import CryptoKit
import Foundation

/// Apple Grand Slam authentication handshake (SRP-6a over the RFC 5054 2048-bit
/// group, SHA-256), matching the parameters Apple's GsService2 expects.
///
/// The class is deliberately synchronous: the transport layer owns the requests,
/// this type only owns the mathematics and the derived secrets.
final class GGSigningAppleSRP {
    let username: String
    private let password: String

    /// 256-byte padded server salt, as received in the `init` response.
    var salt: Data?
    /// `B` exactly as it arrived on the wire (used un-padded for the scrambling parameter).
    var serverPublicKey: Data?
    /// `S`, the shared secret; later becomes the HMAC key for `spd`/`et` payloads.
    private(set) var sessionKey: Data?
    var dsid: String?

    private var privateExponent: GGSigningBigUInt?
    private var publicKey: Data?
    private var verificationMessage: Data?

    private static let modulus = GGSigningBigUInt(hex: "AC6BDB41324A9A9BF166DE5E1389582FAF72B6651987EE07FC3192943DB56050A37329CBB4A099ED8193E0757767A13DD52312AB4B03310DCD7F48A9DA04FD50E8083969EDB767B0CF6095179A163AB3661A05FBD5FAAAE82918A9962F0B93B855F97993EC975EEAA80D740ADBF4FF747359D041D5C33EA71D281E446B14773BCA97B43A23FB801676BD207A436C6481F1D2B9078717461A5B9D32E688F87748544523B524B0D57D5EA77A2775D2ECFA032CFBDBF52FB3786160279004E57AE6AF874E7303CE53299CCC041C7BC308D82A5698F3A8D0C38271AE35F8E9DBFBB694B5C803D89F7AE435DE236D525F54759B65E372FCD68EF20FA7111F9E4AFF73")!
    private static let generator = GGSigningBigUInt(2)

    init(username: String, password: String) {
        self.username = username
        self.password = password
    }

    private static func padded(_ value: GGSigningBigUInt) -> Data {
        value.padded(to: 256) ?? Data()
    }

    private static func hash(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    /// Generates `a` and returns `A = g^a mod N`, padded to 256 bytes for the wire.
    func start() -> Data? {
        guard self.publicKey == nil else { return nil }
        var exponent = GGSigningBigUInt.zero
        while exponent.isZero {
            exponent = GGSigningBigUInt(bytes: Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
        }
        self.privateExponent = exponent
        guard let montgomery = GGSigningMontgomery(modulus: Self.modulus) else { return nil }
        let publicKey = Self.padded(montgomery.power(Self.generator, exponent))
        self.publicKey = publicKey
        return publicKey
    }

    /// Computes the client proof `M1` from the server's `init` response.
    /// `salt`/`serverPublicKey` must be assigned before calling.
    func makeVerificationMessage(iterations: Int, passwordIsHexDigest: Bool) -> Data? {
        guard self.verificationMessage == nil,
              let privateExponent = self.privateExponent,
              let publicKey = self.publicKey,
              let salt = self.salt,
              let wireB = self.serverPublicKey,
              iterations > 0,
              let montgomery = GGSigningMontgomery(modulus: Self.modulus)
        else { return nil }

        let modulus = Self.modulus
        let serverPublic = GGSigningBigUInt(bytes: wireB)
        guard !serverPublic.isZero, serverPublic < modulus else { return nil }

        guard let passwordKey = Self.applePasswordKey(
            self.password, salt: salt, iterations: iterations, hexDigest: passwordIsHexDigest
        ) else { return nil }

        let x = GGSigningBigUInt(bytes: Self.hash(salt + Self.hash(Data([0x3a]) + passwordKey)))
        // The scrambling parameter hashes B exactly as received; the proof pads B.
        let u = GGSigningBigUInt(bytes: Self.hash(publicKey + wireB))
        guard !u.isZero else { return nil }

        let group = Self.padded(modulus)
        let generator = Self.padded(Self.generator)
        let k = GGSigningBigUInt(bytes: Self.hash(group + generator))
        let verifier = montgomery.power(Self.generator, x)

        // base = (B - k * v) mod N, with the product reduced first.
        let kv = montgomery.modMultiply(k, verifier)
        var base = serverPublic.adding(modulus.subtracting(kv))
        if !(base < modulus) { base = base.subtracting(modulus) }
        guard !base.isZero else { return nil }

        let exponent = privateExponent.adding(u.multiplied(by: x))
        let secret = Self.padded(montgomery.power(base, exponent))

        let groupProof = Data(zip(Self.hash(group), Self.hash(generator)).map { $0 ^ $1 })
        let identity = groupProof + Self.hash(Data(self.username.utf8)) + salt
        let proof = Self.hash(identity + publicKey + Self.padded(serverPublic) + Self.hash(secret))

        self.sessionKey = secret
        self.verificationMessage = proof
        self.privateExponent = nil
        return proof
    }

    /// Constant-time comparison of the server's `M2`.
    func verifyServerProof(_ serverProof: Data) -> Bool {
        guard let publicKey = self.publicKey,
              let proof = self.verificationMessage,
              let secret = self.sessionKey,
              serverProof.count == 32
        else { return false }
        let expected = Self.hash(publicKey + proof + Self.hash(secret))
        var difference: UInt8 = 0
        for (lhs, rhs) in zip(expected, serverProof) { difference |= lhs ^ rhs }
        return difference == 0
    }

    /// `HMAC-SHA256(S, "apptokens" + dsid + appName)`, sent as `checksum`.
    func makeChecksum(appName: String) -> Data? {
        guard let sessionKey = self.sessionKey, let dsid = self.dsid else { return nil }
        var hmac = CryptoKit.HMAC<SHA256>(key: SymmetricKey(data: sessionKey))
        for component in ["apptokens", dsid, appName] {
            hmac.update(data: Data(component.utf8))
        }
        return Data(hmac.finalize())
    }

    func makeHMACKey(_ label: String) -> Data {
        guard let sessionKey = self.sessionKey else { return Data() }
        var hmac = CryptoKit.HMAC<SHA256>(key: SymmetricKey(data: sessionKey))
        hmac.update(data: Data(label.utf8))
        return Data(hmac.finalize())
    }
    /// After the `complete` step the server hands out a new session key (`sk`)
    /// that replaces the SRP shared secret for `checksum`/`spd`/`et`.
    func adoptSessionKey(_ key: Data) {
        self.sessionKey = key
    }

    /// Apple's password transform: PBKDF2-HMAC-SHA256 over `SHA256(password)`,
    /// or over the lowercase hex form of that digest when the server offers `s2k_fo`.
    private static func applePasswordKey(
        _ password: String, salt: Data, iterations: Int, hexDigest: Bool
    ) -> Data? {
        let digest = Data(SHA256.hash(data: Data(password.utf8)))
        let input: Data
        if hexDigest {
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            input = Data(hex.utf8)
        } else {
            input = digest
        }
        return GGSigningAppleCrypto.pbkdf2SHA256(
            password: input, salt: salt, iterations: iterations, keyLength: 32
        )
    }
}
