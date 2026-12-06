import Foundation
import XCTest

/// Structural gates over synthetic, non-installable bytes, NOT a code verifier.
final class GGSigningMachOSectionTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        self.scratch = FileManager.default.temporaryDirectory.appendingPathComponent("GGSigningSections-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: self.scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let scratch { try FileManager.default.removeItem(at: scratch) }
    }

    func testFileBackedSectionsAndRelocationsAreAcceptedInBothWidths() throws {
        for is64 in [false, true] {
            let data = SectionFixture.make(is64: is64)
            let url = try self.file(data)
            let inventory = try GGSigningMachOParser.parse(url: url, cancellation: GGSigningCancellation())
            XCTAssertEqual(inventory.count, 1)
            XCTAssertFalse(inventory[0].hasCodeSignature)
            XCTAssertNil(try GGSigningMachOParser.reinspectEntitlements(url: url, cancellation: GGSigningCancellation(),
                metadataBudget: GGSigningMetadataBudget(bytes: UInt64(data.count)))[0].entitlements)
        }
    }

    func testEveryTruncatedSegmentAndSectionIsRejected() throws {
        for is64 in [false, true] {
            let data = SectionFixture.make(is64: is64)
            for count in 0..<data.count {
                try self.assertMalformed(Data(data.prefix(count)))
            }
        }
    }

    func testSectionCannotPointPastSliceOrIntoHeaderCommands() throws {
        for is64 in [false, true] {
            let layout = SectionFixture.Layout(is64: is64)
            for offset in [UInt32(0), UInt32(layout.content - 1), UInt32(layout.content + 17), UInt32.max] {
                var data = SectionFixture.make(is64: is64)
                data.put32(layout.fileOffset, offset)
                try self.assertMalformed(data)
            }
            var data = SectionFixture.make(is64: is64)
            SectionFixture.putSize(&data, at: layout.sectionSize, value: UInt64.max, is64: is64)
            try self.assertMalformed(data)
        }
    }

    func testSectionMustFitItsContainingSegmentNotJustTheFile() throws {
        for is64 in [false, true] {
            let layout = SectionFixture.Layout(is64: is64)
            for segmentBytes in [UInt64(layout.content - 1), UInt64(layout.content + 15)] {
                var data = SectionFixture.make(is64: is64)
                SectionFixture.putSize(&data, at: layout.segmentSize, value: segmentBytes, is64: is64)
                try self.assertMalformed(data)
            }
            var data = SectionFixture.make(is64: is64)
            SectionFixture.putSize(&data, at: layout.segmentOffset, value: UInt64(layout.content + 1), is64: is64)
            SectionFixture.putSize(&data, at: layout.segmentSize, value: 16, is64: is64)
            try self.assertMalformed(data)
        }
    }

    func testSectionVMRangeMustFitWithoutIntegerOverflow() throws {
        for is64 in [false, true] {
            let layout = SectionFixture.Layout(is64: is64)
            var below = SectionFixture.make(is64: is64)
            SectionFixture.putSize(&below, at: layout.address, value: 0x0fff, is64: is64)
            try self.assertMalformed(below)
            var above = SectionFixture.make(is64: is64)
            SectionFixture.putSize(&above, at: layout.address, value: 0x1000 + UInt64(above.count) - 15, is64: is64)
            try self.assertMalformed(above)
        }
        let layout = SectionFixture.Layout(is64: true)
        var overflowing = SectionFixture.make(is64: true)
        SectionFixture.putSize(&overflowing, at: layout.vmAddress, value: UInt64.max - 8, is64: true)
        try self.assertMalformed(overflowing)
        var highSection = SectionFixture.make(is64: true)
        SectionFixture.putSize(&highSection, at: layout.address, value: UInt64.max, is64: true)
        try self.assertMalformed(highSection)
    }

    func testZeroFillHasVMButNoFileContentsInBothWidths() throws {
        for is64 in [false, true] {
            let layout = SectionFixture.Layout(is64: is64)
            for type in [UInt32(1), 0x0c, 0x12] {
                var data = SectionFixture.make(is64: is64)
                data.put32(layout.flags, type | 0x80000000)
                data.put32(layout.fileOffset, 0)
                SectionFixture.putSize(&data, at: layout.vmSize, value: 0x4000, is64: is64)
                SectionFixture.putSize(&data, at: layout.sectionSize, value: 0x2000, is64: is64)
                XCTAssertEqual(try GGSigningMachOParser.parse(url: self.file(data), cancellation: GGSigningCancellation()).count, 1)
                data.put32(layout.fileOffset, UInt32(layout.content))
                try self.assertMalformed(data)
                data.put32(layout.fileOffset, 0)
                SectionFixture.putSize(&data, at: layout.vmSize, value: 0x1000, is64: is64)
                try self.assertMalformed(data)
            }
        }
    }

    func test32BitVMEndMustFitTheCommandWidthEvenWhenSectionsFitTheWideSum() throws {
        let layout = SectionFixture.Layout(is64: false)
        var data = SectionFixture.make(is64: false)
        data.put32(layout.vmAddress, UInt32.max - 8)
        data.put32(layout.address, UInt32.max - 8)
        // The section fits the declared segment in UInt64, but both wrap UInt32.
        try self.assertMalformed(data)
        data.put32(layout.vmAddress, UInt32.max - 32)
        data.put32(layout.address, UInt32.max - 32)
        data.put32(layout.vmSize, 32)
        XCTAssertEqual(try GGSigningMachOParser.parse(url: self.file(data), cancellation: GGSigningCancellation()).count, 1)
        // An exclusive end exactly at 2^32 is deliberately outside this subset.
        data.put32(layout.vmSize, 33)
        try self.assertMalformed(data)
    }

    func testEmptyFileSectionIsNotMistakenForZeroFill() throws {
        for is64 in [false, true] {
            let layout = SectionFixture.Layout(is64: is64)
            var data = SectionFixture.make(is64: is64)
            data.put32(layout.fileOffset, 0)
            SectionFixture.putSize(&data, at: layout.sectionSize, value: 0, is64: is64)
            XCTAssertEqual(try GGSigningMachOParser.parse(url: self.file(data), cancellation: GGSigningCancellation()).count, 1)
            data.put32(layout.fileOffset, UInt32.max)
            try self.assertMalformed(data)
        }
    }

    func testRelocationTableMustFitSliceAndStayOutOfCommands() throws {
        for is64 in [false, true] {
            let layout = SectionFixture.Layout(is64: is64)
            for offset in [UInt32(0), UInt32(layout.content - 1), UInt32(layout.content + 17), UInt32.max] {
                var data = SectionFixture.make(is64: is64)
                data.put32(layout.relocationOffset, offset)
                try self.assertMalformed(data)
            }
            var data = SectionFixture.make(is64: is64)
            data.put32(layout.relocationCount, UInt32.max)
            try self.assertMalformed(data)
            data.put32(layout.relocationCount, 0)
            data.put32(layout.relocationOffset, 0)
            XCTAssertEqual(try GGSigningMachOParser.parse(url: self.file(data), cancellation: GGSigningCancellation()).count, 1)
        }
    }

    func testSectionTableCountAndCommandWidthMustAgree() throws {
        for is64 in [false, true] {
            let layout = SectionFixture.Layout(is64: is64)
            for count in [UInt32(0), 2, 4_097, UInt32.max] {
                var data = SectionFixture.make(is64: is64)
                data.put32(layout.sectionCount, count)
                try self.assertMalformed(data)
            }
            var data = SectionFixture.make(is64: is64)
            data.put32(layout.header, is64 ? 1 : 0x19)
            try self.assertMalformed(data)
        }
    }

    func testFatSectionAndRelocationOffsetsAreSliceRelativeNotOuterFileBounded() throws {
        for is64 in [false, true] {
            let layout = SectionFixture.Layout(is64: is64)
            let valid = SectionFixture.make(is64: is64)
            XCTAssertEqual(try GGSigningMachOParser.parse(url: self.file(SectionFixture.fat(valid)),
                cancellation: GGSigningCancellation()).count, 1)
            for field in [layout.fileOffset, layout.relocationOffset] {
                var data = valid
                data.put32(field, UInt32(valid.count + 16))
                // Plenty of outer-file bytes exist at this offset, but NOT in the slice.
                try self.assertMalformed(SectionFixture.fat(data))
            }
        }
    }

    func testEquivalentAuditInputsFailClosedWithoutClaimingSignatureValidity() throws {
        try self.assertMalformed(Data([0xcf]))
        var missing = SigningFixture.macho()
        missing.put32(16, 1)
        missing.put32(20, 8)
        try self.assertMalformed(missing)
        var zero = missing + Data(repeating: 0, count: 8)
        zero.put32(36, 0)
        try self.assertMalformed(zero)
        var pastEnd = SigningFixture.macho(signed: true)
        pastEnd.put32(40, UInt32(pastEnd.count))
        try self.assertMalformed(pastEnd)
        var emptySignature = SigningFixture.macho()
        emptySignature.put32(16, 1)
        emptySignature.put32(20, 16)
        var command = Data(repeating: 0, count: 16)
        command.put32(0, 0x1d)
        command.put32(4, 16)
        command.put32(8, 48)
        command.put32(12, 12)
        var blob = Data(repeating: 0, count: 12)
        blob.putBE32(0, 0xfade0cc0)
        blob.putBE32(4, 12)
        emptySignature += command + blob
        try self.assertMalformed(emptySignature)
        let layout = SectionFixture.Layout(is64: true)
        var info = SectionFixture.make(is64: true)
        info.replaceSubrange(layout.section..<(layout.section + 16), with: Array("__info_plist".utf8) + [UInt8](repeating: 0, count: 4))
        info.put32(layout.fileOffset, UInt32(info.count))
        try self.assertMalformed(info)
    }

    private func file(_ data: Data) throws -> URL {
        let url = self.scratch.appendingPathComponent("input.macho")
        try data.write(to: url)
        return url
    }

    private func assertMalformed(_ data: Data, file: StaticString = #filePath, line: UInt = #line) throws {
        let url = try self.file(data)
        XCTAssertThrowsError(try GGSigningMachOParser.parse(url: url, cancellation: GGSigningCancellation()), file: file, line: line) {
            XCTAssertEqual($0 as? GGSigningError, .malformedMachO, file: file, line: line)
        }
        XCTAssertThrowsError(try GGSigningMachOParser.reinspectEntitlements(url: url, cancellation: GGSigningCancellation(),
            metadataBudget: GGSigningMetadataBudget(bytes: 4 * 1_024 * 1_024)), file: file, line: line) {
            XCTAssertEqual($0 as? GGSigningError, .malformedMachO, file: file, line: line)
        }
    }
}

private enum SectionFixture {
    struct Layout {
        let header: Int
        let fixed: Int
        let stride: Int
        let section: Int
        let content: Int
        let vmAddress: Int
        let vmSize: Int
        let segmentOffset: Int
        let segmentSize: Int
        let sectionCount: Int
        let address: Int
        let sectionSize: Int
        let fileOffset: Int
        let relocationOffset: Int
        let relocationCount: Int
        let flags: Int

        init(is64: Bool) {
            self.header = is64 ? 32 : 28
            self.fixed = is64 ? 72 : 56
            self.stride = is64 ? 80 : 68
            self.section = self.header + self.fixed
            self.content = self.section + self.stride
            self.vmAddress = self.header + 24
            self.vmSize = self.header + (is64 ? 32 : 28)
            self.segmentOffset = self.header + (is64 ? 40 : 32)
            self.segmentSize = self.header + (is64 ? 48 : 36)
            self.sectionCount = self.header + (is64 ? 64 : 48)
            self.address = self.section + 32
            self.sectionSize = self.section + (is64 ? 40 : 36)
            self.fileOffset = self.section + (is64 ? 48 : 40)
            self.relocationOffset = self.section + (is64 ? 56 : 48)
            self.relocationCount = self.section + (is64 ? 60 : 52)
            self.flags = self.section + (is64 ? 64 : 56)
        }
    }

    static func make(is64: Bool) -> Data {
        let layout = Layout(is64: is64)
        var data = Data(repeating: 0, count: layout.content + 32)
        data.put32(0, is64 ? 0xfeedfacf : 0xfeedface)
        data.put32(4, is64 ? 0x0100000c : 0x0c)
        data.put32(12, 2)
        data.put32(16, 1)
        data.put32(20, UInt32(layout.fixed + layout.stride))
        data.put32(layout.header, is64 ? 0x19 : 1)
        data.put32(layout.header + 4, UInt32(layout.fixed + layout.stride))
        data.replaceSubrange((layout.header + 8)..<(layout.header + 14), with: "__TEXT".utf8)
        data.replaceSubrange(layout.section..<(layout.section + 6), with: "__text".utf8)
        data.replaceSubrange((layout.section + 16)..<(layout.section + 22), with: "__TEXT".utf8)
        self.putSize(&data, at: layout.vmAddress, value: 0x1000, is64: is64)
        self.putSize(&data, at: layout.vmSize, value: UInt64(data.count), is64: is64)
        self.putSize(&data, at: layout.segmentSize, value: UInt64(data.count), is64: is64)
        data.put32(layout.sectionCount, 1)
        self.putSize(&data, at: layout.address, value: 0x1000 + UInt64(layout.content), is64: is64)
        self.putSize(&data, at: layout.sectionSize, value: 16, is64: is64)
        data.put32(layout.fileOffset, UInt32(layout.content))
        data.put32(layout.relocationOffset, UInt32(layout.content + 16))
        data.put32(layout.relocationCount, 2)
        return data
    }

    static func putSize(_ data: inout Data, at index: Int, value: UInt64, is64: Bool) {
        data.put32(index, UInt32(truncatingIfNeeded: value))
        if is64 { data.put32(index + 4, UInt32(truncatingIfNeeded: value >> 32)) }
    }

    static func fat(_ slice: Data) -> Data {
        var data = Data(repeating: 0, count: 4_096)
        data.putBE32(0, 0xcafebabe)
        data.putBE32(4, 1)
        data.putBE32(8, slice.u32(4))
        data.putBE32(16, 4_096)
        data.putBE32(20, UInt32(slice.count))
        data.putBE32(24, 12)
        return data + slice + Data(repeating: 0, count: 4_096)
    }
}
