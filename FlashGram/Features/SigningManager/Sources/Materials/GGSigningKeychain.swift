import Foundation
import Security

protocol GGSigningKeychainClient {
    func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?)
    func add(_ attributes: [String: Any]) -> OSStatus
    func delete(_ query: [String: Any]) -> OSStatus
}

struct GGSigningSystemKeychain: GGSigningKeychainClient {
    func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result)
    }
    func add(_ attributes: [String: Any]) -> OSStatus { SecItemAdd(attributes as CFDictionary, nil) }
    func delete(_ query: [String: Any]) -> OSStatus { SecItemDelete(query as CFDictionary) }
}

/// Worker-confined. One atomic Keychain record contains a key and its exact certificate chain.
/// No PKCS#12 password, source archive, access group, synchronisation or file-based private key.
final class GGSigningKeychain {
    static let identityCountLimit = 32
    static let recordByteLimit = 768 * 1_024
    private let service: String
    private let client: GGSigningKeychainClient

    private struct Record: Codable {
        let version: Int
        let importedAt: Date
        let keyType: GGSigningKeyType
        let privateKey: Data
        let certificates: [Data]
    }

    init(service: String = "com.local.telegram.signing-manager.identities.v1",
         client: GGSigningKeychainClient = GGSigningSystemKeychain()) {
        self.service = service
        self.client = client
    }

    func list() throws -> [GGSigningCertificateInfo] {
        return try self.identifiers().map { try self.read(id: $0).info }.sorted { $0.importedAt > $1.importedAt }
    }

    private func identifiers() throws -> [String] {
        var query = self.query()
        // Enumerate IDs without loading all private keys into one result.
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        let (status, value) = self.client.copy(query)
        if status == errSecItemNotFound { return [] }
        try Self.check(status)
        guard let rows = value as? [[String: Any]], rows.count <= Self.identityCountLimit else {
            throw GGSigningMaterialError.corruptStore
        }
        var result: [String] = []
        var seen = Set<String>()
        for row in rows {
            guard let id = row[kSecAttrAccount as String] as? String, GGSigningIdentity.validHash(id),
                  row[kSecAttrService as String] as? String == self.service,
                  seen.insert(id).inserted else { throw GGSigningMaterialError.corruptStore }
            result.append(id)
        }
        return result
    }

    func insert(_ prepared: GGSigningPreparedIdentity) throws {
        // The UI-confirmed operation rechecks the immutable pair before its single atomic add.
        let current = try GGSigningIdentity.info(certificate: prepared.certificate, privateKey: prepared.privateKey, now: prepared.info.importedAt)
        try GGSigningIdentity.validateChain(prepared.chain)
        guard current == prepared.info, prepared.chain.first == (SecCertificateCopyData(prepared.certificate) as Data) else {
            throw GGSigningMaterialError.invalidIdentity
        }
        let existing = try self.identifiers()
        guard !existing.contains(prepared.info.id) else { throw GGSigningMaterialError.duplicate }
        guard existing.count < Self.identityCountLimit else { throw GGSigningMaterialError.limit }
        var error: Unmanaged<CFError>?
        defer { _ = error?.takeRetainedValue() }
        guard let privateData = SecKeyCopyExternalRepresentation(prepared.privateKey, &error) as Data?,
              !privateData.isEmpty, privateData.count <= 32_768 else { throw GGSigningMaterialError.unsupportedKey }
        let record = Record(version: 1, importedAt: prepared.info.importedAt, keyType: current.keyType,
                            privateKey: privateData, certificates: prepared.chain)
        let data = try JSONEncoder().encode(record)
        guard data.count <= Self.recordByteLimit else { throw GGSigningMaterialError.limit }
        var attributes = self.query(id: prepared.info.id)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attributes[kSecValueData as String] = data
        let status = self.client.add(attributes)
        if status == errSecDuplicateItem { throw GGSigningMaterialError.duplicate }
        try Self.check(status)
    }

    func read(id: String) throws -> GGSigningPreparedIdentity {
        guard GGSigningIdentity.validHash(id) else { throw GGSigningMaterialError.corruptStore }
        var query = self.query(id: id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, value) = self.client.copy(query)
        try Self.check(status)
        guard let data = value as? Data, data.count <= Self.recordByteLimit else { throw GGSigningMaterialError.corruptStore }
        let record: Record
        do { record = try JSONDecoder().decode(Record.self, from: data) }
        catch { throw GGSigningMaterialError.corruptStore }
        guard record.version == 1, record.importedAt.timeIntervalSince1970.isFinite,
              !record.privateKey.isEmpty, record.privateKey.count <= 32_768,
              !record.certificates.isEmpty, record.certificates.count <= GGSigningIdentity.chainCountLimit,
              record.certificates.allSatisfy({ !$0.isEmpty && $0.count <= GGSigningIdentity.certificateByteLimit }),
              let certificate = SecCertificateCreateWithData(nil, record.certificates[0] as CFData),
              GGSigningIdentity.hash(record.certificates[0]) == id else { throw GGSigningMaterialError.corruptStore }
        do { try GGSigningIdentity.validateChain(record.certificates) }
        catch { throw GGSigningMaterialError.corruptStore }
        let type = record.keyType == .rsa ? kSecAttrKeyTypeRSA : kSecAttrKeyTypeECSECPrimeRandom
        var error: Unmanaged<CFError>?
        defer { _ = error?.takeRetainedValue() }
        guard let key = SecKeyCreateWithData(record.privateKey as CFData, [
            kSecAttrKeyType as String: type,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrIsPermanent as String: false,
        ] as CFDictionary, &error) else { throw GGSigningMaterialError.corruptStore }
        let info: GGSigningCertificateInfo
        do { info = try GGSigningIdentity.info(certificate: certificate, privateKey: key, now: record.importedAt) }
        catch { throw GGSigningMaterialError.corruptStore }
        guard info.keyType == record.keyType else { throw GGSigningMaterialError.corruptStore }
        return GGSigningPreparedIdentity(certificate: certificate, privateKey: key, chain: record.certificates, info: info)
    }

    func remove(id: String) throws {
        guard GGSigningIdentity.validHash(id) else { throw GGSigningMaterialError.corruptStore }
        // Always service + exact account. Never delete a key/certificate class or another module's items.
        let status = self.client.delete(self.query(id: id))
        if status != errSecItemNotFound { try Self.check(status) }
    }

    private func query(id: String? = nil) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: self.service,
            kSecAttrSynchronizable as String: false,
        ]
        if let id { query[kSecAttrAccount as String] = id }
        #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        return query
    }

    private static func check(_ status: OSStatus) throws {
        if status == errSecInteractionNotAllowed || status == errSecNotAvailable { throw GGSigningMaterialError.keychainLocked }
        guard status == errSecSuccess else { throw GGSigningMaterialError.keychain }
    }
}
