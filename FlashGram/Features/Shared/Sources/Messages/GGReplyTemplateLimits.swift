import Foundation

/// Shared by the editor and the setting's validation: import and direct writes have the same limits.
public enum GGReplyTemplateLimits {
    public static let maximumCount = 20
    /// Swift characters, like PromptUI's counter (not UTF-16 code units).
    public static let maximumCharacters = 512

    public static func isValid(_ templates: [String]) -> Bool {
        guard templates.count <= GGReplyTemplateLimits.maximumCount else {
            return false
        }
        return templates.allSatisfy { template in
            return template.count <= GGReplyTemplateLimits.maximumCharacters
                && !template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}
