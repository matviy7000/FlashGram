import CryptoKit
import Foundation
import XCTest

/// Synthetic hash vectors only. No Apple identity, CMS/trust, installed app or
/// production signer is exercised, even when every core assertion passes.
final class GGSigningCodeDirectoryIntegrityTests: XCTestCase {
    func testKnownVersionsHashTypesAndPageModesCoverEveryByte() throws {
        for version in DirectoryFixture.versions {
            for type in UInt8(1)...4 {
                for exponent in [UInt8(0), 12, 14] {
                    let fixture = DirectoryFixture.make(version: version, hashType: type, pageExponent: exponent)
                    var reads: [(UInt64, Int)] = []
                    let evidence = try self.verify(fixture) { offset, count in
                        reads.append((offset, count))
                        return fixture.code.subdata(in: Int(offset)..<(Int(offset) + count))
                    }
                    XCTAssertEqual(evidence.version, version)
                    XCTAssertEqual(evidence.hashType, type)
                    XCTAssertEqual(evidence.identifier, Data("fixture.test".utf8))
                    XCTAssertEqual(evidence.teamIdentifier, version >= 0x20200 ? Data("DEMO12345".utf8) : nil)
                    XCTAssertEqual(evidence.sealedSpecialSlots, Set(DirectoryFixture.inputs.keys))
                    XCTAssertEqual(evidence.codeBytes, UInt64(fixture.code.count))
                    let page = exponent == 0 ? fixture.code.count : 1 << Int(exponent)
                    XCTAssertEqual(evidence.codeSlots, (fixture.code.count - 1) / page + 1)
                    XCTAssertEqual(reads.reduce(0) { $0 + $1.1 }, fixture.code.count)
                    XCTAssertEqual(reads.first?.0, 0)
                    for index in 1..<reads.count {
                        XCTAssertEqual(reads[index].0, reads[index - 1].0 + UInt64(reads[index - 1].1))
                    }
                    XCTAssertEqual(evidence.cdhash.count, 20)
                    XCTAssertEqual(evidence.directoryDigest.count, type == 1 ? 20 : (type == 4 ? 48 : 32))
                    XCTAssertEqual(evidence.cmsContentSHA256, Data(SHA256.hash(data: fixture.directory)))
                }
            }
        }
    }

    func testIndependentPublishedABCHashVectorsAndGoldenDirectoryBytes() throws {
        // Published SHA test vectors, independent of both parser and fixture builder.
        let vectors: [(UInt8, String)] = [
            (1, "a9993e364706816aba3e25717850c26c9cd0d89d"),
            (2, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
            (3, "ba7816bf8f01cfea414140de5dae2223b00361a396"),
            (4, "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7")
        ]
        for (type, vector) in vectors {
            var fixture = DirectoryFixture.make(version: 0x20001, hashType: type, pageExponent: 0,
                code: Data("abc".utf8), inputs: [:])
            let hash = self.hex(vector)
            fixture.directory.replaceSubrange(fixture.hashOffset..<fixture.directory.count, with: hash)
            let evidence = try self.verify(fixture)
            XCTAssertEqual(evidence.codeSlots, 1)
            XCTAssertTrue(evidence.sealedSpecialSlots.isEmpty)
            if type == 2 {
                // Python struct.pack big-endian + hashlib oracle, no Swift encoder.
                let bytes = self.hex("fade0c02000000590002000100000000000000390000002c0000000000000001000000032002000000000000666978747572652e7465737400ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
                XCTAssertEqual(fixture.directory, bytes)
                XCTAssertEqual(evidence.directoryDigest, self.hex("f67dee58b213f1bfe9cbd17298e18320f7de40ca77cfa4a5a1937673e0446bb4"))
            }
        }
    }

    func testEveryPageAndTheUnpaddedPartialFinalPageDetectTampering() throws {
        for type in UInt8(1)...4 {
            let fixture = DirectoryFixture.make(hashType: type, code: DirectoryFixture.code(bytes: 8_199))
            for (offset, slot) in [(0, 0), (4_096, 1), (8_198, 2)] {
                var code = fixture.code
                code[offset] ^= 1
                XCTAssertThrowsError(try self.verify(fixture) { start, count in
                    code.subdata(in: Int(start)..<(Int(start) + count))
                }) { XCTAssertEqual($0 as? GGSigningCodeDirectoryError, .pageHashMismatch(slot)) }
            }
            var directory = fixture
            directory.directory[directory.hashOffset + directory.hashSize * 2] ^= 1
            self.assertError(directory, .pageHashMismatch(2))
        }
    }

    func testLimitAndPageCountMustAgreeWithTheIndependentSignedRange() throws {
        let fixture = DirectoryFixture.make()
        for limit in [UInt32(0), UInt32(fixture.code.count - 1), UInt32(fixture.code.count + 1)] {
            var bad = fixture
            bad.directory.putBE32(32, limit)
            self.assertError(bad, .coverage, noReads: true)
        }
        var oversized = fixture
        oversized.directory.putBE32(32, UInt32.max)
        self.assertError(oversized, .limitExceeded, noReads: true)
        for count in [UInt32(0), UInt32(fixture.codeSlots - 1), UInt32(fixture.codeSlots + 1), UInt32.max] {
            var bad = fixture
            bad.directory.putBE32(28, count)
            self.assertError(bad, .coverage, noReads: true)
        }
        for expected in [UInt64(0), UInt64(fixture.code.count - 1), UInt64(fixture.code.count + 1)] {
            self.assertError(fixture, .coverage, signedBytes: expected, noReads: true)
        }
        self.assertError(fixture, .limitExceeded, signedBytes: GGSigningCodeDirectoryIntegrity.maximumCodeBytes + 1, noReads: true)
    }

    func testSpecialSlotsUseExactSerializedBytesAndPresenceNotJustTheirValues() throws {
        for type in UInt8(1)...4 {
            let fixture = DirectoryFixture.make(hashType: type)
            for slot in DirectoryFixture.inputs.keys {
                var changed = fixture
                var input = changed.inputs[slot]!
                input[input.startIndex] ^= 1
                changed.inputs[slot] = input
                self.assertError(changed, .specialSlotHashMismatch(slot.rawValue), noReads: true)
                var missing = fixture
                missing.inputs.removeValue(forKey: slot)
                self.assertError(missing, .missingSpecialSlot(slot.rawValue), noReads: true)
                var absent = fixture
                let start = absent.hashOffset - Int(slot.rawValue) * absent.hashSize
                absent.directory.replaceSubrange(start..<(start + absent.hashSize), with: Data(repeating: 0, count: absent.hashSize))
                self.assertError(absent, .unsealedSpecialSlot(slot.rawValue), noReads: true)
            }
        }
        let noSlots = DirectoryFixture.make(inputs: [:])
        var actualButUndeclared = noSlots
        actualButUndeclared.inputs[.infoPlist] = Data()
        self.assertError(actualButUndeclared, .unsealedSpecialSlot(1), noReads: true)
        let emptyInput = DirectoryFixture.make(inputs: [.infoPlist: Data()])
        XCTAssertEqual(try self.verify(emptyInput).sealedSpecialSlots, [.infoPlist])
        var missingEmptyInput = emptyInput
        missingEmptyInput.inputs = [:]
        self.assertError(missingEmptyInput, .missingSpecialSlot(1), noReads: true)
        // Different serialization of the same plist must not be substituted.
        let original = Data("<?xml version=\"1.0\"?><plist version=\"1.0\"><dict/></plist>".utf8)
        var plist = DirectoryFixture.make(inputs: [.infoPlist: original])
        plist.inputs[.infoPlist] = Data("<?xml version=\"1.0\"?><plist version=\"1.0\">\n<dict/></plist>".utf8)
        self.assertError(plist, .specialSlotHashMismatch(1), noReads: true)
    }

    func testUnknownNonzeroSlotsAndExtendedSpecialTablesFailClosed() throws {
        for slot in [4, 6] {
            var fixture = DirectoryFixture.make()
            fixture.directory[fixture.hashOffset - slot * fixture.hashSize] = 1
            self.assertError(fixture, .unsupportedMode, noReads: true)
        }
        for count in [UInt32(8), UInt32.max] {
            var fixture = DirectoryFixture.make()
            fixture.directory.putBE32(24, count)
            self.assertError(fixture, .unsupportedMode, noReads: true)
        }
        var tooFew = DirectoryFixture.make()
        tooFew.directory.putBE32(24, 5)
        self.assertError(tooFew, .unsealedSpecialSlot(7), noReads: true)
    }

    func testEveryTruncationAndIncorrectBlobLengthIsRejectedWithoutCodeReads() {
        let fixture = DirectoryFixture.make()
        for count in 0..<fixture.directory.count {
            var bad = fixture
            bad.directory = Data(bad.directory.prefix(count))
            self.assertError(bad, .malformed, noReads: true)
        }
        for length in [UInt32(0), UInt32(fixture.directory.count - 1), UInt32(fixture.directory.count + 1), UInt32.max] {
            var bad = fixture
            bad.directory.putBE32(4, length)
            self.assertError(bad, .malformed, noReads: true)
        }
        for version in DirectoryFixture.versions {
            let full = DirectoryFixture.make(version: version)
            if full.fixed > 44 {
                var short = full
                short.directory = Data(short.directory.prefix(short.fixed - 1))
                short.directory.putBE32(4, UInt32(short.directory.count))
                self.assertError(short, .malformed, noReads: true)
            }
        }
    }

    func testHeadersOffsetsHashTablesAndStringRangesCannotOverlap() throws {
        let fixture = DirectoryFixture.make()
        for offset in [UInt32(0), UInt32(fixture.fixed), UInt32(fixture.hashOffset - 1), UInt32.max] {
            var bad = fixture
            bad.directory.putBE32(16, offset)
            self.assertError(bad, .malformed, noReads: true)
        }
        for field in [20, 48] {
            for offset in [UInt32(0), UInt32(fixture.fixed - 1), UInt32(fixture.hashStart), UInt32.max] {
                // teamOffset == 0 is valid absence; identifier offset 0 is not.
                if field == 48 && offset == 0 { continue }
                var bad = fixture
                bad.directory.putBE32(field, offset)
                self.assertError(bad, .malformed, noReads: true)
            }
        }
        for offset in [UInt32(fixture.fixed), UInt32(fixture.fixed + 1)] {
            var overlap = fixture
            overlap.directory.putBE32(48, offset)
            self.assertError(overlap, .malformed, noReads: true)
        }
        for field in [0, 40, 52] {
            var reserved = fixture
            reserved.directory.putBE32(field, 1)
            self.assertError(reserved, .malformed, noReads: true)
        }
        for extra in [-1, 1, fixture.hashSize] {
            var trailing = fixture
            if extra < 0 { trailing.directory.removeLast() }
            else { trailing.directory += Data(repeating: 0, count: extra) }
            trailing.directory.putBE32(4, UInt32(trailing.directory.count))
            self.assertError(trailing, .malformed, noReads: true)
        }
    }

    func testIdentifiersAreBoundedTerminatedUTF8AndKeepExactEncoding() throws {
        for identifier in [Data(), Data([0xff]), Data(repeating: 0x61, count: 1_025)] {
            let fixture = DirectoryFixture.make(version: 0x20001, inputs: [:], identifier: identifier)
            self.assertError(fixture, .malformed, noReads: true)
        }
        for identifier in [Data(repeating: 0x61, count: 1_024), Data("café".utf8), Data("cafe\u{301}".utf8)] {
            let fixture = DirectoryFixture.make(version: 0x20001, inputs: [:], identifier: identifier)
            XCTAssertEqual(try self.verify(fixture).identifier, identifier)
        }
        var noTerminator = DirectoryFixture.make(version: 0x20001, inputs: [:])
        noTerminator.directory[noTerminator.hashStart - 1] = 0x61
        self.assertError(noTerminator, .malformed, noReads: true)
        var invalidTeam = DirectoryFixture.make()
        invalidTeam.directory[invalidTeam.fixed + "fixture.test".utf8.count + 1] = 0xff
        self.assertError(invalidTeam, .malformed, noReads: true)
        var noTeam = DirectoryFixture.make()
        noTeam.directory.putBE32(48, 0)
        XCTAssertNil(try self.verify(noTeam).teamIdentifier)
        var sliced = DirectoryFixture.make()
        let outer = Data([9, 9, 9]) + sliced.directory
        sliced.directory = outer.dropFirst(3)
        XCTAssertEqual(try self.verify(sliced).identifier, Data("fixture.test".utf8))
    }

    func testUnsupportedVersionsHashCombinationsAndPageModesNeverReadCode() {
        for version in [UInt32(0), 0x20000, 0x20101, 0x20601, 0x20700, UInt32.max] {
            var bad = DirectoryFixture.make()
            bad.directory.putBE32(8, version)
            self.assertError(bad, .unsupportedVersion, noReads: true)
        }
        for (type, size) in [(UInt8(0), UInt8(0)), (1, 32), (2, 20), (3, 32), (4, 20), (5, 48), (255, 255)] {
            var bad = DirectoryFixture.make()
            bad.directory[37] = type
            bad.directory[36] = size
            self.assertError(bad, .unsupportedHash, noReads: true)
        }
        for exponent in [UInt8(1), 11, 13, 15, 31, 63, 255] {
            var bad = DirectoryFixture.make()
            bad.directory[39] = exponent
            self.assertError(bad, .unsupportedMode, noReads: true)
        }
    }

    func testScatterWideLimitsExecutableRangesPreEncryptAndLinkageFailClosed() {
        for field in [44, 92] {
            var bad = DirectoryFixture.make()
            bad.directory.putBE32(field, UInt32.max)
            self.assertError(bad, .unsupportedMode, noReads: true)
        }
        for index in 96..<108 {
            var bad = DirectoryFixture.make()
            bad.directory[index] = 1
            self.assertError(bad, .unsupportedMode, noReads: true)
        }
        for wideLimit in [UInt64(1), UInt64(32_771), UInt64.max] {
            var bad = DirectoryFixture.make()
            DirectoryFixture.put64(&bad.directory, 56, wideLimit)
            self.assertError(bad, .malformed, noReads: true)
        }
        var canonicalWide = DirectoryFixture.make()
        canonicalWide.directory.putBE32(32, UInt32.max)
        DirectoryFixture.put64(&canonicalWide.directory, 56, UInt64(UInt32.max) + 1)
        self.assertError(canonicalWide, .limitExceeded, noReads: true)
        for (base, size) in [(UInt64.max, UInt64(1)), (1, UInt64.max), (0, UInt64(32_772)), (32_771, 1)] {
            var bad = DirectoryFixture.make()
            DirectoryFixture.put64(&bad.directory, 64, base)
            DirectoryFixture.put64(&bad.directory, 72, size)
            self.assertError(bad, .malformed, noReads: true)
        }
    }

    func testUnpagedHashStreamsBoundedContiguousReadsAndKeepsTheFinalShortChunk() throws {
        let fixture = DirectoryFixture.make(pageExponent: 0, code: DirectoryFixture.code(bytes: 200_003))
        var reads: [(UInt64, Int)] = []
        _ = try self.verify(fixture) { offset, count in
            reads.append((offset, count))
            return fixture.code.subdata(in: Int(offset)..<(Int(offset) + count))
        }
        XCTAssertEqual(reads.map { $0.0 }, [0, 65_536, 131_072, 196_608])
        XCTAssertEqual(reads.map { $0.1 }, [65_536, 65_536, 65_536, 3_395])
        // A fat container reader must translate from slice-relative offsets. The
        // core neither reads nor claims coverage of the fat header/signature/tail.
        let base = 4_096
        let outer = Data(repeating: 9, count: base) + fixture.code + Data(repeating: 7, count: 128)
        XCTAssertEqual(try self.verify(fixture) { offset, count in
            outer.subdata(in: (base + Int(offset))..<(base + Int(offset) + count))
        }.codeBytes, UInt64(fixture.code.count))
    }

    func testMatchingPageHashesDoNotAuthenticateDirectoryMetadataWithoutCMS() throws {
        let fixture = DirectoryFixture.make()
        let original = try self.verify(fixture)
        for index in [12, 38, fixture.fixed, fixture.fixed + "fixture.test".utf8.count + 1] {
            var changed = fixture
            changed.directory[index] ^= 2
            let evidence = try self.verify(changed)
            XCTAssertEqual(evidence.codeBytes, original.codeBytes)
            XCTAssertEqual(evidence.sealedSpecialSlots, original.sealedSpecialSlots)
            XCTAssertNotEqual(evidence.directoryDigest, original.directoryDigest)
            XCTAssertNotEqual(evidence.cmsContentSHA256, original.cmsContentSHA256)
            // There is intentionally no SignatureState/verified result here. The
            // owning verifier must authenticate the directory with CMS separately.
        }
    }

    func testShortLongAndThrowingReadsNeverProduceEvidence() {
        let fixture = DirectoryFixture.make()
        for adjustment in [-4_096, -1, 1] {
            XCTAssertThrowsError(try self.verify(fixture) { _, count in
                Data(repeating: 0, count: max(0, count + adjustment))
            }) { XCTAssertEqual($0 as? GGSigningCodeDirectoryError, .readLength) }
        }
        XCTAssertThrowsError(try self.verify(fixture) { _, _ in throw GGSigningError.storage }) {
            XCTAssertEqual($0 as? GGSigningError, .storage)
        }
    }

    func testCancellationBeforeAndDuringAReadCannotBecomeSuccessfulEvidence() {
        let fixture = DirectoryFixture.make(pageExponent: 0, code: DirectoryFixture.code(bytes: 200_003))
        let before = GGSigningCancellation()
        before.cancel()
        var calls = 0
        XCTAssertThrowsError(try self.verify(fixture, cancellation: before) { _, _ in
            calls += 1
            return Data()
        }) { XCTAssertEqual($0 as? GGSigningError, .cancelled) }
        XCTAssertEqual(calls, 0)
        for cancelAt in [1, 4] {
            let during = GGSigningCancellation()
            calls = 0
            XCTAssertThrowsError(try self.verify(fixture, cancellation: during) { offset, count in
                calls += 1
                if calls == cancelAt { during.cancel() }
                return fixture.code.subdata(in: Int(offset)..<(Int(offset) + count))
            }) { XCTAssertEqual($0 as? GGSigningError, .cancelled) }
            XCTAssertEqual(calls, cancelAt)
        }
    }

    func testBudgetsReserveBeforeReadsAndAccumulateAcrossDirectories() throws {
        let fixture = DirectoryFixture.make()
        let metadata = UInt64(fixture.directory.count + fixture.inputs.values.reduce(0) { $0 + $1.count })
        let hashed = metadata + UInt64(fixture.code.count)
        for budget in [GGSigningCodeDirectoryBudget(metadataBytes: metadata - 1, hashedBytes: hashed),
                       GGSigningCodeDirectoryBudget(metadataBytes: metadata, hashedBytes: hashed - 1)] {
            self.assertError(fixture, .limitExceeded, budget: budget, noReads: true)
        }
        let exact = GGSigningCodeDirectoryBudget(metadataBytes: metadata, hashedBytes: hashed)
        _ = try self.verify(fixture, budget: exact)
        self.assertError(fixture, .limitExceeded, budget: exact, noReads: true)
        var hugeDirectory = fixture
        hugeDirectory.directory = Data(repeating: 0, count: GGSigningCodeDirectoryIntegrity.maximumDirectoryBytes + 1)
        self.assertError(hugeDirectory, .limitExceeded, noReads: true)
        var hugeSlot = fixture
        hugeSlot.inputs[.infoPlist] = Data(repeating: 0, count: GGSigningCodeDirectoryIntegrity.maximumSpecialSlotBytes + 1)
        self.assertError(hugeSlot, .limitExceeded, noReads: true)
    }

    func testAdditionalCMSHashWorkIsReservedBeforeCodeReadsOnlyForSHA1AndSHA384() throws {
        for type in UInt8(1)...4 {
            let fixture = DirectoryFixture.make(hashType: type)
            let metadata = UInt64(fixture.directory.count + fixture.inputs.values.reduce(0) { $0 + $1.count })
            let base = metadata + UInt64(fixture.code.count)
            let extra = type == 1 || type == 4 ? UInt64(fixture.directory.count) : 0
            let exact = GGSigningCodeDirectoryBudget(metadataBytes: metadata, hashedBytes: base + extra)
            let evidence = try self.verify(fixture, budget: exact)
            XCTAssertEqual(evidence.cmsContentSHA256, Data(SHA256.hash(data: fixture.directory)))
            self.assertError(fixture, .limitExceeded, budget: exact, noReads: true)
            self.assertError(fixture, .limitExceeded,
                budget: GGSigningCodeDirectoryBudget(metadataBytes: metadata, hashedBytes: base + extra - 1), noReads: true)
            if extra > 0 {
                self.assertError(fixture, .limitExceeded,
                    budget: GGSigningCodeDirectoryBudget(metadataBytes: metadata, hashedBytes: base), noReads: true)
            }
        }
    }

    private func verify(_ fixture: DirectoryFixture, signedBytes: UInt64? = nil,
                        cancellation: GGSigningCancellation = GGSigningCancellation(),
                        budget: GGSigningCodeDirectoryBudget = GGSigningCodeDirectoryBudget(),
                        read: ((UInt64, Int) throws -> Data)? = nil) throws -> GGSigningCodeDirectoryIntegrityEvidence {
        return try GGSigningCodeDirectoryIntegrity.verify(fixture.directory, signedBytes: signedBytes ?? UInt64(fixture.code.count),
            specialSlots: fixture.inputs, cancellation: cancellation, budget: budget, readCode: read ?? { offset, count in
                fixture.code.subdata(in: Int(offset)..<(Int(offset) + count))
            })
    }

    private func assertError(_ fixture: DirectoryFixture, _ expected: GGSigningCodeDirectoryError,
                             signedBytes: UInt64? = nil, budget: GGSigningCodeDirectoryBudget = GGSigningCodeDirectoryBudget(),
                             noReads: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        var calls = 0
        XCTAssertThrowsError(try self.verify(fixture, signedBytes: signedBytes, budget: budget) { offset, count in
            calls += 1
            guard offset <= UInt64(fixture.code.count), UInt64(count) <= UInt64(fixture.code.count) - offset else {
                XCTFail("Unexpected out-of-range code read", file: file, line: line)
                throw GGSigningCodeDirectoryError.readLength
            }
            return fixture.code.subdata(in: Int(offset)..<(Int(offset) + count))
        }, file: file, line: line) { XCTAssertEqual($0 as? GGSigningCodeDirectoryError, expected, file: file, line: line) }
        if noReads { XCTAssertEqual(calls, 0, file: file, line: line) }
    }

    private func hex(_ value: String) -> Data {
        let bytes = Array(value.utf8)
        return Data(stride(from: 0, to: bytes.count, by: 2).map { index in
            UInt8(String(bytes: bytes[index..<(index + 2)], encoding: .utf8)!, radix: 16)!
        })
    }
}

// Shared by the independent Mach-O envelope regressions, never the app target.
struct DirectoryFixture {
    static let versions: [UInt32] = [0x20001, 0x20100, 0x20200, 0x20300, 0x20400, 0x20500, 0x20600]
    static let inputs: [GGSigningCodeDirectorySpecialSlot: Data] = [
        .infoPlist: Data("info-raw\n".utf8), .resources: Data("resources-raw\n".utf8),
        .requirements: blob(0xfade0c01, Data([0, 0, 0, 0])),
        .xmlEntitlements: blob(0xfade7171, Data("<plist><dict/></plist>".utf8)),
        .derEntitlements: blob(0xfade7172, Data([0x31, 0]))
    ]
    var directory: Data
    let code: Data
    var inputs: [GGSigningCodeDirectorySpecialSlot: Data]
    let fixed: Int
    let hashOffset: Int
    let hashSize: Int
    let codeSlots: Int
    var hashStart: Int { return self.hashOffset - Int(self.directory.be32(24)) * self.hashSize }

    static func make(version: UInt32 = 0x20600, hashType: UInt8 = 2, pageExponent: UInt8 = 12,
                     code: Data = DirectoryFixture.code(bytes: 32_771),
                     inputs: [GGSigningCodeDirectorySpecialSlot: Data] = DirectoryFixture.inputs,
                     identifier: Data = Data("fixture.test".utf8)) -> DirectoryFixture {
        let sizes: [UInt32: Int] = [0x20001: 44, 0x20100: 48, 0x20200: 52, 0x20300: 64, 0x20400: 88, 0x20500: 96, 0x20600: 108]
        let fixed = sizes[version]!
        let hashSize = hashType == 1 || hashType == 3 ? 20 : (hashType == 4 ? 48 : 32)
        let specialCount = Int(inputs.keys.map { $0.rawValue }.max() ?? 0)
        let pageBytes = pageExponent == 0 ? code.count : 1 << Int(pageExponent)
        let codeSlots = (code.count - 1) / pageBytes + 1
        var strings = identifier + Data([0])
        let teamOffset = version >= 0x20200 ? fixed + strings.count : 0
        if teamOffset != 0 { strings += Data("DEMO12345\0".utf8) }
        let hashOffset = fixed + strings.count + specialCount * hashSize
        var directory = Data(repeating: 0, count: hashOffset + codeSlots * hashSize)
        directory.putBE32(0, 0xfade0c02)
        directory.putBE32(4, UInt32(directory.count))
        directory.putBE32(8, version)
        directory.putBE32(16, UInt32(hashOffset))
        directory.putBE32(20, UInt32(fixed))
        directory.putBE32(24, UInt32(specialCount))
        directory.putBE32(28, UInt32(codeSlots))
        directory.putBE32(32, UInt32(code.count))
        directory[36] = UInt8(hashSize)
        directory[37] = hashType
        directory[39] = pageExponent
        if version >= 0x20200 { directory.putBE32(48, UInt32(teamOffset)) }
        directory.replaceSubrange(fixed..<(fixed + strings.count), with: strings)
        for (slot, input) in inputs {
            let start = hashOffset - Int(slot.rawValue) * hashSize
            directory.replaceSubrange(start..<(start + hashSize), with: self.digest(input, type: hashType).prefix(hashSize))
        }
        for slot in 0..<codeSlots {
            let start = slot * pageBytes
            let bytes = code.subdata(in: start..<min(start + pageBytes, code.count))
            directory.replaceSubrange((hashOffset + slot * hashSize)..<(hashOffset + (slot + 1) * hashSize),
                with: self.digest(bytes, type: hashType).prefix(hashSize))
        }
        return DirectoryFixture(directory: directory, code: code, inputs: inputs, fixed: fixed,
            hashOffset: hashOffset, hashSize: hashSize, codeSlots: codeSlots)
    }

    static func code(bytes: Int) -> Data {
        return Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 * 17 + $0 / 251) })
    }

    static func put64(_ data: inout Data, _ index: Int, _ value: UInt64) {
        data.putBE32(index, UInt32(truncatingIfNeeded: value >> 32))
        data.putBE32(index + 4, UInt32(truncatingIfNeeded: value))
    }

    private static func blob(_ magic: UInt32, _ payload: Data) -> Data {
        var result = Data(repeating: 0, count: 8)
        result.putBE32(0, magic)
        result.putBE32(4, UInt32(8 + payload.count))
        return result + payload
    }

    private static func digest(_ data: Data, type: UInt8) -> Data {
        switch type {
        case 1: return Data(Insecure.SHA1.hash(data: data))
        case 4: return Data(SHA384.hash(data: data))
        default: return Data(SHA256.hash(data: data))
        }
    }
}
