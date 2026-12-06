import CryptoKit
import Foundation

/// A bounded DER reader, not a search for an XML substring in arbitrary archive bytes.
/// Reading eContent does NOT verify CMS. Metadata from this parser is always untrusted.
enum GGSigningProfileParser {
    private struct Node {
        let tag: UInt8
        let content: Range<Int>
        let end: Int
    }

    static func parse(_ data: Data) throws -> GGSigningProfileMetadata {
        return try self.parseContents(data).metadata
    }

    /// Original, untrusted CMS eContent. A consumer must not treat this as a
    /// verified profile, even when every structural/compatibility check passes.
    static func parseContents(_ data: Data) throws -> (metadata: GGSigningProfileMetadata, properties: [String: Any]) {
        guard !data.isEmpty, data.count <= 4 * 1_024 * 1_024 else { throw GGSigningError.malformedProfile }
        let outer = try self.node(data, at: 0, limit: data.count)
        guard outer.tag == 0x30, outer.end == data.count else { throw GGSigningError.malformedProfile }
        let fields = try self.children(data, node: outer)
        let signedDataOID = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07, 0x02])
        guard fields.count == 2, fields[0].tag == 0x06,
              data.subdata(in: fields[0].content) == signedDataOID, fields[1].tag == 0xa0 else {
            throw GGSigningError.malformedProfile
        }
        let wrapped = try self.children(data, node: fields[1])
        guard wrapped.count == 1, wrapped[0].tag == 0x30 else { throw GGSigningError.malformedProfile }
        let signed = try self.children(data, node: wrapped[0])
        guard signed.count >= 4, signed[0].tag == 0x02, signed[1].tag == 0x31,
              signed[2].tag == 0x30, signed.last?.tag == 0x31 else { throw GGSigningError.malformedProfile }
        let encapsulated = try self.children(data, node: signed[2])
        let dataOID = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07, 0x01])
        guard encapsulated.count == 2, encapsulated[0].tag == 0x06,
              data.subdata(in: encapsulated[0].content) == dataOID, encapsulated[1].tag == 0xa0 else {
            throw GGSigningError.malformedProfile
        }
        let content = try self.children(data, node: encapsulated[1])
        guard content.count == 1, content[0].tag == 0x04 else { throw GGSigningError.malformedProfile }
        let plistData = data.subdata(in: content[0].content)
        let plist: Any
        do { plist = try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) }
        catch { throw GGSigningError.malformedProfile }
        guard let values = plist as? [String: Any],
              let uuid = values["UUID"] as? String, !uuid.isEmpty, uuid.utf8.count <= 128,
               let name = values["Name"] as? String, name.utf8.count <= 1_024,
               let created = values["CreationDate"] as? Date, created.timeIntervalSince1970.isFinite,
               let expiry = values["ExpirationDate"] as? Date, expiry.timeIntervalSince1970.isFinite, expiry > created,
              let teams = values["TeamIdentifier"] as? [String], !teams.isEmpty, teams.count <= 16,
              teams.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 }),
              let prefixes = values["ApplicationIdentifierPrefix"] as? [String], !prefixes.isEmpty,
              prefixes.count <= 16, prefixes.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 }),
              let entitlements = values["Entitlements"] as? [String: Any],
              let certificates = values["DeveloperCertificates"] as? [Data],
              !certificates.isEmpty, certificates.count <= 64,
              certificates.allSatisfy({ !$0.isEmpty && $0.count <= 65_536 }) else {
            throw GGSigningError.malformedProfile
        }
        let devices: [String]
        if let value = values["ProvisionedDevices"] {
            guard let list = value as? [String] else { throw GGSigningError.malformedProfile }
            devices = list
        } else { devices = [] }
        guard devices.count <= 10_000, devices.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 }) else {
            throw GGSigningError.malformedProfile
        }
        let applicationIdentifier: String?
        if let value = entitlements["application-identifier"] {
            guard let identifier = value as? String, !identifier.isEmpty, identifier.utf8.count <= 1_024 else {
                throw GGSigningError.malformedProfile
            }
            applicationIdentifier = identifier
        } else { applicationIdentifier = nil }
        let metadata = GGSigningProfileMetadata(
            uuid: uuid, name: name, teamIdentifiers: teams, applicationIdentifierPrefixes: prefixes,
            applicationIdentifier: applicationIdentifier,
            creationDate: created, expirationDate: expiry,
            developerCertificateSHA256: Array(Set(certificates.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() })).sorted(),
            deviceCount: devices.count, cmsVerified: false
        )
        return (metadata, values)
    }

    private static func node(_ data: Data, at index: Int, limit: Int) throws -> Node {
        guard index >= 0, index + 2 <= limit else { throw GGSigningError.malformedProfile }
        let tag = data[index]
        guard tag & 0x1f != 0x1f else { throw GGSigningError.malformedProfile }
        var cursor = index + 2
        let firstLength = data[index + 1]
        var length = Int(firstLength)
        if firstLength & 0x80 != 0 {
            let bytes = Int(firstLength & 0x7f)
            guard bytes > 0, bytes <= 4, cursor + bytes <= limit, data[cursor] != 0 else {
                throw GGSigningError.malformedProfile
            }
            length = 0
            for _ in 0..<bytes {
                length = (length << 8) | Int(data[cursor])
                cursor += 1
            }
            guard length >= 128 else { throw GGSigningError.malformedProfile }
        }
        guard length <= limit - cursor else { throw GGSigningError.malformedProfile }
        return Node(tag: tag, content: cursor..<(cursor + length), end: cursor + length)
    }

    private static func children(_ data: Data, node: Node) throws -> [Node] {
        var index = node.content.lowerBound
        var result: [Node] = []
        while index < node.content.upperBound {
            guard result.count < 128 else { throw GGSigningError.malformedProfile }
            let child = try self.node(data, at: index, limit: node.content.upperBound)
            result.append(child)
            index = child.end
        }
        return result
    }
}
