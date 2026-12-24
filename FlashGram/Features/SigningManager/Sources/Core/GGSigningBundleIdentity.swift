import CryptoKit
import Foundation

/// An explicit App ID in the user's own development team, stable across updated IPAs.
enum GGSigningBundleIdentity {
    private static let prefix = "org.flashgram.sideload."

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.lowercased().utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private static func portalSafeSuffix(_ raw: String) -> String? {
        let normalized = raw.replacingOccurrences(of: "_", with: "-")
        let parts = normalized.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ part in
            !part.isEmpty && part.utf8.allSatisfy { byte in
                (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45
            }
        }) else { return nil }
        return normalized
    }

    static func rootIdentifier(original: String, namespace: String) -> String {
        self.prefix + self.digest(namespace) + "." + self.digest(original)
    }

    static func isGeneratedRoot(_ identifier: String) -> Bool {
        guard identifier.hasPrefix(self.prefix) else { return false }
        let components = identifier.dropFirst(self.prefix.count).split(separator: ".", omittingEmptySubsequences: false)
        return components.count == 2 && components.allSatisfy { component in
            component.utf8.count == 24 && component.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
    }

    /// Whether an installer turned `original` into `identifier`: kept as it is, followed by the team, or generated here.
    static func isInstalled(_ identifier: String, original: String) -> Bool {
        guard !original.isEmpty else { return false }
        if identifier == original || identifier.hasPrefix(original + ".") { return true }
        return self.isGeneratedRoot(identifier) && identifier.hasSuffix("." + self.digest(original))
    }

    /// A saved provisioning profile can recover the generated App ID after
    /// the original IPA has been removed and imported again. The suffix binds
    /// it to the original bundle, including profiles issued before a team was selected.
    static func recoveredRoots(original: String, profiles: [GGSigningProfileMetadata], team: String?, now: Date,
                               includeExpired: Bool = false) -> [String] {
        let suffix = "." + self.digest(original)
        var seen = Set<String>()
        var result: [String] = []
        for profile in profiles.sorted(by: {
            if $0.expirationDate != $1.expirationDate { return $0.expirationDate > $1.expirationDate }
            return ($0.applicationIdentifier ?? "") < ($1.applicationIdentifier ?? "")
        }) {
            guard profile.creationDate <= now, includeExpired || profile.expirationDate > now,
                  team.map({ profile.teamIdentifiers.contains($0) }) ?? true,
                  let applicationIdentifier = profile.applicationIdentifier else { continue }
            for prefix in profile.applicationIdentifierPrefixes {
                let qualifiedPrefix = prefix + "."
                guard applicationIdentifier.hasPrefix(qualifiedPrefix) else { continue }
                let identifier = String(applicationIdentifier.dropFirst(qualifiedPrefix.count))
                guard self.isGeneratedRoot(identifier), identifier.hasSuffix(suffix), seen.insert(identifier).inserted else { continue }
                result.append(identifier)
            }
        }
        return result
    }

    static func replacingIdentifiers(in application: GGSigningApplication, rootIdentifier: String) throws -> GGSigningApplication {
        guard self.isGeneratedRoot(rootIdentifier) else { throw GGSigningError.invalidApplication }
        return try self.replacingIdentifiers(in: application, root: rootIdentifier, installed: [:])
    }

    /// The same application under the identifiers of its installed copy, so that iOS updates it in place.
    static func updatingInstalled(_ application: GGSigningApplication, rootIdentifier: String,
                                  installed: [String: String]) throws -> GGSigningApplication {
        guard let main = application.mainBundle, self.isInstalled(rootIdentifier, original: main.bundleIdentifier) else {
            throw GGSigningError.invalidApplication
        }
        return try self.replacingIdentifiers(in: application, root: rootIdentifier, installed: installed)
    }

    private static func replacingIdentifiers(in application: GGSigningApplication, root rootIdentifier: String,
                                             installed: [String: String]) throws -> GGSigningApplication {
        guard let root = application.mainBundle else { throw GGSigningError.invalidApplication }
        var identifiers = [root.path: rootIdentifier]
        let applications = application.bundles.filter { $0.kind != .framework }.sorted { $0.path.count < $1.path.count }
        for bundle in applications where bundle.path != root.path {
            guard let parent = applications.filter({ bundle.path.hasPrefix($0.path + "/") }).max(by: { $0.path.count < $1.path.count }),
                  parent.kind == .application, let parentID = identifiers[parent.path] else { throw GGSigningError.invalidApplication }
            if let known = installed[String(bundle.path.dropFirst(root.path.count + 1))],
               known.hasPrefix(parentID + "."), known.utf8.count <= 255 {
                identifiers[bundle.path] = known
                continue
            }
            let originalPrefix = parent.bundleIdentifier + "."
            let rawSuffix: String?
            if bundle.bundleIdentifier.hasPrefix(originalPrefix) {
                rawSuffix = String(bundle.bundleIdentifier.dropFirst(originalPrefix.count))
            } else if bundle.bundleIdentifier.lowercased().hasPrefix(originalPrefix.lowercased()) {
                rawSuffix = String(bundle.bundleIdentifier.dropFirst(originalPrefix.count))
            } else {
                rawSuffix = nil
            }
            let defaultSuffix = (bundle.kind == .application ? "app-" : "ext-") + self.digest(bundle.bundleIdentifier)
            let suffix = rawSuffix.flatMap(Self.portalSafeSuffix) ?? defaultSuffix
            let candidate = parentID + "." + suffix
            let fallbackPrefix = bundle.kind == .application ? ".app-" : ".ext-"
            identifiers[bundle.path] = candidate.utf8.count <= 255 ? candidate : parentID + fallbackPrefix + self.digest(bundle.bundleIdentifier)
        }
        guard identifiers.values.allSatisfy({ $0.utf8.count <= 255 }), Set(identifiers.values.map { $0.lowercased() }).count == identifiers.count else {
            throw GGSigningError.invalidApplication
        }
        let bundles = application.bundles.map { bundle in
            GGSigningBundleMetadata(path: bundle.path, kind: bundle.kind, name: bundle.name,
                                    bundleIdentifier: identifiers[bundle.path] ?? bundle.bundleIdentifier,
                                    version: bundle.version, build: bundle.build, executable: bundle.executable,
                                    slices: bundle.slices, profile: bundle.profile, hasResourceSeal: bundle.hasResourceSeal,
                                    iconPaths: bundle.iconPaths)
        }
        return GGSigningApplication(id: application.id, importedAt: application.importedAt, originalFilename: application.originalFilename,
                                    archiveBytes: application.archiveBytes, expandedBytes: application.expandedBytes,
                                    archiveSHA256: application.archiveSHA256, rootBundlePath: application.rootBundlePath,
                                    bundles: bundles, dynamicLibraries: application.dynamicLibraries, signature: application.signature,
                                    installation: application.installation, lastSignedAt: application.lastSignedAt)
    }

    static func rewrittenInfo(_ data: Data, originalIdentifier: String, replacement: String,
                              identifiers: [String: String]) throws -> Data {
        guard var info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == originalIdentifier else { throw GGSigningError.invalidApplication }
        info["CFBundleIdentifier"] = replacement
        func rewriteReferences(_ dictionary: [String: Any]) -> [String: Any] {
            var result = dictionary
            for key in ["WKCompanionAppBundleIdentifier", "WKAppBundleIdentifier", "NSAppClipParentApplicationBundleIdentifier"] {
                if let value = dictionary[key] as? String, let identifier = identifiers[value] { result[key] = identifier }
            }
            if let values = dictionary["NSExtension"] as? [String: Any] {
                result["NSExtension"] = rewriteReferences(values)
            }
            if let values = dictionary["NSExtensionAttributes"] as? [String: Any] {
                result["NSExtensionAttributes"] = rewriteReferences(values)
            }
            return result
        }
        return try PropertyListSerialization.data(fromPropertyList: rewriteReferences(info), format: .xml, options: 0)
    }
}
