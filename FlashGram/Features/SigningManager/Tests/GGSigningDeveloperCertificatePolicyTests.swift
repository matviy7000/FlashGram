import CryptoKit
import Foundation
import Security
import XCTest

/// Exact field/date gates, NOT Apple chain, revocation or whole-IPA acceptance.
/// All retained fixtures are PUBLIC and signed with one ephemeral non-Apple key.
final class GGSigningDeveloperCertificatePolicyTests: XCTestCase {
    private let team = "TEAMID1234"
    private let controls = ["iphone", "unified", "noBasicConstraints", "printableTeam",
        "multiAttributeRDN", "futureGeneralized", "unknownNoncritical"]
    private let negatives: [(String, GGSigningDeveloperCertificateError)] = [
        ("noTeam", .invalidTeam), ("duplicateTeam", .invalidTeam), ("lowerTeam", .invalidTeam),
        ("unicodeTeam", .invalidTeam), ("whitespaceTeam", .invalidTeam), ("nulTeam", .invalidTeam),
        ("noMarker", .unsupportedPurpose), ("macOnly", .unsupportedPurpose),
        ("otherApplePurpose", .unsupportedPurpose), ("ca", .unsupportedPurpose),
        ("noKU", .unsupportedPurpose), ("noEKU", .unsupportedPurpose),
        ("extraKU", .unsupportedPurpose), ("nonDigitalKU", .unsupportedPurpose),
        ("serverEKU", .unsupportedPurpose), ("multipleEKU", .unsupportedPurpose),
        ("unknownCritical", .unsupportedPurpose), ("invalidMarkerValue", .unsupportedPurpose),
        ("duplicateExtension", .malformedCertificate), ("explicitFalse", .malformedCertificate),
        ("noncanonicalTrue", .malformedCertificate), ("nonminimalOID", .malformedCertificate)
    ]

    func testPublicControlsDecodeInSecurityAndRemainUnauthenticatedMetadata() throws {
        for name in self.controls {
            let data = try self.fixture(name)
            XCTAssertNotNil(SecCertificateCreateWithData(nil, data as CFData), name)
            let now = try self.utc(name == "futureGeneralized" ? "2050-01-01T00:00:00Z" : "2026-01-01T00:00:00Z")
            let metadata = try GGSigningDeveloperCertificatePolicy.evaluate(data, expectedTeam: self.team,
                now: now, cancellation: GGSigningCancellation())
            XCTAssertEqual(metadata.teamIdentifier, self.team, name)
            XCTAssertEqual(metadata.certificateSHA256, Data(SHA256.hash(data: data)), name)
            XCTAssertEqual(metadata.notBefore, try self.utc(name == "futureGeneralized" ? "2049-12-31T23:59:59Z" : "2024-01-01T00:00:00Z"), name)
            XCTAssertEqual(metadata.notAfter, try self.utc(name == "futureGeneralized" ? "2051-01-01T00:00:00Z" : "2034-01-01T00:00:00Z"), name)
            XCTAssertTrue(metadata.requiresAppleTrust, name)
            XCTAssertTrue(metadata.requiresRevocation, name)
            var sliced = Data([0xff]) + data
            sliced.removeFirst()
            XCTAssertEqual(try self.inspect(sliced).certificateSHA256, metadata.certificateSHA256, name)
        }
    }

    func testEveryControlAndNegativeHasAValidRawCertificateSignature() throws {
        let baseline = try self.fixture("iphone")
        let certificate = try XCTUnwrap(SecCertificateCreateWithData(nil, baseline as CFData))
        let key = try XCTUnwrap(SecCertificateCopyKey(certificate))
        let algorithm = SecKeyAlgorithm.rsaSignatureMessagePKCS1v15SHA256
        XCTAssertTrue(SecKeyIsAlgorithmSupported(key, .verify, algorithm))
        for name in self.controls + self.negatives.map({ $0.0 }) {
            let data = try self.fixture(name)
            let tbs = try CMSFixtureDER.at(data, path: [0]).encoded
            let bits = try CMSFixtureDER.at(data, path: [2]).content
            XCTAssertEqual(bits.first, 0, name)
            var error: Unmanaged<CFError>?
            let valid = SecKeyVerifySignature(key, algorithm, tbs as CFData, Data(bits.dropFirst()) as CFData, &error)
            _ = error?.takeRetainedValue()
            XCTAssertTrue(valid, name)
        }
        // A matching leaf marker, OU and raw signature are deliberately NOT a
        // trusted chain; this suite never installs anchors or evaluates SecTrust.
    }

    func testSignedNegativeFieldsFailTheirExactGateRatherThanAHashOrTrustError() throws {
        for (name, error) in self.negatives { self.assertError(try self.fixture(name), error, name: name) }
        XCTAssertEqual(Set(GGSigningSyntheticDeveloperCertificates.base64.keys),
            Set(self.controls + self.negatives.map({ $0.0 })))
    }

    func testCNAndIssuerTeamCannotSubstituteForTheSubjectOUOrPurpose() throws {
        let noMarker = try self.fixture("noMarker")
        let cn = CMSFixtureDER.encode(0x30, Data([6, 3, 0x55, 4, 3]) +
            CMSFixtureDER.encode(12, Data("Apple Development: PUBLIC test (TEAMID1234)".utf8)))
        let changed = try CMSFixtureDER.replacing(noMarker, path: [0, 5, 0], with: CMSFixtureDER.encode(0x31, cn))
        self.assertError(changed, .unsupportedPurpose)
        // The issuer still has a valid-looking OU. It is never the leaf Team ID.
        self.assertError(try self.fixture("noTeam"), .invalidTeam)
        let data = try self.fixture("iphone")
        let now = try self.utc("2026-01-01T00:00:00Z")
        for value in ["", "TEAMID123", "TEAMID12345", "teamid1234", "TEAMID1234 ", "ＴEAMID1234", "TEAMID1234\0"] {
            self.assertEvaluationError(data, team: value, now: now, .invalidTeam)
        }
        self.assertEvaluationError(data, team: "OTHER12345", now: now, .wrongTeam)
        self.assertEvaluationError(data, team: "OTHER12345", now: try self.utc("2040-01-01T00:00:00Z"), .wrongTeam)
    }

    func testVerificationUsesCurrentTimeAndHalfOpenCertificateDates() throws {
        let data = try self.fixture("iphone")
        let start = try self.utc("2024-01-01T00:00:00Z")
        let end = try self.utc("2034-01-01T00:00:00Z")
        for now in [start, end.addingTimeInterval(-1)] {
            _ = try GGSigningDeveloperCertificatePolicy.evaluate(data, expectedTeam: self.team,
                now: now, cancellation: GGSigningCancellation())
        }
        self.assertEvaluationError(data, team: self.team, now: start.addingTimeInterval(-1), .notYetValid)
        for now in [end, end.addingTimeInterval(1)] {
            self.assertEvaluationError(data, team: self.team, now: now, .expired)
        }
        for seconds in [Double.nan, .infinity, -.infinity] {
            self.assertEvaluationError(data, team: self.team, now: Date(timeIntervalSince1970: seconds), .invalidVerificationTime)
        }
        self.assertEvaluationError(try self.fixture("futureGeneralized"), team: self.team,
            now: try self.utc("2026-01-01T00:00:00Z"), .notYetValid)
    }

    func testUTCPivotCalendarRoundTripAndStrictRFC5280TimeEncodings() throws {
        let data = try self.fixture("iphone")
        for (tag, text) in [(UInt8(0x17), "240230000000Z"), (0x17, "250229000000Z"),
            (0x17, "241301000000Z"), (0x17, "240101240000Z"), (0x17, "240101006000Z"),
            (0x17, "240101000060Z"), (0x17, "24010100000AZ"), (0x17, "240101000000z"),
            (0x17, "2401010000Z"), (0x17, "240101000000+0000"),
            (0x18, "20240101000000Z"), (0x18, "20500230000000Z"), (0x18, "20500101000000.0Z"),
            (0x0c, "240101000000Z")] {
            self.assertError(try CMSFixtureDER.replacing(data, path: [0, 4, 0],
                with: CMSFixtureDER.encode(tag, Data(text.utf8))), .malformedCertificate, name: text)
        }
        let leap = try CMSFixtureDER.replacing(data, path: [0, 4, 0],
            with: CMSFixtureDER.encode(0x17, Data("240229000000Z".utf8)))
        XCTAssertEqual(try self.inspect(leap).notBefore, try self.utc("2024-02-29T00:00:00Z"))
        let pivot = try CMSFixtureDER.replacing(data, path: [0, 4], with: CMSFixtureDER.encode(0x30,
            CMSFixtureDER.encode(0x17, Data("500101000000Z".utf8)) + CMSFixtureDER.encode(0x17, Data("491231235959Z".utf8))))
        let dates = try self.inspect(pivot)
        XCTAssertEqual(dates.notBefore, try self.utc("1950-01-01T00:00:00Z"))
        XCTAssertEqual(dates.notAfter, try self.utc("2049-12-31T23:59:59Z"))
        for text in ["240101000000Z", "230101000000Z"] {
            self.assertError(try CMSFixtureDER.replacing(data, path: [0, 4, 1],
                with: CMSFixtureDER.encode(0x17, Data(text.utf8))), .malformedCertificate)
        }
    }

    func testDEREnvelopeVersionAlgorithmIntegerBitStringAndBoundedCollectionGates() throws {
        let data = try self.fixture("iphone")
        for (path, value, expected) in [
            ([0, 0, 0], Data([2, 1, 1]), GGSigningDeveloperCertificateError.unsupportedPurpose),
            ([0, 1], Data([2, 1, 0]), .malformedCertificate),
            ([0, 1], Data([2, 2, 0, 1]), .malformedCertificate),
            ([0, 1], Data([2, 1, 0xff]), .malformedCertificate),
            ([1], CMSFixtureDER.encode(0x30, Data([6, 8, 0x2a, 0x86, 0x48, 0xce, 0x3d, 4, 3, 2])), .malformedCertificate),
            ([2], Data([3, 1, 0]), .malformedCertificate),
            ([0, 6, 1], Data([3, 2, 1, 0x80]), .malformedCertificate),
            ([0, 5], CMSFixtureDER.encode(0x30, Data()), .malformedCertificate),
            ([0, 7], CMSFixtureDER.encode(0xa3, Data()), .malformedCertificate)
        ] {
            self.assertError(try CMSFixtureDER.replacing(data, path: path, with: value), expected)
        }
        self.assertError(data + Data([0]), .malformedCertificate)
        self.assertError(Data([0x30, 0x80, 0, 0]), .malformedCertificate)
        for raw in [Data(), Data(repeating: 0, count: GGSigningDeveloperCertificatePolicy.maximumCertificateBytes + 1)] {
            self.assertError(raw, .limit)
        }
        let rdn = try CMSFixtureDER.at(data, path: [0, 5, 0]).encoded
        self.assertError(try CMSFixtureDER.replacing(data, path: [0, 5], with: CMSFixtureDER.encode(0x30,
            (0..<33).reduce(Data()) { result, _ in result + rdn })), .limit)
        let multi = try self.fixture("multiAttributeRDN")
        let attributes = try CMSFixtureDER.at(multi, path: [0, 5, 1]).children()
        XCTAssertEqual(attributes.count, 2)
        self.assertError(try CMSFixtureDER.replacing(multi, path: [0, 5, 1], with: CMSFixtureDER.encode(0x31,
            attributes.reversed().reduce(Data()) { $0 + $1.encoded })), .malformedCertificate)
    }

    func testBudgetIsSharedAndCancellationWinsBeforeAllocationOrTimeValidation() throws {
        let data = try self.fixture("iphone")
        for budget in [GGSigningCodeDirectoryBudget(metadataBytes: UInt64(data.count - 1)),
            GGSigningCodeDirectoryBudget(metadataBytes: UInt64(data.count + 127)),
            GGSigningCodeDirectoryBudget(hashedBytes: UInt64(data.count - 1))] {
            XCTAssertThrowsError(try GGSigningDeveloperCertificatePolicy.inspect(data, cancellation: GGSigningCancellation(), budget: budget)) {
                XCTAssertEqual($0 as? GGSigningCodeDirectoryError, .limitExceeded)
            }
        }
        let exact = GGSigningCodeDirectoryBudget(hashedBytes: UInt64(data.count))
        _ = try GGSigningDeveloperCertificatePolicy.inspect(data, cancellation: GGSigningCancellation(), budget: exact)
        XCTAssertThrowsError(try GGSigningDeveloperCertificatePolicy.inspect(data, cancellation: GGSigningCancellation(), budget: exact)) {
            XCTAssertEqual($0 as? GGSigningCodeDirectoryError, .limitExceeded)
        }
        let cancellation = GGSigningCancellation()
        cancellation.cancel()
        let empty = GGSigningCodeDirectoryBudget(metadataBytes: 0, hashedBytes: 0)
        XCTAssertThrowsError(try GGSigningDeveloperCertificatePolicy.inspect(Data(), cancellation: cancellation, budget: empty)) {
            XCTAssertEqual($0 as? GGSigningError, .cancelled)
        }
        XCTAssertThrowsError(try GGSigningDeveloperCertificatePolicy.evaluate(data, expectedTeam: "",
            now: Date(timeIntervalSince1970: .nan), cancellation: cancellation, budget: empty)) {
            XCTAssertEqual($0 as? GGSigningError, .cancelled)
        }
    }

    private func fixture(_ name: String) throws -> Data {
        let encoded = try XCTUnwrap(GGSigningSyntheticDeveloperCertificates.base64[name], name)
        let data = try XCTUnwrap(Data(base64Encoded: encoded), name)
        let expected = try XCTUnwrap(GGSigningSyntheticDeveloperCertificates.sha256[name], name)
        XCTAssertEqual(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), expected, name)
        return data
    }

    private func inspect(_ data: Data) throws -> GGSigningDeveloperCertificateMetadata {
        return try GGSigningDeveloperCertificatePolicy.inspect(data, cancellation: GGSigningCancellation())
    }

    private func utc(_ text: String) throws -> Date {
        return try XCTUnwrap(ISO8601DateFormatter().date(from: text), text)
    }

    private func assertError(_ data: Data, _ expected: GGSigningDeveloperCertificateError, name: String = "",
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try self.inspect(data), file: file, line: line) {
            XCTAssertEqual($0 as? GGSigningDeveloperCertificateError, expected, name, file: file, line: line)
        }
    }

    private func assertEvaluationError(_ data: Data, team: String, now: Date, _ expected: GGSigningDeveloperCertificateError,
                                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try GGSigningDeveloperCertificatePolicy.evaluate(data, expectedTeam: team, now: now,
            cancellation: GGSigningCancellation()), file: file, line: line) {
            XCTAssertEqual($0 as? GGSigningDeveloperCertificateError, expected, file: file, line: line)
        }
    }
}
