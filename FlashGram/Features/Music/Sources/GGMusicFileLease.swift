import Foundation

/// Cancellation and the final rename have one linearisation point. Copying may finish after
/// cancellation, but cannot publish a new offline file if cancellation won the lock first.
final class GGMusicFileLease {
    private let lock = NSLock()
    private var active = true

    func cancel() {
        self.lock.lock()
        self.active = false
        self.lock.unlock()
    }

    var isActive: Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.active
    }

    func commit(_ action: () throws -> Void) rethrows -> Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard self.active else { return false }
        try action()
        return true
    }
}
