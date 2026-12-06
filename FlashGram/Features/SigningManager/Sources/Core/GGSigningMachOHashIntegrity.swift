import Darwin
import Foundation

enum GGSigningMachOHashError: Error, Equatable {
    case unsafeFile, fileChanged, malformed, unsigned, encrypted, coverage, unsupportedMode, inconsistentDirectories
}

struct GGSigningMachOHashEvidence {
    struct Directory {
        let slot: UInt32
        let integrity: GGSigningCodeDirectoryIntegrityEvidence
    }
    struct Slice {
        let offset: UInt64
        let bytes: UInt64
        let cpuType: UInt32
        let cpuSubtype: UInt32
        let directories: [Directory]
        // Unauthenticated serialized CMS payload, not decoded content or trust.
        let cms: Data?
    }
    let slices: [Slice]
}

/// Strict physical hash coverage of a stable app-owned Mach-O file. Independent
/// of the signer and the permissive inventory parser. NOT full code validity:
/// CMS/Apple trust, executable/entitlement policy, resource rules and package
/// ownership are still absent. Ad-hoc files can produce evidence here.
///
/// The owner supplies this binary's actual Info.plist/CodeResources bytes (or
/// absence); embedded requirements/XML/DER slots are obtained from the file.
/// Every primary/alternate directory and fat slice is checked, without selecting
/// a "best" hash. The fat envelope is structurally checked, not CMS-authenticated.
/// File, its parent directories and external inputs must stay immutable under the
/// worker's workspace lease. O_NOFOLLOW only protects the final component; stat
/// checks are a mutation diagnostic, NOT a sandbox or proof against hostile writers.
enum GGSigningMachOHashIntegrity {
    private static let maximumSignatureBytes = 16 * 1_024 * 1_024
    private static let maximumCommandBytes = 2 * 1_024 * 1_024

    static func verify(url: URL, externalSlots: [GGSigningCodeDirectorySpecialSlot: Data],
                       cancellation: GGSigningCancellation,
                       budget: GGSigningCodeDirectoryBudget = GGSigningCodeDirectoryBudget()) throws -> GGSigningMachOHashEvidence {
        try cancellation.check()
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              url.query == nil, url.fragment == nil, !url.path.utf8.contains(0),
              externalSlots.keys.allSatisfy({ $0 == .infoPlist || $0 == .resources }) else {
            throw GGSigningMachOHashError.unsafeFile
        }
        guard externalSlots.values.allSatisfy({ $0.count <= GGSigningCodeDirectoryIntegrity.maximumSpecialSlotBytes }) else {
            throw GGSigningCodeDirectoryError.limitExceeded
        }
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw GGSigningMachOHashError.unsafeFile }
        var original = stat()
        guard fstat(descriptor, &original) == 0, original.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), original.st_size >= 4 else {
            _ = Darwin.close(descriptor)
            throw GGSigningMachOHashError.unsafeFile
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        let size = UInt64(original.st_size)
        guard size <= GGSigningCodeDirectoryIntegrity.maximumCodeBytes else { throw GGSigningCodeDirectoryError.limitExceeded }
        let magic = try self.read(file, offset: 0, count: 4, end: size)
        let slices: [GGSigningMachOHashEvidence.Slice]
        if magic.u32(0) == 0xfeedface || magic.u32(0) == 0xfeedfacf {
            slices = [try self.slice(file, start: 0, size: size, cpu: nil, subtype: nil,
                externalSlots: externalSlots, cancellation: cancellation, budget: budget)]
        } else {
            slices = try self.fat(file, size: size, magic: magic.be32(0), externalSlots: externalSlots,
                cancellation: cancellation, budget: budget)
        }
        try cancellation.check()
        var current = stat()
        guard fstat(descriptor, &current) == 0, original.st_dev == current.st_dev, original.st_ino == current.st_ino,
              original.st_size == current.st_size,
              original.st_mtimespec.tv_sec == current.st_mtimespec.tv_sec,
              original.st_mtimespec.tv_nsec == current.st_mtimespec.tv_nsec,
              original.st_ctimespec.tv_sec == current.st_ctimespec.tv_sec,
              original.st_ctimespec.tv_nsec == current.st_ctimespec.tv_nsec else {
            throw GGSigningMachOHashError.fileChanged
        }
        return GGSigningMachOHashEvidence(slices: slices)
    }

    private static func fat(_ file: FileHandle, size: UInt64, magic: UInt32,
                            externalSlots: [GGSigningCodeDirectorySpecialSlot: Data],
                            cancellation: GGSigningCancellation,
                            budget: GGSigningCodeDirectoryBudget) throws -> [GGSigningMachOHashEvidence.Slice] {
        guard magic == 0xcafebabe || magic == 0xcafebabf else { throw GGSigningMachOHashError.malformed }
        let header = try self.read(file, offset: 0, count: 8, end: size)
        let count = Int(header.be32(4))
        let stride = magic == 0xcafebabf ? 32 : 20
        guard count > 0, count <= 16 else { throw GGSigningMachOHashError.malformed }
        try budget.reserve(metadata: UInt64(count * stride), hashed: 0)
        let table = try self.read(file, offset: 8, count: count * stride, end: size)
        var layouts: [(start: UInt64, size: UInt64, cpu: UInt32, subtype: UInt32)] = []
        var architectures = Set<UInt64>()
        for index in 0..<count {
            try cancellation.check()
            let base = index * stride
            let start = stride == 32 ? table.be64(base + 8) : UInt64(table.be32(base + 8))
            let bytes = stride == 32 ? table.be64(base + 16) : UInt64(table.be32(base + 12))
            let align = table.be32(base + (stride == 32 ? 24 : 16))
            let architecture = UInt64(table.be32(base)) << 32 | UInt64(table.be32(base + 4))
            guard bytes >= 28, start >= UInt64(8 + table.count), start <= size, bytes <= size - start,
                  align <= 30, start % (UInt64(1) << align) == 0,
                  architectures.insert(architecture).inserted,
                  stride != 32 || table.be32(base + 28) == 0 else { throw GGSigningMachOHashError.malformed }
            let range = start..<(start + bytes)
            guard !layouts.contains(where: { ($0.start..<($0.start + $0.size)).overlaps(range) }) else {
                throw GGSigningMachOHashError.malformed
            }
            layouts.append((start, bytes, table.be32(base), table.be32(base + 4)))
        }
        layouts.sort { $0.start < $1.start }
        var end = UInt64(8 + table.count)
        var result: [GGSigningMachOHashEvidence.Slice] = []
        for layout in layouts {
            try self.zeroPadding(file, start: end, end: layout.start, cancellation: cancellation, budget: budget)
            result.append(try self.slice(file, start: layout.start, size: layout.size, cpu: layout.cpu, subtype: layout.subtype,
                externalSlots: externalSlots, cancellation: cancellation, budget: budget))
            end = layout.start + layout.size
        }
        try self.zeroPadding(file, start: end, end: size, cancellation: cancellation, budget: budget)
        // No architecture may silently seal a different bundle identity or team.
        if let first = result.first?.directories.first?.integrity {
            for slice in result.dropFirst() {
                guard let other = slice.directories.first?.integrity,
                      first.identifier == other.identifier, first.teamIdentifier == other.teamIdentifier,
                      first.flags == other.flags, first.platform == other.platform else {
                    throw GGSigningMachOHashError.inconsistentDirectories
                }
            }
        }
        return result
    }

    private static func slice(_ file: FileHandle, start: UInt64, size: UInt64, cpu: UInt32?, subtype: UInt32?,
                              externalSlots: [GGSigningCodeDirectorySpecialSlot: Data], cancellation: GGSigningCancellation,
                              budget: GGSigningCodeDirectoryBudget) throws -> GGSigningMachOHashEvidence.Slice {
        let header = try self.read(file, offset: start, count: 28, end: start + size)
        let is64 = header.u32(0) == 0xfeedfacf
        guard is64 || header.u32(0) == 0xfeedface, [UInt32(2), 6, 8].contains(header.u32(12)),
              cpu == nil || header.u32(4) == cpu, subtype == nil || header.u32(8) == subtype else {
            throw GGSigningMachOHashError.malformed
        }
        let headerBytes = is64 ? 32 : 28
        guard size >= UInt64(headerBytes) else { throw GGSigningMachOHashError.malformed }
        if is64 {
            let reserved = try self.read(file, offset: start + 28, count: 4, end: start + size)
            guard reserved.u32(0) == 0 else { throw GGSigningMachOHashError.malformed }
        }
        let commandCount = Int(header.u32(16))
        let commandBytes = Int(header.u32(20))
        guard commandCount <= 4_096, commandBytes <= self.maximumCommandBytes, commandBytes >= commandCount * 8 else {
            throw GGSigningMachOHashError.malformed
        }
        try budget.reserve(metadata: UInt64(commandBytes), hashed: 0)
        let commands = try self.read(file, offset: start + UInt64(headerBytes), count: commandBytes, end: start + size)
        var cursor = 0
        var signature: (offset: UInt64, bytes: Int)?
        var encryption: Range<UInt64>?
        for _ in 0..<commandCount {
            try cancellation.check()
            guard cursor + 8 <= commands.count else { throw GGSigningMachOHashError.malformed }
            let command = commands.u32(cursor)
            let length = Int(commands.u32(cursor + 4))
            guard length >= 8, length % (is64 ? 8 : 4) == 0, length <= commands.count - cursor else {
                throw GGSigningMachOHashError.malformed
            }
            if command == 0x1d {
                guard signature == nil, length == 16 else { throw GGSigningMachOHashError.malformed }
                let offset = UInt64(commands.u32(cursor + 8))
                let bytes = Int(commands.u32(cursor + 12))
                guard offset >= UInt64(headerBytes + commandBytes), bytes >= 12, bytes <= self.maximumSignatureBytes,
                      offset <= size, UInt64(bytes) == size - offset else { throw GGSigningMachOHashError.coverage }
                signature = (offset, bytes)
            } else if command == 0x21 || command == 0x2c {
                guard encryption == nil, (command == 0x2c) == is64,
                      length == (is64 ? 24 : 20) else { throw GGSigningMachOHashError.malformed }
                let offset = UInt64(commands.u32(cursor + 8))
                let bytes = UInt64(commands.u32(cursor + 12))
                guard offset <= size, bytes <= size - offset else { throw GGSigningMachOHashError.malformed }
                if is64, commands.u32(cursor + 20) != 0 { throw GGSigningMachOHashError.malformed }
                guard commands.u32(cursor + 16) == 0 else { throw GGSigningMachOHashError.encrypted }
                encryption = offset..<(offset + bytes)
            }
            cursor += length
        }
        guard cursor == commands.count else { throw GGSigningMachOHashError.malformed }
        guard let signature else { throw GGSigningMachOHashError.unsigned }
        if let encryption, !encryption.isEmpty {
            guard encryption.lowerBound >= UInt64(headerBytes + commandBytes), encryption.upperBound <= signature.offset else {
                throw GGSigningMachOHashError.coverage
            }
        }
        try budget.reserve(metadata: UInt64(signature.bytes), hashed: 0)
        let blob = try self.read(file, offset: start + signature.offset, count: signature.bytes, end: start + size)
        let parsed = try self.signature(blob, externalSlots: externalSlots, cancellation: cancellation, budget: budget)
        var directories: [GGSigningMachOHashEvidence.Directory] = []
        var hashTypes = Set<UInt8>()
        for item in parsed.directories.sorted(by: { $0.slot < $1.slot }) {
            let evidence = try GGSigningCodeDirectoryIntegrity.verify(item.data, signedBytes: signature.offset,
                specialSlots: parsed.specialSlots, cancellation: cancellation, budget: budget) { offset, count in
                    return try self.read(file, offset: start + offset, count: count, end: start + signature.offset)
                }
            guard hashTypes.insert(evidence.hashType).inserted else { throw GGSigningMachOHashError.inconsistentDirectories }
            if let first = directories.first?.integrity {
                guard first.identifier == evidence.identifier, first.teamIdentifier == evidence.teamIdentifier,
                      first.flags == evidence.flags, first.platform == evidence.platform else {
                    throw GGSigningMachOHashError.inconsistentDirectories
                }
            }
            directories.append(GGSigningMachOHashEvidence.Directory(slot: item.slot, integrity: evidence))
        }
        return GGSigningMachOHashEvidence.Slice(offset: start, bytes: size, cpuType: header.u32(4), cpuSubtype: header.u32(8),
            directories: directories, cms: parsed.cms)
    }

    private struct Signature {
        var directories: [(slot: UInt32, data: Data)] = []
        var specialSlots: [GGSigningCodeDirectorySpecialSlot: Data]
        var cms: Data?
    }

    private static func signature(_ data: Data, externalSlots: [GGSigningCodeDirectorySpecialSlot: Data],
                                  cancellation: GGSigningCancellation, budget: GGSigningCodeDirectoryBudget) throws -> Signature {
        guard data.count >= 12, data.be32(0) == 0xfade0cc0 else { throw GGSigningMachOHashError.malformed }
        let size = Int(data.be32(4))
        let count = Int(data.be32(8))
        guard count > 0, count <= 64, size >= 12 + count * 8, size <= data.count else { throw GGSigningMachOHashError.malformed }
        var slots = Set<UInt32>()
        var ranges: [Range<Int>] = []
        var result = Signature(specialSlots: externalSlots)
        for index in 0..<count {
            try cancellation.check()
            let slot = data.be32(12 + index * 8)
            let offset = Int(data.be32(16 + index * 8))
            guard slots.insert(slot).inserted, offset >= 12 + count * 8, offset <= size, 8 <= size - offset else {
                throw GGSigningMachOHashError.malformed
            }
            let magic = data.be32(offset)
            let length = Int(data.be32(offset + 4))
            guard length >= 8, length <= size - offset else { throw GGSigningMachOHashError.malformed }
            let range = offset..<(offset + length)
            guard !ranges.contains(where: { $0.overlaps(range) }) else { throw GGSigningMachOHashError.malformed }
            ranges.append(range)
            if slot == 0 || (0x1000..<0x1005).contains(slot) {
                guard magic == 0xfade0c02 else { throw GGSigningMachOHashError.malformed }
                try budget.reserve(metadata: UInt64(length), hashed: 0)
                result.directories.append((slot, data.subdata(in: range)))
            } else if slot == 2 || slot == 5 || slot == 7 {
                let expected: UInt32 = slot == 2 ? 0xfade0c01 : (slot == 5 ? 0xfade7171 : 0xfade7172)
                guard magic == expected, length <= GGSigningCodeDirectoryIntegrity.maximumSpecialSlotBytes,
                      let key = GGSigningCodeDirectorySpecialSlot(rawValue: slot) else { throw GGSigningMachOHashError.malformed }
                try budget.reserve(metadata: UInt64(length), hashed: 0)
                result.specialSlots[key] = data.subdata(in: range)
            } else if slot == 0x10000 {
                guard magic == 0xfade0b01 else { throw GGSigningMachOHashError.malformed }
                try budget.reserve(metadata: UInt64(length - 8), hashed: 0)
                result.cms = data.subdata(in: (offset + 8)..<(offset + length))
            } else {
                // Includes misplaced directories/entitlements and unsupported
                // identification, tickets, application and launch constraints.
                throw GGSigningMachOHashError.unsupportedMode
            }
        }
        guard slots.contains(0) else { throw GGSigningMachOHashError.malformed }
        let alternates = slots.filter { (0x1000..<0x1005).contains($0) }.sorted()
        for (index, slot) in alternates.enumerated() {
            guard slot == 0x1000 + UInt32(index) else { throw GGSigningMachOHashError.unsupportedMode }
        }
        var cursor = 12 + count * 8
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            try cancellation.check()
            guard data[cursor..<range.lowerBound].allSatisfy({ $0 == 0 }) else { throw GGSigningMachOHashError.coverage }
            cursor = range.upperBound
        }
        guard data[cursor..<data.count].allSatisfy({ $0 == 0 }) else { throw GGSigningMachOHashError.coverage }
        return result
    }

    private static func zeroPadding(_ file: FileHandle, start: UInt64, end: UInt64, cancellation: GGSigningCancellation,
                                    budget: GGSigningCodeDirectoryBudget) throws {
        guard start <= end else { throw GGSigningMachOHashError.malformed }
        try budget.reserve(metadata: 0, hashed: end - start)
        var offset = start
        while offset < end {
            try cancellation.check()
            let count = Int(min(65_536, end - offset))
            guard try self.read(file, offset: offset, count: count, end: end).allSatisfy({ $0 == 0 }) else {
                throw GGSigningMachOHashError.coverage
            }
            offset += UInt64(count)
        }
    }

    private static func read(_ file: FileHandle, offset: UInt64, count: Int, end: UInt64) throws -> Data {
        guard count >= 0, offset <= end, UInt64(count) <= end - offset else { throw GGSigningMachOHashError.malformed }
        try file.seek(toOffset: offset)
        if count == 0 { return Data() }
        guard let data = try file.read(upToCount: count), data.count == count else { throw GGSigningMachOHashError.malformed }
        return data
    }
}
