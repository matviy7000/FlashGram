import Foundation

/// Repairs applications that crash before their first screen because of the site that repacked them.
///
/// To add its own library a site needs room for one more load command. When the header is full, its tool (LIEF)
/// moves everything behind the header by whole pages, but leaves the values that are counted from the start of the
/// image as they were: the initializer table, the unwind table and the code's references to the header itself.
/// iOS then starts such an application inside the empty space behind the header.
///
/// The move is recognised only when every initializer and every unwind page misses the functions of the image and
/// one and the same distance puts all of them back. A healthy file is never written to.
enum GGSigningMachOShiftRepair {
    struct Patch: Equatable {
        let offset: Int
        let data: Data
    }

    private struct Image {
        var firstSection = Int.max
        var code: [Range<Int>] = []
        var initializers: Range<Int>?
        var unwind: Range<Int>?
        var functionStarts: Range<Int>?
    }

    private static let step = 0x4000
    private static let maximumShift = 0x40000
    private static let minimumEvidence = 3
    private static let maximumTableBytes = 64 * 1_024 * 1_024

    @discardableResult
    static func repairIfNeeded(_ url: URL, cancellation: GGSigningCancellation) throws -> Bool {
        let patches = try self.patches(for: Data(contentsOf: url, options: [.mappedIfSafe]), cancellation: cancellation)
        guard !patches.isEmpty else { return false }
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        for patch in patches {
            try file.seek(toOffset: UInt64(patch.offset))
            try file.write(contentsOf: patch.data)
        }
        try file.synchronize()
        return true
    }

    /// Empty for a healthy or an unfamiliar file. Throws when an initializer points into the header and nothing can
    /// be put back: iOS would close such an application at once.
    static func patches(for data: Data, cancellation: GGSigningCancellation) throws -> [Patch] {
        return try data.withUnsafeBytes { bytes in
            guard let image = try self.image(bytes, cancellation: cancellation) else { return [] }
            let initializers = image.initializers.map { self.words(bytes, in: $0) } ?? []
            let pages = image.unwind.flatMap { self.unwindPages(bytes, in: $0) } ?? []
            let anchors = Set(initializers + pages)
            guard !anchors.isEmpty, let starts = image.functionStarts.flatMap({ self.functions(bytes, in: $0) }) else { return [] }
            if anchors.allSatisfy({ starts.contains($0) }) { return [] }
            try cancellation.check()
            let shift = anchors.count < self.minimumEvidence ? nil
                : stride(from: self.step, through: min(self.maximumShift, image.firstSection - 1), by: self.step).first { shift in
                    anchors.allSatisfy { starts.contains($0 &+ UInt32(shift)) }
                }
            guard let shift else {
                guard initializers.allSatisfy({ Int($0) >= image.firstSection }) else { throw GGSigningError.malformedMachO }
                return []
            }
            var result: [Patch] = []
            if let range = image.initializers {
                var table = Data(bytes[range])
                for index in stride(from: 0, to: table.count - 3, by: 4) { self.add(shift, to: &table, at: index) }
                result.append(Patch(offset: range.lowerBound, data: table))
            }
            if let range = image.unwind {
                result.append(Patch(offset: range.lowerBound, data: try self.unwind(Data(bytes[range]), movedBy: shift)))
            }
            for range in image.code {
                try self.headerReferences(bytes, in: range, header: shift..<image.firstSection, movedBy: shift,
                                          cancellation: cancellation, to: &result)
            }
            return result
        }
    }

    /// Thin arm64 applications only: the tools add their library to the main executable.
    private static func image(_ bytes: UnsafeRawBufferPointer, cancellation: GGSigningCancellation) throws -> Image? {
        guard bytes.count >= 32, bytes.count <= Int(UInt32.max), self.u32(bytes, 0) == 0xfeedfacf,
              self.u32(bytes, 4) == 0x0100000c, self.u32(bytes, 12) == 2 else { return nil }
        let count = Int(self.u32(bytes, 16))
        let end = 32 + Int(self.u32(bytes, 20))
        guard count <= 4_096, end <= bytes.count else { throw GGSigningError.malformedMachO }
        var image = Image()
        var cursor = 32
        for _ in 0..<count {
            try cancellation.check()
            guard end - cursor >= 8 else { throw GGSigningError.malformedMachO }
            let length = Int(self.u32(bytes, cursor + 4))
            guard length >= 8, length <= end - cursor else { throw GGSigningError.malformedMachO }
            switch self.u32(bytes, cursor) {
            case 0x19:
                guard length >= 72, length == 72 + Int(self.u32(bytes, cursor + 64)) * 80 else { throw GGSigningError.malformedMachO }
                let name = bytes[(cursor + 8)..<(cursor + 24)].prefix { $0 != 0 }
                guard name.elementsEqual("__TEXT".utf8) else { break }
                let address = self.u64(bytes, cursor + 24)
                guard self.u64(bytes, cursor + 40) == 0 else { return nil }
                for section in stride(from: cursor + 72, to: cursor + length, by: 80) {
                    let size = self.u64(bytes, section + 40)
                    let offset = Int(self.u32(bytes, section + 48))
                    if size == 0 { continue }
                    // Offsets in the file have to equal distances from the header, which all the tables are counted from.
                    guard offset > 0, size <= UInt64(bytes.count - min(offset, bytes.count)),
                          self.u64(bytes, section + 32) == address &+ UInt64(offset) else { return nil }
                    let range = offset..<(offset + Int(size))
                    let flags = self.u32(bytes, section + 64)
                    image.firstSection = min(image.firstSection, offset)
                    if flags & 0x80000000 != 0 { image.code.append(range) }
                    if flags & 0xff == 0x16 { image.initializers = range }
                    if bytes[section..<(section + 16)].prefix(while: { $0 != 0 }).elementsEqual("__unwind_info".utf8) { image.unwind = range }
                }
            case 0x26:
                guard length == 16 else { throw GGSigningError.malformedMachO }
                let offset = Int(self.u32(bytes, cursor + 8)), size = Int(self.u32(bytes, cursor + 12))
                guard offset <= bytes.count, size <= bytes.count - offset else { throw GGSigningError.malformedMachO }
                image.functionStarts = offset..<(offset + size)
            default: break
            }
            cursor += length
        }
        guard image.firstSection != Int.max else { return nil }
        for table in [image.initializers, image.unwind, image.functionStarts] {
            guard (table?.count ?? 0) <= self.maximumTableBytes else { return nil }
        }
        return image
    }

    private static func functions(_ bytes: UnsafeRawBufferPointer, in range: Range<Int>) -> Set<UInt32>? {
        var result = Set<UInt32>()
        var address: UInt64 = 0
        var value: UInt64 = 0
        var shift: UInt64 = 0
        for index in range {
            let byte = bytes[index]
            guard shift < 35 else { return nil }
            value |= UInt64(byte & 0x7f) << shift
            shift += 7
            if byte & 0x80 != 0 { continue }
            if value == 0 { break }
            address += value
            guard address <= UInt64(UInt32.max) else { return nil }
            result.insert(UInt32(address))
            value = 0
            shift = 0
        }
        return result.isEmpty ? nil : result
    }

    private static func words(_ bytes: UnsafeRawBufferPointer, in range: Range<Int>) -> [UInt32] {
        return stride(from: range.lowerBound, to: range.upperBound - 3, by: 4).map { self.u32(bytes, $0) }
    }

    /// The first function of every unwind page. The last entry only marks the end of the code.
    private static func unwindPages(_ bytes: UnsafeRawBufferPointer, in range: Range<Int>) -> [UInt32]? {
        guard range.count >= 28, self.u32(bytes, range.lowerBound) == 1 else { return nil }
        let index = Int(self.u32(bytes, range.lowerBound + 20)), count = Int(self.u32(bytes, range.lowerBound + 24))
        guard count > 0, index <= range.count, count <= (range.count - index) / 12 else { return nil }
        return (0..<(count - 1)).map { self.u32(bytes, range.lowerBound + index + $0 * 12) }
    }

    /// Moves every value of `__unwind_info` that is counted from the header: personalities, pages, handlers' tables
    /// and the entries of uncompressed pages. Compressed pages count from their own first function.
    private static func unwind(_ original: Data, movedBy shift: Int) throws -> Data {
        var table = original
        func check(_ offset: Int, _ count: Int, _ stride: Int) throws {
            guard offset <= table.count, count <= (table.count - offset) / stride else { throw GGSigningError.malformedMachO }
        }
        let personalities = Int(original.u32(12)), personalityCount = Int(original.u32(16))
        let index = Int(original.u32(20)), indexCount = Int(original.u32(24))
        try check(personalities, personalityCount, 4)
        try check(index, indexCount, 12)
        for item in 0..<personalityCount { self.add(shift, to: &table, at: personalities + item * 4) }
        var pages = Set<Int>()
        for item in 0..<indexCount {
            self.add(shift, to: &table, at: index + item * 12)
            let page = Int(original.u32(index + item * 12 + 4))
            guard page != 0, pages.insert(page).inserted else { continue }
            try check(page, 1, 8)
            guard original.u32(page) == 2 else { continue }
            let entries = page + Int(original.u16(page + 4)), count = Int(original.u16(page + 6))
            try check(entries, count, 8)
            for entry in 0..<count { self.add(shift, to: &table, at: entries + entry * 8) }
        }
        if indexCount > 0 {
            let first = Int(original.u32(index + 8)), last = Int(original.u32(index + (indexCount - 1) * 12 + 8))
            guard first <= last, (last - first) % 8 == 0 else { throw GGSigningError.malformedMachO }
            try check(first, (last - first) / 4, 4)
            for item in stride(from: first, to: last, by: 4) { self.add(shift, to: &table, at: item) }
        }
        return table
    }

    /// Code finds the header relative to itself (`__dso_handle`, `_mh_execute_header`), so it looks one shift too far.
    /// Nothing else can live there: the first section starts behind it.
    private static func headerReferences(_ bytes: UnsafeRawBufferPointer, in range: Range<Int>, header: Range<Int>, movedBy shift: Int,
                                         cancellation: GGSigningCancellation, to result: inout [Patch]) throws {
        let pages = (header.lowerBound >> 12)..<((header.upperBound + 0xfff) >> 12)
        var checked = 0
        for offset in stride(from: range.lowerBound, to: range.upperBound - 3, by: 4) {
            checked += 1
            if checked & 0xfffff == 0 { try cancellation.check() }
            let word = self.u32(bytes, offset)
            guard word & 0x1f000000 == 0x10000000 else { continue }
            let raw = Int((word >> 5) & 0x7ffff) << 2 | Int((word >> 29) & 3)
            let distance = raw >= (1 << 20) ? raw - (1 << 21) : raw
            let moved: Int
            if word >> 31 == 1 {
                guard pages.contains((offset >> 12) + distance) else { continue }
                moved = distance - (shift >> 12)
            } else {
                guard header.contains(offset + distance) else { continue }
                moved = distance - shift
            }
            guard moved >= -(1 << 20) else { continue }
            let encoded = UInt32(truncatingIfNeeded: moved) & 0x1fffff
            var patch = Data()
            withUnsafeBytes(of: ((word & 0x9f00001f) | ((encoded & 3) << 29) | ((encoded >> 2) << 5)).littleEndian) { patch.append(contentsOf: $0) }
            result.append(Patch(offset: offset, data: patch))
        }
    }

    private static func add(_ shift: Int, to data: inout Data, at offset: Int) {
        let value = data.u32(offset) &+ UInt32(shift)
        for byte in 0..<4 { data[offset + byte] = UInt8(truncatingIfNeeded: value >> (8 * UInt32(byte))) }
    }

    private static func u32(_ bytes: UnsafeRawBufferPointer, _ offset: Int) -> UInt32 {
        return UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
    }

    private static func u64(_ bytes: UnsafeRawBufferPointer, _ offset: Int) -> UInt64 {
        return UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
    }
}
