import Foundation

/// Cancellation is sticky: a wait registered after cancellation is woken too.
/// Callbacks and their captured objects are always released outside the lock.
final class MediaPlayerReadCancellation {
    private let lock = NSLock()
    private var cancelled = false
    private var wakeups: [UUID: () -> Void] = [:]

    var isCancelled: Bool {
        self.lock.lock()
        let value = self.cancelled
        self.lock.unlock()
        return value
    }

    func register(_ wakeup: @escaping () -> Void) -> UUID? {
        self.lock.lock()
        if self.cancelled {
            self.lock.unlock()
            wakeup()
            return nil
        }
        let id = UUID()
        self.wakeups[id] = wakeup
        self.lock.unlock()
        return id
    }

    func unregister(_ id: UUID) {
        self.lock.lock()
        let removed = self.wakeups.removeValue(forKey: id)
        self.lock.unlock()
        withExtendedLifetime(removed) {}
    }

    func cancel() {
        self.lock.lock()
        self.cancelled = true
        let wakeups = self.wakeups
        self.wakeups = [:]
        self.lock.unlock()
        for wakeup in wakeups.values {
            wakeup()
        }
    }
}

/// Transfers one asynchronous result to the FFmpeg worker without captured-var
/// races. Cancellation revokes even a result delivered before the worker wakes.
/// The producer only delivers data/path metadata; actual file reads stay on the
/// worker so its termination acknowledgement includes the last file read.
final class MediaPlayerReadWait<Value> {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var result: Value?
    private var completed = false
    private var cancelled = false
    private var registrations: [(MediaPlayerReadCancellation, UUID)] = []

    init(cancellations: [MediaPlayerReadCancellation]) {
        for cancellation in cancellations {
            if let id = cancellation.register({ [weak self] in self?.cancel() }) {
                self.registrations.append((cancellation, id))
            }
        }
    }

    deinit {
        self.unregister()
    }

    @discardableResult
    func complete(_ result: Value) -> Bool {
        self.lock.lock()
        guard !self.completed && !self.cancelled else {
            self.lock.unlock()
            return false
        }
        self.completed = true
        self.result = result
        self.lock.unlock()
        self.semaphore.signal()
        return true
    }

    private func cancel() {
        self.lock.lock()
        let firstCancellation = !self.cancelled
        self.cancelled = true
        let removed = self.result
        self.result = nil
        self.lock.unlock()
        withExtendedLifetime(removed) {}
        if firstCancellation {
            self.semaphore.signal()
        }
    }

    /// Call once, from the IO worker, never from the player's queue.
    func wait() -> Value? {
        self.semaphore.wait()
        self.lock.lock()
        let result = self.cancelled ? nil : self.result
        self.result = nil
        self.lock.unlock()
        self.unregister()
        return result
    }

    private func unregister() {
        let registrations = self.registrations
        self.registrations = []
        for (cancellation, id) in registrations {
            cancellation.unregister(id)
        }
    }
}
