import Foundation

struct GGSigningArchiveLimits {
    var archiveBytes: UInt64 = 2 * 1_024 * 1_024 * 1_024
    var expandedBytes: UInt64 = 6 * 1_024 * 1_024 * 1_024
    var entryBytes: UInt64 = 1 * 1_024 * 1_024 * 1_024
    var entryCount: Int = 60_000
    var metadataBytes: UInt64 = 4 * 1_024 * 1_024
    var inventoryBytes: UInt64 = 32 * 1_024 * 1_024
    var reserveBytes: UInt64 = 128 * 1_024 * 1_024
}

/// Worker-confined, shared across every bundle/slice in one import. Per-file limits alone
/// allow hundreds of individually small plists/signature inventories to accumulate.
/// This limits input bytes before decoding, not Foundation's measured peak allocation.
final class GGSigningMetadataBudget {
    private var remaining: UInt64

    init(bytes: UInt64) {
        self.remaining = bytes
    }

    func reserve(_ bytes: UInt64) throws {
        guard bytes <= self.remaining else { throw GGSigningError.archiveLimit }
        self.remaining -= bytes
    }
}

struct GGSigningZIPEntry {
    let path: String
    let directory: Bool
    let compressedBytes: UInt64
    let expandedBytes: UInt64
    let crc32: UInt32
    let localOffset: UInt64
    let endOffset: UInt64
}

enum GGSigningArchivePolicy {
    static func pathKey(_ path: String, directory: Bool) throws -> String {
        guard !path.isEmpty, path.utf8.count <= 1_024,
              !path.contains("\\"), !path.contains(":"),
              !path.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
            throw GGSigningError.unsafePath
        }
        let trimmed = directory && path.hasSuffix("/") ? String(path.dropLast()) : path
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count <= 32, !parts.isEmpty,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw GGSigningError.unsafePath
        }
        return trimmed.precomposedStringWithCanonicalMapping.lowercased()
    }

    static func validatePaths(_ entries: [GGSigningZIPEntry]) throws {
        var paths: [String: Bool] = [:]
        for entry in entries {
            let key = try self.pathKey(entry.path, directory: entry.directory)
            guard paths.updateValue(entry.directory, forKey: key) == nil else {
                throw GGSigningError.duplicatePath
            }
        }
        for key in paths.keys {
            var parts = key.split(separator: "/")
            while parts.count > 1 {
                parts.removeLast()
                if paths[parts.joined(separator: "/")] == false { throw GGSigningError.unsafePath }
            }
        }
    }
}

/// Bounds-check ZIP's central and local headers BEFORE passing it to a decompressor.
/// ZIP64, split archives, encryption and symlinks are deliberately unsupported in this milestone.
/// Iteration in ZIPFoundation can end early on malformed input; this independent count catches it.
enum GGSigningZIPPreflight {
    static func read(url: URL, limits: GGSigningArchiveLimits, cancellation: GGSigningCancellation) throws -> [GGSigningZIPEntry] {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        guard size >= 22, size <= limits.archiveBytes else { throw GGSigningError.archiveLimit }
        let tailSize = Int(min(size, 65_557))
        let tailStart = size - UInt64(tailSize)
        let tail = try self.read(file, at: tailStart, count: tailSize)
        var endIndex: Int?
        for i in stride(from: tail.count - 22, through: 0, by: -1) {
            if tail.u32(i) == 0x06054b50 && i + 22 + Int(tail.u16(i + 20)) == tail.count {
                endIndex = i
                break
            }
        }
        guard let endIndex else { throw GGSigningError.invalidArchive }
        let count = Int(tail.u16(endIndex + 10))
        let centralBytes = UInt64(tail.u32(endIndex + 12))
        let centralStart = UInt64(tail.u32(endIndex + 16))
        guard tail.u16(endIndex + 4) == 0, tail.u16(endIndex + 6) == 0,
              tail.u16(endIndex + 8) == UInt16(count), count != 65_535,
              centralBytes != UInt64(UInt32.max), centralStart != UInt64(UInt32.max) else {
            throw GGSigningError.unsupportedArchive
        }
        guard count > 0, count <= limits.entryCount, centralBytes <= 64 * 1_024 * 1_024,
              centralStart + centralBytes == tailStart + UInt64(endIndex) else {
            throw GGSigningError.invalidArchive
        }
        var offset = centralStart
        var expanded: UInt64 = 0
        var result: [GGSigningZIPEntry] = []
        for _ in 0..<count {
            try cancellation.check()
            guard offset + 46 <= centralStart + centralBytes else { throw GGSigningError.invalidArchive }
            let header = try self.read(file, at: offset, count: 46)
            guard header.u32(0) == 0x02014b50 else { throw GGSigningError.invalidArchive }
            let flags = header.u16(8)
            let method = header.u16(10)
            let crc = header.u32(16)
            let compressed = UInt64(header.u32(20))
            let uncompressed = UInt64(header.u32(24))
            let nameLength = Int(header.u16(28))
            let extraLength = Int(header.u16(30))
            let commentLength = Int(header.u16(32))
            let localOffset = UInt64(header.u32(42))
            // Only deflate's compression bits, data descriptor and UTF-8 are accepted.
            guard flags & ~UInt16(0x080e) == 0, method == 0 || method == 8,
                  header.u16(34) == 0, compressed != UInt64(UInt32.max),
                  uncompressed != UInt64(UInt32.max), localOffset != UInt64(UInt32.max) else {
                throw GGSigningError.unsupportedArchive
            }
            let variableSize = nameLength + extraLength + commentLength
            guard nameLength > 0, nameLength <= 1_024,
                  offset + 46 + UInt64(variableSize) <= centralStart + centralBytes else {
                throw GGSigningError.invalidArchive
            }
            let nameData = try self.read(file, at: offset + 46, count: nameLength)
            guard let path = String(data: nameData, encoding: .utf8) else { throw GGSigningError.unsafePath }
            let directory = path.hasSuffix("/")
            _ = try GGSigningArchivePolicy.pathKey(path, directory: directory)
            let unixType = (header.u32(38) >> 16) & 0xf000
            guard unixType == 0 || unixType == 0x8000 || unixType == 0x4000,
                  unixType != 0x4000 || directory,
                  unixType != 0x8000 || !directory else { throw GGSigningError.unsafePath }
            guard uncompressed <= limits.entryBytes,
                  uncompressed <= limits.expandedBytes - expanded,
                  !directory || (uncompressed == 0 && compressed == 0 && crc == 0),
                  method != 0 || compressed == uncompressed else { throw GGSigningError.archiveLimit }
            expanded += uncompressed
            guard localOffset + 30 <= centralStart else { throw GGSigningError.invalidArchive }
            let local = try self.read(file, at: localOffset, count: 30)
            let localName = Int(local.u16(26))
            let dataStart = localOffset + 30 + UInt64(localName) + UInt64(local.u16(28))
            guard local.u32(0) == 0x04034b50, local.u16(6) == flags, local.u16(8) == method,
                  localName == nameLength, dataStart + compressed <= centralStart,
                  try self.read(file, at: localOffset + 30, count: localName) == nameData else {
                throw GGSigningError.invalidArchive
            }
            var end = dataStart + compressed
            if flags & 8 != 0 {
                guard end + 12 <= centralStart else { throw GGSigningError.invalidArchive }
                let first = try self.read(file, at: end, count: 4)
                let signed = first.u32(0) == 0x08074b50
                let descriptorLength = signed ? 16 : 12
                guard end + UInt64(descriptorLength) <= centralStart else { throw GGSigningError.invalidArchive }
                let descriptor = try self.read(file, at: end, count: descriptorLength)
                let base = signed ? 4 : 0
                guard descriptor.u32(base) == crc,
                      UInt64(descriptor.u32(base + 4)) == compressed,
                      UInt64(descriptor.u32(base + 8)) == uncompressed else { throw GGSigningError.invalidArchive }
                end += UInt64(descriptorLength)
            } else {
                guard local.u32(14) == crc, UInt64(local.u32(18)) == compressed,
                      UInt64(local.u32(22)) == uncompressed else { throw GGSigningError.invalidArchive }
            }
            result.append(GGSigningZIPEntry(path: path, directory: directory, compressedBytes: compressed,
                                           expandedBytes: uncompressed, crc32: crc, localOffset: localOffset, endOffset: end))
            offset += 46 + UInt64(variableSize)
        }
        guard offset == centralStart + centralBytes else { throw GGSigningError.invalidArchive }
        let ordered = result.sorted(by: { $0.localOffset < $1.localOffset })
        for i in 1..<ordered.count {
            guard ordered[i - 1].endOffset <= ordered[i].localOffset else { throw GGSigningError.invalidArchive }
        }
        try GGSigningArchivePolicy.validatePaths(result)
        return result
    }

    static func read(_ file: FileHandle, at offset: UInt64, count: Int) throws -> Data {
        try file.seek(toOffset: offset)
        guard let data = try file.read(upToCount: count), data.count == count else {
            throw GGSigningError.invalidArchive
        }
        return data
    }
}

// All callers bounds-check before using these byte readers. Never load misaligned native integers.
extension Data {
    func u16(_ i: Int) -> UInt16 { UInt16(self[i]) | UInt16(self[i + 1]) << 8 }
    func u32(_ i: Int) -> UInt32 { UInt32(self.u16(i)) | UInt32(self.u16(i + 2)) << 16 }
    func be32(_ i: Int) -> UInt32 {
        UInt32(self[i]) << 24 | UInt32(self[i + 1]) << 16 | UInt32(self[i + 2]) << 8 | UInt32(self[i + 3])
    }
    func be64(_ i: Int) -> UInt64 { UInt64(self.be32(i)) << 32 | UInt64(self.be32(i + 4)) }
}
