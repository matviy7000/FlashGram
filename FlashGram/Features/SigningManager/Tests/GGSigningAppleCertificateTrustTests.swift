import CryptoKit
import Foundation
import Security
import XCTest

/// Pure pinned-asset, signer-selection and result-gate regressions.
///
/// These tests do NOT call SecTrust, the network, OCSP/CRL or Apple. Synthetic
/// evaluation snapshots can never manufacture GGSigningAppleCertificateTrustEvidence,
/// and no test proves an Apple-issued developer certificate, profile or IPA.
final class GGSigningAppleCertificateTrustTests: XCTestCase {
    private let team = "TEAMID1234"
    private let verifiedAt = Date(timeIntervalSince1970: 1_700_000_000)
    private let leaf = Data("synthetic-leaf-certificate".utf8)

    private let rootOriginal = "b0b1730ecbc7ff4505142c49f1295e6eda6bcaed7e2c68c5be91b5a11001f024"
    private let rootG2 = "c2b9b042dd57830e7d117dac55ac8ae19407d38e41d88f3215bc3a890444a050"
    private let rootG3 = "63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179"
    private let wwdrG3 = "dcf21878c77f4198e4b4614f03d696d89c66c66008d4244e1b99161aac91601f"
    private let wwdrG6 = "bdd4ed6e74691f0c2bfd01be0296197af1379e0418e2d300efa9c3bef642ca30"

    private func assets() throws -> GGSigningAppleTrustAssets.Certificates {
        return try GGSigningAppleTrustAssets.load(cancellation: GGSigningCancellation(),
            budget: GGSigningCodeDirectoryBudget())
    }

    private func sha256(_ data: Data) -> String {
        return SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined()
    }

    private func asset(_ assets: GGSigningAppleTrustAssets.Certificates, _ pin: String) throws -> Data {
        return try XCTUnwrap((assets.anchors + assets.intermediates).first { self.sha256($0) == pin })
    }

    private func cms(_ slices: [GGSigningCMSBindingEvidence.Slice]) -> GGSigningCMSBindingEvidence {
        return GGSigningCMSBindingEvidence(slices: slices)
    }

    private func slice(offset: UInt64, leaf: Data? = nil, candidates: [Data]? = nil,
                       hash: Data? = nil) -> GGSigningCMSBindingEvidence.Slice {
        let der = leaf ?? self.leaf
        return GGSigningCMSBindingEvidence.Slice(offset: offset, boundSlots: [], algorithm: .rsaPKCS1SHA256,
            signerCertificateDER: der,
            signerCertificateSHA256: hash ?? Data(SHA256.hash(data: der)),
            certificateCandidatesDER: candidates ?? [der],
            cmsSHA256: Data(repeating: 0, count: 32), hasHashAgilityV1: false, hasHashAgilityV2: false)
    }

    private func deadline(_ assets: GGSigningAppleTrustAssets.Certificates, chain: [Data],
                          trusted: Bool = true, checked: Bool? = true, until: Date?,
                          verified: Date? = nil, completed: Date? = nil, leafExpires: Date? = nil,
                          cancellation: GGSigningCancellation = GGSigningCancellation()) throws -> Date {
        let start = verified ?? self.verifiedAt
        let result = GGSigningAppleTrustEvaluation(trusted: trusted, chainDER: chain,
            revocationChecked: checked, revocationValidUntil: until)
        return try GGSigningAppleCertificateTrust.checkResult(result, expectedLeaf: self.leaf,
            leafExpires: leafExpires ?? start.addingTimeInterval(86_400),
            verifiedAt: start, completedAt: completed ?? start.addingTimeInterval(1),
            assets: assets, cancellation: cancellation)
    }

    private func assertGate(_ assets: GGSigningAppleTrustAssets.Certificates, chain: [Data],
                            trusted: Bool = true, checked: Bool? = true, until: Date?,
                            verified: Date? = nil, completed: Date? = nil, leafExpires: Date? = nil,
                            cancellation: GGSigningCancellation = GGSigningCancellation(),
                            equals expected: GGSigningAppleTrustError) {
        XCTAssertThrowsError(try self.deadline(assets, chain: chain, trusted: trusted, checked: checked,
            until: until, verified: verified, completed: completed, leafExpires: leafExpires,
            cancellation: cancellation)) { error in
            XCTAssertEqual(error as? GGSigningAppleTrustError, expected)
        }
    }

    func testPinnedAssetsLoadExactlyOnceWithTwoPinnedIssuerPaths() throws {
        let assets = try self.assets()
        XCTAssertEqual(assets.anchors.count, 3)
        XCTAssertEqual(assets.intermediates.count, 2)
        XCTAssertEqual(Set(assets.anchors.map(self.sha256)), Set([self.rootOriginal, self.rootG2, self.rootG3]))
        XCTAssertEqual(Set(assets.intermediates.map(self.sha256)), Set([self.wwdrG3, self.wwdrG6]))
        XCTAssertEqual(assets.issuerAnchors[try self.asset(assets, self.wwdrG3)], try self.asset(assets, self.rootOriginal))
        XCTAssertEqual(assets.issuerAnchors[try self.asset(assets, self.wwdrG6)], try self.asset(assets, self.rootG3))
        XCTAssertEqual(assets.validity[try self.asset(assets, self.wwdrG3)],
            Date(timeIntervalSince1970: 1_582_136_027)..<Date(timeIntervalSince1970: 1_897_776_000))
        XCTAssertEqual(assets.validity[try self.asset(assets, self.rootG3)],
            Date(timeIntervalSince1970: 1_398_881_946)..<Date(timeIntervalSince1970: 2_187_800_346))
    }

    func testAssetLoadHonoursCancellationAndMetadataBudget() throws {
        let cancellation = GGSigningCancellation()
        cancellation.cancel()
        XCTAssertThrowsError(try GGSigningAppleTrustAssets.load(cancellation: cancellation,
            budget: GGSigningCodeDirectoryBudget())) { XCTAssertEqual($0 as? GGSigningError, .cancelled) }
        XCTAssertThrowsError(try GGSigningAppleTrustAssets.load(cancellation: GGSigningCancellation(),
            budget: GGSigningCodeDirectoryBudget(metadataBytes: 1))) {
            XCTAssertEqual($0 as? GGSigningCodeDirectoryError, .limitExceeded)
        }
    }

    func testSignerDERRequiresExactAllSliceLeafAndBoundedCandidates() throws {
        let cancellation = GGSigningCancellation()
        let accepted = try GGSigningAppleCertificateTrust.signerDER(
            self.cms([self.slice(offset: 0), self.slice(offset: 16, candidates: [self.leaf, Data("extra".utf8)])]),
            cancellation: cancellation, budget: GGSigningCodeDirectoryBudget())
        XCTAssertEqual(accepted, self.leaf)

        let mutations: [(String, GGSigningCMSBindingEvidence)] = [
            ("empty", self.cms([])),
            ("duplicateOffset", self.cms([self.slice(offset: 0), self.slice(offset: 0)])),
            ("differentLeaf", self.cms([self.slice(offset: 0),
                self.slice(offset: 8, leaf: Data("other-leaf".utf8))])),
            ("hashMismatch", self.cms([self.slice(offset: 0),
                self.slice(offset: 8, hash: Data(repeating: 0xaa, count: 32))])),
            ("tooManySlices", self.cms((0..<17).map({ self.slice(offset: UInt64($0)) }))),
            ("tooManyCandidates", self.cms([self.slice(offset: 0,
                candidates: [self.leaf] + (0..<8).map({ Data("candidate-\($0)".utf8) }))])),
            ("candidateSetWithoutLeaf", self.cms([self.slice(offset: 0,
                candidates: [Data("candidate".utf8)])])),
            ("emptyCandidates", self.cms([self.slice(offset: 0, candidates: [])])),
        ]
        for (name, evidence) in mutations {
            XCTAssertThrowsError(try GGSigningAppleCertificateTrust.signerDER(evidence,
                cancellation: GGSigningCancellation(), budget: GGSigningCodeDirectoryBudget()), name) {
                XCTAssertEqual($0 as? GGSigningAppleTrustError, .invalidEvidence, name)
            }
        }
        XCTAssertThrowsError(try GGSigningAppleCertificateTrust.signerDER(self.cms([self.slice(offset: 0,
            leaf: Data(repeating: 0, count: GGSigningDeveloperCertificatePolicy.maximumCertificateBytes + 1))]),
            cancellation: GGSigningCancellation(), budget: GGSigningCodeDirectoryBudget())) {
            XCTAssertEqual($0 as? GGSigningAppleTrustError, .limit)
        }
        XCTAssertThrowsError(try GGSigningAppleCertificateTrust.signerDER(self.cms([self.slice(offset: 0)]),
            cancellation: GGSigningCancellation(), budget: GGSigningCodeDirectoryBudget(metadataBytes: 1))) {
            XCTAssertEqual($0 as? GGSigningCodeDirectoryError, .limitExceeded)
        }
    }

    func testRevocationPolicyAlwaysRequiresPositiveResponse() {
        let disabled = GGSigningAppleCertificateTrust.revocationFlags(for: .disabled)
        XCTAssertNotEqual(disabled & CFOptionFlags(kSecRevocationUseAnyAvailableMethod), 0)
        XCTAssertNotEqual(disabled & CFOptionFlags(kSecRevocationRequirePositiveResponse), 0)
        XCTAssertNotEqual(disabled & CFOptionFlags(kSecRevocationNetworkAccessDisabled), 0)
        let allowed = GGSigningAppleCertificateTrust.revocationFlags(for: .allowed)
        XCTAssertNotEqual(allowed & CFOptionFlags(kSecRevocationUseAnyAvailableMethod), 0)
        XCTAssertNotEqual(allowed & CFOptionFlags(kSecRevocationRequirePositiveResponse), 0)
        XCTAssertEqual(allowed & CFOptionFlags(kSecRevocationNetworkAccessDisabled), 0)
    }

    /// Apple's server did not answer: a certificate of the account's own list still signs, unless it is known to be revoked.
    func testUnlessRevokedNeedsNoAnswerButStillEveryOtherCheck() throws {
        let flags = GGSigningAppleCertificateTrust.revocationFlags(for: .allowed, revocation: .unlessRevoked)
        XCTAssertEqual(flags & CFOptionFlags(kSecRevocationRequirePositiveResponse), 0)
        XCTAssertNotEqual(flags & CFOptionFlags(kSecRevocationNetworkAccessDisabled), 0)

        let assets = try self.assets()
        let chain = [self.leaf, try self.asset(assets, self.wwdrG3), try self.asset(assets, self.rootOriginal)]
        func deadline(_ chain: [Data], trusted: Bool = true) throws -> Date {
            return try GGSigningAppleCertificateTrust.checkResult(
                GGSigningAppleTrustEvaluation(trusted: trusted, chainDER: chain, revocationChecked: nil, revocationValidUntil: nil),
                expectedLeaf: self.leaf, leafExpires: self.verifiedAt.addingTimeInterval(86_400), verifiedAt: self.verifiedAt,
                completedAt: self.verifiedAt.addingTimeInterval(1), assets: assets, revocation: .unlessRevoked, cancellation: GGSigningCancellation())
        }
        XCTAssertEqual(try deadline(chain), self.verifiedAt.addingTimeInterval(GGSigningAppleCertificateTrust.maximumEvaluationSeconds))
        XCTAssertThrowsError(try deadline(chain, trusted: false)) { XCTAssertEqual($0 as? GGSigningAppleTrustError, .trustNotEstablished) }
        XCTAssertThrowsError(try deadline([Data("other-leaf".utf8)] + chain.dropFirst())) { XCTAssertEqual($0 as? GGSigningAppleTrustError, .unexpectedLeaf) }
    }

    func testOnlyAnAnswerThatWasNotGivenIsInconclusive() {
        for error in [GGSigningAppleTrustError.revocationNotConfirmed, .trustNotEstablished, .staleEvaluation] { XCTAssertTrue(error.isInconclusive, "\(error)") }
        for error in [GGSigningAppleTrustError.certificateRevoked, .unexpectedLeaf, .untrustedAnchor, .unexpectedChain] { XCTAssertFalse(error.isInconclusive, "\(error)") }
    }

    func testResultGateAcceptsEachPinnedChainButClampsToSixtySeconds() throws {
        let assets = try self.assets()
        let completed = self.verifiedAt.addingTimeInterval(1)
        for chain in [[self.leaf, try self.asset(assets, self.wwdrG3), try self.asset(assets, self.rootOriginal)],
                      [self.leaf, try self.asset(assets, self.wwdrG6), try self.asset(assets, self.rootG3)]] {
            let until = completed.addingTimeInterval(3_600)
            let value = try self.deadline(assets, chain: chain, until: until, completed: completed)
            XCTAssertEqual(value, self.verifiedAt.addingTimeInterval(GGSigningAppleCertificateTrust.maximumEvaluationSeconds))
        }
    }

    func testResultGateClampsToLeafAndCAExpiry() throws {
        let assets = try self.assets()
        let completed = self.verifiedAt.addingTimeInterval(1)
        let until = completed.addingTimeInterval(100_000)
        let leafDeadline = try self.deadline(assets,
            chain: [self.leaf, try self.asset(assets, self.wwdrG3), try self.asset(assets, self.rootOriginal)],
            until: until, completed: completed, leafExpires: self.verifiedAt.addingTimeInterval(30))
        XCTAssertEqual(leafDeadline, self.verifiedAt.addingTimeInterval(30))

        // WWDR G3 expires at 2030-02-20T00:00:00Z; verify just before it.
        let nearExpiry = Date(timeIntervalSince1970: 1_897_775_970)
        let caDeadline = try self.deadline(assets,
            chain: [self.leaf, try self.asset(assets, self.wwdrG3), try self.asset(assets, self.rootOriginal)],
            until: nearExpiry.addingTimeInterval(10_000), verified: nearExpiry,
            completed: nearExpiry.addingTimeInterval(5), leafExpires: nearExpiry.addingTimeInterval(86_400))
        XCTAssertEqual(caDeadline, Date(timeIntervalSince1970: 1_897_776_000))
    }

    func testResultGateRejectsUntrustedChainShapeAndUnpinnedCertificates() throws {
        let assets = try self.assets()
        let wwdrG3 = try self.asset(assets, self.wwdrG3)
        let wwdrG6 = try self.asset(assets, self.wwdrG6)
        let rootOriginal = try self.asset(assets, self.rootOriginal)
        let rootG2 = try self.asset(assets, self.rootG2)
        let rootG3 = try self.asset(assets, self.rootG3)
        let completed = self.verifiedAt.addingTimeInterval(1)
        let until = completed.addingTimeInterval(3_600)

        self.assertGate(assets, chain: [self.leaf, wwdrG3, rootOriginal], trusted: false,
            until: until, equals: .trustNotEstablished)
        self.assertGate(assets, chain: [self.leaf, wwdrG3], until: until, equals: .unexpectedChain)
        self.assertGate(assets, chain: [self.leaf, wwdrG3, rootOriginal, rootG2],
            until: until, equals: .unexpectedChain)
        self.assertGate(assets, chain: [Data("other-leaf".utf8), wwdrG3, rootOriginal],
            until: until, equals: .unexpectedLeaf)
        self.assertGate(assets, chain: [self.leaf, rootOriginal, rootOriginal],
            until: until, equals: .unsupportedIntermediate)
        self.assertGate(assets, chain: [self.leaf, wwdrG3, wwdrG6],
            until: until, equals: .untrustedAnchor)
        // Both pinned, but G3 has no relationship to the G3 root: no union fallback.
        self.assertGate(assets, chain: [self.leaf, wwdrG3, rootG3],
            until: until, equals: .untrustedAnchor)
    }

    func testResultGateRequiresFreshPositiveRevocation() throws {
        let assets = try self.assets()
        let wwdrG3 = try self.asset(assets, self.wwdrG3)
        let rootOriginal = try self.asset(assets, self.rootOriginal)
        let chain = [self.leaf, wwdrG3, rootOriginal]
        let completed = self.verifiedAt.addingTimeInterval(1)
        let until = completed.addingTimeInterval(3_600)
        self.assertGate(assets, chain: chain, checked: nil, until: until, equals: .revocationNotConfirmed)
        self.assertGate(assets, chain: chain, checked: false, until: until, equals: .revocationNotConfirmed)
        self.assertGate(assets, chain: chain, until: nil, equals: .revocationNotConfirmed)
        self.assertGate(assets, chain: chain, until: completed, equals: .revocationNotConfirmed)
        self.assertGate(assets, chain: chain, until: completed.addingTimeInterval(-1),
            equals: .revocationNotConfirmed)
        self.assertGate(assets, chain: chain, until: Date(timeIntervalSince1970: .nan),
            equals: .revocationNotConfirmed)
    }

    func testResultGateRejectsStaleAndInvalidClocks() throws {
        let assets = try self.assets()
        let wwdrG3 = try self.asset(assets, self.wwdrG3)
        let rootOriginal = try self.asset(assets, self.rootOriginal)
        let chain = [self.leaf, wwdrG3, rootOriginal]
        let completed = self.verifiedAt.addingTimeInterval(1)
        let until = completed.addingTimeInterval(3_600)
        self.assertGate(assets, chain: chain, until: until,
            completed: self.verifiedAt.addingTimeInterval(GGSigningAppleCertificateTrust.maximumEvaluationSeconds),
            equals: .staleEvaluation)
        self.assertGate(assets, chain: chain, until: until,
            leafExpires: completed, equals: .staleEvaluation)
        self.assertGate(assets, chain: chain, until: until,
            verified: Date(timeIntervalSince1970: .nan), equals: .invalidClock)
        self.assertGate(assets, chain: chain, until: until,
            completed: self.verifiedAt.addingTimeInterval(-1), equals: .invalidClock)
    }

    func testResultGateRejectsExpiredPinnedCA() throws {
        let assets = try self.assets()
        let wwdrG6 = try self.asset(assets, self.wwdrG6)
        let rootG3 = try self.asset(assets, self.rootG3)
        // 2036-03-19T00:00:00Z, the pinned WWDR G6 notAfter.
        let expired = Date(timeIntervalSince1970: 2_089_497_600)
        self.assertGate(assets, chain: [self.leaf, wwdrG6, rootG3],
            until: expired.addingTimeInterval(10_000), verified: expired.addingTimeInterval(10),
            completed: expired.addingTimeInterval(11), leafExpires: expired.addingTimeInterval(86_400),
            equals: .trustNotEstablished)
    }

    func testResultGateCancellationPrecedesAllEvaluation() throws {
        let assets = try self.assets()
        let wwdrG3 = try self.asset(assets, self.wwdrG3)
        let rootOriginal = try self.asset(assets, self.rootOriginal)
        let cancellation = GGSigningCancellation()
        cancellation.cancel()
        XCTAssertThrowsError(try self.deadline(assets, chain: [self.leaf, wwdrG3, rootOriginal],
            until: self.verifiedAt.addingTimeInterval(3_600), cancellation: cancellation)) {
            XCTAssertEqual($0 as? GGSigningError, .cancelled)
        }
    }

    func testWorkerGateMatchesCurrentThreadWithoutDependingOnTestThread() {
        if Thread.isMainThread {
            XCTAssertThrowsError(try GGSigningAppleCertificateTrust.requireWorkerThread()) {
                XCTAssertEqual($0 as? GGSigningAppleTrustError, .workerRequired)
            }
        } else {
            XCTAssertNoThrow(try GGSigningAppleCertificateTrust.requireWorkerThread())
        }
    }

    func testVerifyChecksCancellationBeforeWorkerAndPlatformGates() {
        let cancellation = GGSigningCancellation()
        cancellation.cancel()
        XCTAssertThrowsError(try GGSigningAppleCertificateTrust.verify(self.cms([]), expectedTeam: self.team,
            cancellation: cancellation)) {
            XCTAssertEqual($0 as? GGSigningError, .cancelled)
        }
    }

    func testVerifyOnWorkerFailsClosedWithoutTrustMaterial() {
        let expectation = self.expectation(description: "worker")
        DispatchQueue.global(qos: .userInitiated).async {
            self.verifyWithoutTrustMaterial()
            expectation.fulfill()
        }
        self.wait(for: [expectation], timeout: 10)
    }

    private func verifyWithoutTrustMaterial() {
        XCTAssertFalse(Thread.isMainThread)
        XCTAssertThrowsError(try GGSigningAppleCertificateTrust.verify(self.cms([]),
            expectedTeam: self.team, cancellation: GGSigningCancellation())) {
            XCTAssertEqual($0 as? GGSigningAppleTrustError, .invalidEvidence)
        }
        let cancellation = GGSigningCancellation()
        cancellation.cancel()
        XCTAssertThrowsError(try GGSigningAppleCertificateTrust.verify(self.cms([]),
            expectedTeam: self.team, cancellation: cancellation)) {
            XCTAssertEqual($0 as? GGSigningError, .cancelled)
        }
    }
}
