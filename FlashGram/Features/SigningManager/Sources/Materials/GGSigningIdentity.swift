import CryptoKit
import Foundation
import Security

enum GGSigningMaterialError: Error, Equatable {
    case file, limit, passwordOrDamagedPKCS12, invalidIdentity, multipleIdentities
    case unsupportedKey, keyMismatch, duplicate, keychainLocked, keychain, corruptStore
    case noMatchingCertificate, unsupportedSystem
}

struct GGSigningCertificateInfo: Codable, Equatable, Identifiable {
    // The leaf certificate's hash, not a claimed Apple account or Team ID.
    let id: String
    let subject: String
    let keyType: GGSigningKeyType
    let notValidBefore: Date?
    let notValidAfter: Date?
    let importedAt: Date

    var expirySource: GGSigningExpirySource { GGSigningExpirySource(kind: .certificate, id: self.id, expiry: self.notValidAfter) }
}

enum GGSigningKeyType: String, Codable { case rsa, ec }

protocol GGSigningPKCS12Client {
    func unpack(_ data: Data, options: [String: Any]) -> (OSStatus, CFArray?)
}

struct GGSigningSystemPKCS12: GGSigningPKCS12Client {
    func unpack(_ data: Data, options: [String: Any]) -> (OSStatus, CFArray?) {
        var result: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &result)
        return (status, result)
    }
}

/// In-memory only until the user confirms import. Neither the PKCS#12 nor its password is retained.
struct GGSigningPreparedIdentity {
    let certificate: SecCertificate
    let privateKey: SecKey
    let chain: [Data]
    let info: GGSigningCertificateInfo
}

enum GGSigningIdentity {
    static let pkcs12ByteLimit = 4 * 1_024 * 1_024
    static let certificateByteLimit = 65_536
    static let chainCountLimit = 8

    static func prepare(pkcs12: Data, password: String, now: Date = Date(),
                        client: GGSigningPKCS12Client = GGSigningSystemPKCS12()) throws -> GGSigningPreparedIdentity {
        guard !pkcs12.isEmpty, pkcs12.count <= self.pkcs12ByteLimit, password.utf8.count <= 4_096 else {
            throw GGSigningMaterialError.limit
        }
        var options: [String: Any] = [kSecImportExportPassphrase as String: password]
        if #available(iOS 18.0, macOS 15.0, *) {
            options[kSecImportToMemoryOnly as String] = true
        } else {
            #if !os(iOS)
            // macOS otherwise imports into the default keychain *during review*.
            throw GGSigningMaterialError.unsupportedSystem
            #endif
        }
        let (status, result) = client.unpack(pkcs12, options: options)
        if status == errSecAuthFailed || status == errSecDecode { throw GGSigningMaterialError.passwordOrDamagedPKCS12 }
        guard status == errSecSuccess, let items = result as? [[String: Any]], !items.isEmpty else {
            throw GGSigningMaterialError.invalidIdentity
        }
        guard items.count == 1 else { throw GGSigningMaterialError.multipleIdentities }
        guard let value = items[0][kSecImportItemIdentity as String],
              CFGetTypeID(value as CFTypeRef) == SecIdentityGetTypeID() else {
            throw GGSigningMaterialError.invalidIdentity
        }
        // CF type identity was checked before the cast; no unchecked cast of file-supplied objects.
        let identity = value as! SecIdentity
        var certificate: SecCertificate?
        var privateKey: SecKey?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess,
              SecIdentityCopyPrivateKey(identity, &privateKey) == errSecSuccess,
              let certificate, let privateKey else { throw GGSigningMaterialError.invalidIdentity }
        let info = try self.info(certificate: certificate, privateKey: privateKey, now: now)
        var chain = [SecCertificateCopyData(certificate) as Data]
        if let value = items[0][kSecImportItemCertChain as String] {
            guard let supplied = value as? [Any] else { throw GGSigningMaterialError.invalidIdentity }
            guard supplied.count <= self.chainCountLimit else { throw GGSigningMaterialError.limit }
            for value in supplied {
                guard CFGetTypeID(value as CFTypeRef) == SecCertificateGetTypeID() else {
                    throw GGSigningMaterialError.invalidIdentity
                }
                let item = value as! SecCertificate
                let data = SecCertificateCopyData(item) as Data
                guard data.count <= self.certificateByteLimit else { throw GGSigningMaterialError.limit }
                if !chain.contains(data) { chain.append(data) }
            }
        }
        try self.validateChain(chain)
        return GGSigningPreparedIdentity(certificate: certificate, privateKey: privateKey, chain: chain, info: info)
    }

    static func info(certificate: SecCertificate, privateKey: SecKey, now: Date) throws -> GGSigningCertificateInfo {
        guard now.timeIntervalSince1970.isFinite else { throw GGSigningMaterialError.invalidIdentity }
        let data = SecCertificateCopyData(certificate) as Data
        guard !data.isEmpty, data.count <= self.certificateByteLimit else { throw GGSigningMaterialError.limit }
        let keyType = try self.verifyKeyPair(certificate: certificate, privateKey: privateKey)
        let subject = (SecCertificateCopySubjectSummary(certificate) as String?) ?? ""
        guard subject.utf8.count <= 1_024 else { throw GGSigningMaterialError.limit }
        var start: Date?
        var end: Date?
        if #available(iOS 18.0, macOS 15.0, *) {
            start = SecCertificateCopyNotValidBeforeDate(certificate) as Date?
            end = SecCertificateCopyNotValidAfterDate(certificate) as Date?
        }
        guard start?.timeIntervalSince1970.isFinite != false, end?.timeIntervalSince1970.isFinite != false else {
            throw GGSigningMaterialError.invalidIdentity
        }
        if let start, let end, end <= start { throw GGSigningMaterialError.invalidIdentity }
        // On older systems dates are Unknown, never guessed from a profile or display name.
        return GGSigningCertificateInfo(id: self.hash(data), subject: subject, keyType: keyType,
                                        notValidBefore: start, notValidAfter: end, importedAt: now)
    }

    /// Proves possession and correspondence only. NOT Apple trust, revocation, code signing or CMS verification.
    @discardableResult
    static func verifyKeyPair(certificate: SecCertificate, privateKey: SecKey) throws -> GGSigningKeyType {
        guard let publicKey = SecCertificateCopyKey(certificate),
              let attributes = SecKeyCopyAttributes(privateKey) as? [String: Any],
              let type = attributes[kSecAttrKeyType as String] as? String,
              let bits = attributes[kSecAttrKeySizeInBits as String] as? Int,
              attributes[kSecAttrKeyClass as String] as? String == (kSecAttrKeyClassPrivate as String) else {
            throw GGSigningMaterialError.unsupportedKey
        }
        let keyType: GGSigningKeyType
        let algorithm: SecKeyAlgorithm
        if type == (kSecAttrKeyTypeRSA as String), bits >= 2_048, bits <= 8_192 {
            keyType = .rsa
            algorithm = .rsaSignatureMessagePKCS1v15SHA256
        } else if type == (kSecAttrKeyTypeECSECPrimeRandom as String), [256, 384, 521].contains(bits) {
            keyType = .ec
            algorithm = .ecdsaSignatureMessageX962SHA256
        } else { throw GGSigningMaterialError.unsupportedKey }
        guard SecKeyIsAlgorithmSupported(privateKey, .sign, algorithm),
              SecKeyIsAlgorithmSupported(publicKey, .verify, algorithm) else { throw GGSigningMaterialError.unsupportedKey }
        var challenge = Data(count: 32)
        let status = challenge.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, bytes.count, bytes.baseAddress!)
        }
        guard status == errSecSuccess else { throw GGSigningMaterialError.invalidIdentity }
        var signError: Unmanaged<CFError>?
        defer { _ = signError?.takeRetainedValue() }
        guard let signature = SecKeyCreateSignature(privateKey, algorithm, challenge as CFData, &signError) else {
            throw GGSigningMaterialError.keyMismatch
        }
        var verifyError: Unmanaged<CFError>?
        defer { _ = verifyError?.takeRetainedValue() }
        guard SecKeyVerifySignature(publicKey, algorithm, challenge as CFData, signature, &verifyError) else {
            throw GGSigningMaterialError.keyMismatch
        }
        return keyType
    }

    static func validateChain(_ chain: [Data]) throws {
        guard !chain.isEmpty, chain.count <= self.chainCountLimit, Set(chain).count == chain.count,
              chain.allSatisfy({ !$0.isEmpty && $0.count <= self.certificateByteLimit &&
                  SecCertificateCreateWithData(nil, $0 as CFData) != nil }) else {
            throw GGSigningMaterialError.invalidIdentity
        }
    }

    static func hash(_ data: Data) -> String {
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func validHash(_ value: String) -> Bool {
        return value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
