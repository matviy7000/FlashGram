import CoreFoundation
import CryptoKit
import Foundation

struct GGSigningCompatibilityContext {
    let teamIdentifier: String
    let applicationIdentifierPrefix: String
    let certificateSHA256: String
    // A provisioning UDID supplied by the device/provisioning backend, NOT IFV.
    let deviceUDID: String
    let now: Date
}

enum GGSigningProfileIncompatibility: Equatable {
    case notIOSDevelopmentProfile, notYetValid, expired
    case wrongTeam, wrongPrefix, certificateNotIncluded, deviceNotIncluded
    case bundleIdentifierNotAllowed
    case entitlementNotAllowed(String)
}

struct GGSigningProfileCompatibilityResult {
    let profileSHA256: String
    let metadata: GGSigningProfileMetadata
    let blockers: [GGSigningProfileIncompatibility]
    // Present only when metadata matches. Never copy all profile grants into the app.
    let candidateEntitlements: GGSigningEntitlements?

    var isMetadataCompatible: Bool { return self.blockers.isEmpty }
    var requiresCryptographicVerification: Bool { return true }
}

/// Negative preflight gate only. Passing this gate proves neither Apple CMS trust,
/// certificate eligibility/revocation, source-entitlement integrity, signature
/// validity nor installation. It does not authorize a signing/export success.
enum GGSigningProfileCompatibility {
    static let applicationIdentifierKey = "application-identifier"
    static let teamIdentifierKey = "com.apple.developer.team-identifier"
    private static let identifierByteLimit = 128
    private static let bundleIdentifierByteLimit = 255
    // The prefix is additional to CFBundleIdentifier, not part of its 255-byte budget.
    private static let qualifiedIdentifierByteLimit = identifierByteLimit + 1 + bundleIdentifierByteLimit

    static func assess(profileData: Data, bundleIdentifier: String, requested: GGSigningEntitlements,
                       context: GGSigningCompatibilityContext, allowIdentityRewrite: Bool = false) throws -> GGSigningProfileCompatibilityResult {
        guard self.validIdentifier(context.teamIdentifier), self.validIdentifier(context.applicationIdentifierPrefix),
              context.certificateSHA256.utf8.count == 64,
              context.certificateSHA256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              self.validUDID(context.deviceUDID), context.now.timeIntervalSince1970.isFinite else {
            throw GGSigningCompatibilityError.invalidContext
        }
        guard self.validBundleIdentifier(bundleIdentifier) else { throw GGSigningCompatibilityError.invalidBundle }
        let parsed = try GGSigningProfileParser.parseContents(profileData)
        let metadata = parsed.metadata
        guard metadata.teamIdentifiers.allSatisfy(self.validIdentifier),
              Set(metadata.teamIdentifiers).count == metadata.teamIdentifiers.count,
              metadata.applicationIdentifierPrefixes.allSatisfy(self.validIdentifier),
              Set(metadata.applicationIdentifierPrefixes).count == metadata.applicationIdentifierPrefixes.count,
              let rawEntitlements = parsed.properties["Entitlements"] as? [String: Any] else {
            throw GGSigningError.malformedProfile
        }
        let grants = try GGSigningEntitlements(propertyList: rawEntitlements)
        let platforms: [String]
        if let raw = parsed.properties["Platform"] {
            guard let values = raw as? [String], values.count <= 16,
                  Set(values).count == values.count,
                  values.allSatisfy({ self.validIdentifier($0) }) else { throw GGSigningError.malformedProfile }
            platforms = values
        } else { platforms = [] }
        let allDevices: Bool
        if let raw = parsed.properties["ProvisionsAllDevices"] {
            guard let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                throw GGSigningError.malformedProfile
            }
            allDevices = number.boolValue
        } else { allDevices = false }
        let devices = parsed.properties["ProvisionedDevices"] as? [String] ?? []
        guard devices.allSatisfy(self.validUDID),
              Set(devices.map { $0.lowercased() }).count == devices.count else { throw GGSigningError.malformedProfile }

        var blockers: [GGSigningProfileIncompatibility] = []
        // Apple issues development profiles authorizing iOS alongside xrOS and
        // visionOS. Explicit iOS authorization is sufficient for this iOS target.
        if !platforms.contains("iOS") || allDevices || devices.isEmpty || grants.values["get-task-allow"] != .boolean(true) {
            blockers.append(.notIOSDevelopmentProfile)
        }
        if metadata.creationDate > context.now { blockers.append(.notYetValid) }
        if metadata.expirationDate <= context.now { blockers.append(.expired) }
        if !metadata.teamIdentifiers.contains(context.teamIdentifier) ||
            grants.values[self.teamIdentifierKey] != .string(context.teamIdentifier) {
            blockers.append(.wrongTeam)
        }
        if !metadata.applicationIdentifierPrefixes.contains(context.applicationIdentifierPrefix) { blockers.append(.wrongPrefix) }
        if !metadata.developerCertificateSHA256.contains(context.certificateSHA256) { blockers.append(.certificateNotIncluded) }
        if !devices.contains(where: { $0.lowercased() == context.deviceUDID.lowercased() }) { blockers.append(.deviceNotIncluded) }
        let applicationIdentifier = context.applicationIdentifierPrefix + "." + bundleIdentifier
        if let pattern = metadata.applicationIdentifier {
            if !self.identifierPattern(pattern, permits: applicationIdentifier) { blockers.append(.bundleIdentifierNotAllowed) }
        } else { blockers.append(.bundleIdentifierNotAllowed) }

        var candidate = requested.propertyList
        // Only mandatory target identity is filled when absent. Existing requested
        // identity values must match; no old prefix/team/keychain group is rewritten
        // unless the caller explicitly allows the rewrite.
        if candidate[self.applicationIdentifierKey] == nil { candidate[self.applicationIdentifierKey] = applicationIdentifier }
        if candidate[self.teamIdentifierKey] == nil { candidate[self.teamIdentifierKey] = context.teamIdentifier }
        if allowIdentityRewrite {
            // Sideload mode: the signer's identity replaces the original one and
            // capabilities the profile does not grant are dropped, because iOS
            // rejects a signature carrying entitlements absent from its profile.
            candidate[self.applicationIdentifierKey] = applicationIdentifier
            candidate[self.teamIdentifierKey] = context.teamIdentifier
            if candidate["keychain-access-groups"] != nil {
                if grants.values["keychain-access-groups"] != nil {
                    candidate["keychain-access-groups"] = [applicationIdentifier]
                } else {
                    candidate.removeValue(forKey: "keychain-access-groups")
                }
            }
            if candidate["get-task-allow"] == nil, let grant = grants.values["get-task-allow"] {
                candidate["get-task-allow"] = grant.propertyList
            }
            for (key, raw) in candidate.sorted(by: { $0.key < $1.key }) where key != self.applicationIdentifierKey && key != self.teamIdentifierKey {
                guard let grant = grants.values[key],
                      let value = (try? GGSigningEntitlements(propertyList: [key: raw]))?.values[key],
                      self.permits(grant: grant, requested: value, key: key) else {
                    candidate.removeValue(forKey: key)
                    continue
                }
            }
        }
        let proposed = try GGSigningEntitlements(propertyList: candidate)
        for key in proposed.values.keys.sorted() {
            let value = proposed.values[key]!
            let allowed: Bool
            if key == self.applicationIdentifierKey {
                allowed = value == .string(applicationIdentifier)
            } else if key == self.teamIdentifierKey {
                allowed = value == .string(context.teamIdentifier)
            } else if let grant = grants.values[key] {
                allowed = self.permits(grant: grant, requested: value, key: key)
            } else { allowed = false }
            if !allowed { blockers.append(.entitlementNotAllowed(key)) }
        }
        return GGSigningProfileCompatibilityResult(
            profileSHA256: SHA256.hash(data: profileData).map { String(format: "%02x", $0) }.joined(),
            metadata: metadata, blockers: blockers, candidateEntitlements: blockers.isEmpty ? proposed : nil
        )
    }

    private static func permits(grant: GGSigningEntitlements.Value, requested: GGSigningEntitlements.Value, key: String) -> Bool {
        switch (grant, requested) {
        case let (.boolean(allowed), .boolean(value)):
            // Debugging may be disabled under a development grant. Unknown Boolean
            // capabilities are NOT assumed to be monotone (false != less privilege).
            return allowed == value || (key == "get-task-allow" && allowed && !value)
        case let (.string(allowed), .string(value)): return !value.contains("*") && allowed == value
        case let (.strings(allowed), .strings(values)):
            return values.allSatisfy { value in
                guard !value.contains("*") else { return false }
                // Wildcards are interpreted ONLY for Apple identifier/keychain
                // grants, never generic fnmatch, App Groups or unknown capabilities.
                if key == "keychain-access-groups" {
                    return allowed.contains(where: { self.identifierPattern($0, permits: value) })
                }
                return allowed.contains(value)
            }
        default: return false
        }
    }

    static func identifierPattern(_ pattern: String, permits value: String) -> Bool {
        guard !value.contains("*"), self.validIdentifierPath(value, byteLimit: self.qualifiedIdentifierByteLimit) else { return false }
        if !pattern.contains("*") { return pattern == value }
        guard pattern.hasSuffix(".*"), pattern.filter({ $0 == "*" }).count == 1 else { return false }
        let literal = String(pattern.dropLast(2))
        guard self.validIdentifierPath(literal, byteLimit: self.qualifiedIdentifierByteLimit - 2) else { return false }
        let prefix = literal + "."
        return value.hasPrefix(prefix) && value.count > prefix.count
    }

    private static func validIdentifier(_ value: String) -> Bool {
        return !value.isEmpty && value.utf8.count <= self.identifierByteLimit && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }
    }

    private static func validBundleIdentifier(_ value: String) -> Bool {
        return self.validIdentifierPath(value, byteLimit: self.bundleIdentifierByteLimit)
    }

    private static func validIdentifierPath(_ value: String, byteLimit: Int) -> Bool {
        return !value.isEmpty && value.utf8.count <= byteLimit && !value.split(separator: ".", omittingEmptySubsequences: false).contains("") &&
            value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 46 || $0 == 45 }
    }

    private static func validUDID(_ value: String) -> Bool {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard (parts.count == 1 && parts[0].utf8.count == 40) ||
              (parts.count == 2 && parts[0].utf8.count == 8 && parts[1].utf8.count == 16) else { return false }
        return parts.allSatisfy { $0.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) } }
    }
}
