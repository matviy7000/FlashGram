import Foundation

/// Linearizes disposal against handing a verified staging file to its caller.
/// File work stays on the download queue; cancellation must not wait behind that work.
final class GGDownloadCompletionGate {
    private enum State { case pending, cancelled, completed }
    private let lock = NSLock()
    private var state: State = .pending

    var isCancelled: Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.state == .cancelled
    }

    func cancel() {
        self.lock.lock()
        defer { self.lock.unlock() }
        if self.state == .pending { self.state = .cancelled }
    }

    /// After this succeeds, disposal cannot revoke the caller's ownership of the file.
    func tryComplete() -> Bool {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard self.state == .pending else { return false }
        self.state = .completed
        return true
    }
}
