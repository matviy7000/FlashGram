import Foundation

extension GGSigningStorage {
    func inspectSigningEntitlements(id: UUID, deviceUDID: String, preservingInstalledIdentity: Bool, cancellation: GGSigningCancellation) throws
        -> (application: GGSigningApplication, inspections: [Data: [GGSigningMachOEntitlementInspection]]) {
        let (application, inspections) = try self.inspectEntitlements(id: id, cancellation: cancellation,
                                                                    allowRepresentationMismatch: !preservingInstalledIdentity)
        return (try self.applicationForSigning(application, inspections: inspections, deviceUDID: deviceUDID,
                                               preservingInstalledIdentity: preservingInstalledIdentity, cancellation: cancellation), inspections)
    }

    private func applicationForSigning(_ application: GGSigningApplication,
                                       inspections: [Data: [GGSigningMachOEntitlementInspection]],
                                       deviceUDID: String, preservingInstalledIdentity: Bool,
                                       cancellation: GGSigningCancellation) throws -> GGSigningApplication {
        guard !preservingInstalledIdentity, let main = application.mainBundle else { return application }
        if let current = GGSigningSelfApplication(bundle: .main), current.isUpdated(by: application) {
            return try GGSigningBundleIdentity.updatingInstalled(application, rootIdentifier: current.bundleIdentifier,
                                                                 installed: current.installedIdentifiers())
        }
        if let identifier = try self.signingRootIdentifier(id: application.id, proposed: nil) {
            return try GGSigningBundleIdentity.replacingIdentifiers(in: application, rootIdentifier: identifier)
        }
        let accountStorage = (try? GGSigningAccountStorage.defaultRoot()).map(GGSigningAccountStorage.init(root:))
        let preferences = accountStorage?.loadPreferences() ?? GGSigningAccountPreferences()
        let account = accountStorage?.loadAccount()
        let mayProvision = preferences.autoProvision && account != nil
        let selectedTeam = preferences.selectedTeamID
        let path = Data((main.path + "/" + main.executable).utf8)
        let originalTeam: String?
        if case let .string(team)? = inspections[path]?.first?.entitlements?.values[GGSigningProfileCompatibility.teamIdentifierKey], !team.isEmpty {
            originalTeam = team
        } else {
            originalTeam = nil
        }

        if mayProvision, let selectedTeam, originalTeam == selectedTeam { return application }

        let canSignOriginalWithoutProvisioning = try !GGSigningLocalPlan.needsProvisioning(
            application: application, inspections: inspections, deviceUDID: deviceUDID,
            materialsRoot: self.root, laterThan: nil, cancellation: cancellation, allowIdentityRewrite: true
        )
        // Manual signing (or already-valid local profiles for the original ID) keeps the original ID.
        if !mayProvision, canSignOriginalWithoutProvisioning { return application }
        if try self.localRevision(id: application.id) != nil {
            if !mayProvision || canSignOriginalWithoutProvisioning { return application }
            // Never try to register another developer's Bundle ID on our team.
            if originalTeam == nil { return application }
        }

        let preferredRoot = (selectedTeam ?? account?.dsid).map {
            GGSigningBundleIdentity.rootIdentifier(original: main.bundleIdentifier, namespace: $0)
        }
        let profileStore = GGSigningProfileStore(root: self.root)
        try profileStore.prepare()
        let metadata = try profileStore.list().map(\.metadata)
        let now = Date()
        let preferredRecovered = GGSigningBundleIdentity.recoveredRoots(original: main.bundleIdentifier, profiles: metadata, team: selectedTeam, now: now)
        let otherRecovered = !mayProvision && selectedTeam != nil
            ? GGSigningBundleIdentity.recoveredRoots(original: main.bundleIdentifier, profiles: metadata, team: nil, now: now) : []
        var seen = Set<String>()
        let candidates = ((preferredRoot.map { [$0] } ?? []) + preferredRecovered + otherRecovered).filter { seen.insert($0).inserted }
        for identifier in candidates {
            try cancellation.check()
            let rewritten = try GGSigningBundleIdentity.replacingIdentifiers(in: application, rootIdentifier: identifier)
            if try !GGSigningLocalPlan.needsProvisioning(application: rewritten, inspections: inspections, deviceUDID: deviceUDID,
                materialsRoot: self.root, laterThan: nil, cancellation: cancellation, allowIdentityRewrite: true) {
                guard let saved = try self.signingRootIdentifier(id: application.id, proposed: identifier) else { return application }
                return saved == identifier ? rewritten : try GGSigningBundleIdentity.replacingIdentifiers(in: application, rootIdentifier: saved)
            }
        }
        // Only creating a new App ID requires automatic provisioning. Existing
        // compatible IDs above are reusable even with that toggle switched off.
        let historicalRoot = selectedTeam.flatMap { team in
            GGSigningBundleIdentity.recoveredRoots(original: main.bundleIdentifier, profiles: metadata, team: team,
                now: now, includeExpired: true).first
        }
        if mayProvision, let proposed = historicalRoot ?? preferredRoot,
           let saved = try self.signingRootIdentifier(id: application.id, proposed: proposed) {
            return try GGSigningBundleIdentity.replacingIdentifiers(in: application, rootIdentifier: saved)
        }
        return application
    }

    private static func hasInstalledIdentity(_ application: GGSigningApplication,
                                             inspections: [Data: [GGSigningMachOEntitlementInspection]]) -> Bool {
        guard let main = application.mainBundle,
              let slices = inspections[Data((main.path + "/" + main.executable).utf8)], !slices.isEmpty else { return false }
        return slices.allSatisfy { slice in
            guard let values = slice.entitlements?.values,
                  case let .string(appID)? = values[GGSigningProfileCompatibility.applicationIdentifierKey],
                  case let .string(team)? = values[GGSigningProfileCompatibility.teamIdentifierKey] else { return false }
            return !team.isEmpty && appID.hasSuffix("." + main.bundleIdentifier)
        }
    }

    /// Makes sure FlashGram can be signed again before its certificate is given up: the profiles it was
    /// installed with have to pass the same check the new profiles of these App IDs will go through.
    func checkInstalledSignature(id: UUID, current: GGSigningSelfApplication, deviceUDID: String,
                                 cancellation: GGSigningCancellation) throws {
        let (application, inspections) = try self.inspectSigningEntitlements(id: id, deviceUDID: deviceUDID,
            preservingInstalledIdentity: true, cancellation: cancellation)
        guard Self.hasInstalledIdentity(application, inspections: inspections) else {
            throw GGSigningProvisioningError.currentApplicationNotRenewable
        }
        var selections: [GGSigningBundleProfileSelection] = []
        var profiles: [GGSigningProfileMetadata] = []
        for bundle in application.bundles where bundle.kind != .framework {
            let folder = current.bundleURL.appendingPathComponent(String(bundle.path.dropFirst(application.rootBundlePath.count)))
            let file = folder.appendingPathComponent("embedded.mobileprovision")
            guard let size = try? Self.regularFile(file), size <= 4 * 1_024 * 1_024, let data = try? Data(contentsOf: file),
                  let profile = try? GGSigningProfileParser.parse(data),
                  let inspected = inspections[Data((bundle.path + "/" + bundle.executable).utf8)]?.first else {
                throw GGSigningProvisioningError.currentApplicationNotRenewable
            }
            profiles.append(profile)
            selections.append(GGSigningBundleProfileSelection(bundlePath: bundle.path, profileData: data,
                requestedEntitlements: try inspected.entitlements ?? GGSigningEntitlements(propertyList: [:])))
        }
        let certificates = profiles.dropFirst().reduce(Set(profiles.first?.developerCertificateSHA256 ?? [])) {
            $0.intersection($1.developerCertificateSHA256)
        }
        guard let team = profiles.first?.teamIdentifiers.first, let certificate = certificates.sorted().first,
              let prefix = profiles.first?.applicationIdentifierPrefixes.first else {
            throw GGSigningProvisioningError.currentApplicationNotRenewable
        }
        let context = GGSigningCompatibilityContext(teamIdentifier: team, applicationIdentifierPrefix: prefix,
            certificateSHA256: certificate, deviceUDID: deviceUDID, now: Date())
        do {
            let result = try GGSigningOriginalPreflight.assess(application: application, selections: selections,
                inspections: inspections, context: context, cancellation: cancellation)
            guard result.isMetadataCompatible else { throw GGSigningProvisioningError.currentApplicationNotRenewable }
        } catch {
            try cancellation.check()
            throw GGSigningProvisioningError.currentApplicationNotRenewable
        }
        // Signing needs one more copy of the archive, its contents and the signed result at the same time.
        let filesystem = try FileManager.default.attributesOfFileSystem(forPath: self.root.path)
        guard let free = filesystem[.systemFreeSize] as? NSNumber else { throw GGSigningError.insufficientSpace }
        try Self.requireCopySpace(archiveBytes: application.archiveBytes * 3, analysisBytes: application.expandedBytes,
                                  reserveBytes: self.limits.reserveBytes, freeBytes: free.uint64Value)
    }

    func signLocally(id: UUID, deviceUDID: String, laterThan expiry: Date? = nil, preservingInstalledIdentity: Bool = false,
                     certificates: [GGSigningLocalPlan.Certificates] = [.confirmed], cancellation: GGSigningCancellation,
                     progress: (Double) -> Void) throws -> GGSigningLocalRevision {
        return try self.signRevision(id: id, cancellation: cancellation, progress: progress,
                                     allowRepresentationMismatch: !preservingInstalledIdentity) { application, inspections, work, signed in
            if preservingInstalledIdentity, !Self.hasInstalledIdentity(application, inspections: inspections) {
                throw GGSigningLocalError.incompatibleMaterials
            }
            let signingApplication = try self.applicationForSigning(application, inspections: inspections, deviceUDID: deviceUDID,
                preservingInstalledIdentity: preservingInstalledIdentity, cancellation: cancellation)
            guard let identifier = signingApplication.mainBundle?.bundleIdentifier else { throw GGSigningError.invalidApplication }
            let plan = try GGSigningLocalPlan.first(of: certificates, cancellation: cancellation) { allowed in
                try GGSigningLocalPlan.select(application: signingApplication, inspections: inspections, deviceUDID: deviceUDID,
                                              materialsRoot: self.root, cancellation: cancellation,
                                              allowIdentityRewrite: !preservingInstalledIdentity, allowed: allowed)
            }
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

extension GGSigningProvisioner {
    /// Resume at the signing stage after a recoverable material failure. A fresh
    /// profile is requested only if the local signing attempt actually failed.
    ///
    /// Apple's revocation service may never answer (a DNS filter or a VPN blocks it). The developer portal then says
    /// whether the certificate is still in the account, and makes a new one if it is not; when the portal is out of
    /// reach too, the app is signed anyway: iOS checks the certificate itself, and a refusal there brings the caller
    /// back with `refreshRejectedSignature`.
    static func signWithRecovery(id: UUID, materialsRoot: URL, deviceUDID: String, deviceName: String,
                                 isIPad: Bool, laterThan expiry: Date?, preservingInstalledIdentity: Bool,
                                 cancellation: GGSigningCancellation,
                                 revokeCertificateID: String? = nil,
                                 replacingCurrentCertificate: Bool = false,
                                 refreshRejectedSignature: Bool = false,
                                 allowProvisioningRecovery: Bool = true,
                                 onProvisioning: (@Sendable () -> Void)? = nil,
                                 onCertificateRevoked: (@Sendable (String) -> Void)? = nil,
                                 onMaterialChange: (@Sendable (GGSigningMaterialExpiryChange) -> Void)? = nil,
                                 progress: @Sendable @escaping (Double) -> Void) async throws -> GGSigningLocalRevision {
        let sign: @Sendable ([GGSigningLocalPlan.Certificates]) async throws -> GGSigningLocalRevision = { certificates in
            try await Self.onWorker {
                try GGSigningStorage(root: materialsRoot).signLocally(id: id, deviceUDID: deviceUDID, laterThan: expiry,
                    preservingInstalledIdentity: preservingInstalledIdentity, certificates: certificates,
                    cancellation: cancellation, progress: progress)
            }
        }
        let account = GGSigningAccountStorage(root: try GGSigningAccountStorage.defaultRoot())
        let isSignedIn = account.loadAccount() != nil
        let mayProvision = allowProvisioningRecovery && account.loadPreferences().autoProvision
        let canProvision = mayProvision && isSignedIn
        var failure: Error = GGSigningLocalError.invalidProfile
        if !refreshRejectedSignature {
            // A series of applications asks the portal once. Apple is asked twice: the phone may be changing networks.
            var certificates: [GGSigningLocalPlan.Certificates] = GGSigningListedCertificate.current().map { [.listed($0)] } ?? []
            certificates += [.confirmed, .confirmed]
            if !canProvision { certificates.append(.unconfirmed) }
            do {
                return try await sign(certificates)
            } catch {
                try cancellation.check()
                failure = error
            }
        }
        let isUnconfirmed = (failure as? GGSigningAppleTrustError)?.isInconclusive == true
        let forceRefresh: Bool
        switch failure as? GGSigningLocalError {
        case .missingMaterials?, .incompatibleMaterials?, .renewalMaterialsRequired?: forceRefresh = false
        case .invalidProfile?: forceRefresh = true
        default:
            guard isUnconfirmed || failure is GGSigningCMSBindingError || failure is GGSigningDeveloperCertificateError
                || (failure as? GGSigningAppleTrustError) == .certificateRevoked
                || (failure as? GGSigningMaterialError) == .invalidIdentity || (failure as? GGSigningMaterialError) == .keyMismatch else { throw failure }
            forceRefresh = !isUnconfirmed
        }
        guard canProvision else {
            // FlashGram gets all of this by itself, and only the account is missing.
            if mayProvision, !isSignedIn { throw GGSigningProvisioningError.notSignedIn }
            throw failure
        }
        let loadTargets: @Sendable () async throws -> [GGSigningProvisioningBundleTarget] = {
            try await Self.onWorker {
                let storage = GGSigningStorage(root: materialsRoot)
                let (application, inspections) = try storage.inspectSigningEntitlements(id: id, deviceUDID: deviceUDID,
                    preservingInstalledIdentity: preservingInstalledIdentity, cancellation: cancellation)
                return Self.targets(for: application, inspections: inspections, allowIdentityRewrite: !preservingInstalledIdentity)
            }
        }
        let provision: @Sendable ([GGSigningProvisioningBundleTarget], Bool, String?) async throws -> GGSigningProvisioningOutcome = { targets, refresh, revoke in
            onProvisioning?()
            let outcome = try await Self.provision(targets: targets, deviceUDID: deviceUDID, deviceName: deviceName, isIPad: isIPad,
                minimumExpiry: expiry, forceRefreshProfiles: refresh, revokeCertificateID: revoke,
                replacingCurrentCertificate: replacingCurrentCertificate && preservingInstalledIdentity,
                materialsRoot: materialsRoot, accountStorage: account,
                cancellation: cancellation, onCertificateRevoked: onCertificateRevoked, onMaterialChange: onMaterialChange)
            GGSigningListedCertificate.remember(outcome.certificateSHA256)
            return outcome
        }
        // The portal has just named this certificate, which is enough when Apple's revocation service stays silent.
        let signListed: @Sendable (GGSigningProvisioningOutcome) async throws -> GGSigningLocalRevision = { outcome in
            try await sign(isUnconfirmed ? [.listed(outcome.certificateSHA256)] : [.confirmed, .listed(outcome.certificateSHA256)])
        }
        var targets = try await loadTargets()
        guard !targets.isEmpty else {
            if isUnconfirmed { return try await sign([.unconfirmed]) }
            throw failure
        }
        var outcome: GGSigningProvisioningOutcome
        do {
            outcome = try await provision(targets, forceRefresh, revokeCertificateID)
        } catch let error as GGSigningProvisioningError where !preservingInstalledIdentity && error.unavailableBundleIdentifier != nil {
            let unavailableID = error.unavailableBundleIdentifier ?? ""
            try cancellation.check()
            let rewrote = try await Self.onWorker { () -> Bool in
                let storage = GGSigningStorage(root: materialsRoot)
                guard let original = try storage.load().first(where: { $0.id == id })?.mainBundle?.bundleIdentifier,
                      let activeAccount = account.loadAccount() else { return false }
                let currentSaved = try? storage.signingRootIdentifier(id: id, proposed: nil)
                let activeTeam = account.loadPreferences().selectedTeamID
                var replacement = GGSigningBundleIdentity.rootIdentifier(original: original,
                    namespace: activeTeam ?? activeAccount.dsid)
                if replacement == currentSaved || replacement == unavailableID || unavailableID.hasPrefix(replacement + ".") {
                    replacement = GGSigningBundleIdentity.rootIdentifier(original: original,
                        namespace: (activeTeam ?? "") + ":" + activeAccount.dsid + ":" + id.uuidString)
                }
                try storage.replaceSigningRootIdentifier(id: id, replacement: replacement)
                return true
            }
            guard rewrote else { throw error }
            targets = try await loadTargets()
            guard !targets.isEmpty else { throw error }
            outcome = try await provision(targets, forceRefresh, revokeCertificateID)
        } catch let error as GGSigningProvisioningError where isUnconfirmed && error.isPortalUnavailable {
            try cancellation.check()
            return try await sign([.unconfirmed])
        }
        try cancellation.check()
        do {
            return try await signListed(outcome)
        } catch {
            try cancellation.check()
            guard !forceRefresh, case .incompatibleMaterials? = error as? GGSigningLocalError else { throw error }
            // The first request may return an old profile with the right device
            // and certificate but outdated capabilities. Regenerate it once.
            outcome = try await provision(targets, true, nil)
            try cancellation.check()
            return try await signListed(outcome)
        }
    }
}

/// The certificate the developer portal has just listed as active, for the applications signed right after it.
enum GGSigningListedCertificate {
    private static let lifetime: TimeInterval = 10 * 60
    private static let lock = NSLock()
    nonisolated(unsafe) private static var value: (id: String, date: Date)?

    static func remember(_ id: String, now: Date = Date()) {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.value = (id, now)
    }

    static func current(now: Date = Date()) -> String? {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard let value = self.value, abs(now.timeIntervalSince(value.date)) < self.lifetime else { return nil }
        return value.id
    }
}
