import Foundation

/// Main-queue lifetime for a player or one of its playback items. Effects can reenter
/// playback synchronously, so validity is checked between steps, not just on entry.
final class SharedMediaPlayerGuard {
    private(set) var isValid = true

    func invalidate() {
        self.isValid = false
    }

    /// Terminal teardown is one-shot. Revoke callbacks first, request silence before
    /// source disposal can reenter file cleanup, and finish disposing only this owner.
    @discardableResult
    func terminate(revoke: () -> Void, stop: () -> Void, dispose: () -> Void) -> Bool {
        guard self.isValid else { return false }
        self.invalidate()
        revoke()
        stop()
        dispose()
        return true
    }

    @discardableResult
    func perform(isCurrent: () -> Bool = { true }, _ actions: (() -> Void)...) -> Bool {
        for action in actions {
            guard self.isValid, isCurrent() else { return false }
            action()
        }
        return self.isValid && isCurrent()
    }
}
