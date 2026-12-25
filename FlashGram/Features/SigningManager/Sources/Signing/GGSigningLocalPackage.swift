import CryptoKit
import Foundation
import Security
import ZIPFoundation

enum GGSigningLocalPackage {
    static func sign(_ workspace: GGSigningOriginalWorkspace, signingApplication: GGSigningApplication, plan: GGSigningLocalPlan, destination: URL,
                     limits: GGSigningArchiveLimits, cancellation: GGSigningCancellation,
                     progress: (Double) -> Void) throws {
        let application = workspace.application
        let bundles = Dictionary(uniqueKeysWithValues: application.bundles.map { ($0.path, $0) })
        let selections = Dictionary(uniqueKeysWithValues: plan.selections.map { ($0.bundlePath, $0.profileData) })
        let assignments = Dictionary(uniqueKeysWithValues: workspace.preflight.assignments.map { ($0.bundlePath, $0.compatibility) })
        let identity = plan.identity
        let team = plan.context.teamIdentifier
        var generated: [Data: GGSigningWorkspaceFile] = [:]
        let signingBundles = Dictionary(uniqueKeysWithValues: signingApplication.bundles.map { ($0.path, $0) })
        var rewrittenIdentifiers: [String: String] = [:]
        for bundle in application.bundles {
            guard let target = signingBundles[bundle.path] else { throw GGSigningLocalError.invalidPackage }
            if target.bundleIdentifier != bundle.bundleIdentifier {
                rewrittenIdentifiers[bundle.bundleIdentifier] = target.bundleIdentifier
            }
        }
        if !rewrittenIdentifiers.isEmpty {
            for bundle in application.bundles where bundle.kind != .framework {
                try cancellation.check()
                guard let target = signingBundles[bundle.path] else { throw GGSigningLocalError.invalidPackage }
                let info = try workspace.fileURL(path: bundle.path + "/Info.plist")
                guard try GGSigningStorage.regularFile(info) <= UInt64(GGSigningCodeDirectoryIntegrity.maximumSpecialSlotBytes) else {
                    throw GGSigningLocalError.invalidPackage
                }
                let data = try GGSigningBundleIdentity.rewrittenInfo(Data(contentsOf: info), originalIdentifier: bundle.bundleIdentifier,
                    replacement: target.bundleIdentifier, identifiers: rewrittenIdentifiers)
                let updated = try workspace.writeSigningMaterial(data, inside: bundle, named: "Info.plist")
                generated[Data(updated.path.utf8)] = updated
            }
        }
        let steps = workspace.preflight.nestedSigningOrder
        let budget = GGSigningCodeDirectoryBudget()
        for (index, path) in steps.enumerated() {
            try cancellation.check()
            if let bundle = bundles[path] {
                var entitlements: GGSigningEntitlements?
                if bundle.kind != .framework {
                    guard let profile = selections[path], let compatible = assignments[path]?.candidateEntitlements else {
                        throw GGSigningLocalError.incompatibleMaterials
                    }
                    let generatedProfile = try workspace.writeSigningMaterial(profile, inside: bundle, named: "embedded.mobileprovision")
                    generated[Data(generatedProfile.path.utf8)] = generatedProfile
                    entitlements = compatible
                }
                let resources = try GGSigningResourceSeal.build(bundle: bundle, workspace: workspace,
                                                               additionalFiles: Array(generated.values), cancellation: cancellation)
                let seal = try workspace.writeSigningMaterial(resources, inside: bundle, named: "_CodeSignature/CodeResources")
                generated[Data(seal.path.utf8)] = seal
                let infoURL = try workspace.fileURL(path: path + "/Info.plist")
                let size = try GGSigningStorage.regularFile(infoURL)
                guard size <= UInt64(GGSigningCodeDirectoryIntegrity.maximumSpecialSlotBytes) else { throw GGSigningLocalError.invalidPackage }
                let info = try Data(contentsOf: infoURL)
                guard let target = signingBundles[path] else { throw GGSigningLocalError.invalidPackage }
                try self.signCode(workspace.fileURL(path: path + "/" + bundle.executable), identifier: target.bundleIdentifier,
                                  team: team, info: info, resources: resources, entitlements: entitlements,
                                  identity: identity, cancellation: cancellation, budget: budget)
            } else {
                try self.signCode(workspace.fileURL(path: path), identifier: URL(fileURLWithPath: path).lastPathComponent,
                                  team: team, info: nil, resources: nil, entitlements: nil,
                                  identity: identity, cancellation: cancellation, budget: budget)
            }
            progress(0.7 * Double(index + 1) / Double(max(1, steps.count)))
        }
        try self.package(workspace, generated: generated, destination: destination, limits: limits, cancellation: cancellation)
        guard plan.expiry > Date() else { throw GGSigningLocalError.invalidProfile }
        progress(1)
    }

    static func signCode(_ url: URL, identifier: String, team: String, info: Data?, resources: Data?,
                         entitlements: GGSigningEntitlements?, identity: GGSigningPreparedIdentity,
                         cancellation: GGSigningCancellation, budget: GGSigningCodeDirectoryBudget) throws {
        try GGSigningMachOShiftRepair.repairIfNeeded(url, cancellation: cancellation)
        let request = GGSigningMachOSigningRequest(url: url, identifier: identifier, teamIdentifier: team,
            infoPlist: info, resourceSeal: resources, entitlements: entitlements)
        try GGSigningMachOWriter.sign(request, identity: identity, cancellation: cancellation)
        var special: [GGSigningCodeDirectorySpecialSlot: Data] = [:]
        if let info { special[.infoPlist] = info }
        if let resources { special[.resources] = resources }
        let evidence = try GGSigningMachOHashIntegrity.verify(url: url, externalSlots: special, cancellation: cancellation, budget: budget)
        let binding = try GGSigningCMSBinding.verify(evidence, cancellation: cancellation, budget: budget)
        let leaf = SecCertificateCopyData(identity.certificate) as Data
        guard !binding.slices.isEmpty, binding.slices.count == evidence.slices.count,
              binding.slices.allSatisfy({ $0.signerCertificateDER == leaf }),
              evidence.slices.allSatisfy({ slice in
                  slice.directories.allSatisfy { $0.integrity.identifier == Data(identifier.utf8) && $0.integrity.teamIdentifier == Data(team.utf8) }
              }) else { throw GGSigningLocalError.invalidPackage }
        let installed = try GGSigningMachOParser.reinspectEntitlements(url: url, cancellation: cancellation,
            metadataBudget: GGSigningMetadataBudget(bytes: GGSigningArchiveLimits().inventoryBytes))
        guard installed.count == evidence.slices.count,
              installed.allSatisfy({ $0.entitlements == entitlements && $0.hasXMLEntitlements == (entitlements != nil) &&
                  $0.inventory.hasDEREntitlements == (entitlements != nil) }) else { throw GGSigningLocalError.invalidPackage }
    }

    private struct ArchivedFile {
        let size: UInt64
        let digest: Data
    }

    private static func package(_ workspace: GGSigningOriginalWorkspace, generated: [Data: GGSigningWorkspaceFile],
                                destination: URL, limits: GGSigningArchiveLimits, cancellation: GGSigningCancellation) throws {
        var inventory = Dictionary(uniqueKeysWithValues: workspace.files.map { (Data($0.path.utf8), $0) })
        inventory.merge(generated) { _, output in output }
        try GGSigningStorage.regularDirectory(destination.deletingLastPathComponent())
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw GGSigningError.storage }
        let archive = try Archive(url: destination, accessMode: .create)
        var manifest: [Data: ArchivedFile] = [:]
        var expanded: UInt64 = 0
        for item in inventory.values.sorted(by: { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }) {
            try cancellation.check()
            let source = try workspace.fileURL(path: item.path)
            let size = try GGSigningStorage.regularFile(source, size: item.executable ? nil : item.bytes)
            guard size <= limits.entryBytes, size <= limits.expandedBytes - expanded else { throw GGSigningError.archiveLimit }
            expanded += size
            let handle = try FileHandle(forReadingFrom: source)
            var hash = SHA256()
            var hashed: UInt64 = 0
            defer { try? handle.close() }
            try archive.addEntry(with: item.path, type: .file, uncompressedSize: Int64(size),
                permissions: UInt16(item.executable ? 0o755 : 0o644), compressionMethod: .deflate) { position, count in
                try cancellation.check()
                guard position >= 0, UInt64(position) == hashed else { throw GGSigningLocalError.invalidPackage }
                try handle.seek(toOffset: UInt64(position))
                guard let bytes = try handle.read(upToCount: count), bytes.count == count else {
                    if count == 0 { return Data() }
                    throw GGSigningLocalError.invalidPackage
                }
                hash.update(data: bytes)
                hashed += UInt64(bytes.count)
                return bytes
            }
            guard size == hashed else { throw GGSigningLocalError.invalidPackage }
            let digest = Data(hash.finalize())
            if !item.executable {
                guard digest.map({ String(format: "%02x", $0) }).joined() == item.sha256 else { throw GGSigningLocalError.invalidPackage }
            }
            manifest[Data(item.path.utf8)] = ArchivedFile(size: size, digest: digest)
        }
        let indexed = try GGSigningZIPPreflight.read(url: destination, limits: limits, cancellation: cancellation)
        let reopened = try Archive(url: destination, accessMode: .read, pathEncoding: .utf8)
        let entries = Array(reopened)
        guard entries.count == indexed.count, indexed.count == manifest.count else { throw GGSigningLocalError.invalidPackage }
        for (entry, index) in zip(entries, indexed) {
            try cancellation.check()
            guard entry.path(using: .utf8).utf8.elementsEqual(index.path.utf8),
                  let expected = manifest.removeValue(forKey: Data(index.path.utf8)), expected.size == index.expandedBytes else {
                throw GGSigningLocalError.invalidPackage
            }
            var hash = SHA256()
            try GGSigningIPAAnalyzer.consume(reopened, entry: entry, index: index, cancellation: cancellation) { hash.update(data: $0) }
            guard Data(hash.finalize()) == expected.digest else { throw GGSigningLocalError.invalidPackage }
        }
    }
}
