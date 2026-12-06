import CryptoKit
import Foundation

enum GGSigningDeveloperCertificateError: Error, Equatable {
    case malformedCertificate, limit, unsupportedPurpose, invalidTeam, wrongTeam
    case invalidVerificationTime, notYetValid, expired
}

/// Unauthenticated X.509 facts, never a certificate-chain or IPA verdict.
struct GGSigningDeveloperCertificateMetadata {
    let certificateSHA256: Data
    let teamIdentifier: String
    let notBefore: Date
    let notAfter: Date
    var requiresAppleTrust: Bool { return true }
    var requiresRevocation: Bool { return true }
}

/// Narrow iOS development-certificate gate, independent of signer libraries and
/// OS-version-specific certificate-value APIs. A matching CN is NOT a purpose.
/// Requires one exact ASCII Team ID OU, the iPhone Developer marker, codeSigning
/// EKU and digitalSignature KU; rejects CA and other Apple leaf purposes.
/// A unified developer certificate may additionally carry the Mac developer
/// marker. Unsupported formats fail closed, not as proof of an invalid Apple IPA.
///
/// The SAME certificate DER still needs Apple-anchored chain verification and
/// revocation, and must occur in each authenticated per-bundle profile. Neither
/// parsing nor current dates authenticate a certificate; no UI state is updated.
/// References: RFC 5280 §§4.1.2.5, 4.1.2.6, 4.2; Apple Security SecPolicy.c's
/// iPhoneProfileApplicationSigning developer and WWDR marker checks.
enum GGSigningDeveloperCertificatePolicy {
    static let maximumCertificateBytes = 64 * 1_024

    static func evaluate(_ data: Data, expectedTeam: String, now: Date,
                         cancellation: GGSigningCancellation,
                         budget: GGSigningCodeDirectoryBudget = GGSigningCodeDirectoryBudget()) throws -> GGSigningDeveloperCertificateMetadata {
        try cancellation.check()
        guard self.isTeamIdentifier(expectedTeam) else { throw GGSigningDeveloperCertificateError.invalidTeam }
        guard now.timeIntervalSince1970.isFinite else { throw GGSigningDeveloperCertificateError.invalidVerificationTime }
        let metadata = try self.inspect(data, cancellation: cancellation, budget: budget)
        guard metadata.teamIdentifier.utf8.elementsEqual(expectedTeam.utf8) else { throw GGSigningDeveloperCertificateError.wrongTeam }
        guard now >= metadata.notBefore else { throw GGSigningDeveloperCertificateError.notYetValid }
        guard now < metadata.notAfter else { throw GGSigningDeveloperCertificateError.expired }
        try cancellation.check()
        return metadata
    }

    static func inspect(_ data: Data, cancellation: GGSigningCancellation,
                        budget: GGSigningCodeDirectoryBudget = GGSigningCodeDirectoryBudget()) throws -> GGSigningDeveloperCertificateMetadata {
        try cancellation.check()
        guard !data.isEmpty, data.count <= self.maximumCertificateBytes else { throw GGSigningDeveloperCertificateError.limit }
        do {
            let reader = try GGSigningCMSDER(data, cancellation: cancellation, budget: budget)
            let certificate = try self.fields(reader, reader.root(), maximum: 3)
            guard certificate.count == 3 else { throw GGSigningDeveloperCertificateError.malformedCertificate }
            let tbs = try self.fields(reader, certificate[0], maximum: 8)
            guard tbs.count == 8, tbs[0].tag == 0xa0 else { throw GGSigningDeveloperCertificateError.unsupportedPurpose }
            let version = try self.fields(reader, tbs[0], tag: 0xa0, maximum: 1)
            guard version.count == 1, reader.equals(version[0], tag: 2, bytes: [2]) else {
                throw GGSigningDeveloperCertificateError.unsupportedPurpose
            }
            _ = try reader.positiveInteger(tbs[1], maximumBytes: 21)
            try self.algorithm(reader, tbs[2])
            try self.algorithm(reader, certificate[1])
            guard reader.data[tbs[2].encoded].elementsEqual(reader.data[certificate[1].encoded]),
                  certificate[2].tag == 3, (2...1_025).contains(certificate[2].content.count),
                  reader.data[certificate[2].content.lowerBound] == 0 else {
                throw GGSigningDeveloperCertificateError.malformedCertificate
            }
            _ = try self.name(reader, tbs[3], requireTeam: false)
            let validity = try self.fields(reader, tbs[4], maximum: 2)
            guard validity.count == 2 else { throw GGSigningDeveloperCertificateError.malformedCertificate }
            let notBefore = try self.date(reader, validity[0])
            let notAfter = try self.date(reader, validity[1])
            guard notBefore < notAfter else { throw GGSigningDeveloperCertificateError.malformedCertificate }
            let team = try self.name(reader, tbs[5], requireTeam: true)
            let key = try self.fields(reader, tbs[6], maximum: 2)
            guard key.count == 2, key[0].tag == 0x30, key[1].tag == 3,
                  (2...8_193).contains(key[1].content.count), reader.data[key[1].content.lowerBound] == 0 else {
                throw GGSigningDeveloperCertificateError.malformedCertificate
            }
            try self.extensions(reader, tbs[7], cancellation: cancellation, budget: budget)
            try cancellation.check()
            try budget.reserve(metadata: 0, hashed: UInt64(reader.data.count))
            let fingerprint = Data(SHA256.hash(data: reader.data))
            try cancellation.check()
            return GGSigningDeveloperCertificateMetadata(certificateSHA256: fingerprint,
                teamIdentifier: team, notBefore: notBefore, notAfter: notAfter)
        } catch let error as GGSigningCMSBindingError {
            // Reuse only the bounded DER reader, not CMS trust or CMS error semantics.
            throw error == .limit ? GGSigningDeveloperCertificateError.limit : .malformedCertificate
        }
    }

    private static func fields(_ reader: GGSigningCMSDER, _ node: GGSigningCMSDER.Node,
                               tag: UInt8 = 0x30, maximum: Int, sorted: Bool = false) throws -> [GGSigningCMSDER.Node] {
        guard node.tag == tag else { throw GGSigningDeveloperCertificateError.malformedCertificate }
        return try reader.children(node, maximum: maximum, sorted: sorted)
    }

    private static func oid(_ reader: GGSigningCMSDER, _ node: GGSigningCMSDER.Node) throws -> Data {
        guard !node.content.isEmpty, node.content.count <= 32 else { throw GGSigningDeveloperCertificateError.malformedCertificate }
        let bytes = try reader.content(node, tag: 6)
        var beginning = true
        var componentBytes = 0
        for byte in bytes {
            guard !(beginning && byte == 0x80) else { throw GGSigningDeveloperCertificateError.malformedCertificate }
            componentBytes += 1
            guard componentBytes <= 9 else { throw GGSigningDeveloperCertificateError.malformedCertificate }
            beginning = byte & 0x80 == 0
            if beginning { componentBytes = 0 }
        }
        guard beginning else { throw GGSigningDeveloperCertificateError.malformedCertificate }
        return bytes
    }

    private static func algorithm(_ reader: GGSigningCMSDER, _ node: GGSigningCMSDER.Node) throws {
        let fields = try self.fields(reader, node, maximum: 2)
        guard !fields.isEmpty, fields.count == 1 || reader.equals(fields[1], tag: 5, bytes: []) else {
            throw GGSigningDeveloperCertificateError.malformedCertificate
        }
        _ = try self.oid(reader, fields[0])
    }

    private static func name(_ reader: GGSigningCMSDER, _ node: GGSigningCMSDER.Node, requireTeam: Bool) throws -> String {
        let rdns = try self.fields(reader, node, maximum: 32)
        guard !rdns.isEmpty else { throw GGSigningDeveloperCertificateError.malformedCertificate }
        var team: String?
        for rdn in rdns {
            let attributes = try self.fields(reader, rdn, tag: 0x31, maximum: 8, sorted: true)
            guard !attributes.isEmpty else { throw GGSigningDeveloperCertificateError.malformedCertificate }
            for attribute in attributes {
                let fields = try self.fields(reader, attribute, maximum: 2)
                guard fields.count == 2, [UInt8(12), 19, 20, 22, 30].contains(fields[1].tag),
                      !fields[1].content.isEmpty, fields[1].content.count <= 1_024 else {
                    throw GGSigningDeveloperCertificateError.malformedCertificate
                }
                let oid = try self.oid(reader, fields[0])
                if requireTeam, oid.elementsEqual(OID.organizationalUnit) {
                    guard team == nil, [UInt8(12), 19].contains(fields[1].tag) else {
                        throw GGSigningDeveloperCertificateError.invalidTeam
                    }
                    let bytes = try reader.copy(fields[1].content)
                    guard let value = String(data: bytes, encoding: .utf8), self.isTeamIdentifier(value) else {
                        throw GGSigningDeveloperCertificateError.invalidTeam
                    }
                    team = value
                }
            }
        }
        guard !requireTeam || team != nil else { throw GGSigningDeveloperCertificateError.invalidTeam }
        return team ?? ""
    }

    private static func extensions(_ reader: GGSigningCMSDER, _ node: GGSigningCMSDER.Node,
                                   cancellation: GGSigningCancellation, budget: GGSigningCodeDirectoryBudget) throws {
        let wrapper = try self.fields(reader, node, tag: 0xa3, maximum: 1)
        guard wrapper.count == 1 else { throw GGSigningDeveloperCertificateError.malformedCertificate }
        let extensions = try self.fields(reader, wrapper[0], maximum: 32)
        var seen = Set<Data>()
        for ext in extensions {
            try cancellation.check()
            let fields = try self.fields(reader, ext, maximum: 3)
            guard fields.count == 2 || fields.count == 3 else { throw GGSigningDeveloperCertificateError.malformedCertificate }
            let oid = try self.oid(reader, fields[0])
            guard seen.insert(oid).inserted else { throw GGSigningDeveloperCertificateError.malformedCertificate }
            let critical = fields.count == 3
            // DEFAULT FALSE must be omitted in DER; TRUE is encoded as ff only.
            guard !critical || reader.equals(fields[1], tag: 1, bytes: [0xff]) else {
                throw GGSigningDeveloperCertificateError.malformedCertificate
            }
            let value = try reader.content(fields[fields.count - 1], tag: 4)
            if oid.elementsEqual(OID.keyUsage) {
                guard critical, value == Data([3, 2, 7, 0x80]) else { throw GGSigningDeveloperCertificateError.unsupportedPurpose }
            } else if oid.elementsEqual(OID.extendedKeyUsage) {
                let ekuReader = try GGSigningCMSDER(value, cancellation: cancellation, budget: budget)
                let usages = try self.fields(ekuReader, ekuReader.root(), maximum: 16)
                guard usages.count == 1 else { throw GGSigningDeveloperCertificateError.unsupportedPurpose }
                let usage = try self.oid(ekuReader, usages[0])
                guard usage.elementsEqual(OID.codeSigning) else {
                    throw GGSigningDeveloperCertificateError.unsupportedPurpose
                }
            } else if oid.elementsEqual(OID.basicConstraints) {
                guard value == Data([0x30, 0]) else { throw GGSigningDeveloperCertificateError.unsupportedPurpose }
            } else if oid.elementsEqual(OID.iPhoneDeveloper) || oid.elementsEqual(OID.macDeveloper) {
                guard value == Data([5, 0]) else { throw GGSigningDeveloperCertificateError.unsupportedPurpose }
            } else if critical || oid.starts(with: OID.appleLeafPurpose) {
                throw GGSigningDeveloperCertificateError.unsupportedPurpose
            }
        }
        for required in [OID.keyUsage, OID.extendedKeyUsage, OID.iPhoneDeveloper] {
            guard seen.contains(Data(required)) else { throw GGSigningDeveloperCertificateError.unsupportedPurpose }
        }
    }

    private static func date(_ reader: GGSigningCMSDER, _ node: GGSigningCMSDER.Node) throws -> Date {
        let length = node.tag == 0x17 ? 13 : (node.tag == 0x18 ? 15 : 0)
        guard length > 0, node.content.count == length else { throw GGSigningDeveloperCertificateError.malformedCertificate }
        let bytes = Array(try reader.copy(node.content))
        guard bytes.last == 0x5a, bytes.dropLast().allSatisfy({ (48...57).contains($0) }) else {
            throw GGSigningDeveloperCertificateError.malformedCertificate
        }
        func number(_ start: Int, _ count: Int = 2) -> Int {
            return bytes[start..<(start + count)].reduce(0) { $0 * 10 + Int($1 - 48) }
        }
        let short = node.tag == 0x17
        let year = short ? number(0) + (number(0) >= 50 ? 1_900 : 2_000) : number(0, 4)
        let base = short ? 2 : 4
        let components = [year, number(base), number(base + 2), number(base + 4), number(base + 6), number(base + 8)]
        guard (short || year >= 2_050), (1...12).contains(components[1]), (1...31).contains(components[2]),
              (0...23).contains(components[3]), (0...59).contains(components[4]), (0...59).contains(components[5]) else {
            throw GGSigningDeveloperCertificateError.malformedCertificate
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let fields = DateComponents(year: year, month: components[1], day: components[2], hour: components[3], minute: components[4], second: components[5])
        guard let result = calendar.date(from: fields) else { throw GGSigningDeveloperCertificateError.malformedCertificate }
        let roundTrip = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: result)
        guard [roundTrip.year, roundTrip.month, roundTrip.day, roundTrip.hour, roundTrip.minute, roundTrip.second] == components.map(Optional.some) else {
            throw GGSigningDeveloperCertificateError.malformedCertificate
        }
        return result
    }

    private static func isTeamIdentifier(_ value: String) -> Bool {
        return value.utf8.count == 10 && value.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) })
    }

    private enum OID {
        static let organizationalUnit: [UInt8] = [0x55, 4, 11]
        static let keyUsage: [UInt8] = [0x55, 0x1d, 15]
        static let extendedKeyUsage: [UInt8] = [0x55, 0x1d, 37]
        static let basicConstraints: [UInt8] = [0x55, 0x1d, 19]
        static let codeSigning: [UInt8] = [0x2b, 6, 1, 5, 5, 7, 3, 3]
        static let appleLeafPurpose: [UInt8] = [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x63, 0x64, 6, 1]
        static let iPhoneDeveloper = appleLeafPurpose + [2]
        static let macDeveloper = appleLeafPurpose + [12]
    }
}
