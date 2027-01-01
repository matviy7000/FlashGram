import CryptoKit
import Foundation
import Security

enum GGSigningLocalError: Error {
    case missingMaterials, incompatibleMaterials, renewalMaterialsRequired, invalidProfile, invalidPackage
}

struct GGSigningLocalPlan {
    /// Which certificates of this phone may sign.
    enum Certificates: Equatable, Sendable {
        /// Those Apple has just confirmed.
        case confirmed
        /// Apple's revocation service does not answer, but its portal has just listed this one as active.
        case listed(String)
        /// Neither answers: any that is not known to be revoked. iOS has the last word when it installs the app.
        case unconfirmed
    }

    let identity: GGSigningPreparedIdentity
    let selections: [GGSigningBundleProfileSelection]
    let context: GGSigningCompatibilityContext
    let expiry: Date

    /// Decide whether a portal request is necessary using exactly the same
    /// profile/certificate matching as the final signing plan. Signing still
    /// authenticates the chosen certificate and all profiles before use.
    static func needsProvisioning(application: GGSigningApplication, inspections: [Data: [GGSigningMachOEntitlementInspection]],
                                  deviceUDID: String, materialsRoot: URL, laterThan expiry: Date?,
                                  cancellation: GGSigningCancellation, allowIdentityRewrite: Bool,
                                  certificates: GGSigningKeychain = GGSigningKeychain()) throws -> Bool {
        do {
            let candidate = try self.selectCandidate(application: application, inspections: inspections, deviceUDID: deviceUDID,
                                                     materialsRoot: materialsRoot, cancellation: cancellation, allowIdentityRewrite: allowIdentityRewrite,
                                                     certificates: certificates)
            return expiry.map { candidate.expiry <= $0 } ?? false
        } catch GGSigningLocalError.missingMaterials {
            return true
        } catch GGSigningLocalError.incompatibleMaterials {
            return true
        }
    }

    /// The plan of the first choice that has one. Only Apple's silence about a certificate leads from one choice to the
    /// next: anything it did say, and materials that are missing or do not fit, end the search.
    static func first(of choices: [Certificates], cancellation: GGSigningCancellation, pause: TimeInterval = 1.0,
                      select: (Certificates) throws -> Self) throws -> Self {
        var failure: Error = GGSigningLocalError.invalidProfile
        for (index, choice) in choices.enumerated() {
            if index > 0, choices[index - 1] == choice { Thread.sleep(forTimeInterval: pause) }
            try cancellation.check()
            do {
                return try select(choice)
            } catch {
                try cancellation.check()
                failure = error
                if case .listed = choice { continue }
                guard (error as? GGSigningAppleTrustError)?.isInconclusive == true else { throw error }
            }
        }
        throw failure
    }

    private struct Candidate {
        let selections: [GGSigningBundleProfileSelection]
        let context: GGSigningCompatibilityContext
        let expiry: Date
        let identity: GGSigningPreparedIdentity?
    }

    static func select(application: GGSigningApplication, inspections: [Data: [GGSigningMachOEntitlementInspection]],
                       deviceUDID: String, materialsRoot: URL, cancellation: GGSigningCancellation,
                       allowIdentityRewrite: Bool = false, allowed: Certificates = .confirmed) throws -> Self {
        let certificates = GGSigningKeychain()
        let best = try self.selectCandidate(application: application, inspections: inspections, deviceUDID: deviceUDID,
                                            materialsRoot: materialsRoot, cancellation: cancellation, allowIdentityRewrite: allowIdentityRewrite,
                                            certificates: certificates, authenticate: true, allowed: allowed)
        guard let identity = best.identity else { throw GGSigningLocalError.invalidProfile }
        return Self(identity: identity, selections: best.selections, context: best.context, expiry: best.expiry)
    }

    private static func authenticateIdentity(_ certificate: GGSigningCertificateInfo, team: String,
                                             certificates: GGSigningKeychain, allowed: Certificates,
                                             cancellation: GGSigningCancellation) throws -> GGSigningPreparedIdentity {
        let importedIdentity = try certificates.read(id: certificate.id)
        let leaf = SecCertificateCopyData(importedIdentity.certificate) as Data
        let verified = try GGSigningAppleCertificateTrust.verifyCertificate(leaf, expectedTeam: team,
            network: .allowed, revocation: allowed == .confirmed ? .confirmed : .unlessRevoked, cancellation: cancellation)
        let assets = try GGSigningAppleTrustAssets.load(cancellation: cancellation, budget: GGSigningCodeDirectoryBudget())
        guard let intermediate = assets.intermediates.first(where: { Data(SHA256.hash(data: $0)) == verified.intermediateSHA256 }) else {
            throw GGSigningLocalError.invalidProfile
        }
        return GGSigningPreparedIdentity(certificate: importedIdentity.certificate, privateKey: importedIdentity.privateKey,
                                          chain: [leaf, intermediate], info: importedIdentity.info)
    }

    private static func selectCandidate(application: GGSigningApplication, inspections: [Data: [GGSigningMachOEntitlementInspection]],
                                        deviceUDID: String, materialsRoot: URL, cancellation: GGSigningCancellation,
                                        allowIdentityRewrite: Bool, certificates: GGSigningKeychain,
                                        authenticate: Bool = false, allowed: Certificates = .confirmed) throws -> Candidate {
        try cancellation.check()
        let profiles = GGSigningProfileStore(root: materialsRoot)
        try profiles.prepare()
        let now = Date()
        let imported = try profiles.list().filter { $0.metadata.creationDate <= now && $0.metadata.expirationDate > now }
        let available = try certificates.list().filter { info in
            if case let .listed(id) = allowed, info.id != id { return false }
            return (info.notValidAfter ?? .distantFuture) > now
        }
        guard !imported.isEmpty, !available.isEmpty else { throw GGSigningLocalError.missingMaterials }
        let certificateIDs = Set(available.map(\.id))
        var profileBytes = 0
        let candidates = try imported.filter { !certificateIDs.isDisjoint(with: $0.metadata.developerCertificateSHA256) }.map { profile in
            let data = try profiles.signingBytes(profile, cancellation: cancellation)
            profileBytes += data.count
            guard profileBytes <= 32 * 1024 * 1024 else { throw GGSigningCompatibilityError.limit }
            return (profile, data)
        }
        let bundles = application.bundles.filter { $0.kind != .framework }
        let requests = try bundles.map { bundle -> (GGSigningBundleMetadata, GGSigningEntitlements) in
            let path = Data((bundle.path + "/" + bundle.executable).utf8)
            guard let first = inspections[path]?.first else { throw GGSigningLocalError.invalidPackage }
            return (bundle, try first.entitlements ?? GGSigningEntitlements(propertyList: [:]))
        }

        var best: Candidate?
        var authenticatedProfiles: [String: Bool] = [:]
        var firstAuthenticationError: Error?
        var checks = 0
        for info in available {
            let matching = candidates.filter { $0.0.metadata.developerCertificateSHA256.contains(info.id) }
            let contexts = Set(matching.flatMap { profile, _ in
                profile.metadata.teamIdentifiers.flatMap { team in
                    profile.metadata.applicationIdentifierPrefixes.map { ContextKey(team: team, prefix: $0) }
                }
            })
            for key in contexts.sorted(by: { ($0.team, $0.prefix) < ($1.team, $1.prefix) }) {
                try cancellation.check()
                let context = GGSigningCompatibilityContext(teamIdentifier: key.team, applicationIdentifierPrefix: key.prefix,
                    certificateSHA256: info.id, deviceUDID: deviceUDID, now: now)
                var selections: [GGSigningBundleProfileSelection] = []
                var expiry = info.notValidAfter ?? .distantFuture
                for (bundle, requested) in requests {
                    let eligible = try matching.compactMap { profile, data -> (GGSigningImportedProfile, Data)? in
                        try cancellation.check()
                        guard profile.metadata.teamIdentifiers.contains(key.team),
                              profile.metadata.applicationIdentifierPrefixes.contains(key.prefix) else { return nil }
                        checks += 1
                        guard checks <= 8_192 else { throw GGSigningCompatibilityError.limit }
                        let assessment = try GGSigningProfileCompatibility.assess(profileData: data, bundleIdentifier: bundle.bundleIdentifier,
                                                                                 requested: requested, context: context,
                                                                                 allowIdentityRewrite: allowIdentityRewrite)
                        return assessment.isMetadataCompatible ? (profile, data) : nil
                    }
                    let ordered = eligible.sorted {
                        if $0.0.metadata.expirationDate != $1.0.metadata.expirationDate {
                            return $0.0.metadata.expirationDate > $1.0.metadata.expirationDate
                        }
                        return $0.0.importedAt > $1.0.importedAt
                    }
                    let chosen = try ordered.first { profile, data in
                        guard authenticate else { return true }
                        if let valid = authenticatedProfiles[profile.id] { return valid }
                        do {
                            try self.authenticateProfile(data, cancellation: cancellation)
                            authenticatedProfiles[profile.id] = true
                            return true
                        } catch {
                            try cancellation.check()
                            if firstAuthenticationError == nil { firstAuthenticationError = error }
                            authenticatedProfiles[profile.id] = false
                            return false
                        }
                    }
                    guard let chosen else { break }
                    selections.append(GGSigningBundleProfileSelection(bundlePath: bundle.path, profileData: chosen.1, requestedEntitlements: requested))
                    expiry = min(expiry, chosen.0.metadata.expirationDate)
                }
                if selections.count == requests.count, !selections.isEmpty, expiry > (best?.expiry ?? .distantPast) {
                    let identity: GGSigningPreparedIdentity?
                    do {
                        identity = authenticate ? try self.authenticateIdentity(info, team: key.team, certificates: certificates,
                                                                               allowed: allowed, cancellation: cancellation) : nil
                    } catch {
                        try cancellation.check()
                        if firstAuthenticationError == nil { firstAuthenticationError = error }
                        continue
                    }
                    best = Candidate(selections: selections, context: context, expiry: expiry, identity: identity)
                }
            }
        }
        guard let best else { throw firstAuthenticationError ?? GGSigningLocalError.incompatibleMaterials }
        return best
    }

    private struct ContextKey: Hashable {
        let team: String
        let prefix: String
    }

    static func authenticateProfile(_ data: Data, cancellation: GGSigningCancellation) throws {
        let signed = try GGSigningCMSBinding.verifyProvisioningContent(data, cancellation: cancellation)
        var name: CFString?
        guard SecCertificateCopyCommonName(signed.leaf, &name) == errSecSuccess,
              name as String? == "Apple iPhone OS Provisioning Profile Signing" else { throw GGSigningLocalError.invalidProfile }
        let assets = try GGSigningAppleTrustAssets.load(cancellation: cancellation, budget: GGSigningCodeDirectoryBudget())
        let anchors = assets.anchors.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        guard !anchors.isEmpty, anchors.count == assets.anchors.count else { throw GGSigningLocalError.invalidProfile }
        let leafData = SecCertificateCopyData(signed.leaf) as Data
        var known = Set([leafData])
        var chain = [signed.leaf]
        for candidate in signed.candidates where known.insert(SecCertificateCopyData(candidate) as Data).inserted {
            chain.append(candidate)
        }
        for der in assets.intermediates where known.insert(der).inserted {
            if let certificate = SecCertificateCreateWithData(nil, der as CFData) { chain.append(certificate) }
        }
        var result: SecTrust?
        guard SecTrustCreateWithCertificates(chain as CFArray, SecPolicyCreateBasicX509(), &result) == errSecSuccess,
              let trust = result,
              SecTrustSetAnchorCertificates(trust, anchors as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustSetNetworkFetchAllowed(trust, true) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil) else { throw GGSigningLocalError.invalidProfile }
        try cancellation.check()
    }
}
