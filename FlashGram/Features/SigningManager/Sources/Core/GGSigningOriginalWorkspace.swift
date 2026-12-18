import CryptoKit
import Foundation
import ZIPFoundation

enum GGSigningWorkspaceError: Error, Equatable {
    case incompatibleProfiles, expired
}

struct GGSigningWorkspaceFile {
    let path: String
    let bytes: UInt64
    let sha256: String
    let executable: Bool
}

/// Worker-confined, synchronous lease over one freshly unpacked original. This
/// is preparation only: no signature, export or installation result is asserted.
/// URLs must not escape the owning callback; this is not a process sandbox for an
/// untrusted signer. Metadata and file hashes are never saved to the library.
final class GGSigningOriginalWorkspace {
    let application: GGSigningApplication
    let preflight: GGSigningOriginalPreflightResult
    let files: [GGSigningWorkspaceFile]
    private let contents: URL
    private var filePaths: Set<Data>
    private var active = true
    private var inUse = false

    fileprivate init(application: GGSigningApplication, preflight: GGSigningOriginalPreflightResult,
                     files: [GGSigningWorkspaceFile], contents: URL) {
        self.application = application
        self.preflight = preflight
        self.files = files
        self.contents = contents
        self.filePaths = Set(files.map { Data($0.path.utf8) })
    }

    func contentsURL() throws -> URL {
        guard self.active else { throw GGSigningWorkspaceError.expired }
        return self.contents
    }

    func fileURL(path: String) throws -> URL {
        guard self.active else { throw GGSigningWorkspaceError.expired }
        // Exact spelling, not Swift's Unicode-normalized String equality.
        guard self.filePaths.contains(Data(path.utf8)) else { throw GGSigningError.unsafePath }
        return self.contents.appendingPathComponent(path)
    }

    func applicationURL() throws -> URL {
        return try self.contentsURL().appendingPathComponent(self.application.rootBundlePath, isDirectory: true)
    }

    func writeSigningMaterial(_ data: Data, inside bundle: GGSigningBundleMetadata, named name: String) throws -> GGSigningWorkspaceFile {
        guard self.active, self.application.bundles.contains(bundle),
              name == "embedded.mobileprovision" || name == "_CodeSignature/CodeResources" || name == "Info.plist",
              !data.isEmpty, data.count <= 4 * 1024 * 1024 else { throw GGSigningError.storage }
        let relative = bundle.path + "/" + name
        if name == "Info.plist" {
            guard self.filePaths.contains(Data(relative.utf8)) else { throw GGSigningError.invalidApplication }
        }
        let target = self.contents.appendingPathComponent(relative)
        let folder = target.deletingLastPathComponent()
        if name == "_CodeSignature/CodeResources" {
            try Self.directory(folder)
        } else {
            try GGSigningStorage.regularDirectory(folder)
        }
        if self.filePaths.contains(Data(relative.utf8)) { _ = try GGSigningStorage.regularFile(target) }
        try data.write(to: target, options: [.atomic])
        self.filePaths.insert(Data(relative.utf8))
        return GGSigningWorkspaceFile(path: relative, bytes: UInt64(data.count),
            sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), executable: false)
    }

    fileprivate func invalidate() { self.active = false }

    static func prepare(archiveURL: URL, contents: URL, application: GGSigningApplication,
                        preflight: GGSigningOriginalPreflightResult, limits: GGSigningArchiveLimits,
                        cancellation: GGSigningCancellation, progress: (Double) -> Void) throws -> GGSigningOriginalWorkspace {
        try cancellation.check()
        guard preflight.isMetadataCompatible else { throw GGSigningWorkspaceError.incompatibleProfiles }
        guard preflight.originalArchiveSHA256 == application.archiveSHA256 else { throw GGSigningError.corruptLibrary }
        try GGSigningStorage.regularFile(archiveURL, size: application.archiveBytes)
        let indexed = try GGSigningZIPPreflight.read(url: archiveURL, limits: limits, cancellation: cancellation)
        let expanded = indexed.reduce(UInt64(0)) { $0 + $1.expandedBytes }
        guard expanded == application.expandedBytes else { throw GGSigningError.corruptLibrary }
        try self.validateDirectorySpellings(indexed, limits: limits, cancellation: cancellation)
        let codePaths = application.bundles.map { $0.path + "/" + $0.executable } + application.dynamicLibraries.map { $0.path }
        let archiveFiles = Set(indexed.filter { !$0.directory }.map { Data($0.path.utf8) })
        // Dictionary/String lookup elsewhere can normalize Unicode. A plist's
        // code target must name the actual entry byte-for-byte before unpacking.
        guard codePaths.allSatisfy({ archiveFiles.contains(Data($0.utf8)) }) else { throw GGSigningError.corruptLibrary }
        // The original copy already occupies disk. Reserve the entire unpacked
        // tree before allocating it; import's one-executable reserve is not enough.
        let filesystem = try FileManager.default.attributesOfFileSystem(forPath: contents.deletingLastPathComponent().path)
        guard let free = filesystem[.systemFreeSize] as? NSNumber else { throw GGSigningError.insufficientSpace }
        try self.requireSpace(expandedBytes: expanded, freeBytes: free.uint64Value, reserveBytes: limits.reserveBytes)
        guard !FileManager.default.fileExists(atPath: contents.path) else { throw GGSigningError.storage }
        try self.directory(contents)
        let archive: Archive
        do { archive = try Archive(url: archiveURL, accessMode: .read, pathEncoding: .utf8) }
        catch { throw GGSigningError.invalidArchive }
        let entries = Array(archive)
        guard entries.count == indexed.count else { throw GGSigningError.invalidArchive }
        let executables = Set(codePaths.map { Data($0.utf8) })
        var files: [GGSigningWorkspaceFile] = []
        var completed: UInt64 = 0
        for (entry, index) in zip(entries, indexed) {
            try cancellation.check()
            guard entry.path(using: .utf8).utf8.elementsEqual(index.path.utf8),
                  entry.uncompressedSize == index.expandedBytes, entry.compressedSize == index.compressedBytes,
                  entry.type == (index.directory ? .directory : .file) else { throw GGSigningError.invalidArchive }
            let destination = try self.destination(index, contents: contents)
            if !index.directory {
                let executable = executables.contains(Data(index.path.utf8))
                try GGSigningStorage.createFile(at: destination)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
                let output = try FileHandle(forWritingTo: destination)
                var hash = SHA256()
                do {
                    try GGSigningIPAAnalyzer.consume(archive, entry: entry, index: index, cancellation: cancellation) { chunk in
                        hash.update(data: chunk)
                        try output.write(contentsOf: chunk)
                    }
                    try output.synchronize()
                    try output.close()
                } catch {
                    try? output.close()
                    throw error
                }
                // No archive-supplied setuid/group/world permissions. Known code
                // targets are executable; this workspace is not yet an export tree.
                try FileManager.default.setAttributes([.posixPermissions: executable ? 0o700 : 0o600], ofItemAtPath: destination.path)
                files.append(GGSigningWorkspaceFile(path: index.path, bytes: index.expandedBytes,
                    sha256: hash.finalize().map { String(format: "%02x", $0) }.joined(), executable: executable))
                completed += index.expandedBytes
            }
            progress(Double(completed) / Double(max(1, expanded)))
        }
        try cancellation.check()
        // Recheck the SAME private archive after reinspection and extraction,
        // before handing any mutable tree to the future signing worker.
        try self.checkArchive(archiveURL, application: application, cancellation: cancellation)
        return GGSigningOriginalWorkspace(application: application, preflight: preflight, files: files, contents: contents)
    }

    private static func destination(_ entry: GGSigningZIPEntry, contents: URL) throws -> URL {
        let parts = entry.path.split(separator: "/").map(String.init)
        var directory = contents
        // Every ancestor is checked, including already-created implicit dirs.
        // Extraction never delegates path creation or permissions to ZIPFoundation.
        try GGSigningStorage.regularDirectory(directory)
        guard let last = parts.last else { throw GGSigningError.unsafePath }
        for part in (entry.directory ? parts : Array(parts.dropLast())) {
            directory.appendPathComponent(part, isDirectory: true)
            try self.directory(directory)
        }
        return entry.directory ? directory : directory.appendingPathComponent(last)
    }

    private static func directory(_ url: URL) throws {
        try GGSigningStorage.regularDirectory(url.deletingLastPathComponent())
        // Never create intermediate ancestors through an unchecked path/link.
        try GGSigningStorage.directory(url, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    static func requireSpace(expandedBytes: UInt64, freeBytes: UInt64, reserveBytes: UInt64) throws {
        guard freeBytes >= expandedBytes, reserveBytes <= freeBytes - expandedBytes else { throw GGSigningError.insufficientSpace }
    }

    private static func validateDirectorySpellings(_ entries: [GGSigningZIPEntry], limits: GGSigningArchiveLimits,
                                                   cancellation: GGSigningCancellation) throws {
        // Bound new prefix records and the future manifest before allocating
        // them. Repeating whole path prefixes otherwise amplifies 60k ZIP names
        // into millions of strings. This is a record/input budget, not peak RSS.
        let budget = GGSigningMetadataBudget(bytes: limits.inventoryBytes)
        var spellings: [String: String] = [:]
        for entry in entries {
            try cancellation.check()
            let parts = entry.path.split(separator: "/").map(String.init)
            guard parts.allSatisfy({ $0.utf8.count <= 255 }) else { throw GGSigningError.unsafePath }
            try budget.reserve(UInt64(entry.path.utf8.count) * 4 + 256)
            for count in 1...parts.count {
                let literal = parts.prefix(count).joined(separator: "/")
                let key = try GGSigningArchivePolicy.pathKey(literal, directory: false)
                if let old = spellings[key] {
                    guard old.utf8.elementsEqual(literal.utf8) else { throw GGSigningError.duplicatePath }
                } else {
                    try budget.reserve(UInt64(literal.utf8.count + key.utf8.count) * 2 + 256)
                    spellings[key] = literal
                }
            }
        }
    }

    private static func checkArchive(_ url: URL, application: GGSigningApplication, cancellation: GGSigningCancellation) throws {
        try GGSigningStorage.regularFile(url, size: application.archiveBytes)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        var bytes: UInt64 = 0
        while let chunk = try file.read(upToCount: 256 * 1_024), !chunk.isEmpty {
            try cancellation.check()
            guard UInt64(chunk.count) <= application.archiveBytes - bytes else { throw GGSigningError.corruptLibrary }
            bytes += UInt64(chunk.count)
            hash.update(data: chunk)
        }
        try cancellation.check()
        guard bytes == application.archiveBytes, hash.finalize().map({ String(format: "%02x", $0) }).joined() == application.archiveSHA256 else {
            throw GGSigningError.corruptLibrary
        }
    }

    // Storage owns callback scope and all cleanup, including throwing callbacks.
    static func use<Value>(_ workspace: GGSigningOriginalWorkspace, cancellation: GGSigningCancellation,
                           action: (GGSigningOriginalWorkspace) throws -> Value) throws -> Value {
        guard workspace.active, !workspace.inUse else { throw GGSigningWorkspaceError.expired }
        workspace.inUse = true
        defer { workspace.invalidate() }
        try cancellation.check()
        let result = try action(workspace)
        try cancellation.check()
        return result
    }
}
