import Foundation

/// Compare the entire draft value, not just its displayed string. A gone composer is never current.
enum GGDraftGuard {
    static func isCurrent<State: Equatable>(original: State, current: State?) -> Bool {
        guard let current else {
            return false
        }
        return current == original
    }
}
