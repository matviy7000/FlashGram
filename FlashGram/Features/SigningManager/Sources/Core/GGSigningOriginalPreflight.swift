import Foundation

struct GGSigningOriginalPreflightResult {
    let originalArchiveSHA256: String
    let assignments: [GGSigningProfileAssignmentPreflightResult.Assignment]
    let nestedSigningOrder: [String]

    var isMetadataCompatible: Bool { return self.assignments.allSatisfy { $0.compatibility.isMetadataCompatible } }
    var requiresCryptographicVerification: Bool { return true }
}

/// Internal negative gate for freshly reinspected, hash-checked original bytes.
/// Does not validate signatures or authorize export/signing/installation. Values
/// are kept in memory only, never substituted into the persisted import inventory.
enum GGSigningOriginalPreflight {
    static func assess(application: GGSigningApplication, selections: [GGSigningBundleProfileSelection],
                       inspections: [Data: [GGSigningMachOEntitlementInspection]], context: GGSigningCompatibilityContext,
                       cancellation: GGSigningCancellation, allowIdentityRewrite: Bool = false) throws -> GGSigningOriginalPreflightResult {
        let metadata = try GGSigningProfileAssignmentPreflight.assess(application: application, selections: selections,
            context: context, cancellation: cancellation, allowIdentityRewrite: allowIdentityRewrite)
        // The metadata gate has already rejected duplicate/missing/extra selections.
        let byPath = Dictionary(uniqueKeysWithValues: selections.map { (Data($0.bundlePath.utf8), $0.requestedEntitlements) })
        let codePaths = application.bundles.map { Data(($0.path + "/" + $0.executable).utf8) } + application.dynamicLibraries.map { Data($0.path.utf8) }
        let expectedPaths = Set(codePaths)
        // Both the complete set and every lookup use exact bytes; normalized
        // aliases must neither replace an inspection nor collapse an extra one.
        guard expectedPaths.count == codePaths.count, Set(inspections.keys) == expectedPaths else {
            throw GGSigningAssignmentError.invalidInventory
        }
        for bundle in application.bundles {
            try cancellation.check()
            let path = bundle.path + "/" + bundle.executable
            let inspected = try self.consistent(inspections[Data(path.utf8)], inventory: bundle.slices, path: path)
            if bundle.kind == .framework {
                guard !inspected.hasXMLEntitlements, !inspected.inventory.hasDEREntitlements else {
                    throw GGSigningAssignmentError.nonApplicationEntitlements(bundle.path)
                }
            } else if !allowIdentityRewrite {
                guard let requested = byPath[Data(bundle.path.utf8)] else { throw GGSigningAssignmentError.incompleteSelection }
                for (key, value) in (inspected.entitlements?.values ?? [:]).sorted(by: { $0.key < $1.key }) {
                    try cancellation.check()
                    // The sole explicit downgrade: debugging may be disabled.
                    // Existing team/prefix/groups and all other values are exact.
                    let disabledDebugging = key == "get-task-allow" && value == .boolean(true) && requested.values[key] == .boolean(false)
                    guard requested.values[key] == value || disabledDebugging else {
                        throw GGSigningOriginalEntitlementError.changedValue(bundle.path, key)
                    }
                }
            }
        }
        for binary in application.dynamicLibraries {
            try cancellation.check()
            let inspected = try self.consistent(inspections[Data(binary.path.utf8)], inventory: binary.slices, path: binary.path)
            guard !inspected.hasXMLEntitlements, !inspected.inventory.hasDEREntitlements else {
                throw GGSigningAssignmentError.nonApplicationEntitlements(binary.path)
            }
        }
        try cancellation.check()
        return GGSigningOriginalPreflightResult(originalArchiveSHA256: application.archiveSHA256,
            assignments: metadata.assignments, nestedSigningOrder: metadata.nestedSigningOrder)
    }

    private static func consistent(_ values: [GGSigningMachOEntitlementInspection]?, inventory: [GGSigningMachOSlice],
                                   path: String) throws -> GGSigningMachOEntitlementInspection {
        guard let values, values.map({ $0.inventory }) == inventory, let first = values.first else {
            throw GGSigningAssignmentError.invalidInventory
        }
        guard values.allSatisfy({ value in
            let hasPayload = value.hasXMLEntitlements || value.inventory.hasDEREntitlements
            let keys = value.hasXMLEntitlements ? (value.entitlements?.values.keys.sorted() ?? []) : []
            return hasPayload == (value.entitlements != nil) && value.inventory.entitlementKeys == keys &&
                (!hasPayload || value.inventory.hasCodeSignature)
        }) else { throw GGSigningAssignmentError.invalidInventory }
        guard values.allSatisfy({ $0.entitlements == first.entitlements && $0.hasXMLEntitlements == first.hasXMLEntitlements &&
            $0.inventory.hasDEREntitlements == first.inventory.hasDEREntitlements &&
            $0.inventory.hasCodeSignature == first.inventory.hasCodeSignature }) else {
            throw GGSigningOriginalEntitlementError.inconsistentSlices(path)
        }
        return first
    }
}
