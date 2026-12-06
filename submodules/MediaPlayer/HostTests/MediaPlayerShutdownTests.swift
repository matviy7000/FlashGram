import Foundation
import XCTest

/// Compiles the production lifetime helpers without UIKit, FFmpeg or an audio
/// device. All ordering checks use explicit gates, never timing sleeps.
final class MediaPlayerShutdownTests: XCTestCase {
    private final class Trace {
        private let lock = NSLock()
        private var events: [String] = []

        func add(_ event: String) {
            self.lock.lock()
            self.events.append(event)
            self.lock.unlock()
        }

        var values: [String] {
            self.lock.lock()
            let result = self.events
            self.lock.unlock()
            return result
        }
    }

    private final class OnDeinit {
        private let action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        deinit { self.action() }
    }

    private func wait(_ gate: DispatchSemaphore, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(gate.wait(timeout: .now() + 5.0), .success, file: file, line: line)
    }

    func testStopRevokesBeforeRequestAndSharesDelayedAcknowledgement() {
        let state = MediaPlayerStopState()
        var acknowledge: (() -> Void)?
        var requests = 0
        var completed: [Int] = []
        state.stop(request: { callback in
            XCTAssertTrue(state.isStopped)
            requests += 1
            acknowledge = callback
            state.stop(request: { _ in XCTFail("Repeated stop requested shutdown") }, completion: { completed.append(2) })
        }, completion: { completed.append(1) })
        XCTAssertEqual(requests, 1)
        XCTAssertTrue(completed.isEmpty)
        acknowledge?()
        XCTAssertEqual(completed, [1, 2])
        acknowledge?()
        state.stop(request: { _ in XCTFail("Finished stop requested shutdown") }, completion: { completed.append(3) })
        XCTAssertEqual(completed, [1, 2, 3])
        acknowledge = nil
    }

    func testSynchronousStopAcknowledgementAllowsReentrantCompletion() {
        let state = MediaPlayerStopState()
        var completed = 0
        state.stop(request: { $0() }, completion: {
            completed += 1
            state.stop(request: { _ in XCTFail("Reentrant stop restarted") }, completion: { completed += 1 })
        })
        XCTAssertEqual(completed, 2)
    }

    func testCancellationIsStickyAndCallbacksCanReenter() {
        let cancellation = MediaPlayerReadCancellation()
        var completed = 0
        let id = cancellation.register {
            XCTAssertTrue(cancellation.isCancelled)
            completed += 1
            XCTAssertNil(cancellation.register { completed += 1 })
            cancellation.cancel()
        }
        XCTAssertNotNil(id)
        cancellation.cancel()
        cancellation.cancel()
        XCTAssertEqual(completed, 2)
        XCTAssertNil(cancellation.register { completed += 1 })
        XCTAssertEqual(completed, 3)
    }

    private func registerProbe(_ cancellation: MediaPlayerReadCancellation, onDeinit: @escaping () -> Void) -> UUID? {
        let probe = OnDeinit(onDeinit)
        return cancellation.register { [probe] in withExtendedLifetime(probe) {} }
    }

    func testUnregisterDropsCallbackCapturesOutsideLock() throws {
        let cancellation = MediaPlayerReadCancellation()
        var destroyed = false
        let id = try XCTUnwrap(self.registerProbe(cancellation) {
            XCTAssertFalse(cancellation.isCancelled)
            cancellation.cancel()
            destroyed = true
        })
        cancellation.unregister(id)
        XCTAssertTrue(destroyed)
        XCTAssertTrue(cancellation.isCancelled)
    }

    func testReadWaitAcceptsOnlyFirstResult() {
        let cancellation = MediaPlayerReadCancellation()
        let wait = MediaPlayerReadWait<Int>(cancellations: [cancellation])
        XCTAssertTrue(wait.complete(42))
        XCTAssertFalse(wait.complete(43))
        XCTAssertEqual(wait.wait(), 42)
        cancellation.cancel()
    }

    func testReadWaitRejectsResultsDeliveredBeforeOrAfterCancellation() {
        let cancellation = MediaPlayerReadCancellation()
        let wait = MediaPlayerReadWait<Int>(cancellations: [cancellation])
        XCTAssertTrue(wait.complete(42))
        cancellation.cancel()
        XCTAssertNil(wait.wait())
        XCTAssertFalse(wait.complete(43))
        let late = MediaPlayerReadWait<Int>(cancellations: [cancellation])
        XCTAssertFalse(late.complete(44))
        XCTAssertNil(late.wait())
    }

    func testEitherReadCancellationWakesBlockedWorker() {
        let lifetime = MediaPlayerReadCancellation()
        let operation = MediaPlayerReadCancellation()
        let wait = MediaPlayerReadWait<Int>(cancellations: [lifetime, operation])
        let entered = DispatchSemaphore(value: 0)
        let completed = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            entered.signal()
            XCTAssertNil(wait.wait())
            completed.signal()
        }
        self.wait(entered)
        operation.cancel()
        self.wait(completed)
        lifetime.cancel()
        XCTAssertFalse(wait.complete(1))
    }

    private func completeProbe(_ wait: MediaPlayerReadWait<OnDeinit>, onDeinit: @escaping () -> Void) {
        XCTAssertTrue(wait.complete(OnDeinit(onDeinit)))
    }

    func testReadCancellationDropsDeliveredValueOutsideLock() {
        let cancellation = MediaPlayerReadCancellation()
        let wait = MediaPlayerReadWait<OnDeinit>(cancellations: [cancellation])
        var destroyed = false
        self.completeProbe(wait) {
            XCTAssertFalse(wait.complete(OnDeinit({})))
            destroyed = true
        }
        cancellation.cancel()
        XCTAssertTrue(destroyed)
        XCTAssertNil(wait.wait())
    }

    func testReadWaitDeinitUnregistersWithoutRetainCycle() {
        let cancellation = MediaPlayerReadCancellation()
        var wait: MediaPlayerReadWait<Int>? = MediaPlayerReadWait(cancellations: [cancellation])
        weak var weakWait = wait
        wait = nil
        XCTAssertNil(weakWait)
        cancellation.cancel()
    }

    func testLeaseReleaseIsIdempotentAndDeinitReleases() {
        var releases = 0
        var lease: MediaPlayerResourceLease? = MediaPlayerResourceLease { releases += 1 }
        lease?.release()
        lease?.release()
        lease = nil
        XCTAssertEqual(releases, 1)
        var implicit: MediaPlayerResourceLease? = MediaPlayerResourceLease { releases += 1 }
        XCTAssertNotNil(implicit)
        implicit = nil
        XCTAssertEqual(releases, 2)
    }

    func testRemovalWaitsForAllReadersAndRejectsNewAcquisitions() throws {
        let registry = MediaPlayerResourceRegistry()
        let first = try XCTUnwrap(registry.acquire(path: "track"))
        let second = try XCTUnwrap(registry.acquire(path: "track"))
        let reserved = DispatchSemaphore(value: 0)
        let completed = DispatchSemaphore(value: 0)
        let trace = Trace()
        DispatchQueue.global().async {
            registry.remove(path: "track", onReserved: { reserved.signal() }) {
                XCTAssertNil(registry.acquire(path: "track"))
                // Filesystem IO does not hold the registry lock.
                XCTAssertNotNil(registry.acquire(path: "other"))
                trace.add("removed")
            }
            completed.signal()
        }
        self.wait(reserved)
        XCTAssertNil(registry.acquire(path: "track"))
        first.release()
        XCTAssertTrue(trace.values.isEmpty)
        second.release()
        self.wait(completed)
        XCTAssertEqual(trace.values, ["removed"])
        XCTAssertNotNil(registry.acquire(path: "track"))
    }

    func testThrowingRemovalAlwaysReleasesReservation() {
        enum Failure: Error { case expected }
        let registry = MediaPlayerResourceRegistry()
        XCTAssertThrowsError(try registry.remove(path: "track") {
            XCTAssertNil(registry.acquire(path: "track"))
            throw Failure.expected
        })
        XCTAssertNotNil(registry.acquire(path: "track"))
    }

    func testOverlappingRemovalReservationsRemainExclusiveUntilBothFinish() {
        let registry = MediaPlayerResourceRegistry()
        let firstEntered = DispatchSemaphore(value: 0)
        let secondEntered = DispatchSemaphore(value: 0)
        let releaseFirst = DispatchSemaphore(value: 0)
        let releaseSecond = DispatchSemaphore(value: 0)
        let firstCompleted = DispatchSemaphore(value: 0)
        let secondCompleted = DispatchSemaphore(value: 0)
        defer { releaseFirst.signal(); releaseSecond.signal() }
        DispatchQueue.global().async {
            registry.remove(path: "track") {
                firstEntered.signal()
                self.wait(releaseFirst)
            }
            firstCompleted.signal()
        }
        self.wait(firstEntered)
        DispatchQueue.global().async {
            registry.remove(path: "track") {
                secondEntered.signal()
                self.wait(releaseSecond)
            }
            secondCompleted.signal()
        }
        self.wait(secondEntered)
        XCTAssertNil(registry.acquire(path: "track"))
        releaseFirst.signal()
        self.wait(firstCompleted)
        XCTAssertNil(registry.acquire(path: "track"))
        releaseSecond.signal()
        self.wait(secondCompleted)
        XCTAssertNotNil(registry.acquire(path: "track"))
    }

    func testTaskQueueTerminationDiscardsPendingWorkAndWaitsForWorker() {
        let queue = MediaPlayerThreadTaskQueue()
        var completed: [Int] = []
        XCTAssertTrue(queue.enqueue { XCTFail("Discarded task ran") })
        queue.terminate(completion: { completed.append(1) })
        queue.terminate(completion: { completed.append(2) })
        XCTAssertTrue(queue.cancellation.isCancelled)
        XCTAssertFalse(queue.enqueue { XCTFail("Late task ran") })
        XCTAssertTrue(completed.isEmpty)
        queue.loop()
        queue.finishTermination()
        queue.finishTermination()
        queue.terminate(completion: { completed.append(3) })
        XCTAssertEqual(completed, [1, 2, 3])
    }

    private func enqueueProbe(_ queue: MediaPlayerThreadTaskQueue, onDeinit: @escaping () -> Void) {
        let probe = OnDeinit(onDeinit)
        XCTAssertTrue(queue.enqueue { [probe] in withExtendedLifetime(probe) {} })
    }

    func testTaskQueueWaitsForDiscardedCaptureDestructionAndAllowsReentry() {
        let queue = MediaPlayerThreadTaskQueue()
        let trace = Trace()
        self.enqueueProbe(queue) {
            trace.add("destroying")
            queue.finishTermination()
            queue.terminate(completion: { trace.add("nested") })
            XCTAssertFalse(queue.enqueue {})
            XCTAssertEqual(trace.values, ["destroying"])
            trace.add("destroyed")
        }
        queue.terminate(completion: { trace.add("stopped") })
        XCTAssertEqual(trace.values, ["destroying", "destroyed", "stopped", "nested"])
    }

    func testTaskQueueReentrantStopDoesNotAcknowledgeInsideLeaseRelease() {
        weak var owner: MediaPlayerThreadTaskQueue?
        let trace = Trace()
        let lease = MediaPlayerResourceLease {
            trace.add("releasing")
            owner?.terminate(completion: { trace.add("nested") })
            XCTAssertEqual(trace.values, ["releasing"])
            trace.add("released")
        }
        let queue = MediaPlayerThreadTaskQueue(resourceLease: lease)
        owner = queue
        queue.terminate(completion: { trace.add("stopped") })
        queue.finishTermination()
        XCTAssertEqual(trace.values, ["releasing", "released", "stopped", "nested"])
    }

    func testTaskQueueConcurrentStopWaitsForInFlightLeaseRelease() {
        let releasing = DispatchSemaphore(value: 0)
        let allowRelease = DispatchSemaphore(value: 0)
        let completed = DispatchSemaphore(value: 0)
        let trace = Trace()
        defer { allowRelease.signal() }
        let lease = MediaPlayerResourceLease {
            releasing.signal()
            self.wait(allowRelease)
            trace.add("released")
        }
        let queue = MediaPlayerThreadTaskQueue(resourceLease: lease)
        queue.terminate(completion: { trace.add("first") })
        DispatchQueue.global().async {
            queue.finishTermination()
            completed.signal()
        }
        self.wait(releasing)
        queue.terminate(completion: { trace.add("second") })
        XCTAssertTrue(trace.values.isEmpty)
        allowRelease.signal()
        self.wait(completed)
        XCTAssertEqual(trace.values, ["released", "first", "second"])
    }

    func testTaskQueueCancellationWakesActiveReadBeforeWorkerCleanupAndLeaseRelease() {
        let trace = Trace()
        let entered = DispatchSemaphore(value: 0)
        let completed = DispatchSemaphore(value: 0)
        let queue = MediaPlayerThreadTaskQueue(resourceLease: MediaPlayerResourceLease { trace.add("lease") })
        XCTAssertTrue(queue.enqueue {
            let wait = MediaPlayerReadWait<Int>(cancellations: [queue.cancellation])
            entered.signal()
            XCTAssertNil(wait.wait())
            trace.add("read-ended")
        })
        DispatchQueue.global().async {
            queue.loop()
            trace.add("context-closed")
            queue.finishTermination()
            completed.signal()
        }
        self.wait(entered)
        queue.terminate(completion: { trace.add("stopped") })
        self.wait(completed)
        XCTAssertEqual(trace.values, ["read-ended", "context-closed", "lease", "stopped"])
    }
}
