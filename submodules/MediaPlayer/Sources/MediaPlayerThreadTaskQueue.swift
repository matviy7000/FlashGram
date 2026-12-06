import Foundation

/// One FFmpeg worker. Termination discards pending work and interrupts all
/// current/future read waits. Acknowledgement is separate from the request: the
/// worker calls finishTermination only after its context/autoreleasepool cleanup.
final class MediaPlayerThreadTaskQueue: NSObject {
    let cancellation = MediaPlayerReadCancellation()
    private let condition = NSCondition()
    private var tasks: [() -> Void] = []
    private var terminated = false
    private var workerFinished = false
    private var releasingLease = false
    private var leaseReleased = false
    private var finished = false
    private var discardingTasks = 0
    private var completions: [() -> Void] = []
    private var resourceLease: MediaPlayerResourceLease?

    init(resourceLease: MediaPlayerResourceLease? = nil) {
        self.resourceLease = resourceLease
        super.init()
    }

    func loop() {
        while true {
            self.condition.lock()
            while self.tasks.isEmpty && !self.terminated {
                self.condition.wait()
            }
            guard !self.terminated else {
                self.condition.unlock()
                return
            }
            let task = self.tasks.removeFirst()
            self.condition.unlock()
            autoreleasepool {
                task()
            }
        }
    }

    @discardableResult
    func enqueue(_ task: @escaping () -> Void) -> Bool {
        self.condition.lock()
        guard !self.terminated else {
            self.condition.unlock()
            return false
        }
        self.tasks.append(task)
        self.condition.signal()
        self.condition.unlock()
        return true
    }

    func terminate(completion: (() -> Void)? = nil) {
        self.condition.lock()
        self.terminated = true
        var discarded: [() -> Void]? = self.tasks
        self.discardingTasks += 1
        self.tasks = []
        let finished = self.finished
        if !finished, let completion {
            self.completions.append(completion)
        }
        self.condition.broadcast()
        self.condition.unlock()
        // Reentrant cancellation callbacks see terminal state, not a live queue.
        self.cancellation.cancel()
        // Captures may reenter terminate/enqueue from deinit. Do not hold the
        // lock, but do not acknowledge before these captures have been dropped.
        withExtendedLifetime(discarded) {}
        discarded = nil
        self.condition.lock()
        self.discardingTasks -= 1
        let acknowledgement = self.takeAcknowledgementLocked()
        self.condition.unlock()
        acknowledgement?()
        if finished {
            completion?()
        }
    }

    func finishTermination() {
        self.condition.lock()
        assert(self.terminated)
        self.workerFinished = true
        let acknowledgement = self.takeAcknowledgementLocked()
        self.condition.unlock()
        acknowledgement?()
    }

    // Never wait on capture destruction: it can reenter this queue from deinit.
    // The last discarder or the worker delivers the acknowledgement, outside lock.
    private func takeAcknowledgementLocked() -> (() -> Void)? {
        guard self.workerFinished && self.discardingTasks == 0 && !self.finished else { return nil }
        if !self.leaseReleased {
            guard !self.releasingLease else { return nil }
            self.releasingLease = true
            let lease = self.resourceLease
            self.resourceLease = nil
            return { [self] in
                // A concurrent/reentrant terminate must join the wait until the
                // release action has returned, not merely until it was taken.
                lease?.release()
                self.condition.lock()
                self.leaseReleased = true
                self.releasingLease = false
                let acknowledgement = self.takeAcknowledgementLocked()
                self.condition.unlock()
                acknowledgement?()
            }
        }
        self.finished = true
        let completions = self.completions
        self.completions = []
        return {
            for completion in completions {
                completion()
            }
        }
    }
}
