import Foundation

/// Imported asset names are accepted verbatim, never rewritten into colliding disk paths.
public enum GGPackageAssetNames {
    public static func isValid(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 128, !name.hasPrefix("."), !name.hasSuffix("."),
            name == name.trimmingCharacters(in: .whitespacesAndNewlines), !name.contains("..") else {
            return false
        }
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:*?\"<>|"))
        return name.unicodeScalars.allSatisfy { !forbidden.contains($0) }
    }

    /// APFS is normally case-insensitive and treats canonically equivalent Unicode names alike.
    public static func areValid(_ names: [String], maximumCount: Int) -> Bool {
        guard names.count <= maximumCount else {
            return false
        }
        var identities = Set<String>()
        for name in names {
            guard GGPackageAssetNames.isValid(name) else {
                return false
            }
            let identity = name.precomposedStringWithCanonicalMapping.lowercased(with: Locale(identifier: "en_US_POSIX"))
            guard identities.insert(identity).inserted else {
                return false
            }
        }
        return true
    }
}
