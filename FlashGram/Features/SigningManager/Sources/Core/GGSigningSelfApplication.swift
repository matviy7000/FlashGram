import Foundation
import ZIPFoundation

struct GGSigningSelfApplication: Sendable {
    let bundleURL: URL
    let displayName: String
    let bundleIdentifier: String
    let version: String
    let build: String
    let expiresAt: Date?

    static let archiveName = "Installed-FlashGram.ipa"

    init?(bundle: Bundle) {
        guard bundle.object(forInfoDictionaryKey: "FlashGramSideload") as? Bool == true,
              bundle.bundleURL.pathExtension == "app", let identifier = bundle.bundleIdentifier,
              let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return nil }
        self.bundleURL = bundle.bundleURL.resolvingSymlinksInPath()
        let rawDisplayName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawName = (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawDisplayName, !rawDisplayName.isEmpty {
            self.displayName = rawDisplayName
        } else if let rawName, !rawName.isEmpty {
            self.displayName = rawName
        } else {
            self.displayName = self.bundleURL.deletingPathExtension().lastPathComponent
        }
        self.bundleIdentifier = identifier
        self.version = version
        self.build = build
        let profileURL = self.bundleURL.appendingPathComponent("embedded.mobileprovision")
        if let size = try? GGSigningStorage.regularFile(profileURL), size <= 4 * 1_024 * 1_024,
           let data = try? Data(contentsOf: profileURL) {
            self.expiresAt = (try? GGSigningProfileParser.parse(data))?.expirationDate
        } else {
            self.expiresAt = nil
        }
    }

    func matches(_ application: GGSigningApplication) -> Bool {
        guard let main = application.mainBundle else { return false }
        return main.bundleIdentifier == self.bundleIdentifier && main.version == self.version && main.build == self.build
    }

    func package(to destination: URL, limits: GGSigningArchiveLimits, cancellation: GGSigningCancellation,
                 progress: (Double) -> Void) throws {
        try Self.package(bundleURL: self.bundleURL, to: destination, limits: limits, cancellation: cancellation, progress: progress)
    }

    static func package(bundleURL: URL, to destination: URL, limits: GGSigningArchiveLimits,
                        cancellation: GGSigningCancellation, progress: (Double) -> Void = { _ in }) throws {
        try cancellation.check()
        try GGSigningStorage.regularDirectory(bundleURL)
        guard bundleURL.pathExtension == "app" else { throw GGSigningError.invalidApplication }
        let manager = FileManager.default
        let attributes: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        var enumerationError: Error?
        guard let files = manager.enumerator(at: bundleURL, includingPropertiesForKeys: Array(attributes), errorHandler: { _, error in
            enumerationError = error
            return false
        }) else { throw GGSigningError.storage }
        let payload = ["Payload", bundleURL.lastPathComponent]
        var directories: [String] = []
        var sources: [(path: String, url: URL, size: UInt64)] = []
        var paths = Set<String>()
        var expanded: UInt64 = 0
        while let file = files.nextObject() as? URL {
            try cancellation.check()
            let values = try file.resourceValues(forKeys: attributes)
            let level = files.level
            guard values.isSymbolicLink == false, (1...30).contains(level), level <= directories.count + 1 else {
                throw GGSigningError.unsafePath
            }
            let components = Array(directories.prefix(level - 1)) + [file.lastPathComponent]
            if values.isDirectory == true {
                directories = components
                continue
            }
            let path = (payload + components).joined(separator: "/")
            let key = try GGSigningArchivePolicy.pathKey(path, directory: false)
            guard paths.insert(key).inserted else { throw GGSigningError.duplicatePath }
            let size = try GGSigningStorage.regularFile(file)
            guard sources.count < limits.entryCount, size <= limits.entryBytes, size <= limits.expandedBytes - expanded else {
                throw GGSigningError.archiveLimit
            }
            expanded += size
            sources.append((path, file, size))
        }
        if let enumerationError { throw enumerationError }
        guard expanded > 0 else { throw GGSigningError.invalidApplication }
        let filesystem = try manager.attributesOfFileSystem(forPath: destination.deletingLastPathComponent().path)
        guard let free = filesystem[.systemFreeSize] as? NSNumber else { throw GGSigningError.insufficientSpace }
        try GGSigningStorage.requireCopySpace(archiveBytes: min(expanded, limits.archiveBytes), analysisBytes: 0,
                                             reserveBytes: limits.reserveBytes, freeBytes: free.uint64Value)
        let archive = try Archive(url: destination, accessMode: .create)
        // A fixed timestamp and sorted paths make retries over this installation deduplicate.
        let modification = Date(timeIntervalSince1970: 946_728_000)
        var written: UInt64 = 0
        for source in sources.sorted(by: { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }) {
            try cancellation.check()
            let handle = try FileHandle(forReadingFrom: source.url)
            defer { try? handle.close() }
            let permissions: UInt16 = manager.isExecutableFile(atPath: source.url.path) ? 0o755 : 0o644
            try archive.addEntry(with: source.path, type: .file, uncompressedSize: Int64(source.size),
                                 modificationDate: modification, permissions: permissions, compressionMethod: .deflate) { position, count in
                try cancellation.check()
                guard position >= 0 else { throw GGSigningError.corruptEntry }
                try handle.seek(toOffset: UInt64(position))
                let bytes = try handle.read(upToCount: count) ?? Data()
                guard bytes.count == count else { throw GGSigningError.corruptEntry }
                return bytes
            }
            guard try GGSigningStorage.regularFile(destination) <= limits.archiveBytes else { throw GGSigningError.archiveLimit }
            written += source.size
            progress(Double(written) / Double(expanded))
        }
    }
}
