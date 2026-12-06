import CryptoKit
import Foundation
import Security

enum GGSigningDERWriter {
    static func item(_ tag: UInt8, _ content: Data) -> Data {
        var result = Data([tag])
        if content.count < 128 {
            result.append(UInt8(content.count))
        } else {
            var length = content.count
            var bytes = [UInt8]()
            while length > 0 {
                bytes.append(UInt8(truncatingIfNeeded: length))
                length >>= 8
            }
            result.append(0x80 | UInt8(bytes.count))
            result.append(contentsOf: bytes.reversed())
        }
        result.append(content)
        return result
    }

    static func concatenate(_ elements: [Data]) -> Data {
        var result = Data()
        for element in elements { result.append(element) }
        return result
    }

    static func sequence(_ items: [Data]) -> Data { return self.item(0x30, self.concatenate(items)) }
    static func oid(_ bytes: [UInt8]) -> Data { return self.item(0x06, Data(bytes)) }
    static func sortedContent(_ items: [Data]) -> Data {
        return self.concatenate(items.sorted { $0.lexicographicallyPrecedes($1) })
    }
}

extension Data {
    mutating func ggAppendBE<T: FixedWidthInteger>(_ number: T) {
        var value = number.bigEndian
        Swift.withUnsafeBytes(of: &value) { self.append(contentsOf: $0) }
    }

    mutating func ggWriteLE<T: FixedWidthInteger>(_ number: T, at offset: Int) {
        var value = number.littleEndian
        Swift.withUnsafeBytes(of: &value) { self.replaceSubrange(offset..<(offset + $0.count), with: $0) }
    }
}

enum GGSigningEntitlementSlots {
    static let emptyRequirements = Data([0xfa, 0xde, 0x0c, 0x01, 0, 0, 0, 12, 0, 0, 0, 0])

    static func blob(_ magic: UInt32, _ data: Data) -> Data {
        var result = Data()
        result.ggAppendBE(magic)
        result.ggAppendBE(UInt32(data.count + 8))
        result.append(data)
        return result
    }

    static func xml(_ values: GGSigningEntitlements, cancellation: GGSigningCancellation) throws -> Data {
        try cancellation.check()
        let content = try PropertyListSerialization.data(fromPropertyList: values.propertyList, format: .xml, options: 0)
        return self.blob(0xfade7171, content)
    }

    static func der(_ entitlements: GGSigningEntitlements, cancellation: GGSigningCancellation) throws -> Data {
        let der = GGSigningDERWriter.self
        let rows = try entitlements.values.keys.sorted().map { key -> Data in
            try cancellation.check()
            let value: Data
            switch entitlements.values[key]! {
            case let .boolean(enabled): value = der.item(0x01, Data([enabled ? 0xff : 0x00]))
            case let .string(string): value = der.item(0x0c, Data(string.utf8))
            case let .strings(strings): value = der.sequence(strings.map { der.item(0x0c, Data($0.utf8)) })
            }
            return der.sequence([der.item(0x0c, Data(key.utf8)), value])
        }
        return self.blob(0xfade7172, der.item(0x70, Data([0x02, 0x01, 0x01]) + der.item(0xb0, der.concatenate(rows))))
    }
}

struct GGSigningCodeDirectoryInput {
    let identifier: String
    let teamIdentifier: String
    let code: Data
    let specialSlots: [GGSigningCodeDirectorySpecialSlot: Data]
    let executableSegmentLimit: UInt64
    let executableSegmentFlags: UInt64
}

enum GGSigningCodeDirectoryBuilder {
    static func build(_ input: GGSigningCodeDirectoryInput, cancellation: GGSigningCancellation) throws -> Data {
        try cancellation.check()
        let identifier = Data(input.identifier.utf8)
        let team = Data(input.teamIdentifier.utf8)
        let signedBytes = input.code.count
        guard !identifier.isEmpty, identifier.count <= 1024, !identifier.contains(0),
              !team.isEmpty, team.count <= 128, !team.contains(0), signedBytes > 0,
              UInt64(signedBytes) <= GGSigningCodeDirectoryIntegrity.maximumCodeBytes,
              input.executableSegmentLimit <= UInt64(signedBytes),
              input.specialSlots.values.allSatisfy({ $0.count <= GGSigningCodeDirectoryIntegrity.maximumSpecialSlotBytes }) else {
            throw GGSigningCodeDirectoryError.limitExceeded
        }
        let fixed = 88
        let pageSize = 4096
        let codeSlots = (signedBytes - 1) / pageSize + 1
        let specialCount = Int(input.specialSlots.keys.map(\.rawValue).max() ?? 0)
        let teamOffset = fixed + identifier.count + 1
        let hashesOffset = teamOffset + team.count + 1 + specialCount * 32
        let length = hashesOffset + codeSlots * 32
        guard length <= GGSigningCodeDirectoryIntegrity.maximumDirectoryBytes else { throw GGSigningCodeDirectoryError.limitExceeded }
        var output = Data(capacity: length)
        for value in [UInt32(0xfade0c02), UInt32(length), 0x20400, 0, UInt32(hashesOffset), UInt32(fixed),
                      UInt32(specialCount), UInt32(codeSlots), UInt32(signedBytes)] {
            output.ggAppendBE(value)
        }
        output.append(contentsOf: [32, 2, 0, 12])
        for value in [UInt32(0), 0, UInt32(teamOffset), 0] { output.ggAppendBE(value) }
        for value in [UInt64(0), 0, input.executableSegmentLimit, input.executableSegmentFlags] { output.ggAppendBE(value) }
        output.append(identifier)
        output.append(0)
        output.append(team)
        output.append(0)
        if specialCount > 0 {
            for number in stride(from: specialCount, through: 1, by: -1) {
                if let slot = GGSigningCodeDirectorySpecialSlot(rawValue: UInt32(number)), let value = input.specialSlots[slot] {
                    output.append(contentsOf: SHA256.hash(data: value))
                } else {
                    output.append(Data(repeating: 0, count: 32))
                }
            }
        }
        for offset in stride(from: 0, to: signedBytes, by: pageSize) {
            try cancellation.check()
            let start = input.code.startIndex + offset
            output.append(contentsOf: SHA256.hash(data: input.code[start..<(start + min(pageSize, signedBytes - offset))]))
        }
        return output
    }
}

enum GGSigningDetachedCMS {
    static func encode(primaryDirectory: Data, identity: GGSigningPreparedIdentity,
                       cancellation: GGSigningCancellation) throws -> Data {
        try cancellation.check()
        let oid = GGSigningCMSBinding.OID.self
        let der = GGSigningDERWriter.self
        let leaf = SecCertificateCopyData(identity.certificate) as Data
        let signer = try GGSigningCMSBinding.signerIdentifier(for: leaf, cancellation: cancellation)
        let signingIdentity = der.sequence([signer.issuer, der.item(0x02, signer.serial)])
        let digest = Data(SHA256.hash(data: primaryDirectory))
        let agility = try PropertyListSerialization.data(fromPropertyList: ["cdhashes": [Data(digest.prefix(20))]], format: .xml, options: 0)
        let sha256 = der.sequence([der.oid(oid.sha256), Data([5, 0])])
        let attributes = der.sortedContent([
            der.sequence([der.oid(oid.contentType), der.item(0x31, der.oid(oid.data))]),
            der.sequence([der.oid(oid.messageDigest), der.item(0x31, der.item(0x04, digest))]),
            der.sequence([der.oid(oid.agilityV1), der.item(0x31, der.item(0x04, agility))]),
            der.sequence([der.oid(oid.agilityV2), der.item(0x31, der.sequence([der.oid(oid.sha256), der.item(0x04, digest)]))]),
        ])
        let algorithm: SecKeyAlgorithm
        let signatureAlgorithm: Data
        switch identity.info.keyType {
        case .rsa:
            algorithm = .rsaSignatureMessagePKCS1v15SHA256
            signatureAlgorithm = der.sequence([der.oid(oid.rsa), Data([5, 0])])
        case .ec:
            algorithm = .ecdsaSignatureMessageX962SHA256
            signatureAlgorithm = der.sequence([der.oid(oid.ecdsaSHA256)])
        }
        var error: Unmanaged<CFError>?
        defer { _ = error?.takeRetainedValue() }
        guard SecKeyIsAlgorithmSupported(identity.privateKey, .sign, algorithm),
              let signature = SecKeyCreateSignature(identity.privateKey, algorithm, der.item(0x31, attributes) as CFData, &error) as Data? else {
            throw GGSigningCMSBindingError.invalidSignature
        }
        let certificates = Array(Set([leaf] + identity.chain))
        guard certificates.count <= 8 else { throw GGSigningCMSBindingError.limit }
        let version = Data([2, 1, 1])
        let signerInfo = der.sequence([version, signingIdentity, sha256, der.item(0xa0, attributes),
                                       signatureAlgorithm, der.item(0x04, signature)])
        let signedData = der.sequence([version, der.item(0x31, sha256), der.sequence([der.oid(oid.data)]),
                                        der.item(0xa0, der.sortedContent(certificates)), der.item(0x31, signerInfo)])
        try cancellation.check()
        return der.sequence([der.oid(oid.signedData), der.item(0xa0, signedData)])
    }
}
