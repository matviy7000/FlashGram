import Foundation

/// A caption mark is provisional until the edit succeeds. Cleanup is independent of signal
/// delivery: disposing a Postbox transaction does not stop its already-enqueued mutation.
public final class GGVoiceCaptionLifetime {
    private enum State { case pending, applied, ended }
    private let lock = NSLock()
    private var state: State = .pending
    private var cleanup: (() -> Void)?

    public init(cleanup: @escaping () -> Void) {
        self.cleanup = cleanup
    }

    deinit { self.finish(applied: false) }

    public var isActive: Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.state == .pending
    }

    /// Call before delivering the successful result, since that delivery may dispose the request.
    /// Failure/disposal schedules cleanup once, outside the lock, including before mark installation.
    public func finish(applied: Bool) {
        self.lock.lock()
        guard self.state == .pending else { self.lock.unlock(); return }
        self.state = applied ? .applied : .ended
        let cleanup = applied ? nil : self.cleanup
        self.cleanup = nil
        self.lock.unlock()
        cleanup?()
    }
}
