import Foundation
import XCTest

/// Independent envelope + real core hashes over synthetic, non-installable
/// Mach-O bytes. A valid hash result is deliberately NOT a signing result.
final class GGSigningMachOHashIntegrityTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        self.scratch = FileManager.default.temporaryDirectory.appendingPathComponent("GGSigningMachOHashes-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: self.scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try FileManager.default.removeItem(at: scratch) }
    }

    func testBothWidthsVerifyEveryDirectoryAndTakeEmbeddedInputsFromTheFile() throws {
        for is64 in [false, true] {
            let fixture = MachOHashFixture.make(is64: is64)
            let evidence = try self.verify(fixture.data)
            XCTAssertEqual(evidence.slices.count, 1)
            let slice = try XCTUnwrap(evidence.slices.first)
            XCTAssertEqual(slice.offset, 0)
            XCTAssertEqual(slice.bytes, UInt64(fixture.data.count))
            XCTAssertEqual(slice.cpuType, is64 ? 0x0100000c : 0x0c)
            XCTAssertEqual(slice.directories.map { $0.slot }, [0, 0x1000])
            XCTAssertEqual(slice.directories.map { $0.integrity.hashType }, [1, 2])
            XCTAssertTrue(slice.directories.allSatisfy { $0.integrity.codeBytes == UInt64(fixture.signatureOffset) })
            XCTAssertTrue(slice.directories.allSatisfy { $0.integrity.sealedSpecialSlots == Set(DirectoryFixture.inputs.keys) })
            // These intentionally invalid CMS bytes are only carried, never
            // decoded or accepted as authenticated signing/Apple-trust evidence.
            XCTAssertEqual(slice.cms, Data("unverified-cms-fixture".utf8))
        }
        let adhoc = MachOHashFixture.make(hashTypes: [2], cms: false)
        XCTAssertNil(try self.verify(adhoc.data).slices.first?.cms)
    }

    func testFat32AndFat64TranslateEverySliceOffsetAndVerifyAllArchitectures() throws {
        let first = MachOHashFixture.make(is64: false)
        let second = MachOHashFixture.make(is64: true)
        for fat64 in [false, true] {
            let fixture = MachOHashFixture.fat([first.data, second.data], fat64: fat64)
            let evidence = try self.verify(fixture.data)
            XCTAssertEqual(evidence.slices.map { $0.offset }, fixture.starts.map { UInt64($0) })
            XCTAssertEqual(evidence.slices.map { $0.cpuType }, [0x0c, 0x0100000c])
            XCTAssertEqual(evidence.slices.flatMap { $0.directories }.count, 4)
            var tampered = fixture.data
            tampered[fixture.starts[1] + 100] ^= 1
            try self.assertCodeError(tampered, .pageHashMismatch(0))
        }
    }

    func testInvalidAlternateCannotBeIgnoredAfterAValidPrimary() throws {
        let fixture = MachOHashFixture.make()
        let alternate = fixture.offsets[0x1000]!
        let hashOffset = Int(fixture.data.be32(alternate + 16))
        var badHash = fixture.data
        badHash[alternate + hashOffset] ^= 1
        try self.assertCodeError(badHash, .pageHashMismatch(0))
        var badType = fixture.data
        badType[alternate + 37] = 255
        try self.assertCodeError(badType, .unsupportedHash)
        var differentIdentity = fixture.data
        differentIdentity[alternate + 108] ^= 2
        try self.assertMachOError(differentIdentity, .inconsistentDirectories)
        var differentFlags = fixture.data
        differentFlags[alternate + 15] = 2
        try self.assertMachOError(differentFlags, .inconsistentDirectories)
        let duplicateType = MachOHashFixture.make(hashTypes: [2, 2])
        try self.assertMachOError(duplicateType.data, .inconsistentDirectories)
        var missingAlternate = fixture.data
        missingAlternate.putBE32(fixture.indices[0x1000]!, 0x1001)
        try self.assertMachOError(missingAlternate, .unsupportedMode)
    }

    func testEveryDirectoryMustCoverExactlyTheLCCodeSignatureBoundary() throws {
        let fixture = MachOHashFixture.make()
        for slot in [UInt32(0), 0x1000] {
            var limited = fixture.data
            limited.putBE32(fixture.offsets[slot]! + 32, UInt32(fixture.signatureOffset - 1))
            try self.assertCodeError(limited, .coverage)
        }
        for appended in [UInt8(0), 99] {
            try self.assertMachOError(fixture.data + Data([appended]), .coverage)
        }
        for offset in [UInt32(0), UInt32(fixture.signatureOffset - 1), UInt32.max] {
            var range = fixture.data
            range.put32(fixture.signatureCommand + 8, offset)
            try self.assertMachOError(range, .coverage)
        }
        for size in [UInt32(0), 11, UInt32(fixture.signatureBytes - 1), UInt32.max] {
            var range = fixture.data
            range.put32(fixture.signatureCommand + 12, size)
            try self.assertMachOError(range, .coverage)
        }
    }

    func testEmbeddedSlotTamperingMissingAndUnsealedPresenceAreRejected() throws {
        let fixture = MachOHashFixture.make()
        for slot in [UInt32(2), 5, 7] {
            var changed = fixture.data
            changed[fixture.offsets[slot]! + 8] ^= 1
            try self.assertCodeError(changed, .specialSlotHashMismatch(slot))
            let missing = MachOHashFixture.make(embedded: MachOHashFixture.embedded.filter { $0.key.rawValue != slot })
            // The directory still seals the omitted slot, but the file cannot
            // obtain it from an external fallback or another architecture.
            try self.assertCodeError(missing.data, .missingSpecialSlot(slot))
            let unsealed = MachOHashFixture.make(sealed: DirectoryFixture.inputs.filter { $0.key.rawValue != slot })
            try self.assertCodeError(unsealed.data, .unsealedSpecialSlot(slot))
        }
        var external = MachOHashFixture.external
        external.removeValue(forKey: .resources)
        try self.assertCodeError(fixture.data, .missingSpecialSlot(3), external: external)
        external = MachOHashFixture.external
        external[.infoPlist] = Data("changed bytes".utf8)
        try self.assertCodeError(fixture.data, .specialSlotHashMismatch(1), external: external)
    }

    func testSuperBlobRejectsDuplicateOverlappingMisplacedAndUnsupportedSlots() throws {
        let fixture = MachOHashFixture.make()
        let signature = fixture.signatureOffset
        var duplicate = fixture.data
        duplicate.putBE32(fixture.indices[0x1000]!, 0)
        try self.assertMachOError(duplicate, .malformed)
        var overlap = fixture.data
        overlap.putBE32(fixture.indices[0x1000]! + 4, UInt32(fixture.offsets[0]! - signature))
        try self.assertMachOError(overlap, .malformed)
        for offset in [UInt32(0), UInt32(12), UInt32(fixture.signatureBytes), UInt32.max] {
            var pointer = fixture.data
            pointer.putBE32(fixture.indices[0]! + 4, offset)
            try self.assertMachOError(pointer, .malformed)
        }
        for slot in [UInt32(4), 6, 8, 0x1005, 0x10001, 0x10002] {
            var unsupported = fixture.data
            unsupported.putBE32(fixture.indices[5]!, slot)
            try self.assertMachOError(unsupported, .unsupportedMode)
        }
        var swapped = fixture.data
        swapped.putBE32(fixture.indices[5]!, 7)
        swapped.putBE32(fixture.indices[7]!, 5)
        try self.assertMachOError(swapped, .malformed)
        var missingPrimary = fixture.data
        missingPrimary.putBE32(fixture.indices[0]!, 0x1002)
        try self.assertMachOError(missingPrimary, .malformed)
        for field in [signature, signature + 4, signature + 8, fixture.offsets[0]! + 4] {
            var bad = fixture.data
            bad.putBE32(field, UInt32.max)
            try self.assertMachOError(bad, .malformed)
        }
    }

    func testOnlyZeroPaddingCanRemainInsideSignatureOrOutsideFatSlices() throws {
        let padded = MachOHashFixture.make(gap: 16, padding: 32)
        XCTAssertEqual(try self.verify(padded.data).slices.count, 1)
        for index in [padded.offsets[0]! - 1, padded.data.count - 1] {
            var bad = padded.data
            bad[index] = 1
            try self.assertMachOError(bad, .coverage)
        }
        var fat = MachOHashFixture.fat([MachOHashFixture.make().data], tail: 128)
        XCTAssertEqual(try self.verify(fat.data).slices.count, 1)
        fat.data[fat.starts[0] - 1] = 1
        try self.assertMachOError(fat.data, .coverage)
        fat = MachOHashFixture.fat([MachOHashFixture.make().data], tail: 128)
        fat.data[fat.data.count - 1] = 1
        try self.assertMachOError(fat.data, .coverage)
    }

    func testFatTablesAreBoundedNonoverlappingAndMatchSliceCPUAndSubtype() throws {
        let slices = [MachOHashFixture.make(is64: false).data, MachOHashFixture.make(is64: true).data]
        for fat64 in [false, true] {
            let fixture = MachOHashFixture.fat(slices, fat64: fat64)
            let stride = fat64 ? 32 : 20
            for count in [UInt32(0), 17, UInt32.max] {
                var bad = fixture.data
                bad.putBE32(4, count)
                try self.assertMachOError(bad, .malformed)
            }
            for field in [8, 12, 8 + stride, 12 + stride] {
                var bad = fixture.data
                bad.putBE32(field, UInt32.max)
                try self.assertMachOError(bad, .malformed)
            }
            var overlap = fixture.data
            if fat64 { DirectoryFixture.put64(&overlap, 8 + stride + 8, UInt64(fixture.starts[0])) }
            else { overlap.putBE32(8 + stride + 8, UInt32(fixture.starts[0])) }
            try self.assertMachOError(overlap, .malformed)
            var huge = fixture.data
            if fat64 { DirectoryFixture.put64(&huge, 8 + 16, UInt64.max) }
            else { huge.putBE32(8 + 12, UInt32.max) }
            try self.assertMachOError(huge, .malformed)
            var alignment = fixture.data
            alignment.putBE32(8 + (fat64 ? 24 : 16), 31)
            try self.assertMachOError(alignment, .malformed)
            if fat64 {
                var reserved = fixture.data
                reserved.putBE32(8 + 28, 1)
                try self.assertMachOError(reserved, .malformed)
            }
        }
        var duplicateCPU = MachOHashFixture.fat(slices).data
        duplicateCPU.putBE32(28, 0x0c)
        try self.assertMachOError(duplicateCPU, .malformed)
        let different = MachOHashFixture.make(identifier: Data("other.bundle".utf8))
        try self.assertMachOError(MachOHashFixture.fat([slices[0], different.data]).data, .inconsistentDirectories)
    }

    func testUnsignedEncryptedMalformedAndTruncatedCommandsCannotBecomeEvidence() throws {
        try self.assertMachOError(SigningFixture.macho(), .unsigned)
        for is64 in [false, true] {
            let encrypted = MachOHashFixture.make(is64: is64, encrypted: true)
            try self.assertMachOError(encrypted.data, .encrypted)
            let fixture = MachOHashFixture.make(is64: is64)
            for count in [0, 1, 27, 28, 31, fixture.signatureCommand + 15, fixture.data.count - 1] {
                XCTAssertThrowsError(try self.verify(Data(fixture.data.prefix(count))))
            }
            for (field, value) in [(16, UInt32.max), (20, UInt32.max), (fixture.signatureCommand + 4, UInt32(0))] {
                var bad = fixture.data
                bad.put32(field, value)
                try self.assertMachOError(bad, .malformed)
            }
        }
        let signature = MachOHashFixture.make()
        var nonaligned = signature.data
        nonaligned.put32(signature.signatureCommand + 4, 12)
        try self.assertMachOError(nonaligned, .malformed)
    }

    func testEncryptionCommandsMustMatchWidthHaveNoDuplicatesAndStayInTheCodeRange() throws {
        for is64 in [false, true] {
            let fixture = MachOHashFixture.make(is64: is64, encrypted: false)
            XCTAssertEqual(try self.verify(fixture.data).slices.count, 1)
            let header = is64 ? 32 : 28
            var wrongWidth = fixture.data
            wrongWidth.put32(header, is64 ? 0x21 : 0x2c)
            try self.assertMachOError(wrongWidth, .malformed)
            // Rewrite the signature command to a second encryption command. It
            // must be rejected as malformed, not hidden as an unsigned binary.
            var duplicate = fixture.data
            duplicate.put32(fixture.signatureCommand, is64 ? 0x2c : 0x21)
            try self.assertMachOError(duplicate, .malformed)
            var headerRange = fixture.data
            headerRange.put32(header + 8, 0)
            headerRange.put32(header + 12, 1)
            try self.assertMachOError(headerRange, .coverage)
            var signatureRange = fixture.data
            signatureRange.put32(header + 8, UInt32(fixture.signatureOffset))
            signatureRange.put32(header + 12, 1)
            try self.assertMachOError(signatureRange, .coverage)
            if is64 {
                for field in [28, header + 20] {
                    var reserved = fixture.data
                    reserved.put32(field, 1)
                    try self.assertMachOError(reserved, .malformed)
                }
            }
        }
    }

    func testSameCPUWithDifferentSubtypesIsNotADuplicateButEachSubtypeMustMatchItsSlice() throws {
        let first = MachOHashFixture.make(subtype: 0)
        let second = MachOHashFixture.make(subtype: 2)
        for fat64 in [false, true] {
            let fixture = MachOHashFixture.fat([first.data, second.data], fat64: fat64)
            XCTAssertEqual(try self.verify(fixture.data).slices.map { $0.cpuSubtype }, [0, 2])
            let file = try self.file(fixture.data)
            XCTAssertEqual(try GGSigningMachOParser.parse(url: file, cancellation: GGSigningCancellation()).count, 2)
            var duplicate = fixture.data
            duplicate.putBE32(8 + (fat64 ? 32 : 20) + 4, 0)
            try self.assertMachOError(duplicate, .malformed)
            XCTAssertThrowsError(try GGSigningMachOParser.parse(url: self.file(duplicate), cancellation: GGSigningCancellation())) {
                XCTAssertEqual($0 as? GGSigningError, .malformedMachO)
            }
            var mismatched = fixture.data
            mismatched.putBE32(8 + (fat64 ? 32 : 20) + 4, 3)
            try self.assertMachOError(mismatched, .malformed)
            XCTAssertThrowsError(try GGSigningMachOParser.parse(url: self.file(mismatched), cancellation: GGSigningCancellation())) {
                XCTAssertEqual($0 as? GGSigningError, .malformedMachO)
            }
        }
    }

    func testFileBoundaryCancellationAndSharedBudgetsFailBeforeSuccess() throws {
        let fixture = MachOHashFixture.make()
        let file = try self.file(fixture.data)
        let link = self.scratch.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        for url in [link, self.scratch!, URL(string: "https://example.invalid/file")!] {
            XCTAssertThrowsError(try GGSigningMachOHashIntegrity.verify(url: url, externalSlots: MachOHashFixture.external,
                cancellation: GGSigningCancellation())) { XCTAssertEqual($0 as? GGSigningMachOHashError, .unsafeFile) }
        }
        XCTAssertThrowsError(try GGSigningMachOHashIntegrity.verify(url: file, externalSlots: DirectoryFixture.inputs,
            cancellation: GGSigningCancellation())) { XCTAssertEqual($0 as? GGSigningMachOHashError, .unsafeFile) }
        let cancelled = GGSigningCancellation()
        cancelled.cancel()
        XCTAssertThrowsError(try GGSigningMachOHashIntegrity.verify(url: file, externalSlots: MachOHashFixture.external,
            cancellation: cancelled)) { XCTAssertEqual($0 as? GGSigningError, .cancelled) }
        for budget in [GGSigningCodeDirectoryBudget(metadataBytes: 0),
                       GGSigningCodeDirectoryBudget(hashedBytes: UInt64(fixture.signatureOffset))] {
            XCTAssertThrowsError(try self.verify(fixture.data, budget: budget)) {
                XCTAssertEqual($0 as? GGSigningCodeDirectoryError, .limitExceeded)
            }
        }
    }

    private func file(_ data: Data) throws -> URL {
        let url = self.scratch.appendingPathComponent("input.macho")
        try data.write(to: url)
        return url
    }

    private func verify(_ data: Data, external: [GGSigningCodeDirectorySpecialSlot: Data] = MachOHashFixture.external,
                        budget: GGSigningCodeDirectoryBudget = GGSigningCodeDirectoryBudget()) throws -> GGSigningMachOHashEvidence {
        return try GGSigningMachOHashIntegrity.verify(url: self.file(data), externalSlots: external,
            cancellation: GGSigningCancellation(), budget: budget)
    }

    private func assertMachOError(_ data: Data, _ error: GGSigningMachOHashError, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertThrowsError(try self.verify(data), file: file, line: line) {
            XCTAssertEqual($0 as? GGSigningMachOHashError, error, file: file, line: line)
        }
    }

    private func assertCodeError(_ data: Data, _ error: GGSigningCodeDirectoryError,
                                 external: [GGSigningCodeDirectorySpecialSlot: Data] = MachOHashFixture.external,
                                 file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertThrowsError(try self.verify(data, external: external), file: file, line: line) {
            XCTAssertEqual($0 as? GGSigningCodeDirectoryError, error, file: file, line: line)
        }
    }
}

private struct MachOHashFixture {
    static let external = DirectoryFixture.inputs.filter { $0.key == .infoPlist || $0.key == .resources }
    static let embedded = DirectoryFixture.inputs.filter { $0.key == .requirements || $0.key == .xmlEntitlements || $0.key == .derEntitlements }
    var data: Data
    let signatureOffset: Int
    let signatureBytes: Int
    let signatureCommand: Int
    let offsets: [UInt32: Int]
    let indices: [UInt32: Int]

    static func make(is64: Bool = true, hashTypes: [UInt8] = [1, 2], encrypted: Bool? = nil, subtype: UInt32 = 0,
                     sealed: [GGSigningCodeDirectorySpecialSlot: Data] = DirectoryFixture.inputs,
                     embedded: [GGSigningCodeDirectorySpecialSlot: Data] = MachOHashFixture.embedded,
                     identifier: Data = Data("fixture.test".utf8), cms: Bool = true, gap: Int = 0, padding: Int = 0) -> MachOHashFixture {
        let header = is64 ? 32 : 28
        let encryptionBytes = encrypted == nil ? 0 : (is64 ? 24 : 20)
        let signatureCommand = header + encryptionBytes
        var code = DirectoryFixture.code(bytes: 8_208)
        code.replaceSubrange(0..<header, with: Data(repeating: 0, count: header))
        code.put32(0, is64 ? 0xfeedfacf : 0xfeedface)
        code.put32(4, is64 ? 0x0100000c : 0x0c)
        code.put32(8, subtype)
        code.put32(12, 2)
        code.put32(16, encrypted == nil ? 1 : 2)
        code.put32(20, UInt32(encryptionBytes + 16))
        if let encrypted {
            code.replaceSubrange(header..<(header + encryptionBytes), with: Data(repeating: 0, count: encryptionBytes))
            code.put32(header, is64 ? 0x2c : 0x21)
            code.put32(header + 4, UInt32(encryptionBytes))
            code.put32(header + 16, encrypted ? 1 : 0)
        }
        code.put32(signatureCommand, 0x1d)
        code.put32(signatureCommand + 4, 16)
        code.put32(signatureCommand + 8, UInt32(code.count))
        // Directory lengths do not depend on page contents. Set datasize before
        // the real page hashes so LC_CODE_SIGNATURE itself is sealed.
        let preliminary = self.signature(code: code, hashTypes: hashTypes, sealed: sealed, embedded: embedded,
            identifier: identifier, cms: cms, gap: gap, padding: padding)
        code.put32(signatureCommand + 12, UInt32(preliminary.data.count))
        let signature = self.signature(code: code, hashTypes: hashTypes, sealed: sealed, embedded: embedded,
            identifier: identifier, cms: cms, gap: gap, padding: padding)
        return MachOHashFixture(data: code + signature.data, signatureOffset: code.count, signatureBytes: signature.data.count,
            signatureCommand: signatureCommand, offsets: signature.offsets.mapValues { $0 + code.count },
            indices: signature.indices.mapValues { $0 + code.count })
    }

    static func fat(_ slices: [Data], fat64: Bool = false, tail: Int = 0) -> (data: Data, starts: [Int]) {
        let stride = fat64 ? 32 : 20
        var result = Data(repeating: 0, count: 4_096)
        result.putBE32(0, fat64 ? 0xcafebabf : 0xcafebabe)
        result.putBE32(4, UInt32(slices.count))
        var starts: [Int] = []
        for (index, slice) in slices.enumerated() {
            let padding = (4_096 - result.count % 4_096) % 4_096
            result += Data(repeating: 0, count: padding)
            let start = result.count
            starts.append(start)
            let base = 8 + index * stride
            result.putBE32(base, slice.u32(4))
            result.putBE32(base + 4, slice.u32(8))
            if fat64 {
                DirectoryFixture.put64(&result, base + 8, UInt64(start))
                DirectoryFixture.put64(&result, base + 16, UInt64(slice.count))
                result.putBE32(base + 24, 12)
            } else {
                result.putBE32(base + 8, UInt32(start))
                result.putBE32(base + 12, UInt32(slice.count))
                result.putBE32(base + 16, 12)
            }
            result += slice
        }
        result += Data(repeating: 0, count: tail)
        return (result, starts)
    }

    private static func signature(code: Data, hashTypes: [UInt8], sealed: [GGSigningCodeDirectorySpecialSlot: Data],
                                  embedded: [GGSigningCodeDirectorySpecialSlot: Data], identifier: Data, cms: Bool,
                                  gap: Int, padding: Int) -> (data: Data, offsets: [UInt32: Int], indices: [UInt32: Int]) {
        var blobs: [(UInt32, Data)] = hashTypes.enumerated().map { index, type in
            (index == 0 ? 0 : 0x1000 + UInt32(index - 1), DirectoryFixture.make(hashType: type, code: code,
                inputs: sealed, identifier: identifier).directory)
        }
        blobs += embedded.sorted { $0.key.rawValue < $1.key.rawValue }.map { ($0.key.rawValue, $0.value) }
        if cms {
            let payload = Data("unverified-cms-fixture".utf8)
            var wrapper = Data(repeating: 0, count: 8)
            wrapper.putBE32(0, 0xfade0b01)
            wrapper.putBE32(4, UInt32(8 + payload.count))
            blobs.append((0x10000, wrapper + payload))
        }
        var result = Data(repeating: 0, count: 12 + blobs.count * 8 + gap)
        result.putBE32(0, 0xfade0cc0)
        result.putBE32(8, UInt32(blobs.count))
        var offsets: [UInt32: Int] = [:]
        var indices: [UInt32: Int] = [:]
        for (index, blob) in blobs.enumerated() {
            indices[blob.0] = 12 + index * 8
            offsets[blob.0] = result.count
            result.putBE32(12 + index * 8, blob.0)
            result.putBE32(16 + index * 8, UInt32(result.count))
            result += blob.1
        }
        result.putBE32(4, UInt32(result.count))
        result += Data(repeating: 0, count: padding)
        return (result, offsets, indices)
    }
}
