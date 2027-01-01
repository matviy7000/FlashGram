import CryptoKit
import Foundation
import Security

enum GGSigningAppleTrustError: Error, Equatable {
    case unsupportedPlatform, workerRequired, invalidEvidence, limit, invalidCertificate
    case invalidTrustAssets, policyConfiguration, trustNotEstablished
    case unexpectedLeaf, unexpectedChain, unsupportedIntermediate, untrustedAnchor
    case revocationNotConfirmed, certificateRevoked, invalidClock, staleEvaluation

    /// Nothing is known against the certificate: Apple's answer about it did not come.
    var isInconclusive: Bool {
        switch self {
        case .revocationNotConfirmed, .trustNotEstablished, .staleEvaluation: return true
        default: return false
        }
    }
}

/// A short-lived certificate-chain fact for the SAME CMS signer DER, NOT a
/// profile, code/package signature, signing-job success or installation verdict.
struct GGSigningAppleCertificateTrustEvidence {
    let certificateDER: Data
    let certificateSHA256: Data
    let teamIdentifier: String
    let verifiedAt: Date
    let completedAt: Date
    let validUntil: Date
    let intermediateSHA256: Data
    let anchorSHA256: Data
    /// False when only the chain was checked (`Revocation.unlessRevoked`).
    let revocationConfirmed: Bool
    var requiresAuthenticatedProfileMembership: Bool { return true }
    var requiresFullIPAVerification: Bool { return true }

    fileprivate init(certificateDER: Data, metadata: GGSigningDeveloperCertificateMetadata,
                     verifiedAt: Date, completedAt: Date, validUntil: Date,
                     intermediateSHA256: Data, anchorSHA256: Data, revocationConfirmed: Bool) {
        self.certificateDER = certificateDER
        self.certificateSHA256 = metadata.certificateSHA256
        self.teamIdentifier = metadata.teamIdentifier
        self.verifiedAt = verifiedAt
        self.completedAt = completedAt
        self.validUntil = validUntil
        self.intermediateSHA256 = intermediateSHA256
        self.anchorSHA256 = anchorSHA256
        self.revocationConfirmed = revocationConfirmed
    }
}

/// Values read from one newly evaluated, private SecTrust. The result gate is
/// separately testable; synthetic snapshots can NEVER manufacture trust evidence.
struct GGSigningAppleTrustEvaluation {
    let trusted: Bool
    let chainDER: [Data]
    let revocationChecked: Bool?
    let revocationValidUntil: Date?
}

/// Public Security only. This does not call Apple's private application-signing
/// policy: strict leaf purpose/OU/date gates + exact pinned WWDR/Apple root chain
/// + BasicX509 + positive revocation implement a deliberately narrower subset.
/// New WWDR generations are unsupported, not automatically trusted.
///
/// Apple's positive answer about revocation is not always to be had: a DNS filter
/// or a VPN often blocks ocsp.apple.com on phones that sideload apps. The signer
/// may then ask for `.unlessRevoked`: the same chain, purpose, team and dates,
/// without that answer. A certificate the system knows to be revoked still fails.
/// The key is the user's own, so nothing but a wasted installation is at stake,
/// and iOS checks the certificate itself when it installs the app.
///
/// Call on the owning serial worker, AFTER independent CMS binding. No imported
/// profile/UI is promoted here. OS trust/OCSP/CRL caches may be consulted; there
/// is no user-anchor fallback, credential lookup, supplied OCSP response, network
/// retry or best-attempt revocation. Network is disabled unless explicitly allowed.
/// Security may block while evaluating; cancellation is checked before and after
/// (it cannot forcibly interrupt SecTrust). Late/expired results fail closed.
enum GGSigningAppleCertificateTrust {
    enum NetworkAccess { case disabled, allowed }
    enum Revocation { case confirmed, unlessRevoked }
    static let maximumEvaluationSeconds: TimeInterval = 60

    /// Split out so the gate is testable without depending on XCTest's thread.
    static func requireWorkerThread() throws {
        guard !Thread.isMainThread else { throw GGSigningAppleTrustError.workerRequired }
    }

    static func verify(_ cms: GGSigningCMSBindingEvidence, expectedTeam: String,
                       network: NetworkAccess = .disabled, cancellation: GGSigningCancellation,
                       budget: GGSigningCodeDirectoryBudget = GGSigningCodeDirectoryBudget()) throws -> GGSigningAppleCertificateTrustEvidence {
        try cancellation.check()
        try self.requireWorkerThread()
        guard #available(iOS 15.0, macOS 12.0, *) else { throw GGSigningAppleTrustError.unsupportedPlatform }
        let leaf = try self.signerDER(cms, cancellation: cancellation, budget: budget)
        return try self.verifyCertificate(leaf, expectedTeam: expectedTeam, network: network, cancellation: cancellation, budget: budget)
    }

    static func verifyCertificate(_ leaf: Data, expectedTeam: String, network: NetworkAccess,
                                  revocation: Revocation = .confirmed, cancellation: GGSigningCancellation,
                                  budget: GGSigningCodeDirectoryBudget = GGSigningCodeDirectoryBudget()) throws -> GGSigningAppleCertificateTrustEvidence {
        try cancellation.check()
        try self.requireWorkerThread()
        guard #available(iOS 15.0, macOS 12.0, *) else { throw GGSigningAppleTrustError.unsupportedPlatform }
        let assets = try GGSigningAppleTrustAssets.load(cancellation: cancellation, budget: budget)
        let verifiedAt = Date()
        let metadata = try GGSigningDeveloperCertificatePolicy.evaluate(leaf, expectedTeam: expectedTeam,
            now: verifiedAt, cancellation: cancellation, budget: budget)
        let result = try self.evaluate(leaf: leaf, assets: assets, at: verifiedAt,
            network: network, revocation: revocation, cancellation: cancellation, budget: budget)
        let completedAt = Date()
        let validUntil = try self.checkResult(result, expectedLeaf: leaf, leafExpires: metadata.notAfter,
            verifiedAt: verifiedAt, completedAt: completedAt, assets: assets, revocation: revocation, cancellation: cancellation)
        try budget.reserve(metadata: 64, hashed: UInt64(result.chainDER[1].count + result.chainDER[2].count))
        let intermediateHash = Data(SHA256.hash(data: result.chainDER[1]))
        let anchorHash = Data(SHA256.hash(data: result.chainDER[2]))
        try cancellation.check()
        return GGSigningAppleCertificateTrustEvidence(certificateDER: leaf, metadata: metadata,
            verifiedAt: verifiedAt, completedAt: completedAt, validUntil: validUntil,
            intermediateSHA256: intermediateHash, anchorSHA256: anchorHash, revocationConfirmed: result.revocationChecked == true)
    }

    /// Requires exact all-slice leaf DER and independently checks the recorded
    /// fingerprint. CMS candidates are bounded but NEVER made trust anchors or
    /// passed to SecTrust: the only supported intermediates are app-owned pins.
    static func signerDER(_ cms: GGSigningCMSBindingEvidence, cancellation: GGSigningCancellation,
                          budget: GGSigningCodeDirectoryBudget) throws -> Data {
        try cancellation.check()
        guard !cms.slices.isEmpty, cms.slices.count <= 16 else { throw GGSigningAppleTrustError.invalidEvidence }
        let original = cms.slices[0].signerCertificateDER
        guard !original.isEmpty, original.count <= GGSigningDeveloperCertificatePolicy.maximumCertificateBytes else {
            throw GGSigningAppleTrustError.limit
        }
        try budget.reserve(metadata: UInt64(original.count), hashed: UInt64(original.count))
        let leaf = original.subdata(in: original.startIndex..<original.endIndex)
        let fingerprint = Data(SHA256.hash(data: leaf))
        var offsets = Set<UInt64>()
        for slice in cms.slices {
            try cancellation.check()
            try budget.reserve(metadata: 128, hashed: 0)
            guard offsets.insert(slice.offset).inserted, slice.signerCertificateDER == leaf,
                  slice.signerCertificateSHA256 == fingerprint,
                  !slice.certificateCandidatesDER.isEmpty, slice.certificateCandidatesDER.count <= 8,
                  slice.certificateCandidatesDER.allSatisfy({ !$0.isEmpty && $0.count <= GGSigningDeveloperCertificatePolicy.maximumCertificateBytes }),
                  slice.certificateCandidatesDER.contains(leaf) else { throw GGSigningAppleTrustError.invalidEvidence }
        }
        try cancellation.check()
        return leaf
    }

    static func revocationFlags(for network: NetworkAccess, revocation: Revocation = .confirmed) -> CFOptionFlags {
        var flags = CFOptionFlags(kSecRevocationUseAnyAvailableMethod)
        switch revocation {
        case .confirmed:
            flags |= CFOptionFlags(kSecRevocationRequirePositiveResponse)
            if case .disabled = network { flags |= CFOptionFlags(kSecRevocationNetworkAccessDisabled) }
        case .unlessRevoked:
            // The network has just been tried. What the system has cached still counts.
            flags |= CFOptionFlags(kSecRevocationNetworkAccessDisabled)
        }
        return flags
    }

    /// The production caller supplies only hash-checked bundled assets. This
    /// gate returns a deadline, NOT trust evidence; a fabricated test snapshot is
    /// not a Security evaluation and cannot be used as a production success.
    static func checkResult(_ result: GGSigningAppleTrustEvaluation, expectedLeaf: Data, leafExpires: Date,
                            verifiedAt: Date, completedAt: Date, assets: GGSigningAppleTrustAssets.Certificates,
                            revocation: Revocation = .confirmed, cancellation: GGSigningCancellation) throws -> Date {
        try cancellation.check()
        guard verifiedAt.timeIntervalSince1970.isFinite, completedAt.timeIntervalSince1970.isFinite,
              leafExpires.timeIntervalSince1970.isFinite, completedAt >= verifiedAt else { throw GGSigningAppleTrustError.invalidClock }
        guard completedAt.timeIntervalSince(verifiedAt) < self.maximumEvaluationSeconds, completedAt < leafExpires else {
            throw GGSigningAppleTrustError.staleEvaluation
        }
        // A successful-looking chain or revocation dictionary must NEVER recover
        // a failed SecTrustEvaluateWithError, including network/revocation errors.
        guard result.trusted else { throw GGSigningAppleTrustError.trustNotEstablished }
        guard result.chainDER.count == 3, result.chainDER.allSatisfy({ !$0.isEmpty && $0.count <= GGSigningDeveloperCertificatePolicy.maximumCertificateBytes }) else {
            throw GGSigningAppleTrustError.unexpectedChain
        }
        guard result.chainDER[0] == expectedLeaf else { throw GGSigningAppleTrustError.unexpectedLeaf }
        guard assets.intermediates.contains(result.chainDER[1]) else { throw GGSigningAppleTrustError.unsupportedIntermediate }
        guard assets.anchors.contains(result.chainDER[2]), assets.issuerAnchors[result.chainDER[1]] == result.chainDER[2] else {
            throw GGSigningAppleTrustError.untrustedAnchor
        }
        var caExpires = leafExpires
        for der in result.chainDER.dropFirst() {
            guard let validity = assets.validity[der] else { throw GGSigningAppleTrustError.invalidTrustAssets }
            guard validity.contains(verifiedAt) else { throw GGSigningAppleTrustError.trustNotEstablished }
            guard validity.contains(completedAt) else { throw GGSigningAppleTrustError.staleEvaluation }
            caExpires = min(caExpires, validity.upperBound)
        }
        let deadline = min(caExpires, verifiedAt.addingTimeInterval(self.maximumEvaluationSeconds))
        switch revocation {
        case .confirmed:
            guard result.revocationChecked == true, let until = result.revocationValidUntil,
                  until.timeIntervalSince1970.isFinite, until > completedAt else { throw GGSigningAppleTrustError.revocationNotConfirmed }
            try cancellation.check()
            return min(until, deadline)
        case .unlessRevoked:
            try cancellation.check()
            return deadline
        }
    }

    @available(iOS 15.0, macOS 12.0, *)
    private static func evaluate(leaf: Data, assets: GGSigningAppleTrustAssets.Certificates, at time: Date,
                                 network: NetworkAccess, revocation: Revocation, cancellation: GGSigningCancellation,
                                 budget: GGSigningCodeDirectoryBudget) throws -> GGSigningAppleTrustEvaluation {
        try cancellation.check()
        func certificate(_ data: Data) throws -> SecCertificate {
            try cancellation.check()
            try budget.reserve(metadata: UInt64(data.count), hashed: 0)
            guard let value = SecCertificateCreateWithData(nil, data as CFData) else { throw GGSigningAppleTrustError.invalidCertificate }
            return value
        }
        let certificates = try ([leaf] + assets.intermediates).map { try certificate($0) }
        let anchors = try assets.anchors.map { try certificate($0) }
        guard let policy = SecPolicyCreateRevocation(self.revocationFlags(for: network, revocation: revocation)) else {
            throw GGSigningAppleTrustError.policyConfiguration
        }
        let policies = [SecPolicyCreateBasicX509(), policy]
        let allowsNetwork: Bool
        if case .allowed = network, case .confirmed = revocation { allowsNetwork = true } else { allowsNetwork = false }
        var value: SecTrust?
        guard SecTrustCreateWithCertificates(certificates as CFArray, policies as CFArray, &value) == errSecSuccess,
              let trust = value,
              SecTrustSetAnchorCertificates(trust, anchors as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustSetVerifyDate(trust, time as CFDate) == errSecSuccess,
              SecTrustSetNetworkFetchAllowed(trust, allowsNetwork) == errSecSuccess else {
            throw GGSigningAppleTrustError.policyConfiguration
        }
        try cancellation.check()
        var error: CFError?
        let trusted = SecTrustEvaluateWithError(trust, &error)
        // Keep only the public OSStatus reason, never certificate/server details.
        try cancellation.check()
        if !trusted, let error {
            switch CFErrorGetCode(error) {
            case Int(errSecCertificateRevoked): throw GGSigningAppleTrustError.certificateRevoked
            case Int(errSecIncompleteCertRevocationCheck): throw GGSigningAppleTrustError.revocationNotConfirmed
            default: break
            }
        }
        guard trusted else { throw GGSigningAppleTrustError.trustNotEstablished }
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], chain.count == 3 else {
            throw GGSigningAppleTrustError.unexpectedChain
        }
        var chainDER: [Data] = []
        for item in chain {
            try cancellation.check()
            // SecTrust owns these bytes. Reserve a per-certificate upper bound
            // BEFORE copying; no unbounded returned chain or allocation fallback.
            try budget.reserve(metadata: UInt64(GGSigningDeveloperCertificatePolicy.maximumCertificateBytes), hashed: 0)
            let data = SecCertificateCopyData(item) as Data
            guard !data.isEmpty, data.count <= GGSigningDeveloperCertificatePolicy.maximumCertificateBytes else {
                throw GGSigningAppleTrustError.unexpectedChain
            }
            chainDER.append(data)
        }
        let details = SecTrustCopyResult(trust) as NSDictionary? as? [String: Any]
        let checked: Bool?
        if let flag = details?[kSecTrustRevocationChecked as String] as? NSNumber,
           CFGetTypeID(flag as CFTypeRef) == CFBooleanGetTypeID() {
            // Do not coerce a numeric 1 or string into a verified CFBoolean.
            checked = flag.boolValue
        } else {
            checked = nil
        }
        let until = details?[kSecTrustRevocationValidUntilDate as String] as? Date
        try cancellation.check()
        return GGSigningAppleTrustEvaluation(trusted: trusted, chainDER: chainDER,
            revocationChecked: checked, revocationValidUntil: until)
    }
}
