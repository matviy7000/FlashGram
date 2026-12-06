import CryptoKit
import Foundation

enum GGSigningCodeDirectoryError: Error, Equatable {
    case malformed, unsupportedVersion, unsupportedHash, unsupportedMode, coverage, limitExceeded, readLength
    case pageHashMismatch(Int), specialSlotHashMismatch(UInt32), missingSpecialSlot(UInt32), unsealedSpecialSlot(UInt32)
}

/// Exact bytes, not parsed/re-serialized plists. Requirements and entitlements
/// include their GenericBlob header; Info.plist and CodeResources do not.
enum GGSigningCodeDirectorySpecialSlot: UInt32, CaseIterable {
    case infoPlist = 1, requirements = 2, resources = 3, xmlEntitlements = 5, derEntitlements = 7
}

/// Worker-confined, cumulative across directories/slices. Reserves BEFORE reads
/// and copies. Bounds work, not peak RSS or an untrusted signer's process.
final class GGSigningCodeDirectoryBudget {
    private var metadataRemaining: UInt64
    private var hashRemaining: UInt64

    init(metadataBytes: UInt64 = 64 * 1_024 * 1_024, hashedBytes: UInt64 = 6 * 1_024 * 1_024 * 1_024) {
        self.metadataRemaining = metadataBytes
        self.hashRemaining = hashedBytes
    }

    func reserve(metadata: UInt64, hashed: UInt64) throws {
        guard metadata <= self.metadataRemaining, hashed <= self.hashRemaining else {
            throw GGSigningCodeDirectoryError.limitExceeded
        }
        self.metadataRemaining -= metadata
        self.hashRemaining -= hashed
    }
}

struct GGSigningCodeDirectoryIntegrityEvidence {
    let version: UInt32
    let flags: UInt32
    let hashType: UInt8
    let platform: UInt8
    // Untrusted, exact UTF-8. This does not bind a bundle ID or a developer team.
    let identifier: Data
    let teamIdentifier: Data?
    let codeBytes: UInt64
    let codeSlots: Int
    let sealedSpecialSlots: Set<GGSigningCodeDirectorySpecialSlot>
    // Full underlying SHA digest; SHA256-truncated uses SHA256 here, 20 bytes in slots.
    let directoryDigest: Data
    // Digest of these exact serialized directory bytes, independent of hashType.
    // Enables detached SHA256 CMS signed-attribute binding without retaining a
    // second directory copy. A digest alone does NOT authenticate anything.
    let cmsContentSHA256: Data
    var cdhash: Data { return Data(self.directoryDigest.prefix(20)) }
}

/// Independent hash-integrity core, NOT signature validity or a full Mach-O verifier.
/// No signer library, CMS extraction, trust, revocation, resource-seal interpretation,
/// entitlement eligibility, alternate-directory selection or UI state is involved.
///
/// The owning verifier must independently derive `signedBytes` from this slice's
/// LC_CODE_SIGNATURE offset, reject uncovered data outside that range, and supply
/// every actual special-slot input (including those missing from the directory).
/// `readCode` offsets are slice-relative; its stable, owned file must not mutate.
/// A caller-supplied range alone is NOT evidence of whole-file coverage.
///
/// Format reference, not copied implementation: Apple xnu-11417.140.69,
/// osfmk/kern/cs_blobs.h (CS_CodeDirectory). Deliberately narrow canonical subset:
/// exact known versions, contiguous 4/16 KiB or unpaged hashing, no scatter,
/// pre-encrypt or linkage. Nonzero unknown special slots fail closed.
enum GGSigningCodeDirectoryIntegrity {
    static let maximumCodeBytes: UInt64 = 1 * 1_024 * 1_024 * 1_024
    static let maximumDirectoryBytes = 16 * 1_024 * 1_024
    static let maximumSpecialSlotBytes = 4 * 1_024 * 1_024
    private static let chunkBytes = 64 * 1_024

    static func verify(_ directory: Data, signedBytes: UInt64,
                       specialSlots: [GGSigningCodeDirectorySpecialSlot: Data],
                       cancellation: GGSigningCancellation, budget: GGSigningCodeDirectoryBudget,
                       readCode: (UInt64, Int) throws -> Data) throws -> GGSigningCodeDirectoryIntegrityEvidence {
        try cancellation.check()
        guard directory.count <= self.maximumDirectoryBytes, signedBytes <= self.maximumCodeBytes,
              specialSlots.values.allSatisfy({ $0.count <= self.maximumSpecialSlotBytes }) else {
            throw GGSigningCodeDirectoryError.limitExceeded
        }
        var metadata = UInt64(directory.count)
        for value in specialSlots.values { metadata += UInt64(value.count) }
        try budget.reserve(metadata: metadata, hashed: metadata + signedBytes)
        // Normalize a Data slice's indices only after the allocation budget gate.
        let data = directory.subdata(in: directory.startIndex..<directory.endIndex)
        guard data.count >= 44, data.be32(0) == 0xfade0c02, UInt64(data.be32(4)) == UInt64(data.count) else {
            throw GGSigningCodeDirectoryError.malformed
        }
        let version = data.be32(8)
        let fixed: Int
        switch version {
        case 0x20001: fixed = 44
        case 0x20100: fixed = 48
        case 0x20200: fixed = 52
        case 0x20300: fixed = 64
        case 0x20400: fixed = 88
        case 0x20500: fixed = 96
        case 0x20600: fixed = 108
        default: throw GGSigningCodeDirectoryError.unsupportedVersion
        }
        guard data.count >= fixed, data.be32(40) == 0 else { throw GGSigningCodeDirectoryError.malformed }
        if version >= 0x20100, data.be32(44) != 0 { throw GGSigningCodeDirectoryError.unsupportedMode }
        var codeLimit = UInt64(data.be32(32))
        if version >= 0x20300 {
            guard data.be32(52) == 0 else { throw GGSigningCodeDirectoryError.malformed }
            let wideLimit = data.be64(56)
            if wideLimit != 0 {
                // This bounded subset cannot accept >4 GiB files. Never silently
                // ignore the wide limit or treat two conflicting limits as valid.
                guard codeLimit == UInt64(UInt32.max), wideLimit > UInt64(UInt32.max) else {
                    throw GGSigningCodeDirectoryError.malformed
                }
                codeLimit = wideLimit
            }
        }
        guard codeLimit <= self.maximumCodeBytes else { throw GGSigningCodeDirectoryError.limitExceeded }
        guard signedBytes > 0, codeLimit == signedBytes else { throw GGSigningCodeDirectoryError.coverage }
        if version >= 0x20400 {
            let base = data.be64(64)
            let bytes = data.be64(72)
            guard base <= signedBytes, bytes <= signedBytes - base else { throw GGSigningCodeDirectoryError.malformed }
        }
        if version >= 0x20500, data.be32(92) != 0 { throw GGSigningCodeDirectoryError.unsupportedMode }
        if version >= 0x20600, !data[96..<108].allSatisfy({ $0 == 0 }) {
            throw GGSigningCodeDirectoryError.unsupportedMode
        }
        let hash = try Hash(type: data[37], size: data[36])
        if data[37] != 2 && data[37] != 3 {
            try budget.reserve(metadata: 0, hashed: UInt64(data.count))
        }
        let pageExponent = data[39]
        guard pageExponent == 0 || pageExponent == 12 || pageExponent == 14 else {
            throw GGSigningCodeDirectoryError.unsupportedMode
        }
        let pageBytes = pageExponent == 0 ? signedBytes : UInt64(1) << pageExponent
        let expectedSlots = (signedBytes - 1) / pageBytes + 1
        let codeSlots = Int(data.be32(28))
        guard UInt64(codeSlots) == expectedSlots else { throw GGSigningCodeDirectoryError.coverage }
        let specialCount = Int(data.be32(24))
        guard specialCount <= 7 else { throw GGSigningCodeDirectoryError.unsupportedMode }
        let hashOffset = Int(data.be32(16))
        let specialBytes = specialCount * hash.size
        // Counts are bounded above before multiplication. No header/string/hash
        // overlap, hidden trailing hashes or partial code-page coverage is accepted.
        guard hashOffset >= fixed + specialBytes, hashOffset <= data.count,
              codeSlots * hash.size == data.count - hashOffset else { throw GGSigningCodeDirectoryError.malformed }
        let hashStart = hashOffset - specialBytes
        let identifier = try self.string(data, offset: Int(data.be32(20)), fixed: fixed, end: hashStart)
        var team: (Data, Range<Int>)?
        if version >= 0x20200, data.be32(48) != 0 {
            let parsed = try self.string(data, offset: Int(data.be32(48)), fixed: fixed, end: hashStart)
            guard !parsed.1.overlaps(identifier.1) else { throw GGSigningCodeDirectoryError.malformed }
            team = parsed
        }
        for slot in specialSlots.keys where Int(slot.rawValue) > specialCount {
            throw GGSigningCodeDirectoryError.unsealedSpecialSlot(slot.rawValue)
        }
        var sealed = Set<GGSigningCodeDirectorySpecialSlot>()
        if specialCount > 0 {
            for number in 1...specialCount {
                try cancellation.check()
                let expected = data.subdata(in: (hashOffset - number * hash.size)..<(hashOffset - (number - 1) * hash.size))
                let absent = expected.allSatisfy({ $0 == 0 })
                guard let slot = GGSigningCodeDirectorySpecialSlot(rawValue: UInt32(number)) else {
                    guard absent else { throw GGSigningCodeDirectoryError.unsupportedMode }
                    continue
                }
                if let input = specialSlots[slot] {
                    guard !absent else { throw GGSigningCodeDirectoryError.unsealedSpecialSlot(slot.rawValue) }
                    guard Data(hash.digest(input).prefix(hash.size)) == expected else {
                        throw GGSigningCodeDirectoryError.specialSlotHashMismatch(slot.rawValue)
                    }
                    sealed.insert(slot)
                } else if !absent {
                    throw GGSigningCodeDirectoryError.missingSpecialSlot(slot.rawValue)
                }
            }
        }
        for slot in 0..<codeSlots {
            try cancellation.check()
            let offset = UInt64(slot) * pageBytes
            let length = min(pageBytes, signedBytes - offset)
            let actual = try hash.codeDigest(offset: offset, bytes: length, cancellation: cancellation, read: readCode)
            let expected = data.subdata(in: (hashOffset + slot * hash.size)..<(hashOffset + (slot + 1) * hash.size))
            guard Data(actual.prefix(hash.size)) == expected else { throw GGSigningCodeDirectoryError.pageHashMismatch(slot) }
        }
        try cancellation.check()
        let digest = hash.digest(data)
        let cmsDigest = data[37] == 2 || data[37] == 3 ? digest : Data(SHA256.hash(data: data))
        try cancellation.check()
        return GGSigningCodeDirectoryIntegrityEvidence(version: version, flags: data.be32(12), hashType: data[37],
            platform: data[38], identifier: identifier.0, teamIdentifier: team?.0, codeBytes: signedBytes,
            codeSlots: codeSlots, sealedSpecialSlots: sealed, directoryDigest: digest, cmsContentSHA256: cmsDigest)
    }

    private static func string(_ data: Data, offset: Int, fixed: Int, end: Int) throws -> (Data, Range<Int>) {
        guard offset >= fixed, offset < end else { throw GGSigningCodeDirectoryError.malformed }
        let stop = offset + min(1_025, end - offset)
        guard let terminator = data[offset..<stop].firstIndex(of: 0), terminator > offset else {
            throw GGSigningCodeDirectoryError.malformed
        }
        let bytes = data.subdata(in: offset..<terminator)
        guard String(data: bytes, encoding: .utf8) != nil else { throw GGSigningCodeDirectoryError.malformed }
        return (bytes, offset..<(terminator + 1))
    }

    private enum Hash {
        case sha1, sha256, sha256Truncated, sha384

        init(type: UInt8, size: UInt8) throws {
            switch (type, size) {
            case (1, 20): self = .sha1
            case (2, 32): self = .sha256
            case (3, 20): self = .sha256Truncated
            case (4, 48): self = .sha384
            default: throw GGSigningCodeDirectoryError.unsupportedHash
            }
        }

        var size: Int {
            switch self {
            case .sha1, .sha256Truncated: return 20
            case .sha256: return 32
            case .sha384: return 48
            }
        }

        func digest(_ data: Data) -> Data {
            switch self {
            case .sha1: return Data(Insecure.SHA1.hash(data: data))
            case .sha256, .sha256Truncated: return Data(SHA256.hash(data: data))
            case .sha384: return Data(SHA384.hash(data: data))
            }
        }

        func codeDigest(offset: UInt64, bytes: UInt64, cancellation: GGSigningCancellation,
                        read: (UInt64, Int) throws -> Data) throws -> Data {
            switch self {
            case .sha1: return try self.stream(Insecure.SHA1.self, offset: offset, bytes: bytes, cancellation: cancellation, read: read)
            case .sha256, .sha256Truncated: return try self.stream(SHA256.self, offset: offset, bytes: bytes, cancellation: cancellation, read: read)
            case .sha384: return try self.stream(SHA384.self, offset: offset, bytes: bytes, cancellation: cancellation, read: read)
            }
        }

        private func stream<H: HashFunction>(_ type: H.Type, offset: UInt64, bytes: UInt64,
                                             cancellation: GGSigningCancellation,
                                             read: (UInt64, Int) throws -> Data) throws -> Data {
            var hasher = H()
            var consumed: UInt64 = 0
            while consumed < bytes {
                try cancellation.check()
                let count = Int(min(UInt64(GGSigningCodeDirectoryIntegrity.chunkBytes), bytes - consumed))
                let chunk = try read(offset + consumed, count)
                try cancellation.check()
                guard chunk.count == count else { throw GGSigningCodeDirectoryError.readLength }
                hasher.update(data: chunk)
                consumed += UInt64(count)
            }
            return Data(hasher.finalize())
        }
    }
}
