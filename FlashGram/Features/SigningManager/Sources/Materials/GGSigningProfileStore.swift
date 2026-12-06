import Foundation

struct GGSigningImportedProfile: Codable, Equatable, Identifiable {
    let id: String
    let importedAt: Date
    let metadata: GGSigningProfileMetadata

    var expirySource: GGSigningExpirySource { GGSigningExpirySource(kind: .profile, id: self.id, expiry: self.metadata.expirationDate) }
}

/// Stores original CMS bytes, never a fabricated or re-serialized Apple provisioning profile.
/// Certificate membership is checked, but CMS trust is still explicitly unavailable.
final class GGSigningProfileStore {
    static let byteLimit = 4 * 1_024 * 1_024
    static let countLimit = 128
    static let metadataByteLimit = 64 * 1_024
    private let root: URL
    private let manager = FileManager.default
    private let removeStagingItem: (URL) throws -> Void
    private var profiles: URL { self.root.appendingPathComponent("Profiles", isDirectory: true) }
    private var staging: URL { self.root.appendingPathComponent("ProfileStaging", isDirectory: true) }

    init(root: URL, removeStagingItem: @escaping (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) {
        self.root = root
        self.removeStagingItem = removeStagingItem
    }

    func prepare() throws {
        try self.directory(self.root)
        try self.directory(self.profiles)
        try self.directory(self.staging)
        // Preflight the whole set before the first deletion. An unknown entry or link
        // must leave even otherwise valid abandoned work untouched for investigation.
        let abandoned = try self.manager.contentsOfDirectory(at: self.staging, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        for url in abandoned {
            let properties = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard UUID(uuidString: url.lastPathComponent) != nil,
                  properties.isDirectory == true, properties.isSymbolicLink != true else {
                throw GGSigningMaterialError.corruptStore
            }
        }
        for url in abandoned { try self.removeStagingItem(url) }
    }

    func review(_ data: Data, certificates: [GGSigningCertificateInfo], now: Date = Date()) throws -> GGSigningImportedProfile {
        guard !data.isEmpty, data.count <= Self.byteLimit else { throw GGSigningMaterialError.limit }
        guard now.timeIntervalSince1970.isFinite else { throw GGSigningMaterialError.corruptStore }
        let metadata = try GGSigningProfileParser.parse(data)
        guard certificates.contains(where: { metadata.developerCertificateSHA256.contains($0.id) }) else {
            throw GGSigningMaterialError.noMatchingCertificate
        }
        return GGSigningImportedProfile(id: GGSigningIdentity.hash(data), importedAt: now, metadata: metadata)
    }

    func insert(_ data: Data, reviewed: GGSigningImportedProfile, certificates: [GGSigningCertificateInfo]) throws {
        let current = try self.review(data, certificates: certificates, now: reviewed.importedAt)
        guard current == reviewed else { throw GGSigningMaterialError.corruptStore }
        let existing = try self.list()
        guard !existing.contains(where: { $0.id == reviewed.id }) else { throw GGSigningMaterialError.duplicate }
        guard existing.count < Self.countLimit else { throw GGSigningMaterialError.limit }
        let metadata = try JSONEncoder().encode(reviewed)
        guard metadata.count <= Self.metadataByteLimit else { throw GGSigningMaterialError.limit }
        let work = self.staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { if self.manager.fileExists(atPath: work.path) { try? self.removeStagingItem(work) } }
        try self.directory(work)
        try self.write(data, to: work.appendingPathComponent("profile.mobileprovision"))
        try self.write(metadata, to: work.appendingPathComponent("metadata.json"))
        try self.manager.moveItem(at: work, to: self.profiles.appendingPathComponent(reviewed.id, isDirectory: true))
    }

    func list() throws -> [GGSigningImportedProfile] {
        let paths = try self.manager.contentsOfDirectory(at: self.profiles, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard paths.count <= Self.countLimit else { throw GGSigningMaterialError.corruptStore }
        var result: [GGSigningImportedProfile] = []
        for path in paths {
            let properties = try path.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard properties.isDirectory == true, properties.isSymbolicLink != true,
                  GGSigningIdentity.validHash(path.lastPathComponent) else { throw GGSigningMaterialError.corruptStore }
            let raw = try GGSigningMaterialFiles.localRead(path.appendingPathComponent("profile.mobileprovision"), byteLimit: Self.byteLimit, cancellation: GGSigningCancellation())
            let saved = try GGSigningMaterialFiles.localRead(path.appendingPathComponent("metadata.json"), byteLimit: Self.metadataByteLimit, cancellation: GGSigningCancellation())
            let row: GGSigningImportedProfile
            do { row = try JSONDecoder().decode(GGSigningImportedProfile.self, from: saved) }
            catch { throw GGSigningMaterialError.corruptStore }
            guard row.id == path.lastPathComponent, GGSigningIdentity.hash(raw) == row.id,
                  row.importedAt.timeIntervalSince1970.isFinite,
                  try GGSigningProfileParser.parse(raw) == row.metadata, !row.metadata.cmsVerified else {
                throw GGSigningMaterialError.corruptStore
            }
            result.append(row)
        }
        return result.sorted { $0.importedAt > $1.importedAt }
    }

    func signingBytes(_ profile: GGSigningImportedProfile, cancellation: GGSigningCancellation) throws -> Data {
        guard GGSigningIdentity.validHash(profile.id) else { throw GGSigningMaterialError.corruptStore }
        let folder = self.profiles.appendingPathComponent(profile.id, isDirectory: true)
        try GGSigningStorage.regularDirectory(folder)
        let bytes = try GGSigningMaterialFiles.localRead(folder.appendingPathComponent("profile.mobileprovision"),
                                                         byteLimit: Self.byteLimit, cancellation: cancellation)
        guard GGSigningIdentity.hash(bytes) == profile.id, try GGSigningProfileParser.parse(bytes) == profile.metadata else {
            throw GGSigningMaterialError.corruptStore
        }
        return bytes
    }

    func remove(id: String) throws {
        guard GGSigningIdentity.validHash(id) else { throw GGSigningMaterialError.corruptStore }
        let source = self.profiles.appendingPathComponent(id, isDirectory: true)
        let properties = try source.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard properties.isDirectory == true, properties.isSymbolicLink != true else { throw GGSigningMaterialError.corruptStore }
        let trash = self.staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try self.manager.moveItem(at: source, to: trash)
        // The rename is the committed removal. A cleanup failure must not report it as undone;
        // prepare() retries removal of this known, app-owned UUID directory on restart.
        try? self.removeStagingItem(trash)
    }

    private func directory(_ url: URL) throws {
        try self.manager.createDirectory(at: url, withIntermediateDirectories: true, attributes: self.directoryAttributes)
        let properties = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard properties.isDirectory == true, properties.isSymbolicLink != true else { throw GGSigningMaterialError.corruptStore }
        // Existing directories also need protection; creation attributes do not update them.
        try self.manager.setAttributes(self.directoryAttributes, ofItemAtPath: url.path)
        try self.excludeBackup(url)
    }

    private var directoryAttributes: [FileAttributeKey: Any] {
        #if os(iOS)
        return [.protectionKey: FileProtectionType.complete]
        #else
        return [.posixPermissions: 0o700]
        #endif
    }

    private var fileAttributes: [FileAttributeKey: Any] {
        #if os(iOS)
        return [.protectionKey: FileProtectionType.complete]
        #else
        return [.posixPermissions: 0o600]
        #endif
    }

    private func write(_ data: Data, to url: URL) throws {
        guard !self.manager.fileExists(atPath: url.path),
              self.manager.createFile(atPath: url.path, contents: nil, attributes: self.fileAttributes) else {
            throw GGSigningMaterialError.file
        }
        try self.excludeBackup(url)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.write(contentsOf: data)
        try file.synchronize()
    }

    private func excludeBackup(_ url: URL) throws {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
}
