import CryptoKit
import Foundation
import XCTest

/// Fresh Security/SecKey verification of Python-generated PUBLIC non-Apple CMS.
/// No signer library, Keychain, account, installation or Apple trust is involved.
final class GGSigningCMSBindingTests: XCTestCase {
    private let controls: [(String, [UInt8])] = [
        ("rsa", [2]), ("rsaSHA256", [2]), ("ec256", [2]), ("ec384", [2]), ("ec521", [2]),
        ("sha1Primary", [1]), ("truncatedPrimary", [3]), ("rsaAgility", [1, 2, 4]),
        ("reversedSlots", [4, 2, 1]), ("v2Only", [1, 2, 4]), ("primaryV1", [2]),
        ("primaryV2", [2]), ("withDecoy", [2])
    ]

    func testIndependentRSACurvesPrimaryAndEveryAlternateControl() throws {
        for (name, types) in self.controls {
            let hashes = try self.hashes(name, types: types)
            let evidence = try GGSigningCMSBinding.verify(hashes, cancellation: GGSigningCancellation())
            let slice = try XCTUnwrap(evidence.slices.first)
            XCTAssertEqual(evidence.slices.count, 1, name)
            XCTAssertEqual(slice.boundSlots, types.indices.map { $0 == 0 ? UInt32(0) : 0x1000 + UInt32($0 - 1) }, name)
            XCTAssertEqual(slice.algorithm, name.hasPrefix("ec") ? .ecdsaSHA256 : .rsaPKCS1SHA256, name)
            XCTAssertEqual(slice.cmsSHA256, Data(SHA256.hash(data: try self.fixture(name))), name)
            XCTAssertEqual(slice.signerCertificateSHA256, Data(SHA256.hash(data: slice.signerCertificateDER)), name)
            XCTAssertEqual(slice.certificateCandidatesDER.count, name == "withDecoy" ? 2 : 1, name)
            XCTAssertTrue(slice.certificateCandidatesDER.contains(slice.signerCertificateDER), name)
            XCTAssertEqual(slice.hasHashAgilityV1, ["rsaAgility", "reversedSlots", "primaryV1"].contains(name), name)
            XCTAssertEqual(slice.hasHashAgilityV2, ["rsaAgility", "reversedSlots", "v2Only", "primaryV2"].contains(name), name)
        }
    }

    func testWellSignedNegativeFixturesFailTheirExactGateNotGenericExtraction() throws {
        let cases: [(String, [UInt8], GGSigningCMSBindingError)] = [
            ("missingV2", [1, 2, 4], .directoryBinding), ("wrongV1", [1, 2, 4], .directoryBinding),
            ("wrongV2", [1, 2, 4], .directoryBinding), ("shortV2", [1, 2, 4], .directoryBinding),
            ("duplicateV2", [1, 2, 4], .directoryBinding), ("extraV2", [2], .directoryBinding),
            ("v1Reversed", [1, 2, 4], .directoryBinding), ("truncatedAndFull", [2, 3], .directoryBinding),
            ("duplicateAttribute", [2], .malformed), ("unknownAttribute", [2], .unsupportedMode),
            ("noDigest", [2], .contentBinding), ("noContentType", [2], .contentBinding),
            ("wrongContentType", [2], .contentBinding), ("encapsulated", [2], .unsupportedMode),
            ("unsignedAttribute", [2], .unsupportedMode), ("twoSigners", [2], .unsupportedMode),
            ("missingSigner", [2], .missingSigner), ("ambiguousSigner", [2], .ambiguousSigner),
            ("wrongSignerKey", [2], .invalidSignature), ("implicitSignatureInput", [2], .invalidSignature),
            ("weakRSA", [2], .unsupportedAlgorithm)
        ]
        for (name, types, error) in cases {
            self.assertBindingError(try self.hashes(name, types: types), error, name: name)
        }
    }

    func testMatchingCodeHashesDoNotAuthenticateChangedPrimaryMetadata() throws {
        for index in [12, 38, 44] {
            var directory = try self.fixture("directory2")
            directory[index] ^= 4 // Non-ad-hoc flags, platform, exact identifier bytes.
            let changed = try self.directory(directory)
            let hashes = GGSigningMachOHashEvidence(slices: [try self.slice("rsa", directories: [changed])])
            self.assertBindingError(hashes, .contentBinding)
        }
    }

    func testAlternateRewriteAdditionRemovalAndCMSTransplantNeverBind() throws {
        let primary = try self.directory(self.fixture("directory1"))
        let alternate = try self.directory(self.fixture("directory2"))
        var rewritten = try self.fixture("directory4")
        rewritten[39] = 0 // One 4096-byte page still hashes identically, serialized CD differs.
        let changed = try self.directory(rewritten)
        self.assertBindingError(GGSigningMachOHashEvidence(slices: [try self.slice("rsaAgility", directories: [primary, alternate, changed])]), .directoryBinding)
        self.assertBindingError(try self.hashes("rsaAgility", types: [1, 2]), .directoryBinding)
        self.assertBindingError(try self.hashes("primaryV2", types: [2, 4]), .directoryBinding)
        self.assertBindingError(try self.hashes("rsaSecond", types: [2]), .contentBinding)
        var cms = try self.fixture("rsa")
        cms[cms.count - 1] ^= 1
        self.assertBindingError(try self.hashes("rsa", types: [2], cms: cms), .invalidSignature)
    }

    func testAllSlicesMustBindAndUseTheExactSameSignerCertificate() throws {
        let first = try XCTUnwrap(self.hashes("rsa", types: [2]).slices.first)
        let secondDirectory = try self.directory(self.fixture("directorySecond2"), code: self.fixture("codeSecond"))
        let second = try self.slice("rsaSecond", directories: [secondDirectory], offset: 16_384)
        let both = try GGSigningCMSBinding.verify(GGSigningMachOHashEvidence(slices: [first, second]), cancellation: GGSigningCancellation())
        XCTAssertEqual(both.slices.map { $0.offset }, [0, 16_384])
        XCTAssertEqual(both.slices[0].signerCertificateDER, both.slices[1].signerCertificateDER)
        let otherSigner = try self.slice("ecSecond", directories: [secondDirectory], offset: 16_384)
        self.assertBindingError(GGSigningMachOHashEvidence(slices: [first, otherSigner]), .inconsistentSigners)
        let transplanted = try self.slice("rsa", directories: [secondDirectory], offset: 16_384)
        self.assertBindingError(GGSigningMachOHashEvidence(slices: [first, transplanted]), .contentBinding)
        let missing = GGSigningMachOHashEvidence.Slice(offset: second.offset, bytes: second.bytes, cpuType: second.cpuType,
            cpuSubtype: second.cpuSubtype, directories: second.directories, cms: nil)
        self.assertBindingError(GGSigningMachOHashEvidence(slices: [first, missing]), .missingCMS)
    }

    func testDEROrderingDuplicateCertificatesUnsupportedFieldsAndSizeGates() throws {
        let source = try self.fixture("rsa")
        let attributes = try CMSFixtureDER.at(source, path: [1, 0, 4, 0, 3]).children()
        let unordered = CMSFixtureDER.encode(0xa0, attributes.reversed().reduce(Data()) { $0 + $1.encoded })
        self.assertBindingError(try self.hashes("rsa", types: [2], cms: CMSFixtureDER.replacing(source, path: [1, 0, 4, 0, 3], with: unordered)), .malformed)
        let certificate = try XCTUnwrap(CMSFixtureDER.at(source, path: [1, 0, 3]).children().first)
        let duplicates = CMSFixtureDER.encode(0xa0, certificate.encoded + certificate.encoded)
        self.assertBindingError(try self.hashes("rsa", types: [2], cms: CMSFixtureDER.replacing(source, path: [1, 0, 3], with: duplicates)), .malformed)
        let decoy = try self.fixture("withDecoy")
        let certificates = try CMSFixtureDER.at(decoy, path: [1, 0, 3]).children()
        self.assertBindingError(try self.hashes("rsa", types: [2], cms: CMSFixtureDER.replacing(decoy, path: [1, 0, 3],
            with: CMSFixtureDER.encode(0xa0, certificates.reversed().reduce(Data()) { $0 + $1.encoded }))), .malformed)
        // Version 3, subjectKeyIdentifier SID, SHA1 digest, RSA-PSS and CRLs are
        // unsupported, never retried with a different grammar/algorithm.
        for (path, replacement, error) in [
            ([1, 0, 0], Data([2, 1, 3]), GGSigningCMSBindingError.unsupportedMode),
            ([1, 0, 4, 0, 1], Data([0x80, 1, 1]), .malformed),
            ([1, 0, 4, 0, 2], CMSFixtureDER.encode(0x30, Data([6, 5, 0x2b, 0x0e, 3, 2, 0x1a])), .unsupportedAlgorithm),
            ([1, 0, 4, 0, 4], CMSFixtureDER.encode(0x30, Data([6, 9, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 1, 0x0a])), .unsupportedAlgorithm)
        ] {
            self.assertBindingError(try self.hashes("rsa", types: [2], cms: CMSFixtureDER.replacing(source, path: path, with: replacement)), error)
        }
        let signed = try CMSFixtureDER.at(source, path: [1, 0]).children()
        let withCRLs = CMSFixtureDER.encode(0x30, signed.prefix(4).reduce(Data()) { $0 + $1.encoded } + Data([0xa1, 0]) + signed[4].encoded)
        self.assertBindingError(try self.hashes("rsa", types: [2], cms: CMSFixtureDER.replacing(source, path: [1, 0], with: withCRLs)), .unsupportedMode)
        for (path, replacement) in [
            ([1, 0, 3], CMSFixtureDER.encode(0xa0, CMSFixtureDER.encode(0x30, Data(repeating: 0, count: 65_537)))),
            ([1, 0, 4, 0, 3], CMSFixtureDER.encode(0xa0, Data(repeating: 0, count: 16_385)))
        ] {
            self.assertBindingError(try self.hashes("rsa", types: [2], cms: CMSFixtureDER.replacing(source, path: path, with: replacement)), .limit)
        }
        self.assertBindingError(try self.hashes("rsa", types: [2], cms: Data(repeating: 0, count: 1_048_577)), .limit)
    }

    func testCMSBudgetIsCumulativeWithHashesAndAcrossSlicesAndCancellationIsNotSuccess() throws {
        let cms = try self.fixture("rsa")
        let hashes = try self.hashes("rsa", types: [2])
        let signed = try CMSFixtureDER.at(cms, path: [1, 0, 4, 0, 3])
        let certificate = try XCTUnwrap(CMSFixtureDER.at(cms, path: [1, 0, 3]).children().first)
        let work = UInt64(signed.encoded.count + certificate.encoded.count + cms.count)
        for budget in [GGSigningCodeDirectoryBudget(metadataBytes: UInt64(cms.count - 1)),
                       GGSigningCodeDirectoryBudget(metadataBytes: UInt64(cms.count + 127)),
                       GGSigningCodeDirectoryBudget(hashedBytes: work - 1)] {
            XCTAssertThrowsError(try GGSigningCMSBinding.verify(hashes, cancellation: GGSigningCancellation(), budget: budget)) {
                XCTAssertEqual($0 as? GGSigningCodeDirectoryError, .limitExceeded)
            }
        }
        let exact = GGSigningCodeDirectoryBudget(hashedBytes: work)
        _ = try GGSigningCMSBinding.verify(hashes, cancellation: GGSigningCancellation(), budget: exact)
        XCTAssertThrowsError(try GGSigningCMSBinding.verify(hashes, cancellation: GGSigningCancellation(), budget: exact)) {
            XCTAssertEqual($0 as? GGSigningCodeDirectoryError, .limitExceeded)
        }
        let first = try XCTUnwrap(hashes.slices.first)
        XCTAssertThrowsError(try GGSigningCMSBinding.verify(GGSigningMachOHashEvidence(slices: [first, first]),
            cancellation: GGSigningCancellation(), budget: GGSigningCodeDirectoryBudget(hashedBytes: work))) {
            XCTAssertEqual($0 as? GGSigningCodeDirectoryError, .limitExceeded)
        }
        let raw = try self.fixture("directory2")
        let code = try self.fixture("code")
        let hashWork = UInt64(raw.count + code.count)
        let shared = GGSigningCodeDirectoryBudget(hashedBytes: hashWork + work)
        let directory = try self.directory(raw, code: code, budget: shared)
        _ = try GGSigningCMSBinding.verify(GGSigningMachOHashEvidence(slices: [try self.slice("rsa", directories: [directory])]),
            cancellation: GGSigningCancellation(), budget: shared)
        let cancellation = GGSigningCancellation()
        cancellation.cancel()
        XCTAssertThrowsError(try GGSigningCMSBinding.verify(hashes, cancellation: cancellation, budget: GGSigningCodeDirectoryBudget(metadataBytes: 0))) {
            XCTAssertEqual($0 as? GGSigningError, .cancelled)
        }
    }

    func testRealThinAndFatEnvelopeToHashToCMSPathAndFailedLaterSlice() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("GGSigningCMS-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        for (name, types) in self.controls {
            let binary = try self.binary(name, types: types)
            let url = scratch.appendingPathComponent(name)
            try binary.write(to: url)
            let budget = GGSigningCodeDirectoryBudget()
            let hashes = try GGSigningMachOHashIntegrity.verify(url: url, externalSlots: [:], cancellation: GGSigningCancellation(), budget: budget)
            XCTAssertEqual(try GGSigningCMSBinding.verify(hashes, cancellation: GGSigningCancellation(), budget: budget).slices.count, 1, name)
        }
        let first = try self.binary("rsa", types: [2])
        let second = try self.binary("rsaSecond", types: [2], second: true)
        let url = scratch.appendingPathComponent("fat")
        try self.fat(first, second).write(to: url)
        let hashes = try GGSigningMachOHashIntegrity.verify(url: url, externalSlots: [:], cancellation: GGSigningCancellation())
        XCTAssertEqual(try GGSigningCMSBinding.verify(hashes, cancellation: GGSigningCancellation()).slices.count, 2)
        var broken = second
        // Alter only the RSA signature, not CodeDirectory/code-page hashes.
        let signatureByte = try self.fixture("codeSecond").count + (12 + 2 * 8) + self.fixture("directorySecond2").count + 8 + self.fixture("rsaSecond").count - 1
        broken[signatureByte] ^= 1
        try self.fat(first, broken).write(to: url)
        let stillHashes = try GGSigningMachOHashIntegrity.verify(url: url, externalSlots: [:], cancellation: GGSigningCancellation())
        self.assertBindingError(stillHashes, .invalidSignature)
    }

    fileprivate func fixture(_ name: String) throws -> Data {
        let encoded = try XCTUnwrap(GGSigningSyntheticCMS.base64[name], name)
        let data = try XCTUnwrap(Data(base64Encoded: encoded), name)
        let expected = try XCTUnwrap(GGSigningSyntheticCMS.sha256[name], name)
        XCTAssertEqual(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), expected, name)
        return data
    }

    private func directory(_ raw: Data, code: Data? = nil,
                           budget: GGSigningCodeDirectoryBudget = GGSigningCodeDirectoryBudget()) throws -> GGSigningCodeDirectoryIntegrityEvidence {
        let bytes = try code ?? self.fixture("code")
        return try GGSigningCodeDirectoryIntegrity.verify(raw, signedBytes: UInt64(bytes.count), specialSlots: [:],
            cancellation: GGSigningCancellation(), budget: budget) { offset, count in bytes.subdata(in: Int(offset)..<(Int(offset) + count)) }
    }

    private func slice(_ name: String, directories: [GGSigningCodeDirectoryIntegrityEvidence], offset: UInt64 = 0,
                       cms: Data? = nil) throws -> GGSigningMachOHashEvidence.Slice {
        return GGSigningMachOHashEvidence.Slice(offset: offset, bytes: 12_288, cpuType: 0x0100000c, cpuSubtype: offset == 0 ? 0 : 2,
            directories: directories.enumerated().map { GGSigningMachOHashEvidence.Directory(slot: $0.offset == 0 ? 0 : 0x1000 + UInt32($0.offset - 1), integrity: $0.element) },
            cms: try cms ?? self.fixture(name))
    }

    private func hashes(_ name: String, types: [UInt8], cms: Data? = nil) throws -> GGSigningMachOHashEvidence {
        return GGSigningMachOHashEvidence(slices: [try self.slice(name, directories: types.map { try self.directory(self.fixture("directory" + String($0))) }, cms: cms)])
    }

    private func assertBindingError(_ hashes: GGSigningMachOHashEvidence, _ expected: GGSigningCMSBindingError,
                                    name: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try GGSigningCMSBinding.verify(hashes, cancellation: GGSigningCancellation()), file: file, line: line) {
            XCTAssertEqual($0 as? GGSigningCMSBindingError, expected, name, file: file, line: line)
        }
    }

    private func binary(_ name: String, types: [UInt8], second: Bool = false) throws -> Data {
        let directories = try types.map { try self.fixture(second ? "directorySecond2" : "directory" + String($0)) }
        var wrapper = Data(repeating: 0, count: 8)
        let cms = try self.fixture(name)
        wrapper.putBE32(0, 0xfade0b01)
        wrapper.putBE32(4, UInt32(cms.count + 8))
        wrapper += cms
        let entries = directories + [wrapper]
        var signature = Data(repeating: 0, count: 12 + entries.count * 8)
        signature.putBE32(0, 0xfade0cc0)
        signature.putBE32(8, UInt32(entries.count))
        for (index, entry) in entries.enumerated() {
            let slot = index == entries.count - 1 ? UInt32(0x10000) : (index == 0 ? 0 : 0x1000 + UInt32(index - 1))
            signature.putBE32(12 + index * 8, slot)
            signature.putBE32(16 + index * 8, UInt32(signature.count))
            signature += entry
        }
        signature.putBE32(4, UInt32(signature.count))
        guard signature.count <= 8_192 else { throw GGSigningCMSBindingError.limit }
        signature += Data(repeating: 0, count: 8_192 - signature.count)
        return try self.fixture(second ? "codeSecond" : "code") + signature
    }

    private func fat(_ first: Data, _ second: Data) -> Data {
        var header = Data(repeating: 0, count: 4_096)
        header.putBE32(0, 0xcafebabe)
        header.putBE32(4, 2)
        for (index, subtype) in [UInt32(0), 2].enumerated() {
            let base = 8 + index * 20
            header.putBE32(base, 0x0100000c)
            header.putBE32(base + 4, subtype)
            header.putBE32(base + 8, UInt32(index == 0 ? 4_096 : 4_096 + first.count))
            header.putBE32(base + 12, UInt32(index == 0 ? first.count : second.count))
            header.putBE32(base + 16, 12)
        }
        return header + first + second
    }
}

/// Tiny independent CMS/certificate fixture editor, never used by the app.
struct CMSFixtureDER {
    let encoded: Data
    let tag: UInt8
    let content: Data

    init(_ data: Data) throws {
        guard data.count >= 2 else { throw GGSigningCMSBindingError.malformed }
        var start = 2
        var count = Int(data[1])
        if count & 0x80 != 0 {
            let bytes = count & 0x7f
            guard (1...4).contains(bytes), data.count >= start + bytes else { throw GGSigningCMSBindingError.malformed }
            count = 0
            for index in start..<(start + bytes) { count = count << 8 | Int(data[index]) }
            start += bytes
        }
        guard count == data.count - start else { throw GGSigningCMSBindingError.malformed }
        self.encoded = data
        self.tag = data[0]
        self.content = data.subdata(in: start..<data.count)
    }

    func children() throws -> [CMSFixtureDER] {
        var result: [CMSFixtureDER] = []
        var cursor = 0
        while cursor < self.content.count {
            guard self.content.count - cursor >= 2 else { throw GGSigningCMSBindingError.malformed }
            var start = cursor + 2
            var count = Int(self.content[cursor + 1])
            if count & 0x80 != 0 {
                let bytes = count & 0x7f
                guard (1...4).contains(bytes), bytes <= self.content.count - start else { throw GGSigningCMSBindingError.malformed }
                count = 0
                for index in start..<(start + bytes) { count = count << 8 | Int(self.content[index]) }
                start += bytes
            }
            guard count <= self.content.count - start else { throw GGSigningCMSBindingError.malformed }
            result.append(try CMSFixtureDER(self.content.subdata(in: cursor..<(start + count))))
            cursor = start + count
        }
        return result
    }

    static func encode(_ tag: UInt8, _ content: Data) -> Data {
        var length: [UInt8] = []
        var count = content.count
        if count < 128 { length = [UInt8(count)] }
        else {
            while count > 0 { length.insert(UInt8(count & 255), at: 0); count >>= 8 }
            length.insert(0x80 | UInt8(length.count), at: 0)
        }
        return Data([tag] + length) + content
    }

    static func at(_ data: Data, path: [Int]) throws -> CMSFixtureDER {
        var node = try CMSFixtureDER(data)
        for index in path {
            let children = try node.children()
            guard children.indices.contains(index) else { throw GGSigningCMSBindingError.malformed }
            node = children[index]
        }
        return node
    }

    static func replacing(_ data: Data, path: [Int], with replacement: Data) throws -> Data {
        guard let index = path.first else { return replacement }
        let node = try CMSFixtureDER(data)
        var children = try node.children().map { $0.encoded }
        guard children.indices.contains(index) else { throw GGSigningCMSBindingError.malformed }
        children[index] = try self.replacing(children[index], path: Array(path.dropFirst()), with: replacement)
        return self.encode(node.tag, children.reduce(Data(), +))
    }
}
