import Foundation
import XCTest
import SwiftSignalKit
@testable import UniversalMediaPlayer

final class MediaPlayerLifecycleTests: XCTestCase {
    func testBufferingPublicationCanSynchronouslyPauseItsOwnSeek() {
        let h = LifecyclePlayerHarness()
        defer { h.close() }
        h.queue.sync {
            h.onStatus = { status in
                if case .buffering = status.status { h.context.pause(lostAudioSession: false) }
            }
            h.context.seek(timestamp: 9.0, action: .play)
            XCTAssertEqual(h.statuses.last?.status, .buffering(initial: false, whilePlaying: false, progress: 0.0, display: true))
            XCTAssertEqual(h.sources[0].subscribers.count, 1, "pause during publication must not abandon its seek")
            h.sources[0].succeed(timestamp: 9.0)
            XCTAssertEqual(h.statuses.last?.status, .paused)
            XCTAssertEqual(h.sources.count, 1)
        }
    }

    func testSameTimestampPendingSeekUsesLatestActionAndRate() {
        let h = LifecyclePlayerHarness()
        defer { h.close() }
        h.queue.sync {
            h.context.seek(timestamp: 9.0, action: .play)
            h.context.seek(timestamp: 9.0, action: .pause)
            XCTAssertEqual(h.statuses.last?.status, .buffering(initial: false, whilePlaying: false, progress: 0.0, display: true))
            h.context.setBaseRate(1.5)
            XCTAssertEqual(h.statuses.last?.status, .buffering(initial: false, whilePlaying: false, progress: 0.0, display: true))
            XCTAssertEqual(h.statuses.last?.baseRate, 1.5)
            h.sources[0].succeed(timestamp: 9.0)
            XCTAssertEqual(h.sources.count, 1)
            XCTAssertEqual(h.statuses.last?.status, .paused)
            XCTAssertEqual(h.statuses.last?.baseRate, 1.5)
            h.context.play()
            XCTAssertEqual(h.statuses.last?.status, .playing)
            XCTAssertEqual(h.sources.count, 1, "pause is resumable, not terminal")
        }
    }

    func testPendingPauseAndPlayAreAuthoritativeForEveryObserver() {
        let h = LifecyclePlayerHarness()
        defer { h.close() }
        h.queue.sync {
            var received: [MediaPlayerPlaybackStatus] = []
            h.onStatus = { status in
                if case .buffering = status.status { h.context.pause(lostAudioSession: false) }
            }
            let observer = h.status.signal.start(next: { received.append($0.status) })
            defer { observer.dispose() }
            h.context.seek(timestamp: 9.0, action: .play)
            let paused = MediaPlayerPlaybackStatus.buffering(initial: false, whilePlaying: false, progress: 0.0, display: true)
            let playing = MediaPlayerPlaybackStatus.buffering(initial: false, whilePlaying: true, progress: 0.0, display: true)
            XCTAssertEqual(received, [paused], "the outer whilePlaying=true snapshot is superseded")
            h.onStatus = nil
            h.context.play()
            XCTAssertEqual(received, [paused, playing])
            XCTAssertEqual(h.sources.count, 1)
            h.sources[0].succeed(timestamp: 9.0)
            XCTAssertEqual(received.last, .playing)
        }
    }

    func testLoadedPlayPublicationCannotFollowItsNestedPause() {
        let h = LifecyclePlayerHarness()
        defer { h.close() }
        h.queue.sync {
            h.context.seek(timestamp: 9.0, action: .pause)
            h.sources[0].succeed(timestamp: 9.0)
            var received: [MediaPlayerPlaybackStatus] = []
            let observer = h.status.signal.start(next: { received.append($0.status) })
            defer { observer.dispose() }
            received = []
            h.onStatus = { status in
                if status.status == .playing { h.context.pause(lostAudioSession: false) }
            }
            h.context.play()
            XCTAssertEqual(received, [.paused])
            let late = h.status.signal.start(next: { received.append($0.status) })
            defer { late.dispose() }
            XCTAssertEqual(received, [.paused, .paused])
            XCTAssertEqual(h.sources.count, 1, "nested pause preserves the loaded source")
        }
    }

    func testStopDuringPublicationRevokesRemainingObserversAndCachedStatus() {
        let h = LifecyclePlayerHarness()
        defer { h.close() }
        h.queue.sync {
            var received: [MediaPlayerStatus] = []
            h.onStatus = { _ in h.context.stop(completion: {}) }
            let observer = h.status.signal.start(next: { received.append($0) })
            defer { observer.dispose() }
            h.context.seek(timestamp: 9.0, action: .play)
            XCTAssertTrue(h.context.isStopped)
            XCTAssertTrue(h.sources[0].subscribers.isEmpty)
            let late = h.status.signal.start(next: { received.append($0) })
            defer { late.dispose() }
            XCTAssertTrue(received.isEmpty)
        }
    }

    func testRatePublicationCannotFollowItsNestedReplacement() {
        let h = LifecyclePlayerHarness()
        defer { h.close() }
        h.queue.sync {
            h.context.seek(timestamp: 9.0, action: .pause)
            var received: [Double] = []
            let observer = h.status.signal.start(next: { received.append($0.baseRate) })
            defer { observer.dispose() }
            received = []
            h.onStatus = { status in
                if status.baseRate == 1.5 { h.context.setBaseRate(2.0) }
            }
            h.context.setBaseRate(1.5)
            XCTAssertEqual(received, [2.0])
            h.sources[0].succeed(timestamp: 9.0)
            XCTAssertEqual(h.statuses.last?.baseRate, 2.0)
            XCTAssertEqual(h.sources.count, 1)
        }
    }

    func testFailureAndEmptyCompletionAreRetryableAndNeverEOF() {
        for failWithError in [true, false] {
            let h = LifecyclePlayerHarness()
            defer { h.close() }
            h.queue.sync {
                var ended = 0
                h.context.setActionAtEnd(.action { ended += 1 })
                h.context.seek(timestamp: 9.0, action: .play)
                if failWithError { h.sources[0].subscribers[0].putError(.generic) }
                else { h.sources[0].subscribers[0].putCompletion() }
                XCTAssertEqual(h.statuses.last?.status, .paused)
                XCTAssertEqual(ended, 0)
                XCTAssertEqual(h.sources[0].stopCalls, 1)
                h.context.play()
                h.sources[1].succeed(timestamp: 0.0)
                XCTAssertEqual(h.statuses.last?.status, .playing)
            }
        }
    }

    func testHandoverDisposalReentryWaitsForDetachedSourceAndDisposalReturn() {
        let h = LifecyclePlayerHarness()
        defer { h.close() }
        h.queue.sync {
            var acknowledgements = 0
            h.context.seek(timestamp: 1.0, action: .play)
            let source = h.sources[0]
            source.onSeekDispose = {
                h.context.stop { acknowledgements += 1 }
                source.finishStop()
                XCTAssertEqual(acknowledgements, 0, "dispose is still on the stack")
            }
            h.context.seek(timestamp: 2.0, action: .play)
            XCTAssertEqual(source.stopCalls, 1)
            XCTAssertEqual(acknowledgements, 1)
            XCTAssertEqual(h.sources.count, 1, "terminal stop prevents replacement construction")
        }
    }

    func testSourceStopReentryCannotAcknowledgeBeforeOldSeekDisposal() {
        let h = LifecyclePlayerHarness()
        defer { h.close() }
        h.queue.sync {
            var acknowledgements = 0
            h.context.seek(timestamp: 1.0, action: .play)
            let source = h.sources[0]
            source.acknowledgeStopImmediately = true
            source.onStop = { h.context.stop { acknowledgements += 1 } }
            source.onSeekDispose = { XCTAssertEqual(acknowledgements, 0) }
            h.context.seek(timestamp: 2.0, action: .play)
            XCTAssertEqual(source.seekDisposals, 1)
            XCTAssertEqual(acknowledgements, 1)
        }
    }

    func testFactoryReentryRetiresAbandonedSourceBeforeRepeatedStopAcknowledgements() {
        let h = LifecyclePlayerHarness()
        defer { h.close() }
        h.queue.sync {
            var acknowledgements = 0
            h.onMakeSource = { _ in h.context.stop { acknowledgements += 1 } }
            h.context.play()
            h.context.stop { acknowledgements += 1 }
            XCTAssertEqual(acknowledgements, 0)
            XCTAssertEqual(h.sources[0].stopCalls, 1)
            XCTAssertTrue(h.sources[0].subscribers.isEmpty)
            h.sources[0].finishStop()
            XCTAssertEqual(acknowledgements, 2)
            h.context.stop { acknowledgements += 1 }
            h.context.play()
            XCTAssertEqual(acknowledgements, 3)
            XCTAssertEqual(h.sources.count, 1)
        }
    }

    func testSignalConstructionReentryWaitsForLateDisposable() {
        let h = LifecyclePlayerHarness()
        defer { h.close() }
        h.queue.sync {
            var acknowledgements = 0
            h.onMakeSource = { source in
                source.acknowledgeStopImmediately = true
                source.onSeekStart = { h.context.stop { acknowledgements += 1 } }
                source.onSeekDispose = { XCTAssertEqual(acknowledgements, 0) }
            }
            h.context.play()
            XCTAssertEqual(h.sources[0].seekDisposals, 1)
            XCTAssertEqual(acknowledgements, 1)
        }
    }

    func testDelayedSeekResultCannotReplaceNewOwner() {
        let h = LifecyclePlayerHarness()
        defer { h.close() }
        let resultQueue = Queue()
        let gate = DispatchSemaphore(value: 0)
        let blocked = self.expectation(description: "result queue blocked")
        resultQueue.justDispatch { blocked.fulfill(); gate.wait() }
        self.wait(for: [blocked], timeout: 2.0)
        h.queue.sync {
            h.context.seek(timestamp: 1.0, action: .play)
            h.sources[0].succeed(timestamp: 1.0, resultQueue: resultQueue)
            h.context.seek(timestamp: 8.0, action: .pause)
            h.sources[1].succeed(timestamp: 8.0)
        }
        let checked = self.expectation(description: "late result rejected")
        gate.signal()
        resultQueue.justDispatch {
            h.queue.justDispatch {
                XCTAssertEqual(h.statuses.last?.timestamp, 8.0)
                XCTAssertEqual(h.statuses.last?.status, .paused)
                checked.fulfill()
            }
        }
        self.wait(for: [checked], timeout: 2.0)
    }

    func testRemovalReservationBlocksPlayerAcquisitionWithoutConstructingSource() {
        let path = "lifecycle-blocked-\(UUID().uuidString)"
        let entered = self.expectation(description: "removal owns path")
        let finished = self.expectation(description: "removal released")
        let gate = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            MediaPlayerResourceFile.remove(path: path) { entered.fulfill(); gate.wait() }
            finished.fulfill()
        }
        self.wait(for: [entered], timeout: 2.0)
        let h = LifecyclePlayerHarness(localFilePath: path)
        h.queue.sync {
            h.context.play()
            XCTAssertTrue(h.context.isStopped)
            XCTAssertTrue(h.sources.isEmpty)
        }
        h.close()
        gate.signal()
        self.wait(for: [finished], timeout: 2.0)
    }

    func testEOFRemainsResumableAndStatusReentryRevokesEndAction() {
        let h = LifecyclePlayerHarness()
        defer { h.close() }
        h.queue.sync {
            var ended = 0
            h.context.setActionAtEnd(.action { ended += 1 })
            h.context.play()
            h.sources[0].succeed(timestamp: 0.0, duration: 0.0)
            XCTAssertEqual(ended, 1)
            XCTAssertFalse(h.context.isStopped)
            h.onStatus = { status in
                if status.status == .paused { h.context.stop(completion: {}) }
            }
            h.context.play()
            h.sources[1].succeed(timestamp: 0.0, duration: 0.0)
            XCTAssertEqual(ended, 1, "a synchronous owner loss revokes the old EOF callback")
        }
    }
}
