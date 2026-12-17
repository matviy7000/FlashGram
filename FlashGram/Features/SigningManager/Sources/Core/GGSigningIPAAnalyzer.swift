import Foundation
import ZIPFoundation

enum GGSigningIPAAnalyzer {
    static func analyze(url: URL, workspace: URL, id: UUID, importedAt: Date, originalFilename: String,
                          archiveBytes: UInt64, sha256: String, limits: GGSigningArchiveLimits,
                          cancellation: GGSigningCancellation, progress: (Double) -> Void,
                          entitlementConsumer: ((String, [GGSigningMachOEntitlementInspection]) throws -> Void)? = nil,
                          allowRepresentationMismatch: Bool = false) throws -> GGSigningApplication {
        let metadataBudget = GGSigningMetadataBudget(bytes: limits.inventoryBytes)
        let indexed = try GGSigningZIPPreflight.read(url: url, limits: limits, cancellation: cancellation)
        let archive: Archive
        do { archive = try Archive(url: url, accessMode: .read, pathEncoding: .utf8) }
        catch { throw GGSigningError.invalidArchive }
        let entries = Array(archive)
        guard entries.count == indexed.count else { throw GGSigningError.invalidArchive }
        var byPath: [String: Entry] = [:]
        var expected: [String: GGSigningZIPEntry] = [:]
        for (entry, index) in zip(entries, indexed) {
            guard entry.path(using: .utf8) == index.path, entry.uncompressedSize == index.expandedBytes,
                  entry.compressedSize == index.compressedBytes,
                  entry.type == (index.directory ? .directory : .file) else { throw GGSigningError.invalidArchive }
            byPath[index.path] = entry
            expected[index.path] = index
        }
        var bundlePaths = Set<String>()
        for entry in indexed {
            let parts = entry.path.split(separator: "/")
            for i in parts.indices {
                if parts[i].hasSuffix(".app") || parts[i].hasSuffix(".appex") || parts[i].hasSuffix(".framework") {
                    bundlePaths.insert(parts[...i].joined(separator: "/"))
                }
            }
        }
        let roots = bundlePaths.filter { $0.split(separator: "/").count == 2 && $0.hasPrefix("Payload/") && $0.hasSuffix(".app") }
        guard roots.count == 1, let root = roots.first, bundlePaths.count <= 128,
              bundlePaths.allSatisfy({ $0 == root || $0.hasPrefix(root + "/") }) else { throw GGSigningError.invalidApplication }
        var infos: [String: [String: Any]] = [:]
        var executablePaths = Set<String>()
        var bundleIDs = Set<String>()
        for path in bundlePaths.sorted() {
            let infoPath = path + "/Info.plist"
            guard let entry = byPath[infoPath], let index = expected[infoPath], !index.directory else {
                throw GGSigningError.invalidApplication
            }
            let infoData = try self.data(archive, entry: entry, index: index, max: limits.metadataBytes,
                                         metadataBudget: metadataBudget, cancellation: cancellation)
            let decoded: Any
            do { decoded = try PropertyListSerialization.propertyList(from: infoData, options: [], format: nil) }
            catch { throw GGSigningError.invalidApplication }
            guard let info = decoded as? [String: Any],
                  let identifier = info["CFBundleIdentifier"] as? String, self.validBundleID(identifier),
                  let executable = info["CFBundleExecutable"] as? String, !executable.contains("/"),
                  executable.utf8.count <= 255, !executable.isEmpty,
                  path.hasSuffix(".framework") || bundleIDs.insert(identifier).inserted else { throw GGSigningError.invalidApplication }
            _ = try GGSigningArchivePolicy.pathKey(executable, directory: false)
            let executablePath = path + "/" + executable
            guard let binary = expected[executablePath], !binary.directory, binary.expandedBytes > 0 else {
                throw GGSigningError.invalidApplication
            }
            infos[path] = info
            executablePaths.insert(executablePath)
        }
        let dylibs = Set(indexed.filter { !$0.directory && $0.path.hasPrefix(root + "/") && $0.path.hasSuffix(".dylib") }.map { $0.path })
        guard dylibs.count <= 1_024 else { throw GGSigningError.archiveLimit }
        executablePaths.formUnion(dylibs)
        var slices: [String: [GGSigningMachOSlice]] = [:]
        var profiles: [String: GGSigningProfileMetadata] = [:]
        // No arbitrary archive path is ever extracted to disk. One UUID-named executable is
        // streamed at a time; resources go straight to a bounded checksum consumer.
        let expanded = indexed.reduce(UInt64(0)) { $0 + $1.expandedBytes }
        var completed: UInt64 = 0
        for (entry, index) in zip(entries, indexed) {
            try cancellation.check()
            if index.directory { continue }
            let binary = executablePaths.contains(index.path)
            let profilePath = bundlePaths.first(where: { index.path == $0 + "/embedded.mobileprovision" })
            if let profilePath {
                let bytes = try self.data(archive, entry: entry, index: index, max: limits.metadataBytes,
                                          metadataBudget: metadataBudget, cancellation: cancellation)
                profiles[profilePath] = try GGSigningProfileParser.parse(bytes)
            } else if binary {
                let temporary = workspace.appendingPathComponent(UUID().uuidString + ".macho")
                try GGSigningStorage.createFile(at: temporary)
                let output = try FileHandle(forWritingTo: temporary)
                do {
                    try self.consume(archive, entry: entry, index: index, cancellation: cancellation) { chunk in
                        try output.write(contentsOf: chunk)
                    }
                    try output.close()
                    if let entitlementConsumer {
                        let inspected = try GGSigningMachOParser.reinspectEntitlements(url: temporary, cancellation: cancellation,
                            metadataBudget: metadataBudget, allowRepresentationMismatch: allowRepresentationMismatch)
                        slices[index.path] = inspected.map { $0.inventory }
                        try entitlementConsumer(index.path, inspected)
                    } else {
                        slices[index.path] = try GGSigningMachOParser.parse(url: temporary, cancellation: cancellation, metadataBudget: metadataBudget)
                    }
                    try FileManager.default.removeItem(at: temporary)
                } catch {
                    try? output.close()
                    try? FileManager.default.removeItem(at: temporary)
                    throw error
                }
            } else {
                try self.consume(archive, entry: entry, index: index, cancellation: cancellation) { _ in }
            }
            completed += index.expandedBytes
            progress(Double(completed) / Double(max(1, expanded)))
        }
        var bundles: [GGSigningBundleMetadata] = []
        for path in bundlePaths.sorted() {
            guard let info = infos[path], let executable = info["CFBundleExecutable"] as? String,
                  let identifier = info["CFBundleIdentifier"] as? String, let binary = slices[path + "/" + executable] else {
                throw GGSigningError.invalidApplication
            }
            let name = self.displayText(info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? executable)
            let iconPaths = self.iconPaths(info: info, bundle: path, available: expected)
            bundles.append(GGSigningBundleMetadata(
                path: path, kind: path.hasSuffix(".framework") ? .framework : (path.hasSuffix(".appex") ? .appExtension : .application),
                name: name, bundleIdentifier: identifier,
                version: self.displayText(info["CFBundleShortVersionString"] as? String ?? ""),
                build: self.displayText(info["CFBundleVersion"] as? String ?? ""), executable: executable,
                slices: binary, profile: profiles[path],
                hasResourceSeal: expected[path + "/_CodeSignature/CodeResources"]?.directory == false, iconPaths: iconPaths
            ))
        }
        // Store only one bounded icon candidate. The UI uses ImageIO thumbnail decoding, not a
        // full-size allocation. Assets.car/CgBI-only icons may fall back to an SF Symbol.
        if let icon = bundles.first(where: { $0.path == root })?.iconPaths.first,
           let entry = byPath[icon], let index = expected[icon], index.expandedBytes <= limits.metadataBytes {
            let bytes = try self.data(archive, entry: entry, index: index, max: limits.metadataBytes,
                                      metadataBudget: metadataBudget, cancellation: cancellation)
            try GGSigningStorage.write(bytes, to: workspace.appendingPathComponent("icon.png"))
        }
        let allSlices = slices.values.flatMap { $0 }
        try cancellation.check()
        return GGSigningApplication(
            id: id, importedAt: importedAt, originalFilename: self.displayText(originalFilename), archiveBytes: archiveBytes,
            expandedBytes: expanded, archiveSHA256: sha256, rootBundlePath: root, bundles: bundles,
            dynamicLibraries: dylibs.sorted().map { GGSigningBinaryMetadata(path: $0, slices: slices[$0] ?? []) },
            signature: allSlices.allSatisfy({ !$0.hasCodeSignature }) ? .unsigned : .unknown,
            installation: .unknown, lastSignedAt: nil
        )
    }

    static func consume(_ archive: Archive, entry: Entry, index: GGSigningZIPEntry,
                        cancellation: GGSigningCancellation, consumer: (Data) throws -> Void) throws {
        var bytes: UInt64 = 0
        let checksum: CRC32
        do {
            checksum = try archive.extract(entry, bufferSize: 64 * 1_024, consumer: { chunk in
                try cancellation.check()
                guard UInt64(chunk.count) <= index.expandedBytes - bytes else { throw GGSigningError.corruptEntry }
                bytes += UInt64(chunk.count)
                try consumer(chunk)
            })
        } catch let error as GGSigningError { throw error }
        catch { throw GGSigningError.corruptEntry }
        guard bytes == index.expandedBytes, checksum == index.crc32 else { throw GGSigningError.corruptEntry }
    }

    private static func data(_ archive: Archive, entry: Entry, index: GGSigningZIPEntry, max: UInt64,
                             metadataBudget: GGSigningMetadataBudget, cancellation: GGSigningCancellation) throws -> Data {
        guard index.expandedBytes <= max else { throw GGSigningError.archiveLimit }
        try metadataBudget.reserve(index.expandedBytes)
        var data = Data()
        try self.consume(archive, entry: entry, index: index, cancellation: cancellation) { data.append($0) }
        return data
    }

    private static func validBundleID(_ value: String) -> Bool {
        return !value.isEmpty && value.utf8.count <= 255 && value.unicodeScalars.allSatisfy {
            (48...57).contains($0.value) || (65...90).contains($0.value) || (97...122).contains($0.value) || $0 == "." || $0 == "-"
        }
    }

    private static func displayText(_ value: String) -> String {
        return String(String.UnicodeScalarView(value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(255)))
    }

    private static func iconPaths(info: [String: Any], bundle: String, available: [String: GGSigningZIPEntry]) -> [String] {
        var names = info["CFBundleIconFiles"] as? [String] ?? []
        if let icon = info["CFBundleIconFile"] as? String { names.append(icon) }
        if let icons = info["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] { names += files }
        var result: [String] = []
        for name in names.prefix(32).reversed() {
            guard !name.contains("/"), (try? GGSigningArchivePolicy.pathKey(name, directory: false)) != nil else { continue }
            let stem = name.hasSuffix(".png") ? String(name.dropLast(4)) : name
            for suffix in ["@3x.png", "@2x.png", ".png"] {
                let path = bundle + "/" + stem + suffix
                if available[path]?.directory == false && !result.contains(path) { result.append(path) }
            }
        }
        return result
    }
}
