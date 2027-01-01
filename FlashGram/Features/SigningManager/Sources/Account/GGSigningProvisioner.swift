import CryptoKit
import Foundation
import Security

enum GGSigningProvisioningError: Error, Equatable {
    case notSignedIn
    case unauthorized
    case noTeams
    case teamMismatch(expectedTeamID: String)
    case invalidDeviceUDID
    case certificateLimitReached([GGSigningApplePortalCertificate])
    case currentApplicationCertificate
    case currentApplicationNotRenewable
    case certificateIssuancePending
    case appIDQuotaExceeded
    case bundleIdentifierUnavailable(String)
    case invalidBundleIdentifier(String)
    case anisette(GGSigningAnisetteError)
    /// The saved session could not be renewed just now. It may still be good.
    case authentication(GGSigningAppleAuthError)
    case portal(GGSigningApplePortalError)
    case material(GGSigningMaterialError)

    /// Apple or the network may answer the same request a moment later.
    var isTemporary: Bool {
        switch self {
        case .certificateIssuancePending, .anisette, .authentication: return true
        case let .portal(error): return error.isUnanswered
        default: return false
        }
    }

    /// The portal could not be asked at all, which says nothing about the certificate.
    var isPortalUnavailable: Bool {
        switch self {
        case .anisette, .authentication, .unauthorized, .notSignedIn: return true
        case let .portal(error): return error.isUnanswered
        default: return false
        }
    }

    var unavailableBundleIdentifier: String? {
        switch self {
        case let .bundleIdentifierUnavailable(identifier), let .invalidBundleIdentifier(identifier): return identifier
        default: return nil
        }
    }
}

struct GGSigningProvisioningBundleTarget: Equatable, Sendable {
    let bundleIdentifier: String
    let displayName: String
    let requiredTeamID: String?
    let appGroups: [String]
    let interAppAudio: Bool
}

struct GGSigningProvisioningOutcome: Equatable, Sendable {
    let team: GGSigningAppleTeam
    let device: GGSigningAppleDevice
    let certificateSHA256: String
    let createdNewCertificate: Bool
    let importedProfileIDs: [String]
}

/// Coordinates end-to-end Apple Developer Portal provisioning for an application
/// (or a batch of applications) and stores the resulting identity and raw CMS
/// `.mobileprovision` files directly into `GGSigningKeychain` and
/// `GGSigningProfileStore` so `GGSigningLocalPlan` can sign immediately.
enum GGSigningProvisioner {
    static func targetsRequiringProvisioning(for application: GGSigningApplication,
                                             inspections: [Data: [GGSigningMachOEntitlementInspection]],
                                             deviceUDID: String, materialsRoot: URL, laterThan expiry: Date?,
                                             cancellation: GGSigningCancellation, allowIdentityRewrite: Bool) throws -> [GGSigningProvisioningBundleTarget] {
        guard try GGSigningLocalPlan.needsProvisioning(application: application, inspections: inspections, deviceUDID: deviceUDID,
                                                       materialsRoot: materialsRoot, laterThan: expiry, cancellation: cancellation,
                                                       allowIdentityRewrite: allowIdentityRewrite) else { return [] }
        return self.targets(for: application, inspections: inspections, allowIdentityRewrite: allowIdentityRewrite)
    }

    static func targets(for application: GGSigningApplication,
                        inspections: [Data: [GGSigningMachOEntitlementInspection]],
                        allowIdentityRewrite: Bool = false) -> [GGSigningProvisioningBundleTarget] {
        var orderedIDs: [String] = []
        var byBundleID: [String: GGSigningProvisioningBundleTarget] = [:]
        for bundle in application.bundles where bundle.kind != .framework {
            let key = Data((bundle.path + "/" + bundle.executable).utf8)
            let values = inspections[key]?.first?.entitlements?.values ?? [:]
            let requiredTeam: String?
            if !allowIdentityRewrite, case let .string(team)? = values[GGSigningProfileCompatibility.teamIdentifierKey], !team.isEmpty {
                requiredTeam = team
            } else {
                requiredTeam = nil
            }
            let groups: [String]
            if !allowIdentityRewrite, case let .strings(rawGroups)? = values["com.apple.security.application-groups"] {
                var seen = Set<String>()
                groups = rawGroups.filter { !$0.isEmpty && seen.insert($0).inserted }
            } else {
                groups = []
            }
            let interAppAudio: Bool
            if case .boolean(true)? = values["inter-app-audio"] {
                interAppAudio = true
            } else {
                interAppAudio = false
            }

            if let existing = byBundleID[bundle.bundleIdentifier] {
                var seenGroups = Set(existing.appGroups)
                var mergedGroups = existing.appGroups
                for group in groups where seenGroups.insert(group).inserted {
                    mergedGroups.append(group)
                }
                byBundleID[bundle.bundleIdentifier] = GGSigningProvisioningBundleTarget(
                    bundleIdentifier: bundle.bundleIdentifier,
                    displayName: existing.displayName,
                    requiredTeamID: existing.requiredTeamID ?? requiredTeam,
                    appGroups: mergedGroups,
                    interAppAudio: existing.interAppAudio || interAppAudio
                )
            } else {
                orderedIDs.append(bundle.bundleIdentifier)
                byBundleID[bundle.bundleIdentifier] = GGSigningProvisioningBundleTarget(
                    bundleIdentifier: bundle.bundleIdentifier,
                    displayName: bundle.name,
                    requiredTeamID: requiredTeam,
                    appGroups: groups,
                    interAppAudio: interAppAudio
                )
            }
        }
        return orderedIDs.compactMap { byBundleID[$0] }
    }

    static func isValidUDID(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard (parts.count == 1 && parts[0].utf8.count == 40) ||
              (parts.count == 2 && parts[0].utf8.count == 8 && parts[1].utf8.count == 16) else { return false }
        return parts.allSatisfy { part in
            part.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
        }
    }

    static func provision(targets: [GGSigningProvisioningBundleTarget],
                          deviceUDID rawUDID: String,
                          deviceName: String,
                          isIPad: Bool = false,
                          minimumExpiry: Date? = nil,
                          forceRefreshProfiles: Bool = false,
                          revokeCertificateID: String? = nil,
                          replacingCurrentCertificate: Bool = false,
                          materialsRoot: URL,
                          accountStorage: GGSigningAccountStorage,
                          cancellation: GGSigningCancellation,
                          onCertificateRevoked: (@Sendable (String) -> Void)? = nil,
                          onMaterialChange: (@Sendable (GGSigningMaterialExpiryChange) -> Void)? = nil) async throws -> GGSigningProvisioningOutcome {
        try cancellation.check()
        let deviceUDID = rawUDID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard self.isValidUDID(deviceUDID) else {
            throw GGSigningProvisioningError.invalidDeviceUDID
        }
        guard var account = accountStorage.loadAccount() else {
            throw GGSigningProvisioningError.notSignedIn
        }
        let initialPreferences = accountStorage.loadPreferences()
        let anisette = GGSigningAnisette(configuration: initialPreferences.anisetteConfiguration, storage: accountStorage)
        var didRefreshToken = false
        if account.canRefreshAppToken, Date().timeIntervalSince(account.updatedAt) > 600 {
            if let refreshed = try? await GGSigningAppleGSAClient(anisette: anisette).refreshAppToken(
                for: account,
                cancellation: cancellation
            ) {
                account = refreshed
                didRefreshToken = true
                try? accountStorage.saveAccount(refreshed)
            }
        }

        var retries = 0
        while true {
            do {
                return try await self.provisionOnce(
                    targets: targets,
                    deviceUDID: deviceUDID,
                    deviceName: deviceName,
                    isIPad: isIPad,
                    minimumExpiry: minimumExpiry,
                    forceRefreshProfiles: forceRefreshProfiles,
                    revokeCertificateID: revokeCertificateID,
                    replacingCurrentCertificate: replacingCurrentCertificate,
                    materialsRoot: materialsRoot,
                    account: account,
                    accountStorage: accountStorage,
                    anisette: anisette,
                    cancellation: cancellation,
                    onCertificateRevoked: onCertificateRevoked,
                    onMaterialChange: onMaterialChange
                )
            } catch GGSigningProvisioningError.unauthorized where !didRefreshToken && account.canRefreshAppToken {
                didRefreshToken = true
                account = try await self.renewedSession(of: account, anisette: anisette, cancellation: cancellation)
                try? accountStorage.saveAccount(account)
            } catch let error as GGSigningProvisioningError where error.isTemporary
                        && retries < self.repetitions(after: error, replacing: replacingCurrentCertificate) {
                // Every step can be repeated: what is done already is found in the portal.
                retries += 1
                try cancellation.check()
                try? await Task.sleep(nanoseconds: UInt64(retries) * 2_000_000_000)
                try cancellation.check()
            }
        }
    }

    private static func repetitions(after error: GGSigningProvisioningError, replacing: Bool) -> Int {
        // FlashGram is left without a valid certificate at this point.
        if replacing, GGSigningCertificateReplacement.started() != nil { return 3 }
        // Every server has already been asked twice.
        if case .anisette = error { return 0 }
        return 1
    }

    /// Only Apple's own refusal means that the password is needed again. A server that did not answer does not.
    static func renewedSession(of account: GGSigningAppleAccount, anisette: GGSigningAnisette,
                               cancellation: GGSigningCancellation) async throws -> GGSigningAppleAccount {
        do {
            return try await GGSigningAppleGSAClient(anisette: anisette).refreshAppToken(for: account, cancellation: cancellation)
        } catch let error as GGSigningAppleAuthError where error.isTemporary {
            throw GGSigningProvisioningError.authentication(error)
        } catch let error as GGSigningAnisetteError {
            throw GGSigningProvisioningError.anisette(error)
        } catch {
            try cancellation.check()
            throw GGSigningProvisioningError.unauthorized
        }
    }

    private static func provisionOnce(targets: [GGSigningProvisioningBundleTarget],
                                      deviceUDID: String,
                                      deviceName: String,
                                      isIPad: Bool,
                                      minimumExpiry: Date?,
                                      forceRefreshProfiles: Bool,
                                      revokeCertificateID: String?,
                                      replacingCurrentCertificate: Bool,
                                      materialsRoot: URL,
                                      account: GGSigningAppleAccount,
                                      accountStorage: GGSigningAccountStorage,
                                      anisette: GGSigningAnisette,
                                      cancellation: GGSigningCancellation,
                                      onCertificateRevoked: (@Sendable (String) -> Void)?,
                                      onMaterialChange: (@Sendable (GGSigningMaterialExpiryChange) -> Void)?) async throws -> GGSigningProvisioningOutcome {
        var preferences = accountStorage.loadPreferences()
        let portal = GGSigningApplePortal(anisette: anisette)

        do {
            let developer = try? await portal.fetchDeveloper(account: account, cancellation: cancellation)
            let teams = try await portal.fetchTeams(account: account, cancellation: cancellation)
            guard !teams.isEmpty else { throw GGSigningProvisioningError.noTeams }

            let requiredTeams = Array(Set(targets.compactMap(\.requiredTeamID))).sorted()
            if requiredTeams.count > 1 {
                throw GGSigningProvisioningError.teamMismatch(expectedTeamID: requiredTeams[0])
            }
            let team: GGSigningAppleTeam
            if let requiredTeamID = requiredTeams.first {
                guard let matched = teams.first(where: { $0.id == requiredTeamID }) else {
                    throw GGSigningProvisioningError.teamMismatch(expectedTeamID: requiredTeamID)
                }
                team = matched
            } else if let selectedID = preferences.selectedTeamID,
                      let matched = teams.first(where: { $0.id == selectedID }) {
                team = matched
            } else {
                team = teams[0]
            }

            var devices = try await portal.fetchDevices(teamID: team.id, account: account, cancellation: cancellation)
            let device: GGSigningAppleDevice
            let deviceWasRegistered: Bool
            if let existing = devices.first(where: { $0.udid.caseInsensitiveCompare(deviceUDID) == .orderedSame }) {
                device = existing
                deviceWasRegistered = false
            } else {
                let registered = try await portal.registerDevice(
                    udid: deviceUDID,
                    name: deviceName,
                    isIPad: isIPad,
                    teamID: team.id,
                    account: account,
                    cancellation: cancellation
                )
                devices.append(registered)
                device = registered
                deviceWasRegistered = true
            }

            preferences = accountStorage.loadPreferences()
            preferences.selectedTeamID = team.id
            preferences.preferredDeviceUDID = device.udid
            try? accountStorage.savePreferences(preferences)
            try? accountStorage.saveMetadata(GGSigningAccountCachedMetadata(
                username: account.username,
                developer: developer,
                teams: teams,
                devices: devices,
                updatedAt: Date()
            ))

            var portalCerts = try await portal.fetchDevelopmentCertificates(
                teamID: team.id,
                account: account,
                cancellation: cancellation
            )
            // Always prefer an existing usable identity, even on a certificate-limit retry.
            let matchedLocalCertID = try await self.findMatchingLocalCertificate(
                portalCertificates: portalCerts, teamID: team.id, cancellation: cancellation
            )
            let recovered = matchedLocalCertID == nil ? try await self.recoverPendingCertificate(
                portalCertificates: portalCerts, teamID: team.id, cancellation: cancellation
            ) : nil
            if let recovered { onMaterialChange?(.upsert(recovered.expirySource)) }
            if matchedLocalCertID == nil, recovered == nil,
               let revokeID = revokeCertificateID, portalCerts.contains(where: { $0.id == revokeID }) {
                guard !self.currentApplicationCertificateIDs(in: portalCerts).contains(revokeID) else {
                    throw GGSigningProvisioningError.currentApplicationCertificate
                }
                try await portal.revokeCertificate(id: revokeID, teamID: team.id, account: account, cancellation: cancellation)
                portalCerts.removeAll { $0.id == revokeID }
            }

            let activeCertID: String
            let createdNewCertificate: Bool
            if let reusable = matchedLocalCertID ?? recovered?.id {
                activeCertID = reusable
                createdNewCertificate = false
            } else {
                let issued: GGSigningCertificateInfo
                do {
                    issued = try await self.issueMakingRoom(
                        portal: portal,
                        certificates: portalCerts,
                        deviceName: deviceName,
                        teamID: team.id,
                        account: account,
                        cancellation: cancellation,
                        onRevoked: onCertificateRevoked
                    )
                } catch GGSigningProvisioningError.certificateLimitReached(let others)
                            where others.isEmpty && GGSigningCertificateReplacement.started() != nil {
                    // Nothing is left to revoke: Apple still counts the certificate that is already gone.
                    throw GGSigningProvisioningError.certificateIssuancePending
                } catch GGSigningProvisioningError.currentApplicationCertificate {
                    guard replacingCurrentCertificate else {
                        // The certificate still exists, so nothing was left half done.
                        GGSigningCertificateReplacement.end()
                        throw GGSigningProvisioningError.currentApplicationCertificate
                    }
                    issued = try await self.replaceCurrentCertificate(
                        portal: portal,
                        certificates: portalCerts,
                        targets: targets,
                        deviceName: deviceName,
                        teamID: team.id,
                        account: account,
                        cancellation: cancellation
                    )
                }
                activeCertID = issued.id
                createdNewCertificate = true
                onMaterialChange?(.upsert(issued.expirySource))
            }

            guard !targets.isEmpty else {
                return GGSigningProvisioningOutcome(
                    team: team,
                    device: device,
                    certificateSHA256: activeCertID,
                    createdNewCertificate: createdNewCertificate,
                    importedProfileIDs: []
                )
            }

            var appIDs = try await portal.fetchAppIDs(teamID: team.id, account: account, cancellation: cancellation)
            let needsAppGroups = targets.contains { !$0.appGroups.isEmpty }
            var portalGroups: [GGSigningAppleAppGroup] = needsAppGroups
                ? (try await portal.fetchAppGroups(teamID: team.id, account: account, cancellation: cancellation))
                : []

            var importedProfiles: [GGSigningImportedProfile] = []
            for target in targets {
                try cancellation.check()
                var appID: GGSigningAppleAppID
                var appIDModified = false
                if let existing = appIDs.first(where: { $0.bundleIdentifier == target.bundleIdentifier }) {
                    appID = existing
                } else {
                    let created = try await portal.addAppID(
                        bundleIdentifier: target.bundleIdentifier,
                        name: target.displayName,
                        teamID: team.id,
                        account: account,
                        cancellation: cancellation
                    )
                    appIDs.append(created)
                    appID = created
                    appIDModified = true
                }

                var featureUpdates: [String: Bool] = [:]
                if !target.appGroups.isEmpty && !appID.enabledFeatures.contains(GGSigningApplePortal.featureAppGroups) {
                    featureUpdates[GGSigningApplePortal.featureAppGroups] = true
                }
                if target.interAppAudio && !appID.enabledFeatures.contains(GGSigningApplePortal.featureInterAppAudio) {
                    featureUpdates[GGSigningApplePortal.featureInterAppAudio] = true
                }
                if !featureUpdates.isEmpty {
                    appID = try await portal.updateAppIDFeatures(
                        appID: appID,
                        features: featureUpdates,
                        teamID: team.id,
                        account: account,
                        cancellation: cancellation
                    )
                    if let idx = appIDs.firstIndex(where: { $0.id == appID.id }) {
                        appIDs[idx] = appID
                    }
                    appIDModified = true
                }

                if !target.appGroups.isEmpty {
                    var groupPortalIDs: [String] = []
                    for groupIdentifier in target.appGroups {
                        if let existingGroup = portalGroups.first(where: { $0.groupIdentifier == groupIdentifier }) {
                            groupPortalIDs.append(existingGroup.id)
                        } else {
                            let createdGroup = try await portal.addAppGroup(
                                groupIdentifier: groupIdentifier,
                                name: target.displayName,
                                teamID: team.id,
                                account: account,
                                cancellation: cancellation
                            )
                            portalGroups.append(createdGroup)
                            groupPortalIDs.append(createdGroup.id)
                        }
                    }
                    try await portal.assignAppGroups(
                        groupPortalIDs,
                        toAppID: appID.id,
                        teamID: team.id,
                        account: account,
                        cancellation: cancellation
                    )
                }

                var profile = try await portal.downloadTeamProvisioningProfile(
                    appID: appID.id,
                    teamID: team.id,
                    account: account,
                    cancellation: cancellation
                )
                let forceRegenerate = forceRefreshProfiles || createdNewCertificate
                    || deviceWasRegistered
                    || appIDModified
                    || !Self.profileCovers(
                        profile.rawData,
                        certificateSHA256: activeCertID,
                        deviceUDID: device.udid,
                        appGroups: target.appGroups,
                        minimumExpiry: minimumExpiry
                    )
                if forceRegenerate, !profile.id.isEmpty {
                    try await portal.deleteProvisioningProfile(
                        id: profile.id,
                        teamID: team.id,
                        account: account,
                        cancellation: cancellation
                    )
                    profile = try await portal.downloadTeamProvisioningProfile(
                        appID: appID.id,
                        teamID: team.id,
                        account: account,
                        cancellation: cancellation
                    )
                }
                // The portal can briefly return the previous profile after regeneration.
                let requiredExpiry = max(minimumExpiry ?? .distantPast, Date())
                for attempt in 0...2 {
                    if Self.profileCovers(profile.rawData, certificateSHA256: activeCertID, deviceUDID: device.udid,
                                          appGroups: target.appGroups, minimumExpiry: requiredExpiry) { break }
                    guard attempt < 2 else { throw GGSigningLocalError.incompatibleMaterials }
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                    try cancellation.check()
                    profile = try await portal.downloadTeamProvisioningProfile(appID: appID.id, teamID: team.id,
                        account: account, cancellation: cancellation)
                }
                // Commit each completed profile before moving to the next component.
                // A failure on an extension must not discard the main app's progress.
                let stored = try await self.storeProfiles([profile.rawData], materialsRoot: materialsRoot, cancellation: cancellation)
                importedProfiles.append(contentsOf: stored)
                for imported in stored {
                    onMaterialChange?(.upsert(imported.expirySource))
                }
            }

            return GGSigningProvisioningOutcome(
                team: team,
                device: device,
                certificateSHA256: activeCertID,
                createdNewCertificate: createdNewCertificate,
                importedProfileIDs: importedProfiles.map(\.id)
            )
        } catch let error as GGSigningProvisioningError {
            throw error
        } catch let error as GGSigningError {
            throw error
        } catch let error as GGSigningLocalError {
            throw error
        } catch let error as GGSigningAnisetteError {
            throw GGSigningProvisioningError.anisette(error)
        } catch let error as GGSigningApplePortalError {
            throw Self.mapPortalError(error)
        } catch let error as GGSigningMaterialError {
            throw GGSigningProvisioningError.material(error)
        } catch {
            throw GGSigningProvisioningError.portal(.network)
        }
    }

    // MARK: - Helpers

    /// Keep the development certificate used by the running application valid.
    /// A provisioning profile may name more than one signing certificate.
    private static func currentApplicationCertificateIDs(in certificates: [GGSigningApplePortalCertificate]) -> Set<String> {
        let profile = Bundle.main.bundleURL.appendingPathComponent("embedded.mobileprovision")
        guard Bundle.main.object(forInfoDictionaryKey: "FlashGramSideload") as? Bool == true || FileManager.default.fileExists(atPath: profile.path) else { return [] }
        guard let size = try? GGSigningStorage.regularFile(profile), size <= 4 * 1_024 * 1_024,
              let data = try? Data(contentsOf: profile),
              let properties = try? GGSigningProfileParser.parseContents(data).properties,
              let developers = properties["DeveloperCertificates"] as? [Data], !developers.isEmpty else { return Set(certificates.map(\.id)) }
        // A profile can list several certificates. Only narrow protection to the
        // running executable's signer when its CMS binding is cryptographically verified.
        let protectedDevelopers: [Data]
        if developers.count > 1, let signer = self.runningApplicationSigner(), developers.contains(signer) {
            protectedDevelopers = [signer]
        } else {
            protectedDevelopers = developers
        }
        let hashes = Set(protectedDevelopers.map(GGSigningIdentity.hash))
        let serials = Set(protectedDevelopers.compactMap { data -> String? in
            guard let certificate = SecCertificateCreateWithData(nil, data as CFData),
                  let serial = SecCertificateCopySerialNumberData(certificate, nil) as Data? else { return nil }
            let value = self.normalizeHex(serial.map { String(format: "%02X", $0) }.joined())
            return value.isEmpty ? nil : value
        })
        return Set(certificates.filter { certificate in
            if let data = certificate.derData, hashes.contains(GGSigningIdentity.hash(data)) { return true }
            return serials.contains(self.normalizeHex(certificate.serialNumber))
        }.map(\.id))
    }

    /// Only for signing FlashGram again right away, after the user has agreed to it.
    private static func replaceCurrentCertificate(portal: GGSigningApplePortal,
                                                  certificates: [GGSigningApplePortalCertificate],
                                                  targets: [GGSigningProvisioningBundleTarget],
                                                  deviceName: String,
                                                  teamID: String,
                                                  account: GGSigningAppleAccount,
                                                  cancellation: GGSigningCancellation) async throws -> GGSigningCertificateInfo {
        let protected = self.currentApplicationCertificateIDs(in: certificates)
        guard !targets.isEmpty, let certificate = certificates.first(where: { protected.contains($0.id) }) else {
            throw GGSigningProvisioningError.currentApplicationCertificate
        }
        // Whatever Apple can refuse without a certificate is asked for while the old one still works.
        let appIDs = try await portal.fetchAppIDs(teamID: teamID, account: account, cancellation: cancellation)
        for target in targets where !appIDs.contains(where: { $0.bundleIdentifier == target.bundleIdentifier }) {
            _ = try await portal.addAppID(bundleIdentifier: target.bundleIdentifier, name: target.displayName,
                                          teamID: teamID, account: account, cancellation: cancellation)
        }
        try cancellation.check()
        GGSigningCertificateReplacement.begin()
        do {
            try await portal.revokeCertificate(id: certificate.id, teamID: teamID, account: account, cancellation: cancellation)
        } catch {
            switch error as? GGSigningApplePortalError {
            case .rejected?, .unauthorized?: GGSigningCertificateReplacement.end()
            // The answer was lost, and the certificate may be revoked already.
            default: break
            }
            throw error
        }
        let remaining = certificates.filter { $0.id != certificate.id }
        var attempt = 0
        while true {
            do {
                return try await self.issueAndStoreDevelopmentCertificate(portal: portal, existingPortalCertificates: remaining,
                    deviceName: deviceName, teamID: teamID, account: account, cancellation: cancellation)
            } catch GGSigningProvisioningError.certificateLimitReached(let others) where others.isEmpty {
                // Apple needs a moment to free the place of the revoked certificate.
                guard attempt < 4 else { throw GGSigningProvisioningError.certificateIssuancePending }
                attempt += 1
                try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_500_000_000)
                try cancellation.check()
            }
        }
    }

    private static func runningApplicationSigner() -> Data? {
        guard let executable = Bundle.main.executableURL else { return nil }
        let root = Bundle.main.bundleURL
        var externalSlots: [GGSigningCodeDirectorySpecialSlot: Data] = [:]
        for (slot, path) in [(GGSigningCodeDirectorySpecialSlot.infoPlist, "Info.plist"), (.resources, "_CodeSignature/CodeResources")] {
            let url = root.appendingPathComponent(path)
            guard let size = try? GGSigningStorage.regularFile(url), size <= UInt64(GGSigningCodeDirectoryIntegrity.maximumSpecialSlotBytes),
                  let data = try? Data(contentsOf: url) else { return nil }
            externalSlots[slot] = data
        }
        let cancellation = GGSigningCancellation()
        let budget = GGSigningCodeDirectoryBudget()
        guard let hashes = try? GGSigningMachOHashIntegrity.verify(url: executable, externalSlots: externalSlots, cancellation: cancellation, budget: budget),
              let binding = try? GGSigningCMSBinding.verify(hashes, cancellation: cancellation, budget: budget) else { return nil }
        return binding.slices.first?.signerCertificateDER
    }

    private static func findMatchingLocalCertificate(portalCertificates: [GGSigningApplePortalCertificate],
                                                     teamID: String,
                                                     cancellation: GGSigningCancellation) async throws -> String? {
        guard !portalCertificates.isEmpty else { return nil }
        let portalHashes = Set(portalCertificates.compactMap { $0.derData.map(GGSigningIdentity.hash) })
        let portalSerials = Set(portalCertificates.map { Self.normalizeHex($0.serialNumber) }.filter { !$0.isEmpty })
        return try await self.onWorker {
            try cancellation.check()
            let keychain = GGSigningKeychain()
            let now = Date()
            let localInfos = try keychain.list().filter { ($0.notValidAfter ?? .distantFuture) > now.addingTimeInterval(300) }
            for info in localInfos {
                try cancellation.check()
                guard let prepared = try? keychain.read(id: info.id) else { continue }
                let leaf = SecCertificateCopyData(prepared.certificate) as Data
                let serialMatch: Bool
                if let serialData = SecCertificateCopySerialNumberData(prepared.certificate, nil) as Data? {
                    let hex = Self.normalizeHex(serialData.map { String(format: "%02X", $0) }.joined())
                    serialMatch = !hex.isEmpty && portalSerials.contains(hex)
                } else {
                    serialMatch = false
                }
                guard portalHashes.contains(info.id) || serialMatch else { continue }
                guard (try? GGSigningDeveloperCertificatePolicy.evaluate(leaf, expectedTeam: teamID, now: now,
                    cancellation: cancellation, budget: GGSigningCodeDirectoryBudget())) != nil else { continue }
                do {
                    _ = try GGSigningAppleCertificateTrust.verifyCertificate(leaf, expectedTeam: teamID,
                        network: .allowed, revocation: .unlessRevoked, cancellation: cancellation)
                    return info.id
                } catch GGSigningAppleTrustError.certificateRevoked {
                    // A revoked identity cannot sign a renewed profile. Issue a replacement if allowed by Apple.
                    continue
                } catch {
                    // A network or temporary trust failure must not consume another certificate slot.
                    try cancellation.check()
                    return info.id
                }
            }
            return nil
        }
    }

    /// Issues FlashGram's certificate. When the account has no place left for it, the certificate that is needed least
    /// is revoked and the request repeated (`GGSigningCertificateSurplus`); the one that signs the running FlashGram
    /// is not among them, `issueAndStoreDevelopmentCertificate` keeps it out.
    private static func issueMakingRoom(portal: GGSigningApplePortal,
                                        certificates: [GGSigningApplePortalCertificate],
                                        deviceName: String,
                                        teamID: String,
                                        account: GGSigningAppleAccount,
                                        cancellation: GGSigningCancellation,
                                        onRevoked: (@Sendable (String) -> Void)?) async throws -> GGSigningCertificateInfo {
        var remaining = certificates
        // Apple needs a moment to free the place of a certificate that was just revoked. No other one goes meanwhile.
        var waits: [TimeInterval] = []
        while true {
            let limit: GGSigningProvisioningError
            do {
                return try await self.issueAndStoreDevelopmentCertificate(portal: portal, existingPortalCertificates: remaining,
                    deviceName: deviceName, teamID: teamID, account: account, cancellation: cancellation)
            } catch let error as GGSigningProvisioningError {
                limit = error
            }
            try cancellation.check()
            let others: [GGSigningApplePortalCertificate]
            switch limit {
            case let .certificateLimitReached(available): others = available
            case .currentApplicationCertificate: others = []
            default: throw limit
            }
            if !waits.isEmpty {
                try await Task.sleep(nanoseconds: UInt64(waits.removeFirst() * 1_000_000_000))
                try cancellation.check()
                continue
            }
            let surplus = GGSigningCertificateSurplus.order(others.map {
                GGSigningCertificateSurplus.Item(id: $0.id, machineName: $0.machineName, expirationDate: $0.expirationDate)
            }, device: deviceName, now: Date()).first
            guard let surplus, let certificate = others.first(where: { $0.id == surplus.id }) else { throw limit }
            do {
                try await portal.revokeCertificate(id: certificate.id, teamID: teamID, account: account, cancellation: cancellation)
            } catch GGSigningApplePortalError.rejected {
                // Apple does not let this one go by itself: the user picks.
                throw limit
            }
            remaining.removeAll { $0.id == certificate.id }
            onRevoked?(certificate.machineName.flatMap { $0.isEmpty ? nil : $0 } ?? certificate.name)
            waits = [1.5, 3.0, 4.5]
        }
    }

    private static func issueAndStoreDevelopmentCertificate(portal: GGSigningApplePortal,
                                                            existingPortalCertificates: [GGSigningApplePortalCertificate],
                                                            deviceName: String,
                                                            teamID: String,
                                                            account: GGSigningAppleAccount,
                                                            cancellation: GGSigningCancellation) async throws -> GGSigningCertificateInfo {
        let generated = try await self.onWorker {
            try cancellation.check()
            return try GGSigningPendingCSR.loadOrCreate(teamID: teamID)
        }

        let submitted: GGSigningApplePortalCertificate?
        do {
            submitted = try await portal.submitDevelopmentCSR(
                generated.pem,
                machineName: GGSigningCertificateSurplus.ownName(device: deviceName),
                teamID: teamID,
                account: account,
                cancellation: cancellation
            )
        } catch GGSigningApplePortalError.certificateLimitReached {
            let protected = self.currentApplicationCertificateIDs(in: existingPortalCertificates)
            let available = existingPortalCertificates.filter { !protected.contains($0.id) }
            if available.isEmpty && !protected.isEmpty {
                throw GGSigningProvisioningError.currentApplicationCertificate
            }
            throw GGSigningProvisioningError.certificateLimitReached(available)
        } catch let error as GGSigningApplePortalError where error.isUnanswered {
            // The portal may have accepted the CSR before the response was lost.
            // Look for the certificate using this key before issuing another CSR.
            submitted = nil
        }

        for attempt in 0..<5 {
            try cancellation.check()
            let derCandidates: [Data]
            if attempt == 0, let immediate = submitted?.derData {
                derCandidates = [immediate]
            } else {
                if attempt > 0 { try await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000) }
                derCandidates = try await portal.fetchDevelopmentCertificates(teamID: teamID, account: account,
                    cancellation: cancellation).compactMap(\.derData)
            }
            if let matched = try await self.storePendingCertificate(generated, candidates: derCandidates, teamID: teamID, cancellation: cancellation) {
                return matched
            }
        }

        throw GGSigningProvisioningError.certificateIssuancePending
    }

    private static func recoverPendingCertificate(portalCertificates: [GGSigningApplePortalCertificate],
                                                  teamID: String, cancellation: GGSigningCancellation) async throws -> GGSigningCertificateInfo? {
        guard let pending = try await self.onWorker({ try GGSigningPendingCSR.load(teamID: teamID) }) else { return nil }
        return try await self.storePendingCertificate(pending, candidates: portalCertificates.compactMap(\.derData), teamID: teamID, cancellation: cancellation)
    }

    private static func storePendingCertificate(_ pending: GGSigningPendingCSR, candidates: [Data],
                                                teamID: String, cancellation: GGSigningCancellation) async throws -> GGSigningCertificateInfo? {
        try await self.onWorker {
            try cancellation.check()
            let privateKey = try GGSigningCSR.reconstructPrivateKey(from: pending.privateKeyData)
            let now = Date()
            for leafDER in candidates {
                guard let certificate = SecCertificateCreateWithData(nil, leafDER as CFData),
                      (try? GGSigningIdentity.verifyKeyPair(certificate: certificate, privateKey: privateKey)) != nil else { continue }
                _ = try GGSigningDeveloperCertificatePolicy.evaluate(leafDER, expectedTeam: teamID, now: now,
                    cancellation: cancellation, budget: GGSigningCodeDirectoryBudget())
                let info = try GGSigningIdentity.info(certificate: certificate, privateKey: privateKey, now: now)
                let prepared = GGSigningPreparedIdentity(certificate: certificate, privateKey: privateKey, chain: [leafDER], info: info)
                do { try GGSigningKeychain().insert(prepared) }
                catch GGSigningMaterialError.duplicate { }
                GGSigningPendingCSR.remove(teamID: teamID)
                return info
            }
            return nil
        }
    }

    private static func storeProfiles(_ rawProfiles: [Data],
                                      materialsRoot: URL,
                                      cancellation: GGSigningCancellation) async throws -> [GGSigningImportedProfile] {
        return try await self.onWorker {
            try cancellation.check()
            let keychain = GGSigningKeychain()
            let store = GGSigningProfileStore(root: materialsRoot)
            try store.prepare()
            let certificates = try keychain.list()
            let now = Date()

            let existing = try store.list()
            if existing.count + rawProfiles.count > GGSigningProfileStore.countLimit {
                for expired in existing where expired.metadata.expirationDate <= now {
                    try? store.remove(id: expired.id)
                }
            }

            var imported: [GGSigningImportedProfile] = []
            for raw in rawProfiles {
                try cancellation.check()
                let reviewed = try store.review(raw, certificates: certificates, now: now)
                do {
                    try store.insert(raw, reviewed: reviewed, certificates: certificates)
                    imported.append(reviewed)
                } catch GGSigningMaterialError.duplicate {
                    imported.append(reviewed)
                }
            }
            return imported
        }
    }

    private static func profileCovers(_ rawData: Data,
                                      certificateSHA256: String,
                                      deviceUDID: String,
                                      appGroups: [String],
                                      minimumExpiry: Date?) -> Bool {
        guard let parsed = try? GGSigningProfileParser.parseContents(rawData) else { return false }
        let metadata = parsed.metadata
        guard metadata.developerCertificateSHA256.contains(certificateSHA256) else { return false }
        let devices = (parsed.properties["ProvisionedDevices"] as? [String]) ?? []
        guard devices.contains(where: { $0.caseInsensitiveCompare(deviceUDID) == .orderedSame }) else { return false }
        let threshold = minimumExpiry ?? Date().addingTimeInterval(4 * 86_400)
        if metadata.expirationDate <= threshold {
            return false
        }
        if !appGroups.isEmpty {
            guard let rawEntitlements = parsed.properties["Entitlements"] as? [String: Any],
                  let grantedGroups = rawEntitlements["com.apple.security.application-groups"] as? [String],
                  appGroups.allSatisfy({ grantedGroups.contains($0) }) else {
                return false
            }
        }
        return true
    }

    private static func normalizeHex(_ value: String) -> String {
        let upper = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let stripped = upper.drop(while: { $0 == "0" })
        return stripped.isEmpty ? (upper.isEmpty ? "" : "0") : String(stripped)
    }

    private static func mapPortalError(_ error: GGSigningApplePortalError) -> GGSigningProvisioningError {
        switch error {
        case .unauthorized:
            return .unauthorized
        case .noTeams:
            return .noTeams
        case .maximumAppIDLimitReached:
            return .appIDQuotaExceeded
        case let .bundleIdentifierUnavailable(bundleID):
            return .bundleIdentifierUnavailable(bundleID)
        case let .invalidBundleIdentifier(bundleID):
            return .invalidBundleIdentifier(bundleID)
        case .invalidDeviceIdentifier:
            return .invalidDeviceUDID
        case .certificateLimitReached:
            return .certificateLimitReached([])
        default:
            return .portal(error)
        }
    }

    static func onWorker<T: Sendable>(_ work: @Sendable @escaping () throws -> T) async throws -> T {
        return try await withCheckedThrowingContinuation { continuation in
            GGSigningLocations.worker.async {
                continuation.resume(with: Result(catching: work))
            }
        }
    }
}
