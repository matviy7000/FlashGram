import CryptoKit
import Foundation
import Security

enum GGSigningCMSBindingError: Error, Equatable {
    case missingCMS, malformed, limit, unsupportedMode, unsupportedAlgorithm
    case missingSigner, ambiguousSigner, invalidCertificate, invalidSignature
    case contentBinding, directoryBinding, inconsistentSigners
}

struct GGSigningCMSBindingEvidence {
    enum Algorithm: Equatable { case rsaPKCS1SHA256, ecdsaSHA256, rsaPKCS1SHA1 }
    struct Slice {
        let offset: UInt64
        let boundSlots: [UInt32]
        let algorithm: Algorithm
        let signerCertificateDER: Data
        let signerCertificateSHA256: Data
        // Embedded candidates, NOT an authenticated/Apple-trusted chain. The CMS
        // certificate set itself is not covered by the signed attributes.
        let certificateCandidatesDER: [Data]
        let cmsSHA256: Data
        let hasHashAgilityV1: Bool
        let hasHashAgilityV2: Bool
    }
    let slices: [Slice]
}

/// Independent detached CMS cryptographic binding via public Security/SecKey.
/// Consumes hash evidence from the SAME immutable workspace, never signer claims.
/// NOT full code validity: no Apple anchor/purpose/Team ID/profile eligibility,
/// certificate dates/revocation, timestamp trust, resource rules or install result.
/// No Keychain lookup, credentials, network, private API, signer library or UI state.
///
/// Narrow canonical subset: SignedData v1, one issuer+serial signer, SHA256 signed
/// attributes, RSA PKCS#1 v1.5 or ECDSA; no encapsulated content, CRLs, unsigned
/// attributes, unknown signed attributes, BER or fallback. Alternates REQUIRE v2
/// full-digest agility; optional v1 XML must also match every cdhash in hashType
/// order. SHA256 and SHA256-truncated cannot share one v2 OID, so that ambiguous
/// combination fails closed. Unsupported is NOT proof of an invalid Apple IPA.
/// Format references only: RFC 5652 §§5.3–5.6; Apple Security cmssiginfo.c's
/// AgileHash schema and StaticCode.cpp's primary/v1/v2 comparisons.
enum GGSigningCMSBinding {
    static let maximumCMSBytes = 1 * 1_024 * 1_024
    private static let maximumCertificateBytes = 64 * 1_024
    private static let maximumAttributeBytes = 16 * 1_024

    static func verify(_ hashes: GGSigningMachOHashEvidence, cancellation: GGSigningCancellation,
                       budget: GGSigningCodeDirectoryBudget = GGSigningCodeDirectoryBudget()) throws -> GGSigningCMSBindingEvidence {
        try cancellation.check()
        guard !hashes.slices.isEmpty, hashes.slices.count <= 16 else { throw GGSigningCMSBindingError.malformed }
        var result: [GGSigningCMSBindingEvidence.Slice] = []
        for slice in hashes.slices {
            try cancellation.check()
            guard let cms = slice.cms, !cms.isEmpty else { throw GGSigningCMSBindingError.missingCMS }
            let directories = slice.directories.sorted { $0.slot < $1.slot }
            guard !directories.isEmpty, directories.count <= 6, directories[0].slot == 0,
                  Set(directories.map { $0.slot }).count == directories.count,
                  Set(directories.map { $0.integrity.hashType }).count == directories.count,
                  directories.allSatisfy({ $0.integrity.cmsContentSHA256.count == 32 && $0.integrity.flags & 2 == 0 }) else {
                throw GGSigningCMSBindingError.unsupportedMode
            }
            for (index, directory) in directories.dropFirst().enumerated() {
                guard directory.slot == 0x1000 + UInt32(index) else { throw GGSigningCMSBindingError.unsupportedMode }
            }
            let reader = try GGSigningCMSDER(cms, cancellation: cancellation, budget: budget)
            let parsed = try self.parse(reader)
            guard parsed.attributes.contentDigest == directories[0].integrity.cmsContentSHA256 else {
                throw GGSigningCMSBindingError.contentBinding
            }
            try self.verifySignature(parsed, cancellation: cancellation, budget: budget)
            try self.bindDirectories(parsed.attributes, directories: directories, cancellation: cancellation, budget: budget)
            try budget.reserve(metadata: 0, hashed: UInt64(parsed.signer.data.count + cms.count))
            let fingerprint = Data(SHA256.hash(data: parsed.signer.data))
            if let first = result.first, first.signerCertificateDER != parsed.signer.data {
                throw GGSigningCMSBindingError.inconsistentSigners
            }
            result.append(GGSigningCMSBindingEvidence.Slice(offset: slice.offset, boundSlots: directories.map { $0.slot },
                algorithm: parsed.algorithm, signerCertificateDER: parsed.signer.data, signerCertificateSHA256: fingerprint,
                certificateCandidatesDER: parsed.certificates.map { $0.data }, cmsSHA256: Data(SHA256.hash(data: cms)),
                hasHashAgilityV1: parsed.attributes.v1 != nil, hasHashAgilityV2: parsed.attributes.v2 != nil))
        }
        try cancellation.check()
        return GGSigningCMSBindingEvidence(slices: result)
    }

    private struct Certificate {
        let data: Data
        let issuer: Data
        let serial: Data
        let certificate: SecCertificate
    }
    private struct Attributes {
        let signedBytes: Data
        let contentDigest: Data
        let v1: Data?
        let v2: [UInt8: Data]?
    }
    private enum Digest: Equatable {
        case sha1, sha256

        var byteCount: Int { self == .sha1 ? 20 : 32 }

        func hash(_ data: Data) -> Data {
            switch self {
            case .sha1: return Data(Insecure.SHA1.hash(data: data))
            case .sha256: return Data(SHA256.hash(data: data))
            }
        }
    }
    private struct Parsed {
        let attributes: Attributes
        let signature: Data
        let algorithm: GGSigningCMSBindingEvidence.Algorithm
        let signer: Certificate
        let certificates: [Certificate]
    }

    static func signerIdentifier(for certificateDER: Data, cancellation: GGSigningCancellation) throws -> (issuer: Data, serial: Data) {
        let reader = try GGSigningCMSDER(certificateDER, cancellation: cancellation, budget: GGSigningCodeDirectoryBudget())
        let certificate = try self.certificate(reader, reader.root())
        return (certificate.issuer, certificate.serial)
    }

    static func verifyProvisioningContent(_ data: Data, cancellation: GGSigningCancellation) throws -> (leaf: SecCertificate, candidates: [SecCertificate]) {
        let budget = GGSigningCodeDirectoryBudget()
        let reader = try GGSigningCMSDER(data, cancellation: cancellation, budget: budget, maximumBytes: 4 * 1024 * 1024)
        let parsed = try self.parse(reader, includesProvisioningContent: true)
        try self.verifySignature(parsed, cancellation: cancellation, budget: budget)
        return (parsed.signer.certificate, parsed.certificates.map(\.certificate))
    }

    private static func fields(_ reader: GGSigningCMSDER, _ node: GGSigningCMSDER.Node,
                               tag: UInt8 = 0x30, maximum: Int, sorted: Bool = false) throws -> [GGSigningCMSDER.Node] {
        guard node.tag == tag else { throw GGSigningCMSBindingError.malformed }
        return try reader.children(node, maximum: maximum, sorted: sorted)
    }

    private static func parse(_ reader: GGSigningCMSDER, includesProvisioningContent: Bool = false) throws -> Parsed {
        let outer = try self.fields(reader, reader.root(), maximum: 2)
        guard outer.count == 2, reader.equals(outer[0], tag: 0x06, bytes: OID.signedData) else {
            throw GGSigningCMSBindingError.malformed
        }
        let wrapper = try self.fields(reader, outer[1], tag: 0xa0, maximum: 1)
        guard wrapper.count == 1 else { throw GGSigningCMSBindingError.malformed }
        let signed = try self.fields(reader, wrapper[0], maximum: 6)
        guard signed.count == 5, reader.equals(signed[0], tag: 0x02, bytes: [1]) else {
            throw GGSigningCMSBindingError.unsupportedMode
        }
        let digests = try self.fields(reader, signed[1], tag: 0x31, maximum: 1, sorted: true)
        guard digests.count == 1 else { throw GGSigningCMSBindingError.unsupportedAlgorithm }
        // Apple's attached provisioning profiles still use RSA/SHA-1. Detached
        // executable signatures continue to require SHA-256.
        let digestType = try self.digestAlgorithm(reader, digests[0], allowsProfileSHA1: includesProvisioningContent)
        let encapsulated = try self.fields(reader, signed[2], maximum: 2)
        guard encapsulated.count == (includesProvisioningContent ? 2 : 1), reader.equals(encapsulated[0], tag: 0x06, bytes: OID.data) else {
            throw GGSigningCMSBindingError.unsupportedMode
        }
        var digest: Data?
        if includesProvisioningContent {
            let payload = try self.fields(reader, encapsulated[1], tag: 0xa0, maximum: 1)
            guard payload.count == 1 else { throw GGSigningCMSBindingError.malformed }
            digest = digestType.hash(try reader.content(payload[0], tag: 0x04))
        }
        let certificateNodes = try self.fields(reader, signed[3], tag: 0xa0, maximum: 8, sorted: true)
        guard !certificateNodes.isEmpty else { throw GGSigningCMSBindingError.missingSigner }
        let certificates = try certificateNodes.map { try self.certificate(reader, $0) }
        let signerNodes = try self.fields(reader, signed[4], tag: 0x31, maximum: 2, sorted: true)
        guard signerNodes.count == 1 else { throw GGSigningCMSBindingError.unsupportedMode }
        let signer = try self.fields(reader, signerNodes[0], maximum: 7)
        guard signer.count == 6, reader.equals(signer[0], tag: 0x02, bytes: [1]) else {
            throw GGSigningCMSBindingError.unsupportedMode
        }
        let identity = try self.fields(reader, signer[1], maximum: 2)
        guard identity.count == 2, identity[0].tag == 0x30 else { throw GGSigningCMSBindingError.unsupportedMode }
        let issuer = try reader.copy(identity[0].encoded)
        let serial = try reader.positiveInteger(identity[1], maximumBytes: 21)
        let matching = certificates.filter { $0.issuer == issuer && $0.serial == serial }
        guard matching.count == 1 else {
            throw matching.isEmpty ? GGSigningCMSBindingError.missingSigner : GGSigningCMSBindingError.ambiguousSigner
        }
        guard try self.digestAlgorithm(reader, signer[2], allowsProfileSHA1: includesProvisioningContent) == digestType else {
            throw GGSigningCMSBindingError.unsupportedAlgorithm
        }
        let algorithm = try self.signatureAlgorithm(reader, signer[4], digest: digestType)
        let attributes = try self.attributes(reader, signer[3], allowsProfileAttributes: includesProvisioningContent,
                                             digestType: digestType, signature: algorithm)
        if let digest, digest != attributes.contentDigest { throw GGSigningCMSBindingError.contentBinding }
        guard signer[5].content.count <= 1_024 else { throw GGSigningCMSBindingError.limit }
        let signature = try reader.content(signer[5], tag: 0x04)
        guard !signature.isEmpty else { throw GGSigningCMSBindingError.invalidSignature }
        return Parsed(attributes: attributes, signature: signature, algorithm: algorithm,
            signer: matching[0], certificates: certificates)
    }

    private static func digestAlgorithm(_ reader: GGSigningCMSDER, _ node: GGSigningCMSDER.Node, allowsProfileSHA1: Bool) throws -> Digest {
        let fields = try self.fields(reader, node, maximum: 2)
        guard !fields.isEmpty,
              fields.count == 1 || reader.equals(fields[1], tag: 0x05, bytes: []) else {
            throw GGSigningCMSBindingError.unsupportedAlgorithm
        }
        if reader.equals(fields[0], tag: 0x06, bytes: OID.sha256) { return .sha256 }
        if allowsProfileSHA1, reader.equals(fields[0], tag: 0x06, bytes: OID.sha1) { return .sha1 }
        throw GGSigningCMSBindingError.unsupportedAlgorithm
    }

    private static func signatureAlgorithm(_ reader: GGSigningCMSDER, _ node: GGSigningCMSDER.Node, digest: Digest, tag: UInt8 = 0x30) throws -> GGSigningCMSBindingEvidence.Algorithm {
        let fields = try self.fields(reader, node, tag: tag, maximum: 2)
        guard !fields.isEmpty else { throw GGSigningCMSBindingError.unsupportedAlgorithm }
        let rsaDigestOID = digest == .sha1 ? OID.rsaSHA1 : OID.rsaSHA256
        if reader.equals(fields[0], tag: 0x06, bytes: OID.rsa) || reader.equals(fields[0], tag: 0x06, bytes: rsaDigestOID) {
            guard fields.count == 1 || reader.equals(fields[1], tag: 0x05, bytes: []) else {
                throw GGSigningCMSBindingError.unsupportedAlgorithm
            }
            return digest == .sha1 ? .rsaPKCS1SHA1 : .rsaPKCS1SHA256
        }
        guard digest == .sha256, fields.count == 1, reader.equals(fields[0], tag: 0x06, bytes: OID.ecdsaSHA256) else {
            throw GGSigningCMSBindingError.unsupportedAlgorithm
        }
        return .ecdsaSHA256
    }

    private static func certificate(_ reader: GGSigningCMSDER, _ node: GGSigningCMSDER.Node) throws -> Certificate {
        guard node.encoded.count <= self.maximumCertificateBytes else { throw GGSigningCMSBindingError.limit }
        let fields = try self.fields(reader, node, maximum: 3)
        guard fields.count == 3, fields[1].tag == 0x30, fields[2].tag == 0x03 else {
            throw GGSigningCMSBindingError.invalidCertificate
        }
        let tbs = try self.fields(reader, fields[0], maximum: 10)
        guard tbs.count >= 6 else { throw GGSigningCMSBindingError.invalidCertificate }
        var start = 0
        if tbs[0].tag == 0xa0 {
            let version = try self.fields(reader, tbs[0], tag: 0xa0, maximum: 1)
            guard version.count == 1, reader.equals(version[0], tag: 0x02, bytes: [2]), tbs.count >= 7 else {
                throw GGSigningCMSBindingError.unsupportedMode
            }
            start = 1
        }
        let serial = try reader.positiveInteger(tbs[start], maximumBytes: 21)
        guard tbs[start + 1].tag == 0x30, tbs[start + 2].tag == 0x30 else { throw GGSigningCMSBindingError.invalidCertificate }
        let issuer = try reader.copy(tbs[start + 2].encoded)
        let data = try reader.copy(node.encoded)
        guard let certificate = SecCertificateCreateWithData(nil, data as CFData) else {
            throw GGSigningCMSBindingError.invalidCertificate
        }
        return Certificate(data: data, issuer: issuer, serial: serial, certificate: certificate)
    }

    private static func attributes(_ reader: GGSigningCMSDER, _ node: GGSigningCMSDER.Node,
                                   allowsProfileAttributes: Bool, digestType: Digest,
                                   signature: GGSigningCMSBindingEvidence.Algorithm) throws -> Attributes {
        guard node.encoded.count <= self.maximumAttributeBytes else { throw GGSigningCMSBindingError.limit }
        let attributes = try self.fields(reader, node, tag: 0xa0, maximum: 16, sorted: true)
        var seen = Set<Data>()
        var digest: Data?
        var hasContentType = false
        var v1: Data?
        var v2: [UInt8: Data]?
        for attribute in attributes {
            let fields = try self.fields(reader, attribute, maximum: 2)
            guard fields.count == 2, fields[0].content.count <= 32,
                  seen.insert(try reader.content(fields[0], tag: 0x06)).inserted else { throw GGSigningCMSBindingError.malformed }
            let values = try self.fields(reader, fields[1], tag: 0x31, maximum: 6, sorted: true)
            guard !values.isEmpty else { throw GGSigningCMSBindingError.malformed }
            if reader.equals(fields[0], tag: 0x06, bytes: OID.agilityV2) {
                v2 = try self.agilityV2(reader, values)
                continue
            }
            if allowsProfileAttributes, reader.equals(fields[0], tag: 0x06, bytes: OID.smimeCapabilities) { continue }
            guard values.count == 1 else { throw GGSigningCMSBindingError.malformed }
            if allowsProfileAttributes, reader.equals(fields[0], tag: 0x06, bytes: OID.cmsAlgorithmProtect) {
                let protected = try self.fields(reader, values[0], maximum: 2)
                guard protected.count == 2,
                      try self.digestAlgorithm(reader, protected[0], allowsProfileSHA1: true) == digestType,
                      try self.signatureAlgorithm(reader, protected[1], digest: digestType, tag: 0xa1) == signature else {
                    throw GGSigningCMSBindingError.unsupportedAlgorithm
                }
            } else if reader.equals(fields[0], tag: 0x06, bytes: OID.contentType) {
                guard reader.equals(values[0], tag: 0x06, bytes: OID.data) else { throw GGSigningCMSBindingError.contentBinding }
                hasContentType = true
            } else if reader.equals(fields[0], tag: 0x06, bytes: OID.messageDigest) {
                let bytes = try reader.content(values[0], tag: 0x04)
                guard bytes.count == digestType.byteCount else { throw GGSigningCMSBindingError.contentBinding }
                digest = bytes
            } else if reader.equals(fields[0], tag: 0x06, bytes: OID.agilityV1) {
                v1 = try reader.content(values[0], tag: 0x04)
            } else if reader.equals(fields[0], tag: 0x06, bytes: OID.signingTime) {
                let value = values[0]
                let length = value.tag == 0x17 ? 13 : (value.tag == 0x18 ? 15 : 0)
                guard length > 0, value.content.count == length,
                      reader.data[value.content.upperBound - 1] == 0x5a,
                      reader.data[value.content.lowerBound..<(value.content.upperBound - 1)].allSatisfy({ (48...57).contains($0) }) else {
                    throw GGSigningCMSBindingError.malformed
                }
                // Signer-asserted time, NOT a TSA timestamp; never use it to
                // change certificate verification time or suppress expiry.
            } else { throw GGSigningCMSBindingError.unsupportedMode }
        }
        guard hasContentType, let digest else { throw GGSigningCMSBindingError.contentBinding }
        var encoded = try reader.copy(node.encoded)
        // RFC 5652: signature input is DER SET OF, NOT the [0] implicit tag.
        // Keep the exact original length and ordered attribute bytes unchanged.
        encoded[0] = 0x31
        return Attributes(signedBytes: encoded, contentDigest: digest, v1: v1, v2: v2)
    }

    private static func agilityV2(_ reader: GGSigningCMSDER, _ nodes: [GGSigningCMSDER.Node]) throws -> [UInt8: Data] {
        var result: [UInt8: Data] = [:]
        for node in nodes {
            let fields = try self.fields(reader, node, maximum: 2)
            guard fields.count == 2 else { throw GGSigningCMSBindingError.malformed }
            let type: UInt8
            let size: Int
            if reader.equals(fields[0], tag: 0x06, bytes: OID.sha1) { type = 1; size = 20 }
            else if reader.equals(fields[0], tag: 0x06, bytes: OID.sha256) { type = 2; size = 32 }
            else if reader.equals(fields[0], tag: 0x06, bytes: OID.sha384) { type = 4; size = 48 }
            else { throw GGSigningCMSBindingError.unsupportedAlgorithm }
            let digest = try reader.content(fields[1], tag: 0x04)
            guard digest.count == size, result[type] == nil else { throw GGSigningCMSBindingError.directoryBinding }
            result[type] = digest
        }
        return result
    }

    private static func verifySignature(_ parsed: Parsed, cancellation: GGSigningCancellation,
                                        budget: GGSigningCodeDirectoryBudget) throws {
        try cancellation.check()
        // SecCertificateCopyKey is macOS 10.14/iOS 12; fail closed on older hosts
        // rather than relying on a test target's deployment minimum.
        guard #available(iOS 12.0, macOS 10.14, *) else { throw GGSigningCMSBindingError.unsupportedMode }
        guard let key = SecCertificateCopyKey(parsed.signer.certificate),
              let attributes = SecKeyCopyAttributes(key) as? [String: Any],
              let type = attributes[kSecAttrKeyType as String] as? String,
              let bits = attributes[kSecAttrKeySizeInBits as String] as? Int else { throw GGSigningCMSBindingError.invalidCertificate }
        let algorithm: SecKeyAlgorithm
        switch parsed.algorithm {
        case .rsaPKCS1SHA256, .rsaPKCS1SHA1:
            guard type == (kSecAttrKeyTypeRSA as String), bits >= 2_048, bits <= 8_192, bits % 8 == 0,
                  parsed.signature.count == bits / 8 else { throw GGSigningCMSBindingError.unsupportedAlgorithm }
            algorithm = parsed.algorithm == .rsaPKCS1SHA1 ? .rsaSignatureMessagePKCS1v15SHA1 : .rsaSignatureMessagePKCS1v15SHA256
        case .ecdsaSHA256:
            guard type == (kSecAttrKeyTypeECSECPrimeRandom as String), [256, 384, 521].contains(bits) else {
                throw GGSigningCMSBindingError.unsupportedAlgorithm
            }
            let reader = try GGSigningCMSDER(parsed.signature, cancellation: cancellation, budget: budget)
            let values = try self.fields(reader, reader.root(), maximum: 2)
            guard values.count == 2 else { throw GGSigningCMSBindingError.invalidSignature }
            for value in values { _ = try reader.positiveInteger(value, maximumBytes: (bits + 7) / 8 + 1) }
            algorithm = .ecdsaSignatureMessageX962SHA256
        }
        guard SecKeyIsAlgorithmSupported(key, .verify, algorithm) else { throw GGSigningCMSBindingError.unsupportedAlgorithm }
        try budget.reserve(metadata: 0, hashed: UInt64(parsed.attributes.signedBytes.count))
        var error: Unmanaged<CFError>?
        defer { _ = error?.takeRetainedValue() }
        guard SecKeyVerifySignature(key, algorithm, parsed.attributes.signedBytes as CFData, parsed.signature as CFData, &error) else {
            throw GGSigningCMSBindingError.invalidSignature
        }
        try cancellation.check()
    }

    private static func bindDirectories(_ attributes: Attributes, directories: [GGSigningMachOHashEvidence.Directory],
                                        cancellation: GGSigningCancellation, budget: GGSigningCodeDirectoryBudget) throws {
        if directories.count > 1, attributes.v2 == nil { throw GGSigningCMSBindingError.directoryBinding }
        if let v2 = attributes.v2 {
            guard v2.count == directories.count else { throw GGSigningCMSBindingError.directoryBinding }
            var seen = Set<UInt8>()
            for directory in directories {
                try cancellation.check()
                let type = directory.integrity.hashType == 3 ? UInt8(2) : directory.integrity.hashType
                guard seen.insert(type).inserted, v2[type] == directory.integrity.directoryDigest else {
                    throw GGSigningCMSBindingError.directoryBinding
                }
            }
        }
        if let v1 = attributes.v1 {
            let expected = directories.sorted { $0.integrity.hashType < $1.integrity.hashType }.map { $0.integrity.cdhash }
            guard try GGSigningCMSHashAgility.v1(v1, cancellation: cancellation, budget: budget) == expected else {
                throw GGSigningCMSBindingError.directoryBinding
            }
        }
    }

    enum OID {
        static let signedData: [UInt8] = [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 7, 2]
        static let data: [UInt8] = [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 7, 1]
        static let sha1: [UInt8] = [0x2b, 0x0e, 3, 2, 0x1a]
        static let sha256: [UInt8] = [0x60, 0x86, 0x48, 1, 0x65, 3, 4, 2, 1]
        static let sha384: [UInt8] = [0x60, 0x86, 0x48, 1, 0x65, 3, 4, 2, 2]
        static let rsa: [UInt8] = [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 1, 1]
        static let rsaSHA1: [UInt8] = [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 1, 5]
        static let rsaSHA256: [UInt8] = [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 1, 0x0b]
        static let ecdsaSHA256: [UInt8] = [0x2a, 0x86, 0x48, 0xce, 0x3d, 4, 3, 2]
        static let contentType: [UInt8] = [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 9, 3]
        static let messageDigest: [UInt8] = [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 9, 4]
        static let signingTime: [UInt8] = [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 9, 5]
        static let smimeCapabilities: [UInt8] = [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 9, 15]
        static let cmsAlgorithmProtect: [UInt8] = [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 9, 52]
        static let agilityV1: [UInt8] = [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x63, 0x64, 9, 1]
        static let agilityV2: [UInt8] = [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x63, 0x64, 9, 2]
    }
}
