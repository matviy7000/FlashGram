import Foundation
import Security

enum GGSigningCSRError: Error, Equatable {
    case keyGenerationFailed
    case signingFailed
}

struct GGSigningGeneratedCSR {
    let pemString: String
    let privateKey: SecKey
    let privateKeyData: Data
}

/// Retain the CSR key until Apple's issued certificate is safely stored. The portal may
/// accept a request even when the client receives a timeout or is terminated.
struct GGSigningPendingCSR: Codable, Sendable {
    let pem: String
    let privateKeyData: Data

    private static func query(teamID: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.local.telegram.signing-manager.pending-csr.v1",
         kSecAttrAccount as String: teamID,
         kSecAttrSynchronizable as String: false]
    }

    static func load(teamID: String) throws -> Self? {
        var query = self.query(teamID: teamID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, data.count <= 64 * 1024 else {
            throw GGSigningMaterialError.keychain
        }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    static func loadOrCreate(teamID: String) throws -> Self {
        if let pending = try self.load(teamID: teamID) { return pending }
        let generated = try GGSigningCSR.generate()
        let pending = Self(pem: generated.pemString, privateKeyData: generated.privateKeyData)
        var attributes = self.query(teamID: teamID)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attributes[kSecValueData as String] = try JSONEncoder().encode(pending)
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem, let existing = try self.load(teamID: teamID) { return existing }
        guard status == errSecSuccess else { throw GGSigningMaterialError.keychain }
        return pending
    }

    static func remove(teamID: String) {
        SecItemDelete(self.query(teamID: teamID) as CFDictionary)
    }
}

/// Generates an in-memory RSA-2048 key pair and a PKCS#10 Certificate Signing
/// Request (PEM) accepted by `ios/submitDevelopmentCSR.action`, using only
/// Security.framework and deterministic DER encoding.
enum GGSigningCSR {
    static func reconstructPrivateKey(from data: Data) throws -> SecKey {
        var unmanagedError: Unmanaged<CFError>?
        defer { _ = unmanagedError?.takeRetainedValue() }
        guard !data.isEmpty, data.count <= 32_768,
              let key = SecKeyCreateWithData(data as CFData, [
                  kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                  kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
                  kSecAttrIsPermanent as String: false
              ] as CFDictionary, &unmanagedError) else {
            throw GGSigningCSRError.keyGenerationFailed
        }
        return key
    }

    static func generate(commonName: String = "FlashGram",
                         organizationName: String = "FlashGram") throws -> GGSigningGeneratedCSR {
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits: 2048,
            kSecAttrIsPermanent: false
        ]
        var unmanagedError: Unmanaged<CFError>?
        defer { _ = unmanagedError?.takeRetainedValue() }
        guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &unmanagedError),
              let privateKeyData = SecKeyCopyExternalRepresentation(privateKey, &unmanagedError) as Data?,
              !privateKeyData.isEmpty,
              let publicKey = SecKeyCopyPublicKey(privateKey),
              let publicKeyPKCS1 = SecKeyCopyExternalRepresentation(publicKey, &unmanagedError) as Data?,
              !publicKeyPKCS1.isEmpty else {
            throw GGSigningCSRError.keyGenerationFailed
        }

        let cn = commonName.trimmingCharacters(in: .whitespacesAndNewlines)
        let org = organizationName.trimmingCharacters(in: .whitespacesAndNewlines)
        let subject = DER.sequence(
            Self.rdn(oidTail: 6, value: "US", printable: true),
            Self.rdn(oidTail: 8, value: "CA", printable: false),
            Self.rdn(oidTail: 7, value: "Cupertino", printable: false),
            Self.rdn(oidTail: 10, value: org.isEmpty ? "FlashGram" : org, printable: false),
            Self.rdn(oidTail: 3, value: cn.isEmpty ? "FlashGram" : cn, printable: false)
        )

        let rsaOID = [1, 2, 840, 113549, 1, 1]
        let spki = DER.sequence(
            Self.algorithmIdentifier(rsaOID + [1]),
            DER.bitString([UInt8](publicKeyPKCS1))
        )
        let extensionRequest = DER.sequence(
            DER.oid([1, 2, 840, 113549, 1, 9, 14]),
            DER.field(0x31, DER.sequence())
        )
        let certificationRequestInfo = DER.sequence(
            DER.integer(0),
            subject,
            spki,
            DER.field(0xA0, extensionRequest)
        )

        let message = Data(certificationRequestInfo)
        let algorithm = SecKeyAlgorithm.rsaSignatureMessagePKCS1v15SHA256
        guard let signature = SecKeyCreateSignature(privateKey, algorithm, message as CFData, &unmanagedError) as Data?,
              SecKeyVerifySignature(publicKey, algorithm, message as CFData, signature as CFData, &unmanagedError) else {
            throw GGSigningCSRError.signingFailed
        }

        let csrDER = Data(DER.sequence(
            certificationRequestInfo,
            Self.algorithmIdentifier(rsaOID + [11]),
            DER.bitString([UInt8](signature))
        ))
        let base64 = csrDER.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        let pem = "-----BEGIN CERTIFICATE REQUEST-----\n\(base64)\n-----END CERTIFICATE REQUEST-----\n"
        return GGSigningGeneratedCSR(pemString: pem, privateKey: privateKey, privateKeyData: privateKeyData)
    }

    private static func rdn(oidTail: Int, value: String, printable: Bool) -> [UInt8] {
        let stringTag: UInt8 = printable ? 0x13 : 0x0C
        return DER.field(0x31, DER.sequence(
            DER.oid([2, 5, 4, oidTail]),
            DER.field(stringTag, Array(value.utf8))
        ))
    }

    private static func algorithmIdentifier(_ arcs: [Int]) -> [UInt8] {
        return DER.sequence(DER.oid(arcs), DER.field(0x05, []))
    }

    private enum DER {
        static func digits(_ number: Int, base: Int) -> [UInt8] {
            var value = number
            var bytes: [UInt8] = []
            repeat {
                bytes.append(UInt8(value % base))
                value /= base
            } while value > 0
            return bytes.reversed()
        }

        static func field(_ tag: UInt8, _ value: [UInt8]) -> [UInt8] {
            let lengthBytes = Self.digits(value.count, base: 256)
            let header = value.count < 128
                ? [tag, UInt8(value.count)]
                : [tag, 0x80 | UInt8(lengthBytes.count)] + lengthBytes
            return header + value
        }

        static func sequence(_ parts: [UInt8]...) -> [UInt8] {
            return Self.field(0x30, parts.flatMap { $0 })
        }

        static func bitString(_ bytes: [UInt8]) -> [UInt8] {
            return Self.field(0x03, [0x00] + bytes)
        }

        static func integer(_ value: Int) -> [UInt8] {
            let bytes = Self.digits(value, base: 256)
            return Self.field(0x02, bytes[0] >= 0x80 ? [0x00] + bytes : bytes)
        }

        static func oid(_ arcs: [Int]) -> [UInt8] {
            let combined = [40 * arcs[0] + arcs[1]] + arcs.dropFirst(2)
            var encoded: [UInt8] = []
            for arc in combined {
                var sub = Self.digits(arc, base: 128)
                for index in 0..<(sub.count - 1) {
                    sub[index] |= 0x80
                }
                encoded.append(contentsOf: sub)
            }
            return Self.field(0x06, encoded)
        }
    }
}
