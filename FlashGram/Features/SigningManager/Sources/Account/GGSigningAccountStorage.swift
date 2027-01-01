import Foundation
import Security

enum GGSigningAccountStorageError: Error, Equatable {
    case invalidName, limit, unavailable
}

struct GGSigningAccountPreferences: Codable, Equatable, Sendable {
    var serverURLString: String
    var clientInfoOverride: String?
    var selectedTeamID: String?
    var preferredDeviceUDID: String?
    var autoProvision: Bool

    init(serverURLString: String = GGSigningAnisetteConfiguration.defaultServer.absoluteString,
         clientInfoOverride: String? = nil,
         selectedTeamID: String? = nil,
         preferredDeviceUDID: String? = nil,
         autoProvision: Bool = true) {
        self.serverURLString = serverURLString
        self.clientInfoOverride = clientInfoOverride
        self.selectedTeamID = selectedTeamID
        self.preferredDeviceUDID = preferredDeviceUDID
        self.autoProvision = autoProvision
    }

    private enum CodingKeys: String, CodingKey {
        case serverURLString, clientInfoOverride, selectedTeamID, preferredDeviceUDID, autoProvision
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.serverURLString = try container.decodeIfPresent(String.self, forKey: .serverURLString)
            ?? GGSigningAnisetteConfiguration.defaultServer.absoluteString
        self.clientInfoOverride = try container.decodeIfPresent(String.self, forKey: .clientInfoOverride)
        self.selectedTeamID = try container.decodeIfPresent(String.self, forKey: .selectedTeamID)
        self.preferredDeviceUDID = try container.decodeIfPresent(String.self, forKey: .preferredDeviceUDID)
        self.autoProvision = try container.decodeIfPresent(Bool.self, forKey: .autoProvision) ?? true
    }

    var anisetteConfiguration: GGSigningAnisetteConfiguration {
        let trimmedURL = self.serverURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        let url: URL
        if let candidate = URL(string: trimmedURL),
           let scheme = candidate.scheme?.lowercased(),
           (scheme == "https" || scheme == "http"),
           candidate.host != nil, candidate.user == nil, candidate.password == nil,
           candidate.query == nil, candidate.fragment == nil,
           !GGSigningAnisetteConfiguration.isClosed(candidate) {
            url = candidate
        } else {
            url = GGSigningAnisetteConfiguration.defaultServer
        }
        let trimmedClient = self.clientInfoOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Apple answers every client whose system is spelled this way with HTTP 503.
        let isUsable = trimmedClient.map { !$0.isEmpty && !$0.contains("<macOS;") } ?? false
        return GGSigningAnisetteConfiguration(baseURL: url, clientInfo: isUsable ? trimmedClient : nil)
    }
}

struct GGSigningAccountCachedMetadata: Codable, Equatable, Sendable {
    var username: String
    var developer: GGSigningAppleDeveloper?
    var teams: [GGSigningAppleTeam]
    var devices: [GGSigningAppleDevice]
    var updatedAt: Date
}

/// App-owned storage for Apple authentication state (the anisette identity and
/// the account session). It is deliberately separate from the IPA library: the
/// Apple password, the SRP secrets and the account tokens never reach the
/// library, are never shared between Telegram accounts and are excluded from
/// backup. Files are readable after the first unlock so background renewal can
/// use the same identity.
struct GGSigningAccountStorage: Sendable {
    static let byteLimit = 64 * 1_024
    private static let keychainService = "com.local.telegram.signing-manager.apple-account.v1"
    private static let keychainAccount = "active-session"

    /// The only files this store will read or write. A fixed allow-list makes
    /// path traversal impossible even if a name is ever built from input.
    enum File: String, CaseIterable, Sendable {
        case account = "account.json"
        case anisette = "anisette.json"
        case session = "session.json"
        case preferences = "preferences.json"
    }

    let root: URL

    init(root: URL) {
        self.root = root
    }

    static func defaultRoot() throws -> URL {
        return try GGSigningLocations.defaultRoot().appendingPathComponent("Account", isDirectory: true)
    }

    func prepare() throws {
        var directory = self.root
        let manager = FileManager.default
        do {
            #if os(iOS)
            let attributes: [FileAttributeKey: Any] = [
                .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
                .posixPermissions: 0o700
            ]
            #else
            let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
            #endif
            try manager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: attributes
            )
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
        } catch {
            throw GGSigningAccountStorageError.unavailable
        }
    }

    func read(_ file: File) throws -> Data? {
        let url = self.url(for: file)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            let data = try Data(contentsOf: url)
            guard data.count <= Self.byteLimit else { throw GGSigningAccountStorageError.limit }
            return data
        } catch let error as GGSigningAccountStorageError {
            throw error
        } catch {
            throw GGSigningAccountStorageError.unavailable
        }
    }

    func write(_ data: Data, to file: File) throws {
        guard data.count <= Self.byteLimit else { throw GGSigningAccountStorageError.limit }
        try self.prepare()
        do {
            #if os(iOS)
            let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            #else
            let options: Data.WritingOptions = [.atomic]
            #endif
            try data.write(to: self.url(for: file), options: options)
        } catch {
            throw GGSigningAccountStorageError.unavailable
        }
    }

    func remove(_ file: File) throws {
        let url = self.url(for: file)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            throw GGSigningAccountStorageError.unavailable
        }
    }

    func erase() throws {
        try? self.clearAccount()
        guard FileManager.default.fileExists(atPath: self.root.path) else { return }
        do {
            try FileManager.default.removeItem(at: self.root)
        } catch {
            throw GGSigningAccountStorageError.unavailable
        }
    }

    func loadPreferences() -> GGSigningAccountPreferences {
        guard let data = try? self.read(.preferences),
              var decoded = try? JSONDecoder().decode(GGSigningAccountPreferences.self, from: data) else {
            return GGSigningAccountPreferences()
        }
        if let server = URL(string: decoded.serverURLString), GGSigningAnisetteConfiguration.isClosed(server) {
            decoded.serverURLString = GGSigningAnisetteConfiguration.defaultServer.absoluteString
        }
        return decoded
    }

    func savePreferences(_ preferences: GGSigningAccountPreferences) throws {
        let encoded = try JSONEncoder().encode(preferences)
        try self.write(encoded, to: .preferences)
    }

    func loadMetadata() -> GGSigningAccountCachedMetadata? {
        guard let data = try? self.read(.session) else { return nil }
        return try? JSONDecoder().decode(GGSigningAccountCachedMetadata.self, from: data)
    }

    func saveMetadata(_ metadata: GGSigningAccountCachedMetadata) throws {
        let encoded = try JSONEncoder().encode(metadata)
        try self.write(encoded, to: .session)
    }

    func loadAccount() -> GGSigningAppleAccount? {
        var query = Self.keychainQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess,
           let data = result as? Data,
           data.count <= Self.byteLimit,
           let decoded = try? JSONDecoder().decode(GGSigningAppleAccount.self, from: data) {
            return decoded
        }
        if let fallback = try? self.read(.account),
           let decoded = try? JSONDecoder().decode(GGSigningAppleAccount.self, from: fallback) {
            return decoded
        }
        return nil
    }

    func saveAccount(_ account: GGSigningAppleAccount) throws {
        let encoded = try JSONEncoder().encode(account)
        guard encoded.count <= Self.byteLimit else { throw GGSigningAccountStorageError.limit }
        let attributes: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: encoded
        ]
        var keychainSaved = false
        let status = SecItemUpdate(Self.keychainQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess {
            keychainSaved = true
        } else {
            if status != errSecItemNotFound {
                _ = SecItemDelete(Self.keychainQuery as CFDictionary)
            }
            let addQuery = Self.keychainQuery.merging(attributes) { _, new in new }
            if SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess {
                keychainSaved = true
            }
        }
        let fileSaved = (try? self.write(encoded, to: .account)) != nil
        guard keychainSaved || fileSaved else {
            throw GGSigningAccountStorageError.unavailable
        }
    }

    func clearAccount() throws {
        let status = SecItemDelete(Self.keychainQuery as CFDictionary)
        try? self.remove(.account)
        try? self.remove(.session)
        let missingEntitlement: OSStatus = -34018
        if status != errSecSuccess && status != errSecItemNotFound && status != missingEntitlement {
            if FileManager.default.fileExists(atPath: self.url(for: .account).path) {
                throw GGSigningAccountStorageError.unavailable
            }
        }
    }

    private static var keychainQuery: [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecAttrSynchronizable as String: false
        ]
        #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        return query
    }

    private func url(for file: File) -> URL {
        return self.root.appendingPathComponent(file.rawValue, isDirectory: false)
    }
}
