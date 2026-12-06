import CryptoKit
import Foundation

/// Regenerate a bundle's complete resource seal after every contained code object
/// has been signed. The workspace inventory provides exact literal paths and sizes;
/// no unrelated filesystem enumeration or symlink traversal is performed.
enum GGSigningResourceSeal {
    static func build(bundle: GGSigningBundleMetadata, workspace: GGSigningOriginalWorkspace,
                      additionalFiles: [GGSigningWorkspaceFile], cancellation: GGSigningCancellation) throws -> Data {
        var inventory: [Data: GGSigningWorkspaceFile] = [:]
        for file in workspace.files + additionalFiles {
            inventory[Data(file.path.utf8)] = file
        }
        try cancellation.check()
        let prefix = bundle.path + "/"
        var files1: [String: Any] = [:]
        var files2: [String: Any] = [:]
        var seen = Set<Data>()
        let selected = inventory.values.filter { $0.path.hasPrefix(prefix) }.sorted {
            $0.path.utf8.lexicographicallyPrecedes($1.path.utf8)
        }
        guard !selected.isEmpty else { throw GGSigningError.invalidApplication }
        for file in selected {
            try cancellation.check()
            let relative = String(file.path.dropFirst(prefix.count))
            guard !relative.isEmpty, relative != "_CodeSignature/CodeResources", relative != bundle.executable,
                  seen.insert(Data(relative.utf8)).inserted else { continue }
            if relative.hasSuffix(".lproj/locversion.plist") { continue }
            let (sha1, sha256) = try self.hashes(file, workspace: workspace, cancellation: cancellation)
            let localized = relative.contains(".lproj/")
            let omitSecond = relative.hasSuffix(".DS_Store") || relative == "Info.plist" || relative == "PkgInfo"
            if localized {
                files1[relative] = ["hash": sha1, "optional": true]
            } else {
                files1[relative] = sha1
            }
            if !omitSecond {
                var second: [String: Any] = ["hash": sha1, "hash2": sha256]
                if localized { second["optional"] = true }
                files2[relative] = second
            }
        }
        let rules: [String: Any] = [
            "^.*": true,
            "^.*\\.lproj/": ["optional": true, "weight": 1_000.0],
            "^.*\\.lproj/locversion.plist$": ["omit": true, "weight": 1_100.0],
            "^Base\\.lproj/": ["weight": 1_010.0],
            "^version.plist$": true,
        ]
        let rules2: [String: Any] = [
            "^.*": true,
            ".*\\.dSYM($|/)": ["weight": 11.0],
            "^(.*/)?\\.DS_Store$": ["omit": true, "weight": 2_000.0],
            "^.*\\.lproj/": ["optional": true, "weight": 1_000.0],
            "^.*\\.lproj/locversion.plist$": ["omit": true, "weight": 1_100.0],
            "^Base\\.lproj/": ["weight": 1_010.0],
            "^Info\\.plist$": ["omit": true, "weight": 20.0],
            "^PkgInfo$": ["omit": true, "weight": 20.0],
            "^embedded\\.provisionprofile$": ["weight": 20.0],
            "^version\\.plist$": ["weight": 20.0],
        ]
        let result = try PropertyListSerialization.data(fromPropertyList:
            ["files": files1, "files2": files2, "rules": rules, "rules2": rules2], format: .xml, options: 0)
        guard !result.isEmpty, result.count <= GGSigningCodeDirectoryIntegrity.maximumSpecialSlotBytes else {
            throw GGSigningCodeDirectoryError.limitExceeded
        }
        try cancellation.check()
        return result
    }

    private static func hashes(_ file: GGSigningWorkspaceFile, workspace: GGSigningOriginalWorkspace,
                                 cancellation: GGSigningCancellation) throws -> (Data, Data) {
        let url = try workspace.fileURL(path: file.path)
        let expectedBytes = try GGSigningStorage.regularFile(url, size: file.executable ? nil : file.bytes)
        guard !file.executable || expectedBytes <= file.bytes + 16 * 1_024 * 1_024 else {
            throw GGSigningError.corruptLibrary
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var first = Insecure.SHA1()
        var second = SHA256()
        var consumed: UInt64 = 0
        while let bytes = try handle.read(upToCount: 1_024 * 1_024), !bytes.isEmpty {
            try cancellation.check()
            guard consumed <= expectedBytes, UInt64(bytes.count) <= expectedBytes - consumed else { throw GGSigningError.corruptLibrary }
            consumed += UInt64(bytes.count)
            first.update(data: bytes)
            second.update(data: bytes)
        }
        try cancellation.check()
        guard consumed == expectedBytes else { throw GGSigningError.corruptLibrary }
        try GGSigningStorage.regularFile(url, size: expectedBytes)
        return (Data(first.finalize()), Data(second.finalize()))
    }
}
