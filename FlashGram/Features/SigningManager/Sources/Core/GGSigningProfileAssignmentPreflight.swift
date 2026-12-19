import Foundation

struct GGSigningBundleProfileSelection {
    let bundlePath: String
    let profileData: Data
    let requestedEntitlements: GGSigningEntitlements
}

enum GGSigningAssignmentError: Error, Equatable {
    case invalidInventory, incompleteSelection, duplicateSelection, unexpectedSelection
    case encryptedBinary(String)
    case missingEntitlements(String, [String])
    case nonApplicationEntitlements(String)
}

struct GGSigningProfileAssignmentPreflightResult {
    struct Assignment {
        let bundlePath: String
        let compatibility: GGSigningProfileCompatibilityResult
    }

    let assignments: [Assignment]
    // Bundle targets include their executable; loose dylibs are separate targets.
    // This is a containment order, not a list of completed signing operations.
    let nestedSigningOrder: [String]

    var isMetadataCompatible: Bool { return self.assignments.allSatisfy { $0.compatibility.isMetadataCompatible } }
    var requiresOriginalReinspection: Bool { return true }
    var requiresCryptographicVerification: Bool { return true }
}

/// Exact, user/backend-selected profile per app/extension. No "first profile"
/// fallback, capability stripping, union of grants or global profile replacement.
/// Saved inventory cannot prove original entitlement values/DER correspondence;
/// GGSigningStorage.preflightOriginal reinspects the hash-checked original; this
/// metadata-only entry point deliberately never reports that work as completed.
enum GGSigningProfileAssignmentPreflight {
    static func assess(application: GGSigningApplication, selections: [GGSigningBundleProfileSelection],
                       context: GGSigningCompatibilityContext, cancellation: GGSigningCancellation,
                       allowIdentityRewrite: Bool = false) throws -> GGSigningProfileAssignmentPreflightResult {
        try cancellation.check()
        guard !application.bundles.isEmpty, application.bundles.count <= 128, application.dynamicLibraries.count <= 1_024,
              let main = application.mainBundle, main.kind == .application,
              application.rootBundlePath.split(separator: "/").count == 2,
              application.rootBundlePath.hasPrefix("Payload/"), application.rootBundlePath.hasSuffix(".app") else {
            throw GGSigningAssignmentError.invalidInventory
        }
        let allPaths = application.bundles.map { $0.path } + application.dynamicLibraries.map { $0.path }
        var paths: [String: Bool] = [:]
        for path in allPaths {
            try cancellation.check()
            let key = try GGSigningArchivePolicy.pathKey(path, directory: false)
            guard paths.updateValue(application.bundles.contains(where: { $0.path == path }), forKey: key) == nil,
                  path == application.rootBundlePath || path.hasPrefix(application.rootBundlePath + "/") else {
                throw GGSigningAssignmentError.invalidInventory
            }
        }
        // Bundles are containers; a loose dylib is a file and can never contain a target.
        for path in paths.keys {
            var parts = path.split(separator: "/")
            while parts.count > 1 {
                parts.removeLast()
                guard paths[parts.joined(separator: "/")] != false else { throw GGSigningAssignmentError.invalidInventory }
            }
        }
        for bundle in application.bundles {
            try cancellation.check()
            guard !bundle.executable.isEmpty, !bundle.executable.contains("/"),
                  !bundle.slices.isEmpty,
                  bundle.path.hasSuffix(bundle.kind == .framework ? ".framework" : (bundle.kind == .appExtension ? ".appex" : ".app")) else {
                throw GGSigningAssignmentError.invalidInventory
            }
            _ = try GGSigningArchivePolicy.pathKey(bundle.executable, directory: false)
            let executableKey = try GGSigningArchivePolicy.pathKey(bundle.path + "/" + bundle.executable, directory: false)
            guard !paths.keys.contains(where: { $0 == executableKey || $0.hasPrefix(executableKey + "/") }) else {
                throw GGSigningAssignmentError.invalidInventory
            }
            if bundle.path != main.path {
                // The closest enclosing code bundle owns this target. In particular,
                // an extension belongs to its containing app, not an unrelated root.
                guard let parent = application.bundles.filter({ bundle.path.hasPrefix($0.path + "/") })
                    .max(by: { $0.path.count < $1.path.count }),
                      bundle.kind == .framework || parent.kind == .application else {
                    throw GGSigningAssignmentError.invalidInventory
                }
                if bundle.kind == .appExtension && !bundle.bundleIdentifier.hasPrefix(parent.bundleIdentifier + ".") {
                    throw GGSigningAssignmentError.invalidInventory
                }
            }
            try self.inspectSlices(bundle.slices, path: bundle.path, requiresProfile: bundle.kind != .framework)
        }
        for binary in application.dynamicLibraries {
            try cancellation.check()
            guard binary.path.hasSuffix(".dylib"), !binary.slices.isEmpty else { throw GGSigningAssignmentError.invalidInventory }
            try self.inspectSlices(binary.slices, path: binary.path, requiresProfile: false)
        }
        let required = application.bundles.filter { $0.kind != .framework }
        guard Set(required.map { $0.bundleIdentifier }).count == required.count else { throw GGSigningAssignmentError.invalidInventory }
        guard selections.count <= 128 else { throw GGSigningCompatibilityError.limit }
        // String keys normalize Unicode. Profile ownership is the literal bundle
        // path, even when two spellings look the same to a person or Foundation.
        var byPath: [Data: GGSigningBundleProfileSelection] = [:]
        let budget = GGSigningMetadataBudget(bytes: GGSigningArchiveLimits().inventoryBytes)
        for selection in selections {
            try cancellation.check()
            let path = Data(selection.bundlePath.utf8)
            guard byPath[path] == nil else { throw GGSigningAssignmentError.duplicateSelection }
            guard required.contains(where: { $0.path.utf8.elementsEqual(selection.bundlePath.utf8) }) else {
                throw GGSigningAssignmentError.unexpectedSelection
            }
            guard !selection.profileData.isEmpty, selection.profileData.count <= 4 * 1_024 * 1_024 else {
                throw GGSigningError.malformedProfile
            }
            try budget.reserve(UInt64(selection.profileData.count))
            byPath[path] = selection
        }
        guard byPath.count == required.count else { throw GGSigningAssignmentError.incompleteSelection }
        var assignments: [GGSigningProfileAssignmentPreflightResult.Assignment] = []
        for bundle in required.sorted(by: { $0.path < $1.path }) {
            try cancellation.check()
            guard let selection = byPath[Data(bundle.path.utf8)] else { throw GGSigningAssignmentError.incompleteSelection }
            // Even existing identity keys must be supplied. Only keys absent from
            // the original inventory may be filled, never an omitted old identity,
            // unless identity rewrite is allowed (sideload of a foreign-team IPA).
            let missing = allowIdentityRewrite ? [] : Set(bundle.slices.flatMap { $0.entitlementKeys }).subtracting(selection.requestedEntitlements.values.keys)
            guard missing.isEmpty else { throw GGSigningAssignmentError.missingEntitlements(bundle.path, missing.sorted()) }
            assignments.append(.init(bundlePath: bundle.path, compatibility: try GGSigningProfileCompatibility.assess(
                profileData: selection.profileData, bundleIdentifier: bundle.bundleIdentifier,
                requested: selection.requestedEntitlements, context: context, allowIdentityRewrite: allowIdentityRewrite
            )))
        }
        try cancellation.check()
        return GGSigningProfileAssignmentPreflightResult(assignments: assignments, nestedSigningOrder: allPaths.sorted {
            let left = $0.split(separator: "/").count
            let right = $1.split(separator: "/").count
            return left == right ? $0 < $1 : left > right
        })
    }

    private static func inspectSlices(_ slices: [GGSigningMachOSlice], path: String, requiresProfile: Bool) throws {
        // The persisted inventory contains CPU types, not CPU subtypes. ARM64
        // and ARM64e share a type and are legitimate slices of the same dylib.
        // Mandatory Mach-O reinspection and the writer verify uniqueness of
        // the complete (type, subtype) pair on the original bytes.
        guard !slices.isEmpty, slices.count <= 16 else {
            throw GGSigningAssignmentError.invalidInventory
        }
        for slice in slices {
            guard slice.entitlementKeys.count <= GGSigningEntitlements.countLimit,
                  Set(slice.entitlementKeys).count == slice.entitlementKeys.count,
                  slice.entitlementKeys.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 1_024 }),
                  slice.hasCodeSignature || (slice.entitlementKeys.isEmpty && !slice.hasDEREntitlements) else {
                throw GGSigningAssignmentError.invalidInventory
            }
        }
        if slices.contains(where: { $0.encrypted }) { throw GGSigningAssignmentError.encryptedBinary(path) }
        if !requiresProfile && slices.contains(where: { !$0.entitlementKeys.isEmpty || $0.hasDEREntitlements }) {
            throw GGSigningAssignmentError.nonApplicationEntitlements(path)
        }
    }
}
