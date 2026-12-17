import Foundation

extension GGSigningStorage {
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
            let plan = try GGSigningLocalPlan.select(application: application, inspections: inspections, deviceUDID: deviceUDID,
                                                    materialsRoot: self.root, cancellation: cancellation,
                                                    allowIdentityRewrite: !preservingInstalledIdentity)
            if let expiry, plan.expiry <= expiry { throw GGSigningLocalError.renewalMaterialsRequired }
            let preflight = try GGSigningOriginalPreflight.assess(application: application, selections: plan.selections,
                inspections: inspections, context: plan.context, cancellation: cancellation,
                allowIdentityRewrite: !preservingInstalledIdentity)
            let workspace = try GGSigningOriginalWorkspace.prepare(archiveURL: work.appendingPathComponent("original.ipa"),
                contents: work.appendingPathComponent("Contents", isDirectory: true), application: application, preflight: preflight,
                limits: self.limits, cancellation: cancellation, progress: { progress(0.30 + $0 * 0.25) })
            try GGSigningOriginalWorkspace.use(workspace, cancellation: cancellation) { workspace in
                try GGSigningLocalPackage.sign(workspace, plan: plan, destination: signed, limits: self.limits,
                                               cancellation: cancellation, progress: { progress(0.55 + $0 * 0.40) })
            }
            return plan.expiry
        }
    }
}
