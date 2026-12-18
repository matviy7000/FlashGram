import Foundation

extension GGSigningStorage {
    func inspectSigningEntitlements(id: UUID, preservingInstalledIdentity: Bool, cancellation: GGSigningCancellation) throws
        -> (application: GGSigningApplication, inspections: [Data: [GGSigningMachOEntitlementInspection]]) {
        let (application, inspections) = try self.inspectEntitlements(id: id, cancellation: cancellation,
                                                                    allowRepresentationMismatch: !preservingInstalledIdentity)
        return (try self.applicationForSigning(application, inspections: inspections,
                                               preservingInstalledIdentity: preservingInstalledIdentity), inspections)
    }

    private func applicationForSigning(_ application: GGSigningApplication,
                                       inspections: [Data: [GGSigningMachOEntitlementInspection]],
                                       preservingInstalledIdentity: Bool) throws -> GGSigningApplication {
        guard !preservingInstalledIdentity, let main = application.mainBundle else { return application }
        var proposed: String?
        if let root = try? GGSigningAccountStorage.defaultRoot() {
            let accountStorage = GGSigningAccountStorage(root: root)
            let preferences = accountStorage.loadPreferences()
            if preferences.autoProvision, let account = accountStorage.loadAccount() {
                let path = Data((main.path + "/" + main.executable).utf8)
                let values = inspections[path]?.first?.entitlements?.values ?? [:]
                let belongsToTeam: Bool
                if let selectedTeam = preferences.selectedTeamID, case let .string(originalTeam)? = values[GGSigningProfileCompatibility.teamIdentifierKey] {
                    belongsToTeam = originalTeam == selectedTeam
                } else {
                    belongsToTeam = false
                }
                if !belongsToTeam {
                    proposed = GGSigningBundleIdentity.rootIdentifier(original: main.bundleIdentifier,
                        namespace: preferences.selectedTeamID ?? account.dsid)
                }
            }
        }
        guard let identifier = try self.signingRootIdentifier(id: application.id, proposed: proposed) else { return application }
        return try GGSigningBundleIdentity.replacingIdentifiers(in: application, rootIdentifier: identifier)
    }

    func signLocally(id: UUID, deviceUDID: String, laterThan expiry: Date? = nil, preservingInstalledIdentity: Bool = false,
                     cancellation: GGSigningCancellation,
                     progress: (Double) -> Void) throws -> GGSigningLocalRevision {
        return try self.signRevision(id: id, cancellation: cancellation, progress: progress,
                                     allowRepresentationMismatch: !preservingInstalledIdentity) { application, inspections, work, signed in
            if preservingInstalledIdentity {
                guard let main = application.mainBundle,
                      let slices = inspections[Data((main.path + "/" + main.executable).utf8)], !slices.isEmpty,
                      slices.allSatisfy({ slice in
                          guard let values = slice.entitlements?.values,
                                case let .string(appID)? = values["application-identifier"],
                                case let .string(team)? = values["com.apple.developer.team-identifier"] else { return false }
                          return !team.isEmpty && appID.hasSuffix("." + main.bundleIdentifier)
                      }) else { throw GGSigningLocalError.incompatibleMaterials }
            }
            let signingApplication = try self.applicationForSigning(application, inspections: inspections,
                preservingInstalledIdentity: preservingInstalledIdentity)
            guard let identifier = signingApplication.mainBundle?.bundleIdentifier else { throw GGSigningError.invalidApplication }
            let plan = try GGSigningLocalPlan.select(application: signingApplication, inspections: inspections, deviceUDID: deviceUDID,
                                                    materialsRoot: self.root, cancellation: cancellation,
                                                    allowIdentityRewrite: !preservingInstalledIdentity)
            if let expiry, plan.expiry <= expiry { throw GGSigningLocalError.renewalMaterialsRequired }
            let preflight = try GGSigningOriginalPreflight.assess(application: signingApplication, selections: plan.selections,
                inspections: inspections, context: plan.context, cancellation: cancellation,
                allowIdentityRewrite: !preservingInstalledIdentity)
            let workspace = try GGSigningOriginalWorkspace.prepare(archiveURL: work.appendingPathComponent("original.ipa"),
                contents: work.appendingPathComponent("Contents", isDirectory: true), application: application, preflight: preflight,
                limits: self.limits, cancellation: cancellation, progress: { progress(0.30 + $0 * 0.25) })
            try GGSigningOriginalWorkspace.use(workspace, cancellation: cancellation) { workspace in
                try GGSigningLocalPackage.sign(workspace, signingApplication: signingApplication, plan: plan, destination: signed, limits: self.limits,
                                               cancellation: cancellation, progress: { progress(0.55 + $0 * 0.40) })
            }
            return (plan.expiry, identifier)
        }
    }
}
