import Foundation

struct GGSigningMachOEntitlementInspection {
    let inventory: GGSigningMachOSlice
    let hasXMLEntitlements: Bool
    // nil means no entitlement slot; an explicitly empty dictionary is different.
    let entitlements: GGSigningEntitlements?
}

/// Structural inventory only. CodeDirectory hashes, resource seals, CMS trust and revocation
/// require a separate verifier; the presence of LC_CODE_SIGNATURE never means Signed.
enum GGSigningMachOParser {
    static func parse(url: URL, cancellation: GGSigningCancellation,
                       metadataBudget: GGSigningMetadataBudget = GGSigningMetadataBudget(bytes: GGSigningArchiveLimits().inventoryBytes)) throws -> [GGSigningMachOSlice] {
        return try self.inspect(url: url, cancellation: cancellation, metadataBudget: metadataBudget, readValues: false).map { $0.inventory }
    }

    static func reinspectEntitlements(url: URL, cancellation: GGSigningCancellation,
                                     metadataBudget: GGSigningMetadataBudget,
                                     allowRepresentationMismatch: Bool = false) throws -> [GGSigningMachOEntitlementInspection] {
        return try self.inspect(url: url, cancellation: cancellation, metadataBudget: metadataBudget, readValues: true,
                                allowRepresentationMismatch: allowRepresentationMismatch)
    }

    private static func inspect(url: URL, cancellation: GGSigningCancellation,
                                metadataBudget: GGSigningMetadataBudget, readValues: Bool,
                                allowRepresentationMismatch: Bool = false) throws -> [GGSigningMachOEntitlementInspection] {
        try cancellation.check()
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        guard size >= 4 else { throw GGSigningError.malformedMachO }
        let magic = try self.read(file, offset: 0, count: 4, end: size)
        if magic.u32(0) == 0xfeedfacf || magic.u32(0) == 0xfeedface {
            return [try self.slice(file, start: 0, size: size, expectedCPU: nil, expectedSubtype: nil, cancellation: cancellation, metadataBudget: metadataBudget, readValues: readValues, allowRepresentationMismatch: allowRepresentationMismatch)]
        }
        let fat = magic.be32(0)
        guard fat == 0xcafebabe || fat == 0xcafebabf else { throw GGSigningError.malformedMachO }
        let header = try self.read(file, offset: 0, count: 8, end: size)
        let count = Int(header.be32(4))
        let stride = fat == 0xcafebabf ? 32 : 20
        guard count > 0, count <= 16 else { throw GGSigningError.malformedMachO }
        try metadataBudget.reserve(UInt64(count * stride))
        let table = try self.read(file, offset: 8, count: count * stride, end: size)
        var ranges: [Range<UInt64>] = []
        var architectures = Set<UInt64>()
        var result: [GGSigningMachOEntitlementInspection] = []
        for i in 0..<count {
            try cancellation.check()
            let base = i * stride
            let cpu = table.be32(base)
            let subtype = table.be32(base + 4)
            let start = stride == 32 ? table.be64(base + 8) : UInt64(table.be32(base + 8))
            let length = stride == 32 ? table.be64(base + 16) : UInt64(table.be32(base + 12))
            let alignment = table.be32(base + (stride == 32 ? 24 : 16))
            guard length > 0, start >= UInt64(8 + table.count), start <= size, length <= size - start,
                  alignment <= 30, start % (UInt64(1) << alignment) == 0,
                  architectures.insert(UInt64(cpu) << 32 | UInt64(subtype)).inserted,
                  stride != 32 || table.be32(base + 28) == 0 else {
                throw GGSigningError.malformedMachO
            }
            let range = start..<(start + length)
            guard !ranges.contains(where: { $0.overlaps(range) }) else { throw GGSigningError.malformedMachO }
            ranges.append(range)
            result.append(try self.slice(file, start: start, size: length, expectedCPU: cpu, expectedSubtype: subtype, cancellation: cancellation, metadataBudget: metadataBudget, readValues: readValues, allowRepresentationMismatch: allowRepresentationMismatch))
        }
        return result
    }

    private static func slice(_ file: FileHandle, start: UInt64, size: UInt64, expectedCPU: UInt32?, expectedSubtype: UInt32?,
                              cancellation: GGSigningCancellation, metadataBudget: GGSigningMetadataBudget,
                              readValues: Bool, allowRepresentationMismatch: Bool = false) throws -> GGSigningMachOEntitlementInspection {
        let header = try self.read(file, offset: start, count: 28, end: start + size)
        let is64 = header.u32(0) == 0xfeedfacf
        guard is64 || header.u32(0) == 0xfeedface,
              expectedCPU == nil || expectedCPU == header.u32(4),
              expectedSubtype == nil || expectedSubtype == header.u32(8),
              [UInt32(2), 6, 8].contains(header.u32(12)) else { throw GGSigningError.malformedMachO }
        let headerSize = is64 ? 32 : 28
        guard size >= UInt64(headerSize) else { throw GGSigningError.malformedMachO }
        let count = Int(header.u32(16))
        let commandBytes = Int(header.u32(20))
        guard count <= 4_096, commandBytes <= 2 * 1_024 * 1_024,
              commandBytes >= count * 8 else { throw GGSigningError.malformedMachO }
        try metadataBudget.reserve(UInt64(commandBytes))
        let commands = try self.read(file, offset: start + UInt64(headerSize), count: commandBytes, end: start + size)
        var index = 0
        var encrypted = false
        var signature: (UInt64, Int)?
        for _ in 0..<count {
            try cancellation.check()
            guard index + 8 <= commands.count else { throw GGSigningError.malformedMachO }
            let command = commands.u32(index)
            let length = Int(commands.u32(index + 4))
            guard length >= 8, length % 4 == 0, length <= commands.count - index else {
                throw GGSigningError.malformedMachO
            }
            if command == 0x21 || command == 0x2c {
                guard length >= (command == 0x2c ? 24 : 20) else { throw GGSigningError.malformedMachO }
                let offset = UInt64(commands.u32(index + 8))
                let bytes = UInt64(commands.u32(index + 12))
                guard offset <= size, bytes <= size - offset else { throw GGSigningError.malformedMachO }
                encrypted = encrypted || commands.u32(index + 16) != 0
            } else if command == 0x1d {
                guard length == 16, signature == nil else { throw GGSigningError.malformedMachO }
                let offset = UInt64(commands.u32(index + 8))
                let bytes = Int(commands.u32(index + 12))
                guard bytes >= 12, bytes <= 16 * 1_024 * 1_024,
                      offset >= UInt64(headerSize + commandBytes), offset <= size,
                      UInt64(bytes) <= size - offset else { throw GGSigningError.malformedMachO }
                signature = (start + offset, bytes)
            } else if command == 1 || command == 0x19 {
                guard (command == 0x19) == is64 else { throw GGSigningError.malformedMachO }
                try self.segment(commands, index: index, length: length, is64: is64, sliceSize: size,
                                 contentStart: UInt64(headerSize + commandBytes), cancellation: cancellation)
            }
            index += length
        }
        guard index == commands.count else { throw GGSigningError.malformedMachO }
        var keys: [String] = []
        var der = false
        var xml = false
        var values: GGSigningEntitlements?
        if let signature {
            try metadataBudget.reserve(UInt64(signature.1))
            let blob = try self.read(file, offset: signature.0, count: signature.1, end: start + size)
            (keys, der, xml, values) = try self.signatureInventory(blob, readValues: readValues, cancellation: cancellation,
                                                                  allowRepresentationMismatch: allowRepresentationMismatch)
        }
        try cancellation.check()
        return GGSigningMachOEntitlementInspection(inventory: GGSigningMachOSlice(cpuType: header.u32(4), encrypted: encrypted,
            hasCodeSignature: signature != nil, entitlementKeys: keys, hasDEREntitlements: der), hasXMLEntitlements: xml, entitlements: values)
    }

    /// A bounded segment command is not enough: a section can point beyond it,
    /// into a different fat slice or back into the header. Never read section
    /// contents here; these are structural rejection gates, not a verifier.
    private static func segment(_ commands: Data, index: Int, length: Int, is64: Bool,
                                sliceSize: UInt64, contentStart: UInt64,
                                cancellation: GGSigningCancellation) throws {
        let fixed = is64 ? 72 : 56
        let stride = is64 ? 80 : 68
        guard length >= fixed else { throw GGSigningError.malformedMachO }
        let vmAddress = is64 ? self.u64(commands, index + 24) : UInt64(commands.u32(index + 24))
        let vmBytes = is64 ? self.u64(commands, index + 32) : UInt64(commands.u32(index + 28))
        let offset = is64 ? self.u64(commands, index + 40) : UInt64(commands.u32(index + 32))
        let bytes = is64 ? self.u64(commands, index + 48) : UInt64(commands.u32(index + 36))
        let sections = Int(commands.u32(index + (is64 ? 64 : 48)))
        // Use the command's address width, not the host's UInt64, for VM ends.
        // This deliberately excludes a wrapping/exclusive end at 2^32 too.
        let maximumVMAddress = is64 ? UInt64.max : UInt64(UInt32.max)
        guard sections <= 4_096, length == fixed + sections * stride,
              offset <= sliceSize, bytes <= sliceSize - offset,
              vmBytes <= maximumVMAddress - vmAddress else { throw GGSigningError.malformedMachO }
        for section in 0..<sections {
            try cancellation.check()
            let base = index + fixed + section * stride
            let address = is64 ? self.u64(commands, base + 32) : UInt64(commands.u32(base + 32))
            let sectionBytes = is64 ? self.u64(commands, base + 40) : UInt64(commands.u32(base + 36))
            let fileOffset = UInt64(commands.u32(base + (is64 ? 48 : 40)))
            let relocationOffset = UInt64(commands.u32(base + (is64 ? 56 : 48)))
            let relocationBytes = UInt64(commands.u32(base + (is64 ? 60 : 52))) * 8
            let type = commands.u32(base + (is64 ? 64 : 56)) & 0xff
            guard address >= vmAddress, address - vmAddress <= vmBytes,
                  sectionBytes <= vmBytes - (address - vmAddress),
                  relocationOffset <= sliceSize, relocationBytes <= sliceSize - relocationOffset,
                  relocationBytes == 0 || relocationOffset >= contentStart else {
                throw GGSigningError.malformedMachO
            }
            // S_ZEROFILL, S_GB_ZEROFILL and S_THREAD_LOCAL_ZEROFILL have no
            // file contents. Their VM size may legitimately exceed filesize.
            if type == 1 || type == 0x0c || type == 0x12 {
                guard fileOffset == 0 else { throw GGSigningError.malformedMachO }
            } else {
                guard fileOffset <= sliceSize, sectionBytes <= sliceSize - fileOffset,
                      sectionBytes == 0 || (fileOffset >= contentStart && fileOffset >= offset
                        && fileOffset - offset <= bytes && sectionBytes <= bytes - (fileOffset - offset)) else {
                    throw GGSigningError.malformedMachO
                }
            }
        }
    }

    private static func u64(_ data: Data, _ index: Int) -> UInt64 {
        return UInt64(data.u32(index)) | UInt64(data.u32(index + 4)) << 32
    }

    private static func signatureInventory(_ data: Data, readValues: Bool, cancellation: GGSigningCancellation,
                                           allowRepresentationMismatch: Bool = false) throws -> ([String], Bool, Bool, GGSigningEntitlements?) {
        guard data.count >= 12, data.be32(0) == 0xfade0cc0 else { throw GGSigningError.malformedMachO }
        let size = Int(data.be32(4))
        let count = Int(data.be32(8))
        guard size <= data.count, count > 0, count <= 64, size >= 12 + count * 8 else {
            throw GGSigningError.malformedMachO
        }
        var keys: [String] = []
        var der = false
        var xml = false
        var xmlValues: GGSigningEntitlements?
        var derValues: GGSigningEntitlements?
        var directory = false
        var slots = Set<UInt32>()
        var ranges: [Range<Int>] = []
        for i in 0..<count {
            try cancellation.check()
            let slot = data.be32(12 + i * 8)
            let offset = Int(data.be32(16 + i * 8))
            guard slots.insert(slot).inserted, offset >= 12 + count * 8, offset + 8 <= size else {
                throw GGSigningError.malformedMachO
            }
            let magic = data.be32(offset)
            let length = Int(data.be32(offset + 4))
            guard length >= 8, length <= size - offset else { throw GGSigningError.malformedMachO }
            let range = offset..<(offset + length)
            guard !ranges.contains(where: { $0.overlaps(range) }) else { throw GGSigningError.malformedMachO }
            ranges.append(range)
            // An entitlement blob under a different slot must not be hidden from
            // preservation. Structural inventory remains deliberately permissive.
            if readValues && ((magic == 0xfade7171 && slot != 5) || (magic == 0xfade7172 && slot != 7)) {
                throw GGSigningError.malformedMachO
            }
            if slot == 0 {
                guard magic == 0xfade0c02, length >= 44 else { throw GGSigningError.malformedMachO }
                directory = true
            } else if slot == 5 {
                guard magic == 0xfade7171, length <= 4 * 1_024 * 1_024 else { throw GGSigningError.malformedMachO }
                xml = true
                let payload = data.subdata(in: (offset + 8)..<(offset + length))
                if readValues {
                    let entitlements = try GGSigningOriginalEntitlements.xml(payload, cancellation: cancellation)
                    keys = entitlements.values.keys.sorted()
                    xmlValues = entitlements
                } else {
                    let plist: Any
                    do { plist = try PropertyListSerialization.propertyList(from: payload, options: [], format: nil) }
                    catch { throw GGSigningError.malformedMachO }
                    guard let entitlements = plist as? [String: Any], entitlements.count <= 512,
                          entitlements.keys.allSatisfy({ $0.utf8.count <= 1_024 }) else { throw GGSigningError.malformedMachO }
                    keys = entitlements.keys.sorted()
                }
            } else if slot == 7 {
                guard magic == 0xfade7172 else { throw GGSigningError.malformedMachO }
                der = true
                if readValues {
                    derValues = try GGSigningOriginalEntitlements.der(data.subdata(in: (offset + 8)..<(offset + length)), cancellation: cancellation)
                }
            }
        }
        guard directory else { throw GGSigningError.malformedMachO }
        if let xmlValues, let derValues, xmlValues != derValues, !allowRepresentationMismatch {
            throw GGSigningOriginalEntitlementError.representationsDiffer
        }
        return (keys, der, xml, xmlValues ?? derValues)
    }

    private static func read(_ file: FileHandle, offset: UInt64, count: Int, end: UInt64) throws -> Data {
        guard offset <= end, count >= 0, UInt64(count) <= end - offset else { throw GGSigningError.malformedMachO }
        try file.seek(toOffset: offset)
        if count == 0 { return Data() }
        guard let data = try file.read(upToCount: count), data.count == count else { throw GGSigningError.malformedMachO }
        return data
    }
}
