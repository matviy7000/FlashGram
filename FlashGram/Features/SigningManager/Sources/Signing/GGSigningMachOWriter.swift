import Foundation

struct GGSigningMachOSigningRequest {
    let url: URL
    let identifier: String
    let teamIdentifier: String
    let infoPlist: Data?
    let resourceSeal: Data?
    let entitlements: GGSigningEntitlements?
}

enum GGSigningMachOSigningError: Error {
    case unsupported, malformed, encrypted, capacity, didNotConverge
}

/// Thin and Universal/FAT 64-bit development-signing writer for validated executables.
/// Unsupported layouts fail before touching the original. CodeDirectory hashing
/// includes the final LC_CODE_SIGNATURE/linkedit fields. The signature slot
/// is sized before the final code hashes are computed.
enum GGSigningMachOWriter {
    private static let maximumSignatureBytes = 16 * 1_024 * 1_024

    static func sign(_ request: GGSigningMachOSigningRequest, identity: GGSigningPreparedIdentity,
                     cancellation: GGSigningCancellation) throws {
        try cancellation.check()
        let original = try Data(contentsOf: request.url, options: [.mappedIfSafe])
        guard original.count <= Int(GGSigningCodeDirectoryIntegrity.maximumCodeBytes) else {
            throw GGSigningMachOSigningError.capacity
        }
        guard original.count >= 4 else { throw GGSigningMachOSigningError.unsupported }
        let output: Data
        if original.u32(0) == 0xfeedfacf {
            output = try self.signThin(original, request: request, identity: identity, cancellation: cancellation)
        } else {
            output = try self.signFat(original, request: request, identity: identity, cancellation: cancellation)
        }
        try self.replace(request.url, with: output, cancellation: cancellation)
    }

    private static func signFat(_ original: Data, request: GGSigningMachOSigningRequest,
                                identity: GGSigningPreparedIdentity,
                                cancellation: GGSigningCancellation) throws -> Data {
        let magic = original.be32(0)
        let isFat64 = magic == 0xcafebabf
        guard magic == 0xcafebabe || isFat64, original.count >= 8 else {
            throw GGSigningMachOSigningError.unsupported
        }
        let count = Int(original.be32(4))
        let stride = isFat64 ? 32 : 20
        let headerBytes = 8 + count * stride
        guard count > 0, count <= 16, headerBytes <= original.count else {
            throw GGSigningMachOSigningError.malformed
        }
        struct SliceSpec {
            let cpuType: UInt32
            let cpuSubtype: UInt32
            let alignment: UInt32
            let originalOffset: UInt64
            let signedData: Data
        }
        var seenArch = Set<UInt64>()
        var specs: [SliceSpec] = []
        var existingRanges: [Range<UInt64>] = []
        for index in 0..<count {
            try cancellation.check()
            let base = 8 + index * stride
            let cpu = original.be32(base)
            let subtype = original.be32(base + 4)
            let start = isFat64 ? original.be64(base + 8) : UInt64(original.be32(base + 8))
            let length = isFat64 ? original.be64(base + 16) : UInt64(original.be32(base + 12))
            let align = original.be32(base + (isFat64 ? 24 : 16))
            guard length >= 32, align <= 30, start >= UInt64(headerBytes), start <= UInt64(original.count),
                  length <= UInt64(original.count) - start, start % (UInt64(1) << align) == 0,
                  seenArch.insert(UInt64(cpu) << 32 | UInt64(subtype)).inserted,
                  !isFat64 || original.be32(base + 28) == 0 else {
                throw GGSigningMachOSigningError.malformed
            }
            let range = start..<(start + length)
            guard !existingRanges.contains(where: { $0.overlaps(range) }) else {
                throw GGSigningMachOSigningError.malformed
            }
            existingRanges.append(range)
            let sliceData = original.subdata(in: Int(start)..<Int(start + length))
            guard sliceData.u32(0) == 0xfeedfacf, sliceData.u32(4) == cpu, sliceData.u32(8) == subtype else { throw GGSigningMachOSigningError.unsupported }
            let signed = try self.signThin(sliceData, request: request, identity: identity, cancellation: cancellation)
            specs.append(SliceSpec(cpuType: cpu, cpuSubtype: subtype, alignment: align,
                originalOffset: start, signedData: signed))
        }
        // Lay out slices in ascending offset order, zero-padded to each slice's declared alignment.
        let ordered = specs.enumerated().sorted { $0.element.originalOffset < $1.element.originalOffset }
        var newOffsets = Array(repeating: UInt64(0), count: specs.count)
        var cursor = UInt64(headerBytes)
        for (originalIndex, spec) in ordered {
            let alignBytes = UInt64(1) << spec.alignment
            let offset = self.aligned(cursor, alignment: alignBytes)
            let sliceEnd = offset + UInt64(spec.signedData.count)
            guard sliceEnd <= UInt64(GGSigningCodeDirectoryIntegrity.maximumCodeBytes),
                  isFat64 || (offset <= UInt64(UInt32.max) && UInt64(spec.signedData.count) <= UInt64(UInt32.max)) else {
                throw GGSigningMachOSigningError.capacity
            }
            newOffsets[originalIndex] = offset
            cursor = sliceEnd
        }
        var output = Data()
        output.reserveCapacity(Int(cursor))
        output.ggAppendBE(magic)
        output.ggAppendBE(UInt32(specs.count))
        for (index, spec) in specs.enumerated() {
            output.ggAppendBE(spec.cpuType)
            output.ggAppendBE(spec.cpuSubtype)
            if isFat64 {
                output.ggAppendBE(newOffsets[index])
                output.ggAppendBE(UInt64(spec.signedData.count))
                output.ggAppendBE(spec.alignment)
                output.ggAppendBE(UInt32(0))
            } else {
                output.ggAppendBE(UInt32(newOffsets[index]))
                output.ggAppendBE(UInt32(spec.signedData.count))
                output.ggAppendBE(spec.alignment)
            }
        }
        for (originalIndex, spec) in ordered {
            try cancellation.check()
            let targetOffset = Int(newOffsets[originalIndex])
            if output.count < targetOffset {
                output.append(Data(repeating: 0, count: targetOffset - output.count))
            }
            output.append(spec.signedData)
        }
        return output
    }

    private static func signThin(_ original: Data, request: GGSigningMachOSigningRequest,
                                 identity: GGSigningPreparedIdentity,
                                 cancellation: GGSigningCancellation) throws -> Data {
        let layout = try self.layout(original, cancellation: cancellation)
        var signatureSize = 0
        for _ in 0..<3 {
            try cancellation.check()
            var code = layout.code
            code.ggWriteLE(UInt32(signatureSize), at: layout.signatureCommand + 12)
            let linkedBytes = code.count - layout.linkeditFileOffset + signatureSize
            code.ggWriteLE(UInt64(linkedBytes), at: layout.linkeditCommand + 48)
            code.ggWriteLE(max(layout.linkeditVMBytes, self.aligned(UInt64(linkedBytes), alignment: 16_384)),
                at: layout.linkeditCommand + 32)
            var slots: [GGSigningCodeDirectorySpecialSlot: Data] = [
                .requirements: GGSigningEntitlementSlots.emptyRequirements,
            ]
            if let info = request.infoPlist { slots[.infoPlist] = info }
            if let resources = request.resourceSeal { slots[.resources] = resources }
            if let entitlements = request.entitlements {
                slots[.xmlEntitlements] = try GGSigningEntitlementSlots.xml(entitlements, cancellation: cancellation)
                slots[.derEntitlements] = try GGSigningEntitlementSlots.der(entitlements, cancellation: cancellation)
            }
            let directory = try GGSigningCodeDirectoryBuilder.build(GGSigningCodeDirectoryInput(
                identifier: request.identifier, teamIdentifier: request.teamIdentifier, code: code,
                specialSlots: slots, executableSegmentLimit: layout.executableSegmentLimit,
                executableSegmentFlags: layout.executableSegmentFlags), cancellation: cancellation)
            let cms = try GGSigningDetachedCMS.encode(primaryDirectory: directory, identity: identity,
                cancellation: cancellation)
            let signature = try self.signature(directory: directory,
                xml: slots[.xmlEntitlements], der: slots[.derEntitlements], cms: cms,
                cancellation: cancellation)
            guard signature.count <= self.maximumSignatureBytes else { throw GGSigningMachOSigningError.capacity }
            if signatureSize >= signature.count {
                return code + signature + Data(repeating: 0, count: signatureSize - signature.count)
            }
            // CMS may contain a variable-size ECDSA value. Seal a rounded allocation
            // and leave zero padding outside the serialized SuperBlob.
            signatureSize = Int(self.aligned(UInt64(signature.count) + 32, alignment: 16))
            guard signatureSize <= self.maximumSignatureBytes else { throw GGSigningMachOSigningError.capacity }
        }
        throw GGSigningMachOSigningError.didNotConverge
    }

    private struct Layout {
        let code: Data
        let signatureCommand: Int
        let linkeditCommand: Int
        let linkeditFileOffset: Int
        let linkeditVMBytes: UInt64
        let executableSegmentLimit: UInt64
        let executableSegmentFlags: UInt64
    }

    private static func layout(_ data: Data, cancellation: GGSigningCancellation) throws -> Layout {
        guard data.count >= 32, data.u32(0) == 0xfeedfacf else { throw GGSigningMachOSigningError.unsupported }
        let fileType = data.u32(12)
        guard [UInt32(2), 6, 8].contains(fileType) else { throw GGSigningMachOSigningError.unsupported }
        let count = Int(data.u32(16))
        let commandBytes = Int(data.u32(20))
        guard count <= 4_096, commandBytes <= 2 * 1_024 * 1_024, commandBytes >= count * 8,
              32 + commandBytes <= data.count else { throw GGSigningMachOSigningError.malformed }
        let commands = data.subdata(in: 32..<(32 + commandBytes))
        var signature: (command: Int, offset: UInt64, bytes: Int)?
        var linkedit: (command: Int, fileOffset: UInt64, fileBytes: UInt64, vmBytes: UInt64)?
        var executableSegmentLimit: UInt64?
        var firstContent = UInt64(data.count)
        var cursor = 0
        for _ in 0..<count {
            try cancellation.check()
            let base = cursor
            guard base <= commands.count, 8 <= commands.count - base else { throw GGSigningMachOSigningError.malformed }
            let length = Int(commands.u32(base + 4))
            guard length >= 8, length % 8 == 0, length <= commands.count - base else {
                throw GGSigningMachOSigningError.malformed
            }
            let command = commands.u32(base)
            switch command {
            case 0x1d:
                guard length == 16, signature == nil else { throw GGSigningMachOSigningError.malformed }
                let offset = UInt64(commands.u32(base + 8))
                let bytes = Int(commands.u32(base + 12))
                guard bytes >= 0, bytes <= self.maximumSignatureBytes, offset <= UInt64(data.count),
                      UInt64(bytes) <= UInt64(data.count) - offset else { throw GGSigningMachOSigningError.malformed }
                signature = (32 + base, offset, bytes)
            case 0x19:
                let fixed = 72
                guard length >= fixed else { throw GGSigningMachOSigningError.malformed }
                let sections = Int(commands.u32(base + 64))
                guard sections <= 4_096, length == fixed + sections * 80 else {
                    throw GGSigningMachOSigningError.malformed
                }
                let vmAddress = commands.ggLE64(base + 24)
                let vmBytes = commands.ggLE64(base + 32)
                let fileOffset = commands.ggLE64(base + 40)
                let fileBytes = commands.ggLE64(base + 48)
                guard fileOffset <= UInt64(data.count), fileBytes <= UInt64(data.count) - fileOffset,
                      vmBytes <= UInt64.max - vmAddress else { throw GGSigningMachOSigningError.malformed }
                let name = commands.subdata(in: (base + 8)..<(base + 24))
                if name == Data("__TEXT".utf8) + Data(repeating: 0, count: 10) {
                    guard executableSegmentLimit == nil else { throw GGSigningMachOSigningError.malformed }
                    executableSegmentLimit = fileBytes
                } else if name == Data("__LINKEDIT".utf8) + Data(repeating: 0, count: 6) {
                    guard linkedit == nil else { throw GGSigningMachOSigningError.malformed }
                    linkedit = (32 + base, fileOffset, fileBytes, vmBytes)
                }
                if fileOffset > 0 { firstContent = min(firstContent, fileOffset) }
                for section in 0..<sections {
                    let offset = UInt64(commands.u32(base + fixed + section * 80 + 48))
                    if offset > 0 { firstContent = min(firstContent, offset) }
                }
            case 0x21:
                guard length == 20, commands.u32(base + 16) == 0 else { throw GGSigningMachOSigningError.encrypted }
            case 0x2c:
                guard length == 24, commands.u32(base + 16) == 0 else { throw GGSigningMachOSigningError.encrypted }
            default: break
            }
            cursor += length
        }
        guard cursor == commands.count else { throw GGSigningMachOSigningError.malformed }
        var code: Data
        let signatureCommand: Int
        if let signature {
            guard signature.offset >= UInt64(32 + commandBytes), signature.bytes == 0 || signature.bytes >= 12,
                  signature.offset % 16 == 0, signature.offset + UInt64(signature.bytes) == UInt64(data.count) else {
                throw GGSigningMachOSigningError.unsupported
            }
            signatureCommand = signature.command
            code = data.subdata(in: 0..<Int(signature.offset))
        } else {
            let start = 32 + commandBytes
            let end = start + 16
            guard end <= Int(firstContent), end <= data.count,
                  data[start..<end].allSatisfy({ $0 == 0 }) else { throw GGSigningMachOSigningError.unsupported }
            let offset = self.aligned(UInt64(data.count), alignment: 16)
            guard offset <= UInt64(Int.max) else { throw GGSigningMachOSigningError.capacity }
            code = data
            code.ggWriteLE(UInt32(count + 1), at: 16)
            code.ggWriteLE(UInt32(commandBytes + 16), at: 20)
            code.ggWriteLE(UInt32(0x1d), at: start)
            code.ggWriteLE(UInt32(16), at: start + 4)
            code.ggWriteLE(UInt32(offset), at: start + 8)
            code.ggWriteLE(UInt32(0), at: start + 12)
            code.append(Data(repeating: 0, count: Int(offset) - data.count))
            signatureCommand = start
        }
        guard let linkedit, linkedit.fileOffset + linkedit.fileBytes == UInt64(data.count),
              linkedit.fileOffset <= UInt64(code.count), let executableSegmentLimit else {
            throw GGSigningMachOSigningError.unsupported
        }
        return Layout(code: code, signatureCommand: signatureCommand, linkeditCommand: linkedit.command,
            linkeditFileOffset: Int(linkedit.fileOffset), linkeditVMBytes: linkedit.vmBytes,
            executableSegmentLimit: executableSegmentLimit, executableSegmentFlags: fileType == 2 ? 1 : 0)
    }

    private static func signature(directory: Data, xml: Data?, der: Data?, cms: Data,
                                  cancellation: GGSigningCancellation) throws -> Data {
        try cancellation.check()
        guard cms.count <= GGSigningCMSBinding.maximumCMSBytes else { throw GGSigningMachOSigningError.capacity }
        var blobs: [(UInt32, Data)] = [(0, directory), (2, GGSigningEntitlementSlots.emptyRequirements)]
        if let xml { blobs.append((5, xml)) }
        if let der { blobs.append((7, der)) }
        blobs.append((0x10000, GGSigningEntitlementSlots.blob(0xfade0b01, cms)))
        let headerSize = 12 + blobs.count * 8
        let bytes = blobs.reduce(headerSize) { $0 + $1.1.count }
        guard bytes <= self.maximumSignatureBytes else { throw GGSigningMachOSigningError.capacity }
        var result = Data(capacity: bytes)
        result.ggAppendBE(UInt32(0xfade0cc0))
        result.ggAppendBE(UInt32(bytes))
        result.ggAppendBE(UInt32(blobs.count))
        var offset = headerSize
        for (slot, blob) in blobs {
            result.ggAppendBE(slot)
            result.ggAppendBE(UInt32(offset))
            offset += blob.count
        }
        for (_, blob) in blobs { result.append(blob) }
        return result
    }

    private static func replace(_ url: URL, with data: Data, cancellation: GGSigningCancellation) throws {
        try cancellation.check()
        _ = try GGSigningStorage.regularFile(url)
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    private static func aligned(_ value: UInt64, alignment: UInt64) -> UInt64 {
        return (value + alignment - 1) & ~(alignment - 1)
    }
}

private extension Data {
    func ggLE64(_ index: Int) -> UInt64 { return UInt64(self.u32(index)) | UInt64(self.u32(index + 4)) << 32 }
}
