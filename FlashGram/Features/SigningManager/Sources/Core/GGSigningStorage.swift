import CryptoKit
import Darwin
import Foundation

struct GGSigningLocalRevision: Codable, Equatable {
    struct Event: Codable, Equatable, Identifiable {
        let id: UUID
        let signedAt: Date
        let expiresAt: Date
    }

    /// Raised when signing starts to change what is inside the copy: 1 puts shifted executables back in order.
    static let currentRecipe = 1

    let id: UUID
    let bytes: UInt64
    let sha256: String
    let signedAt: Date
    let expiresAt: Date
    let earlierEvents: [Event]?
    let bundleIdentifier: String?
    let recipe: Int?

    /// A copy signed by an older FlashGram may still carry a fault that signing repairs now.
    var isCurrentRecipe: Bool { return self.recipe == Self.currentRecipe }
    var fileName: String { return "Signed-\(self.id.uuidString).ipa" }
    var events: [Event] { return [Event(id: self.id, signedAt: self.signedAt, expiresAt: self.expiresAt)] + (self.earlierEvents ?? []) }
}

struct GGSigningInstallationReceipt: Codable, Equatable {
    let revisionID: UUID?
    let bundleIdentifier: String
    let deviceUDID: String
    let installedAt: Date
    let expiresAt: Date?

    func isFor(_ device: String) -> Bool {
        return self.deviceUDID.caseInsensitiveCompare(device) == .orderedSame
    }

    /// Entries of the library whose application has since been installed from another entry. Renewing one of them would
    /// put its older version back over the newer one.
    static func replaced(receipts: [UUID: GGSigningInstallationReceipt], revisions: [UUID: GGSigningLocalRevision],
                         on device: String) -> Set<UUID> {
        let receipts = receipts.filter { $0.value.isFor(device) }
        var installed: [String: (id: UUID, date: Date)] = [:]
        for (id, receipt) in receipts {
            if let known = installed[receipt.bundleIdentifier], known.date >= receipt.installedAt { continue }
            installed[receipt.bundleIdentifier] = (id, receipt.installedAt)
        }
        return Set(receipts.keys).union(revisions.keys).filter { id in
            guard let bundle = receipts[id]?.bundleIdentifier ?? revisions[id]?.bundleIdentifier,
                  let current = installed[bundle] else { return false }
            return current.id != id
        }
    }
}

/// Worker-confined storage. Entries commit by one directory rename, never by overwriting the
/// original IPA or another entry's metadata. This is an app-owned library, not a Telegram account.
final class GGSigningStorage: GGSigningLibraryStore {
    struct Pending {
        let directory: URL
        let application: GGSigningApplication
    }

    let root: URL
    let limits: GGSigningArchiveLimits
    private let manager = FileManager.default
    private let removeStagingItem: (URL) throws -> Void
    private let beforeCommitRename: () -> Void
    private var staging: URL { self.root.appendingPathComponent("Staging", isDirectory: true) }
    private var applications: URL { self.root.appendingPathComponent("Applications", isDirectory: true) }
    private var exports: URL { self.root.appendingPathComponent("Exports", isDirectory: true) }

    init(root: URL, limits: GGSigningArchiveLimits = GGSigningArchiveLimits(),
         removeStagingItem: @escaping (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) },
         beforeCommitRename: @escaping () -> Void = {}) {
        self.root = root
        self.limits = limits
        self.removeStagingItem = removeStagingItem
        self.beforeCommitRename = beforeCommitRename
    }

    static func defaultRoot() throws -> URL {
        return try GGSigningLocations.defaultRoot()
    }

    func prepare() throws {
        try Self.directory(self.root)
        for directory in [self.applications, self.staging, self.exports] {
            try Self.regularDirectory(self.root)
            try Self.directory(directory, withIntermediateDirectories: false)
        }
        // Only our abandoned staging, on first service startup (not while an import is running).
        // Validate the complete cleanup set before removing anything. Unknown work is not ours.
        var abandoned: [URL] = []
        for parent in [self.staging, self.exports] {
            for url in try self.manager.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
                guard UUID(uuidString: url.lastPathComponent) != nil else { throw GGSigningError.corruptLibrary }
                try Self.regularDirectory(url)
                abandoned.append(url)
            }
        }
        for url in abandoned { try self.removeStagingItem(url) }
        if let existing = try? self.load() {
            for application in existing { self.clearUnreferencedRevisions(id: application.id) }
        }
    }

    private func clearUnreferencedRevisions(id: UUID) {
        let folder = self.applications.appendingPathComponent(id.uuidString, isDirectory: true)
        do {
            let active = try self.localRevision(id: id)?.fileName
            for entry in try self.manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                let name = entry.lastPathComponent
                guard name.hasPrefix("Signed-"), entry.pathExtension == "ipa", name != active,
                      UUID(uuidString: String(entry.deletingPathExtension().lastPathComponent.dropFirst(7))) != nil,
                      (try? Self.regularFile(entry)) != nil else { continue }
                try self.removeStagingItem(entry)
            }
        } catch { }
    }

    func load() throws -> [GGSigningApplication] {
        try self.regularLibraryDirectory(self.applications)
        var result: [GGSigningApplication] = []
        for url in try self.manager.contentsOfDirectory(at: self.applications, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
            try Self.regularDirectory(url)
            guard let id = UUID(uuidString: url.lastPathComponent) else { throw GGSigningError.corruptLibrary }
            let data = try self.readMetadata(url.appendingPathComponent("metadata.json"))
            let value: GGSigningApplication
            do { value = try JSONDecoder().decode(GGSigningApplication.self, from: data) }
            catch { throw GGSigningError.corruptLibrary }
            guard value.id == id, value.bundles.count <= 128, value.mainBundle != nil,
                  value.archiveBytes <= self.limits.archiveBytes else { throw GGSigningError.corruptLibrary }
            try Self.regularFile(url.appendingPathComponent("original.ipa"), size: value.archiveBytes)
            result.append(value)
        }
        return result.sorted(by: { $0.importedAt > $1.importedAt })
    }

    func analyze(source: URL, cancellation: GGSigningCancellation, progress: (Double) -> Void) throws -> Pending {
        try cancellation.check()
        try self.regularLibraryDirectory(self.staging)
        let id = UUID()
        let directory = self.staging.appendingPathComponent(id.uuidString, isDirectory: true)
        try Self.directory(directory, withIntermediateDirectories: false)
        do {
            let original = directory.appendingPathComponent("original.ipa")
            let copied = try self.copy(source: source, to: original, cancellation: cancellation, analysisBudget: true) { progress($0 * 0.2) }
            let value = try GGSigningIPAAnalyzer.analyze(
                url: original, workspace: directory, id: id, importedAt: Date(), originalFilename: source.lastPathComponent,
                archiveBytes: copied.bytes, sha256: copied.sha256, limits: self.limits, cancellation: cancellation,
                progress: { progress(0.2 + $0 * 0.8) }
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let metadata = try encoder.encode(value)
            guard UInt64(metadata.count) <= self.limits.metadataBytes else { throw GGSigningError.archiveLimit }
            try Self.write(metadata, to: directory.appendingPathComponent("metadata.json"))
            try cancellation.check()
            return Pending(directory: directory, application: value)
        } catch {
            try? self.manager.removeItem(at: directory)
            throw error
        }
    }

    func importInstalledApplication(_ current: GGSigningSelfApplication, cancellation: GGSigningCancellation,
                                    progress: (Double) -> Void) throws -> GGSigningApplication {
        try self.regularLibraryDirectory(self.staging)
        let work = self.staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try Self.directory(work, withIntermediateDirectories: false)
        defer { try? self.removeStagingItem(work) }
        let source = work.appendingPathComponent(GGSigningSelfApplication.archiveName)
        try current.package(to: source, limits: self.limits, cancellation: cancellation) { progress($0 * 0.6) }
        let pending = try self.analyze(source: source, cancellation: cancellation) { progress(0.6 + $0 * 0.4) }
        defer { try? self.discard(pending) }
        guard current.matches(pending.application) else { throw GGSigningError.invalidApplication }
        if let existing = try self.load().first(where: { $0.archiveSHA256 == pending.application.archiveSHA256 }) {
            return existing
        }
        try self.commit(pending, cancellation: cancellation)
        return pending.application
    }

    func commit(_ pending: Pending, cancellation: GGSigningCancellation) throws {
        try cancellation.check()
        guard pending.directory == self.staging.appendingPathComponent(pending.application.id.uuidString, isDirectory: true) else {
            throw GGSigningError.storage
        }
        try self.regularLibraryDirectory(self.staging)
        try Self.regularDirectory(pending.directory)
        let saved: GGSigningApplication
        do { saved = try JSONDecoder().decode(GGSigningApplication.self, from: self.readMetadata(pending.directory.appendingPathComponent("metadata.json"))) }
        catch { throw GGSigningError.corruptLibrary }
        guard saved == pending.application else { throw GGSigningError.corruptLibrary }
        try Self.regularFile(pending.directory.appendingPathComponent("original.ipa"), size: saved.archiveBytes)
        if try self.load().contains(where: { $0.archiveSHA256 == pending.application.archiveSHA256 }) {
            throw GGSigningError.duplicateApplication
        }
        let destination = self.applications.appendingPathComponent(pending.application.id.uuidString, isDirectory: true)
        // Loading/deduplication can take time. Cancellation still applies right up to the
        // atomic rename, but never retroactively turns a completed rename into a failure.
        self.beforeCommitRename()
        try cancellation.check()
        try self.manager.moveItem(at: pending.directory, to: destination)
    }

    func discard(_ pending: Pending) throws {
        guard pending.directory == self.staging.appendingPathComponent(pending.application.id.uuidString, isDirectory: true) else {
            throw GGSigningError.storage
        }
        try self.regularLibraryDirectory(self.staging)
        if try Self.regularDirectoryIfPresent(pending.directory) {
            try self.manager.removeItem(at: pending.directory)
        }
    }

    func remove(id: UUID) throws {
        let source = self.applications.appendingPathComponent(id.uuidString, isDirectory: true)
        let trash = self.staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try self.regularLibraryDirectory(self.applications)
        try self.regularLibraryDirectory(self.staging)
        try Self.regularDirectory(source)
        // The rename commits removal. Cleanup cannot undo it or offer a destructive retry.
        try self.manager.moveItem(at: source, to: trash)
        try? self.removeStagingItem(trash)
    }

    func iconURL(id: UUID) -> URL {
        return self.applications.appendingPathComponent(id.uuidString).appendingPathComponent("icon.png")
    }

    func createExport(id: UUID, cancellation: GGSigningCancellation) throws -> URL {
        try cancellation.check()
        try self.regularLibraryDirectory(self.exports)
        let directory = self.exports.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try Self.directory(directory, withIntermediateDirectories: false)
        let url = directory.appendingPathComponent("Original.ipa")
        do {
            try self.export(id: id, destination: url, cancellation: cancellation)
            return url
        } catch {
            try? self.manager.removeItem(at: directory)
            throw error
        }
    }

    func localRevision(id: UUID) throws -> GGSigningLocalRevision? {
        let folder = self.applications.appendingPathComponent(id.uuidString, isDirectory: true)
        try Self.regularDirectory(folder)
        let pointer = folder.appendingPathComponent("signed.json")
        guard self.manager.fileExists(atPath: pointer.path) else { return nil }
        let revision = try JSONDecoder().decode(GGSigningLocalRevision.self, from: self.readMetadata(pointer))
        guard revision.bytes <= self.limits.archiveBytes, revision.signedAt < revision.expiresAt,
              revision.sha256.count == 64, revision.events.count <= 20,
              Set(revision.events.map(\.id)).count == revision.events.count,
              revision.events.allSatisfy({ $0.signedAt < $0.expiresAt }) else { throw GGSigningError.corruptLibrary }
        _ = try Self.regularFile(folder.appendingPathComponent(revision.fileName), size: revision.bytes)
        return revision
    }

    func installationReceipt(id: UUID) throws -> GGSigningInstallationReceipt? {
        let folder = self.applications.appendingPathComponent(id.uuidString, isDirectory: true)
        try Self.regularDirectory(folder)
        let file = folder.appendingPathComponent("installed.json")
        guard self.manager.fileExists(atPath: file.path) else { return nil }
        let receipt = try JSONDecoder().decode(GGSigningInstallationReceipt.self, from: self.readMetadata(file))
        guard !receipt.bundleIdentifier.isEmpty, receipt.bundleIdentifier.utf8.count <= 255,
              (20...64).contains(receipt.deviceUDID.count), receipt.deviceUDID.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == "-") }) else { throw GGSigningError.corruptLibrary }
        return receipt
    }

    func recordInstallation(id: UUID, receipt: GGSigningInstallationReceipt) throws {
        let folder = self.applications.appendingPathComponent(id.uuidString, isDirectory: true)
        try Self.regularDirectory(folder)
        guard !receipt.bundleIdentifier.isEmpty, receipt.bundleIdentifier.utf8.count <= 255,
              (20...64).contains(receipt.deviceUDID.count), receipt.deviceUDID.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == "-") }) else { throw GGSigningError.invalidApplication }
        try JSONEncoder().encode(receipt).write(to: folder.appendingPathComponent("installed.json"), options: [.atomic])
    }

    /// Keep the chosen App ID across retries and renewals. Older signed copies
    /// already have an installed identity and retain their original Bundle ID.
    func signingRootIdentifier(id: UUID, proposed: String?) throws -> String? {
        let folder = self.applications.appendingPathComponent(id.uuidString, isDirectory: true)
        try Self.regularDirectory(folder)
        let file = folder.appendingPathComponent("signing-identifier.json")
        if self.manager.fileExists(atPath: file.path) {
            let identifier = try JSONDecoder().decode(String.self, from: self.readMetadata(file))
            guard GGSigningBundleIdentity.isGeneratedRoot(identifier) else { throw GGSigningError.corruptLibrary }
            return identifier
        }
        if let revision = try self.localRevision(id: id) {
            return revision.bundleIdentifier.flatMap { GGSigningBundleIdentity.isGeneratedRoot($0) ? $0 : nil }
        }
        guard let proposed else { return nil }
        guard GGSigningBundleIdentity.isGeneratedRoot(proposed) else { throw GGSigningError.invalidApplication }
        try JSONEncoder().encode(proposed).write(to: file, options: [.atomic])
        return proposed
    }

    @discardableResult
    func replaceSigningRootIdentifier(id: UUID, replacement: String) throws -> String {
        let folder = self.applications.appendingPathComponent(id.uuidString, isDirectory: true)
        try Self.regularDirectory(folder)
        guard GGSigningBundleIdentity.isGeneratedRoot(replacement) else { throw GGSigningError.invalidApplication }
        let file = folder.appendingPathComponent("signing-identifier.json")
        try JSONEncoder().encode(replacement).write(to: file, options: [.atomic])
        return replacement
    }

    func createSignedExport(id: UUID, cancellation: GGSigningCancellation) throws -> URL {
        try cancellation.check()
        guard let revision = try self.localRevision(id: id), revision.expiresAt > Date() else { throw GGSigningError.malformedProfile }
        try self.regularLibraryDirectory(self.exports)
        let work = self.exports.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try Self.directory(work, withIntermediateDirectories: false)
        let url = work.appendingPathComponent("Signed.ipa")
        let source = self.applications.appendingPathComponent(id.uuidString, isDirectory: true).appendingPathComponent(revision.fileName)
        do {
            let copied = try self.copy(source: source, to: url, cancellation: cancellation, analysisBudget: false, progress: { _ in })
            guard copied.bytes == revision.bytes, copied.sha256 == revision.sha256 else { throw GGSigningError.corruptLibrary }
            return url
        } catch {
            try? self.removeStagingItem(work)
            throw error
        }
    }

    func signRevision(id: UUID, cancellation: GGSigningCancellation, progress: (Double) -> Void,
                      allowRepresentationMismatch: Bool = false,
                      sign: (GGSigningApplication, [Data: [GGSigningMachOEntitlementInspection]], URL, URL) throws -> (expiry: Date, bundleIdentifier: String)) throws -> GGSigningLocalRevision {
        try cancellation.check()
        guard let application = try self.load().first(where: { $0.id == id }) else { throw GGSigningError.storage }
        let folder = self.applications.appendingPathComponent(id.uuidString, isDirectory: true)
        let previous = try self.localRevision(id: id)
        let work = self.staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try self.regularLibraryDirectory(self.staging)
        try Self.directory(work, withIntermediateDirectories: false)
        defer { try? self.removeStagingItem(work) }
        let inspections = try self.inspectOriginal(application: application, directory: work, cancellation: cancellation,
                                                   progress: { progress($0 * 0.25) }, allowRepresentationMismatch: allowRepresentationMismatch)
        let signed = work.appendingPathComponent("Signed.ipa")
        let result = try sign(application, inspections, work, signed)
        let expiry = result.expiry
        let bytes = try Self.regularFile(signed)
        let jobID = UUID()
        let fileName = "Signed-\(jobID.uuidString).ipa"
        let destination = folder.appendingPathComponent(fileName)
        let copied = try self.copy(source: signed, to: destination, cancellation: cancellation, analysisBudget: false,
                                   progress: { progress(0.95 + $0 * 0.05) })
        var saved = false
        defer { if !saved { try? self.manager.removeItem(at: destination) } }
        let signedAt = Date()
        guard bytes == copied.bytes, expiry > signedAt else { throw GGSigningError.invalidArchive }
        let history = previous.map { Array($0.events.prefix(19)) }
        let revision = GGSigningLocalRevision(id: jobID, bytes: copied.bytes, sha256: copied.sha256, signedAt: signedAt,
                                             expiresAt: expiry, earlierEvents: history, bundleIdentifier: result.bundleIdentifier,
                                             recipe: GGSigningLocalRevision.currentRecipe)
        let pointer = folder.appendingPathComponent("signed.json")
        try cancellation.check()
        try JSONEncoder().encode(revision).write(to: pointer, options: [.atomic])
        saved = true
        if let previous { try? self.manager.removeItem(at: folder.appendingPathComponent(previous.fileName)) }
        return revision
    }

    func discardExport(_ url: URL) throws {
        let directory = url.deletingLastPathComponent()
        guard directory.deletingLastPathComponent() == self.exports,
              UUID(uuidString: directory.lastPathComponent) != nil else { throw GGSigningError.storage }
        try self.regularLibraryDirectory(self.exports)
        if try Self.regularDirectoryIfPresent(directory) {
            try self.manager.removeItem(at: directory)
        }
    }

    /// Export a separate, hash-checked original. This is explicitly not a newly signed IPA.
    func export(id: UUID, destination: URL, cancellation: GGSigningCancellation) throws {
        guard !self.manager.fileExists(atPath: destination.path) else { throw GGSigningError.storage }
        guard let application = try self.load().first(where: { $0.id == id }) else { throw GGSigningError.storage }
        let source = self.applications.appendingPathComponent(id.uuidString).appendingPathComponent("original.ipa")
        var copied = false
        do {
            let result = try self.copy(source: source, to: destination, cancellation: cancellation, analysisBudget: false, progress: { _ in })
            copied = true
            guard result.bytes == application.archiveBytes, result.sha256 == application.archiveSHA256 else {
                throw GGSigningError.corruptLibrary
            }
        } catch {
            // Failed exclusive creation owns nothing (including a dangling link).
            // copy() cleans its own partial file; only a returned copy is ours here.
            if copied { try? self.manager.removeItem(at: destination) }
            throw error
        }
    }

    func inspectEntitlements(id: UUID, cancellation: GGSigningCancellation,
                             progress: (Double) -> Void = { _ in },
                             allowRepresentationMismatch: Bool = false) throws -> (application: GGSigningApplication, inspections: [Data: [GGSigningMachOEntitlementInspection]]) {
        try cancellation.check()
        guard let application = try self.load().first(where: { $0.id == id }) else { throw GGSigningError.storage }
        let directory = self.staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try self.regularLibraryDirectory(self.staging)
        try Self.directory(directory, withIntermediateDirectories: false)
        defer { try? self.removeStagingItem(directory) }
        let inspections = try self.inspectOriginal(application: application, directory: directory, cancellation: cancellation,
            progress: progress, allowRepresentationMismatch: allowRepresentationMismatch)
        return (application, inspections)
    }

    /// Reinspect only a private copy whose size/SHA-256 matches the committed
    /// original. Re-run bounded ZIP/CRC/inventory checks, then enforce value
    /// preservation in every slice. Neither the original nor metadata is written.
    func preflightOriginal(id: UUID, selections: [GGSigningBundleProfileSelection], context: GGSigningCompatibilityContext,
                           cancellation: GGSigningCancellation, progress: (Double) -> Void = { _ in },
                           allowIdentityRewrite: Bool = false) throws -> GGSigningOriginalPreflightResult {
        try cancellation.check()
        guard let application = try self.load().first(where: { $0.id == id }) else { throw GGSigningError.storage }
        let directory = self.staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try self.regularLibraryDirectory(self.staging)
        try Self.directory(directory, withIntermediateDirectories: false)
        defer { try? self.manager.removeItem(at: directory) }
        return try self.reinspectOriginal(application: application, directory: directory, selections: selections,
            context: context, cancellation: cancellation, progress: progress, allowIdentityRewrite: allowIdentityRewrite)
    }

    /// One synchronous job scope: hash-checked copy -> full reinspection/exact
    /// profile gate -> bounded unpack -> callback -> invalidation/cleanup. A
    /// callback can inspect or sign this tree. The lease expires after it returns.
    func withOriginalWorkspace<Value>(id: UUID, selections: [GGSigningBundleProfileSelection], context: GGSigningCompatibilityContext,
                                      cancellation: GGSigningCancellation, progress: (Double) -> Void = { _ in },
                                      action: (GGSigningOriginalWorkspace) throws -> Value) throws -> Value {
        try cancellation.check()
        guard let application = try self.load().first(where: { $0.id == id }) else { throw GGSigningError.storage }
        let directory = self.staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try self.regularLibraryDirectory(self.staging)
        try Self.directory(directory, withIntermediateDirectories: false)
        var cleanupNeeded = true
        defer { if cleanupNeeded { try? self.removeStagingItem(directory) } }
        let preflight = try self.reinspectOriginal(application: application, directory: directory, selections: selections,
            context: context, cancellation: cancellation, progress: { progress($0 * 0.45) })
        let workspace = try GGSigningOriginalWorkspace.prepare(archiveURL: directory.appendingPathComponent("original.ipa"),
            contents: directory.appendingPathComponent("Contents", isDirectory: true), application: application, preflight: preflight,
            limits: self.limits, cancellation: cancellation, progress: { progress(0.45 + $0 * 0.5) })
        let result = try GGSigningOriginalWorkspace.use(workspace, cancellation: cancellation, action: action)
        cleanupNeeded = false
        // No library mutation has committed. A cleanup failure must not report a
        // completed preparation; the expired lease stays in startup-recoverable staging.
        do { try self.removeStagingItem(directory) }
        catch { throw GGSigningError.storage }
        return result
    }

    private func reinspectOriginal(application: GGSigningApplication, directory: URL, selections: [GGSigningBundleProfileSelection],
                                   context: GGSigningCompatibilityContext, cancellation: GGSigningCancellation,
                                   progress: (Double) -> Void, allowIdentityRewrite: Bool = false) throws -> GGSigningOriginalPreflightResult {
        let inspections = try self.inspectOriginal(application: application, directory: directory, cancellation: cancellation,
            progress: progress, allowRepresentationMismatch: allowIdentityRewrite)
        return try GGSigningOriginalPreflight.assess(application: application, selections: selections, inspections: inspections,
            context: context, cancellation: cancellation, allowIdentityRewrite: allowIdentityRewrite)
    }

    private func inspectOriginal(application: GGSigningApplication, directory: URL, cancellation: GGSigningCancellation,
                                 progress: (Double) -> Void,
                                 allowRepresentationMismatch: Bool = false) throws -> [Data: [GGSigningMachOEntitlementInspection]] {
        let id = application.id
        let source = self.applications.appendingPathComponent(id.uuidString).appendingPathComponent("original.ipa")
        let original = directory.appendingPathComponent("original.ipa")
        let copied = try self.copy(source: source, to: original, cancellation: cancellation, analysisBudget: true) { progress($0 * 0.2) }
        guard copied.bytes == application.archiveBytes, copied.sha256 == application.archiveSHA256 else { throw GGSigningError.corruptLibrary }
        var inspections: [Data: [GGSigningMachOEntitlementInspection]] = [:]
        let reinspected = try GGSigningIPAAnalyzer.analyze(url: original, workspace: directory, id: application.id,
            importedAt: application.importedAt, originalFilename: application.originalFilename, archiveBytes: copied.bytes,
            sha256: copied.sha256, limits: self.limits, cancellation: cancellation, progress: { progress(0.2 + $0 * 0.8) },
            entitlementConsumer: { path, values in
                guard inspections.updateValue(values, forKey: Data(path.utf8)) == nil else { throw GGSigningAssignmentError.invalidInventory }
            },
            allowRepresentationMismatch: allowRepresentationMismatch)
        guard reinspected == application else { throw GGSigningError.corruptLibrary }
        return inspections
    }

    private func copy(source: URL, to destination: URL, cancellation: GGSigningCancellation, analysisBudget: Bool,
                      progress: (Double) -> Void) throws -> (bytes: UInt64, sha256: String) {
        try cancellation.check()
        var properties = stat()
        guard lstat(source.path, &properties) == 0,
              (properties.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), properties.st_size > 0 else {
            throw GGSigningError.invalidArchive
        }
        let size = UInt64(properties.st_size)
        guard size <= self.limits.archiveBytes else { throw GGSigningError.archiveLimit }
        // A complete original plus the largest streamed executable and an emergency reserve.
        let filesystem = try self.manager.attributesOfFileSystem(forPath: destination.deletingLastPathComponent().path)
        guard let free = filesystem[.systemFreeSize] as? NSNumber else { throw GGSigningError.insufficientSpace }
        try Self.requireCopySpace(archiveBytes: size, analysisBytes: analysisBudget ? self.limits.entryBytes : 0,
            reserveBytes: self.limits.reserveBytes, freeBytes: free.uint64Value)
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        try Self.createFile(at: destination)
        var completed = false
        defer { if !completed { try? self.manager.removeItem(at: destination) } }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var bytes: UInt64 = 0
        var hash = SHA256()
        while let chunk = try input.read(upToCount: 256 * 1_024), !chunk.isEmpty {
            try cancellation.check()
            guard UInt64(chunk.count) <= size - bytes else { throw GGSigningError.invalidArchive }
            bytes += UInt64(chunk.count)
            hash.update(data: chunk)
            try output.write(contentsOf: chunk)
            progress(Double(bytes) / Double(size))
        }
        guard bytes == size else { throw GGSigningError.invalidArchive }
        try cancellation.check()
        try output.synchronize()
        completed = true
        return (bytes, hash.finalize().map { String(format: "%02x", $0) }.joined())
    }

    static func requireCopySpace(archiveBytes: UInt64, analysisBytes: UInt64, reserveBytes: UInt64, freeBytes: UInt64) throws {
        // Subtractions after bounds checks avoid overflow even with injected limits.
        guard archiveBytes <= freeBytes, analysisBytes <= freeBytes - archiveBytes,
              reserveBytes <= freeBytes - archiveBytes - analysisBytes else { throw GGSigningError.insufficientSpace }
    }

    static func createFile(at url: URL) throws {
        // fileExists follows links (a dangling link looks absent), and Foundation's
        // createFile can truncate existing targets. Exclusive creation never follows
        // or replaces the final component. This is not an ancestor/race sandbox.
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard descriptor >= 0 else { throw GGSigningError.storage }
        do {
            guard Darwin.close(descriptor) == 0 else { throw GGSigningError.storage }
            try FileManager.default.setAttributes(self.attributes(directory: false), ofItemAtPath: url.path)
            try self.excludeBackup(url)
        } catch {
            // open() succeeded exclusively, so only this new file may be removed.
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    static func write(_ data: Data, to url: URL) throws {
        try self.createFile(at: url)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.write(contentsOf: data)
        try file.synchronize()
    }

    static func directory(_ url: URL, withIntermediateDirectories: Bool = true) throws {
        // lstat observes dangling links too and does not reuse URL resource caches.
        // Only ENOENT allows creation; permissions/I/O failures must not be ignored.
        var properties = stat()
        if lstat(url.path, &properties) == 0 {
            guard (properties.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else { throw GGSigningError.storage }
            try FileManager.default.setAttributes(self.attributes(directory: true), ofItemAtPath: url.path)
            try self.excludeBackup(url)
            return
        }
        guard errno == ENOENT else { throw GGSigningError.storage }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: withIntermediateDirectories, attributes: self.attributes(directory: true))
        guard lstat(url.path, &properties) == 0,
              (properties.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else { throw GGSigningError.storage }
        try self.excludeBackup(url)
    }

    private static func attributes(directory: Bool) -> [FileAttributeKey: Any] {
        #if os(iOS)
        return [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication, .posixPermissions: directory ? 0o700 : 0o600]
        #else
        return [.posixPermissions: directory ? 0o700 : 0o600]
        #endif
    }

    private static func excludeBackup(_ url: URL) throws {
        var path = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try path.setResourceValues(values)
    }

    @discardableResult
    static func regularFile(_ url: URL, size: UInt64? = nil) throws -> UInt64 {
        var properties = stat()
        guard lstat(url.path, &properties) == 0,
              (properties.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), properties.st_size >= 0,
              size == nil || UInt64(properties.st_size) == size else { throw GGSigningError.corruptLibrary }
        return UInt64(properties.st_size)
    }

    static func regularDirectory(_ url: URL) throws {
        guard try self.regularDirectoryIfPresent(url) else { throw GGSigningError.corruptLibrary }
    }

    /// Absence is the only no-op cleanup outcome; a dangling link or an I/O error
    /// is not absence. Like the file helpers, this is not a concurrent-race sandbox.
    static func regularDirectoryIfPresent(_ url: URL) throws -> Bool {
        var properties = stat()
        if lstat(url.path, &properties) != 0 {
            guard errno == ENOENT else { throw GGSigningError.corruptLibrary }
            return false
        }
        guard (properties.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else { throw GGSigningError.corruptLibrary }
        return true
    }

    private func regularLibraryDirectory(_ url: URL) throws {
        // The OS-owned ancestors of root can have legitimate platform links.
        // Check every app-owned ancestor, including a root replaced since prepare.
        try Self.regularDirectory(self.root)
        try Self.regularDirectory(url)
    }

    private func readMetadata(_ url: URL) throws -> Data {
        let size = try Self.regularFile(url)
        guard size > 0, size <= self.limits.metadataBytes, size < UInt64(Int.max) else { throw GGSigningError.corruptLibrary }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: Int(size) + 1) ?? Data()
        guard UInt64(data.count) == size else { throw GGSigningError.corruptLibrary }
        return data
    }
}
