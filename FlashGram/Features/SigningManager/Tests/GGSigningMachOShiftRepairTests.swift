import Foundation
import XCTest

/// Synthetic images only: the same small program built normally, after a tool moved its code, and as it should be then.
final class GGSigningMachOShiftRepairTests: XCTestCase {
    private func patched(_ data: Data) throws -> Data {
        var result = data
        for patch in try GGSigningMachOShiftRepair.patches(for: data, cancellation: GGSigningCancellation()) {
            result.replaceSubrange(patch.offset..<(patch.offset + patch.data.count), with: patch.data)
        }
        return result
    }

    func testHealthyImagesAreLeftAlone() throws {
        for shift in [0, 0x4000, 0x8000] {
            let data = ShiftFixture(shift: shift, tables: shift).make()
            XCTAssertEqual(try GGSigningMachOShiftRepair.patches(for: data, cancellation: GGSigningCancellation()), [])
        }
    }

    func testMovedCodeGetsItsTablesAndHeaderReferencesBack() throws {
        for shift in [0x4000, 0x8000, 0x40000] {
            let broken = ShiftFixture(shift: shift, tables: 0).make()
            let expected = ShiftFixture(shift: shift, tables: shift).make()
            XCTAssertNotEqual(broken, expected)
            let repaired = try self.patched(broken)
            XCTAssertEqual(repaired, expected, "shift \(shift)")
            XCTAssertEqual(try self.patched(repaired), expected, "a second pass changes nothing")
        }
    }

    func testFileIsRepairedInPlace() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("GGSigningShift-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try ShiftFixture(shift: 0x4000, tables: 0).make().write(to: url)
        XCTAssertTrue(try GGSigningMachOShiftRepair.repairIfNeeded(url, cancellation: GGSigningCancellation()))
        XCTAssertEqual(try Data(contentsOf: url), ShiftFixture(shift: 0x4000, tables: 0x4000).make())
        XCTAssertFalse(try GGSigningMachOShiftRepair.repairIfNeeded(url, cancellation: GGSigningCancellation()))
    }

    func testInitializerInsideTheHeaderWithoutACommonShiftIsRefused() {
        var fixture = ShiftFixture(shift: 0x4000, tables: 0)
        fixture.strayInitializer = 0x1004
        XCTAssertThrowsError(try self.patched(fixture.make())) { XCTAssertEqual($0 as? GGSigningError, .malformedMachO) }
    }

    func testUnusualButHarmlessTablesAreNotTouched() throws {
        // An initializer in the middle of the code: no single shift explains it and iOS can still start it.
        var fixture = ShiftFixture(shift: 0, tables: 0)
        fixture.strayInitializer = 0x1004
        let data = fixture.make()
        XCTAssertEqual(try self.patched(data), data)
    }

    func testLibrariesAndOtherProcessorsAreNotTouched() throws {
        for (offset, value) in [(12, UInt32(6)), (4, UInt32(0x01000007))] {
            var data = ShiftFixture(shift: 0x4000, tables: 0).make()
            ShiftFixture.put(value, in: &data, at: offset)
            XCTAssertEqual(try self.patched(data), data)
        }
    }

    func testTruncatedImagesNeverReadOutside() {
        let data = ShiftFixture(shift: 0x4000, tables: 0).make()
        for count in Array(0..<600) + Array(stride(from: 600, to: data.count, by: 61)) {
            _ = try? GGSigningMachOShiftRepair.patches(for: Data(data.prefix(count)), cancellation: GGSigningCancellation())
        }
    }

    func testDamagedUnwindTablesNeverReadOutside() {
        let fixture = ShiftFixture(shift: 0x4000, tables: 0)
        for word in 0..<(ShiftFixture.unwindBytes / 4) {
            for value in [UInt32(0xffffffff), 0x7ffffff0, 0x1000] {
                var data = fixture.make()
                ShiftFixture.put(value, in: &data, at: fixture.unwind + word * 4)
                _ = try? GGSigningMachOShiftRepair.patches(for: data, cancellation: GGSigningCancellation())
            }
        }
    }
}

private struct ShiftFixture {
    static let codeBytes = 0x200
    static let initializerBytes = 12
    static let unwindBytes = 132
    /// Pages the code was moved by, and how far the tables counted from the header know about it.
    let shift: Int
    let tables: Int
    var strayInitializer: UInt32?

    init(shift: Int, tables: Int) {
        self.shift = shift
        self.tables = tables
    }

    var code: Int { return 0x1000 + self.shift }
    var unwind: Int { return self.code + Self.codeBytes + 16 }

    func make() -> Data {
        let initializers = self.code + Self.codeBytes
        let end = self.unwind + Self.unwindBytes
        let starts: [UInt8] = Self.uleb(self.code) + (1..<8).flatMap { _ in Self.uleb(0x40) } + [0]
        var data = Data(count: end + starts.count)
        func put(_ value: Int, _ offset: Int) { Self.put(UInt32(truncatingIfNeeded: value), in: &data, at: offset) }
        func table(_ value: Int, _ offset: Int) { put(value + self.tables, offset) }

        for (index, value) in [0xfeedfacf, 0x0100000c, 0, 2, 2, 72 + 3 * 80 + 16, 0, 0].enumerated() { put(value, index * 4) }
        put(0x19, 32); put(72 + 3 * 80, 36)
        data.replaceSubrange(40..<46, with: Data("__TEXT".utf8))
        put(1, 60); put(end, 64); put(end, 80); put(3, 96)
        let sections = [("__text", self.code, Self.codeBytes, 0x80000400), ("__init_offsets", initializers, Self.initializerBytes, 0x16),
                        ("__unwind_info", self.unwind, Self.unwindBytes, 0)]
        for (index, section) in sections.enumerated() {
            let base = 104 + index * 80
            data.replaceSubrange(base..<(base + section.0.utf8.count), with: Data(section.0.utf8))
            put(section.1, base + 32); put(1, base + 36); put(section.2, base + 40); put(section.1, base + 48); put(section.3, base + 64)
        }
        put(0x26, 344); put(16, 348); put(end, 352); put(starts.count, 356)
        data.replaceSubrange(end..<(end + starts.count), with: Data(starts))

        // The header, seen from code that knows the move (`tables`) or does not: its place is `shift - tables`.
        let header = self.shift - self.tables
        put(Self.adrp(from: self.code, to: header, register: 2), self.code)
        put(0x91000042, self.code + 4)
        put(Self.adrp(from: self.code + 0x40, to: self.code, register: 3), self.code + 0x40)
        put(Self.adr(from: self.code + 0x80, to: header + 0x20, register: 4), self.code + 0x80)
        put(Self.adr(from: self.code + 0xc0, to: self.code, register: 5), self.code + 0xc0)

        for (index, function) in [0x1040, 0x10c0, 0x1140].enumerated() { table(function, initializers + index * 4) }
        if let stray = self.strayInitializer { put(Int(stray) + self.tables, initializers + 8) }

        let unwind = self.unwind
        for (index, value) in [1, 28, 0, 28, 1, 32, 3].enumerated() { put(value, unwind + index * 4) }
        table(0x3000, unwind + 28)
        for (index, entry) in [(0x1000, 84, 68), (0x1100, 108, 76), (0x1201, 0, 84)].enumerated() {
            table(entry.0, unwind + 32 + index * 12); put(entry.1, unwind + 36 + index * 12); put(entry.2, unwind + 40 + index * 12)
        }
        for (index, value) in [0x1000, 0x2000, 0x1140, 0x2010].enumerated() { table(value, unwind + 68 + index * 4) }
        // An uncompressed page counts from the header, a compressed one from its own first function.
        put(2, unwind + 84); put(8 | 2 << 16, unwind + 88)
        table(0x1000, unwind + 92); put(0x02000000, unwind + 96); table(0x1080, unwind + 100); put(0x04000001, unwind + 104)
        put(3, unwind + 108); put(12 | 2 << 16, unwind + 112); put(20, unwind + 116); put(0, unwind + 120); put(0x40, unwind + 124)
        return data
    }

    static func put(_ value: UInt32, in data: inout Data, at offset: Int) {
        for byte in 0..<4 { data[offset + byte] = UInt8(truncatingIfNeeded: value >> UInt32(8 * byte)) }
    }

    private static func uleb(_ value: Int) -> [UInt8] {
        var rest = value
        var result: [UInt8] = []
        repeat {
            let byte = UInt8(rest & 0x7f)
            rest >>= 7
            result.append(rest == 0 ? byte : byte | 0x80)
        } while rest != 0
        return result
    }

    private static func adrp(from source: Int, to target: Int, register: Int) -> Int {
        return 0x90000000 | self.immediate((target >> 12) - (source >> 12)) | register
    }

    private static func adr(from source: Int, to target: Int, register: Int) -> Int {
        return 0x10000000 | self.immediate(target - source) | register
    }

    private static func immediate(_ value: Int) -> Int {
        return ((value & 3) << 29) | (((value >> 2) & 0x7ffff) << 5)
    }
}
