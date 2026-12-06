import Foundation
import CoreMedia
import XCTest
import SwiftSignalKit
import TelegramAudio
@testable import UniversalMediaPlayer

final class MediaPlayerAudioRendererLifecycleTests: XCTestCase {
    private enum SessionActivationReentry {
        case stop
        case shutdown
        case replacement
    }

    func testManagerActivationStopsAfterSynchronousSetupOrOutputModeStop() {
        self.checkManagerActivationReentry(.stop)
    }

    func testManagerActivationStopsAfterSynchronousSetupOrOutputModeShutdown() {
        self.checkManagerActivationReentry(.shutdown)
    }

    func testManagerActivationDoesNotContinueOnReplacedSessionControl() {
        self.checkManagerActivationReentry(.replacement)
    }

    private func checkManagerActivationReentry(_ reentry: SessionActivationReentry) {
        for boundary in ["setup", "output"] {
            audioPlayerRendererQueue.sync {
                let session = LifecycleAudioSession()
                let renderer = lifecycleRenderer(session: .manager(session))
                defer {
                    renderer.shutdown(completion: {})
                    session.finishAllHolders()
                }
                let id = renderer.bufferContextId!
                var calls: [String] = []
                var acknowledged = false
                let call: (String) -> Void = { name in
                    calls.append(name)
                    guard name == boundary else { return }
                    switch reentry {
                    case .stop:
                        renderer.stop()
                    case .shutdown:
                        renderer.shutdown { acknowledged = true }
                    case .replacement:
                        renderer.stop()
                        renderer.start()
                        renderer.setRate(0.0)
                    }
                }
                let control = ManagedAudioSessionControl(setup: { _ in call("setup") }, activate: { _ in
                    // Deliberately keep the completion pending: no real audio graph.
                    call("activate")
                }, setOutputMode: { _ in call("output") }, setupAndActivate: { _, _ in
                    XCTFail("renderer must activate through the individual controls")
                }, setType: { _, completion in completion() })
                renderer.setRate(1.0)
                session.params[0].manualActivate(control)
                XCTAssertEqual(calls, boundary == "setup" ? ["setup"] : ["setup", "output"], "abandoned activation at \(boundary)")
                XCTAssertNil(renderer.audioGraph)
                renderer.enqueueSamples(Data(repeating: 0x44, count: 1024), sampleIndex: 0)
                XCTAssertEqual(lifecycleRender(id: id), Data(repeating: 0, count: 1024))
                switch reentry {
                case .shutdown:
                    XCTAssertTrue(renderer.paused)
                    XCTAssertFalse(acknowledged, "shutdown still owes holder detachment")
                    session.finishAllHolders()
                    XCTAssertTrue(acknowledged)
                    renderer.setRate(1.0)
                    XCTAssertEqual(session.params.count, 1)
                    XCTAssertEqual(lifecycleRender(id: id), Data(repeating: 0, count: 1024))
                case .stop, .replacement:
                    XCTAssertEqual(renderer.paused, reentry == .stop)
                    renderer.setRate(1.0)
                    XCTAssertEqual(session.params.count, 2, "resume must use the newer session only")
                    XCTAssertEqual(lifecycleRender(id: id), Data(repeating: 0x44, count: 1024))
                }
            }
        }
    }

    func testSynchronousSessionRequestPauseCannotBeOverwrittenByOlderRate() {
        audioPlayerRendererQueue.sync {
            var renderer: AudioPlayerRendererContext!
            var requests = 0
            renderer = lifecycleRenderer(session: .custom { _ in
                requests += 1
                renderer.setRate(0.0)
                return EmptyDisposable
            })
            defer { renderer.shutdown(completion: {}); renderer = nil }
            let id = renderer.bufferContextId!
            renderer.enqueueSamples(Data(repeating: 0x11, count: 1024), sampleIndex: 0)
            renderer.setRate(1.0)
            XCTAssertFalse(renderer.paused, "rate zero retains the acquired session")
            XCTAssertEqual(lifecycleRender(id: id), Data(repeating: 0, count: 1024))
            renderer.setRate(1.0)
            XCTAssertEqual(requests, 1, "resuming rate must not reacquire this session")
            XCTAssertEqual(lifecycleRender(id: id), Data(repeating: 0x11, count: 1024))
        }
    }

    func testSynchronousSessionRequestStopCannotBeOverwrittenByOlderRate() {
        audioPlayerRendererQueue.sync {
            var renderer: AudioPlayerRendererContext!
            var requests = 0
            renderer = lifecycleRenderer(session: .custom { _ in
                requests += 1
                if requests == 1 { renderer.stop() }
                return EmptyDisposable
            })
            defer { renderer.shutdown(completion: {}); renderer = nil }
            let id = renderer.bufferContextId!
            renderer.setRate(1.0)
            renderer.enqueueSamples(Data(repeating: 0x22, count: 1024), sampleIndex: 0)
            XCTAssertTrue(renderer.paused)
            XCTAssertEqual(lifecycleRender(id: id), Data(repeating: 0, count: 1024))
            renderer.setRate(1.0)
            XCTAssertEqual(requests, 2, "resumable stop must allow a fresh session")
            XCTAssertEqual(lifecycleRender(id: id), Data(repeating: 0x22, count: 1024))
        }
    }

    func testSynchronousSessionReplacementKeepsNewerPausedRate() {
        audioPlayerRendererQueue.sync {
            var renderer: AudioPlayerRendererContext!
            var requests = 0
            renderer = lifecycleRenderer(session: .custom { _ in
                requests += 1
                if requests == 1 {
                    renderer.stop()
                    renderer.start()
                    renderer.setRate(0.0)
                }
                return EmptyDisposable
            })
            defer { renderer.shutdown(completion: {}); renderer = nil }
            let id = renderer.bufferContextId!
            renderer.enqueueSamples(Data(repeating: 0x33, count: 1024), sampleIndex: 0)
            renderer.setRate(1.0)
            XCTAssertEqual(requests, 2)
            XCTAssertFalse(renderer.paused)
            XCTAssertEqual(lifecycleRender(id: id), Data(repeating: 0, count: 1024))
            renderer.setRate(1.0)
            XCTAssertEqual(requests, 2)
            XCTAssertEqual(lifecycleRender(id: id), Data(repeating: 0x33, count: 1024))
        }
    }

    func testShutdownSilencesCallbackBeforeDelayedHolderAcknowledgement() {
        audioPlayerRendererQueue.sync {
            let holder = LifecycleSessionHolder()
            var control: MediaPlayerAudioSessionCustomControl?
            let renderer = lifecycleRenderer(session: .custom { control = $0; return holder })
            renderer.setRate(1.0)
            let id = renderer.bufferContextId!
            renderer.enqueueSamples(Data(repeating: 0x11, count: 1024), sampleIndex: 0)
            XCTAssertEqual(lifecycleRender(id: id), Data(repeating: 0x11, count: 1024))
            renderer.enqueueSamples(Data(repeating: 0x22, count: 1024), sampleIndex: 256)

            var acknowledgements = 0
            renderer.shutdown { acknowledgements += 1 }
            renderer.shutdown { acknowledgements += 1 }
            XCTAssertEqual(acknowledgements, 0)
            XCTAssertEqual(holder.disposeCalls, 1)
            XCTAssertEqual(lifecycleRender(id: id), Data(repeating: 0, count: 1024))
            control?.activate()
            control?.deactivate()
            renderer.setRate(1.0)
            renderer.enqueueSamples(Data(repeating: 0x33, count: 1024), sampleIndex: 0)
            XCTAssertNil(renderer.audioGraph)
            XCTAssertEqual(lifecycleRender(id: id), Data(repeating: 0, count: 1024))
            holder.finish()
            XCTAssertEqual(acknowledgements, 2)
            renderer.shutdown { acknowledgements += 1 }
            XCTAssertEqual(acknowledgements, 3)
        }
    }

    func testShutdownWaitsForBothCurrentAndRetiringHolders() {
        audioPlayerRendererQueue.sync {
            var holders: [LifecycleSessionHolder] = []
            let renderer = lifecycleRenderer(session: .custom { _ in
                let holder = LifecycleSessionHolder()
                holders.append(holder)
                return holder
            })
            renderer.start()
            renderer.stop()
            renderer.start()
            XCTAssertEqual(holders.count, 2)
            XCTAssertEqual(holders[0].disposeCalls, 1)
            var acknowledged = false
            renderer.shutdown { acknowledged = true }
            holders[1].finish()
            XCTAssertFalse(acknowledged)
            holders[0].finish()
            XCTAssertTrue(acknowledged)
        }
    }

    func testSynchronousCustomRequestStopWaitsForReturnedOrdinaryDisposable() {
        audioPlayerRendererQueue.sync {
            var renderer: AudioPlayerRendererContext!
            var acknowledged = false
            var disposed = false
            renderer = lifecycleRenderer(session: .custom { _ in
                renderer.shutdown { acknowledged = true }
                XCTAssertFalse(acknowledged, "the request has not returned its holder")
                return ActionDisposable {
                    XCTAssertFalse(acknowledged)
                    disposed = true
                }
            })
            renderer.start()
            XCTAssertTrue(disposed)
            XCTAssertTrue(acknowledged)
            XCTAssertTrue(renderer.paused)
            renderer = nil
        }
    }

    func testRetiringHolderReentryWaitsForAcknowledgedDisposalReturn() {
        audioPlayerRendererQueue.sync {
            let holder = LifecycleSessionHolder()
            var requests = 0
            let renderer = lifecycleRenderer(session: .custom { _ in
                requests += 1
                return holder
            })
            renderer.start()
            renderer.stop()
            var acknowledgements = 0
            holder.onDispose = {
                renderer.shutdown { acknowledgements += 1 }
                holder.finish()
                XCTAssertEqual(acknowledgements, 0, "acknowledged dispose is still on the stack")
            }
            renderer.start()
            holder.onDispose = nil
            XCTAssertEqual(holder.disposeCalls, 1)
            XCTAssertEqual(requests, 1, "shutdown during handover must prevent a new request")
            XCTAssertEqual(acknowledgements, 1)
            renderer.shutdown { acknowledgements += 1 }
            XCTAssertEqual(acknowledgements, 2)
        }
    }

    func testCustomDeactivateReentryCannotStopNewSessionGeneration() {
        audioPlayerRendererQueue.sync {
            var renderer: AudioPlayerRendererContext!
            var controls: [MediaPlayerAudioSessionCustomControl] = []
            var holders: [LifecycleSessionHolder] = []
            var pausedCalls = 0
            renderer = lifecycleRenderer(session: .custom { control in
                controls.append(control)
                let holder = LifecycleSessionHolder()
                holders.append(holder)
                return holder
            }, audioPaused: {
                pausedCalls += 1
                renderer.stop()
                renderer.start()
            })
            renderer.start()
            controls[0].deactivate()
            XCTAssertFalse(renderer.paused)
            XCTAssertEqual(holders.count, 2)
            controls[0].deactivate()
            XCTAssertEqual(pausedCalls, 1, "old generation callbacks are terminal")
            renderer.shutdown(completion: {})
            for holder in holders { holder.finish() }
            renderer = nil
        }
    }

    func testManagerDeactivateReentryCannotStopNewSessionGeneration() {
        audioPlayerRendererQueue.sync {
            let session = LifecycleAudioSession()
            var renderer: AudioPlayerRendererContext!
            renderer = lifecycleRenderer(session: .manager(session), audioPaused: {
                renderer.stop()
                renderer.start()
            })
            renderer.start()
            var completed = false
            let disposable = session.params[0].deactivate(false).start(completed: { completed = true })
            XCTAssertTrue(completed)
            XCTAssertFalse(renderer.paused)
            XCTAssertEqual(session.holders.count, 2)
            disposable.dispose()
            renderer.shutdown(completion: {})
            for holder in session.holders { holder.finish() }
            renderer = nil
        }
    }

    func testFlushAndShutdownRejectFramesAlreadyTakenOnSourceQueue() throws {
        for terminal in [false, true] {
            let frame = try lifecyclePCMFrame(bytes: 1024)
            let sourceQueue = DispatchQueue(label: "lifecycle-frame-reply")
            let gate = DispatchSemaphore(value: 0)
            let taken = self.expectation(description: "frame taken before cancellation")
            var renderer: AudioPlayerRendererContext!
            var id: Int32 = 0
            audioPlayerRendererQueue.sync {
                renderer = lifecycleRenderer()
                id = renderer.bufferContextId
                renderer.beginRequestingFrames(queue: sourceQueue, takeFrame: {
                    taken.fulfill()
                    gate.wait()
                    return .frame(frame)
                })
            }
            self.wait(for: [taken], timeout: 2.0)
            audioPlayerRendererQueue.sync {
                if terminal {
                    renderer.shutdown(completion: {})
                } else {
                    renderer.flushBuffers(at: CMTime(value: 88200, timescale: 44100), completion: {})
                    renderer.enqueueSamples(Data(repeating: 0x22, count: 1024), sampleIndex: 88200)
                    renderer.setRate(1.0)
                }
            }
            let checked = self.expectation(description: "late frame rejected")
            gate.signal()
            sourceQueue.async {
                audioPlayerRendererQueue.async {
                    let expected = Data(repeating: terminal ? 0 : 0x22, count: 1024)
                    XCTAssertEqual(lifecycleRender(id: id), expected)
                    XCTAssertEqual(lifecycleRender(id: id), Data(repeating: 0, count: 1024))
                    renderer.shutdown(completion: {})
                    renderer = nil
                    checked.fulfill()
                }
            }
            self.wait(for: [checked], timeout: 2.0)
        }
    }

    func testOverflowDrainsWholeAndPartialTailsWithoutDeadlockOrTimestampLoss() throws {
        for seconds in [7, 12] {
            let frame = try lifecyclePCMFrame(bytes: 44100 * 4 * seconds, sampleIndex: 441000)
            let sourceQueue = DispatchQueue(label: "lifecycle-overflow")
            var renderer: AudioPlayerRendererContext!
            let requested = self.expectation(description: "oversize frame requested")
            audioPlayerRendererQueue.sync {
                renderer = lifecycleRenderer()
                renderer.setRate(1.0)
                renderer.beginRequestingFrames(queue: sourceQueue, takeFrame: {
                    requested.fulfill()
                    return .frame(frame)
                })
            }
            self.wait(for: [requested], timeout: 2.0)
            let checked = self.expectation(description: "overflow drained")
            sourceQueue.async {
                audioPlayerRendererQueue.async {
                    // Stop requesting after this frame, but retain all its overflow.
                    renderer.endRequestingFrames()
                    let id = renderer.bufferContextId!
                    XCTAssertEqual(lifecycleRender(id: id, frames: 44100 * 5), Data(repeating: 0x11, count: 44100 * 4 * 5))
                    renderer.setBaseRate(1.5)
                    let nextSeconds = min(seconds - 5, 5)
                    XCTAssertEqual(lifecycleRender(id: id, frames: 44100 * nextSeconds), Data(repeating: 0x11, count: 44100 * 4 * nextSeconds))
                    XCTAssertEqual(CMTimeGetSeconds(CMTimebaseGetTime(renderer.controlTimebase)), 15.0, accuracy: 0.1, "overflow must continue at its original sample index")
                    if seconds > 10 {
                        renderer.setBaseRate(1.0)
                        XCTAssertEqual(lifecycleRender(id: id, frames: 44100 * (seconds - 10)), Data(repeating: 0x11, count: 44100 * 4 * (seconds - 10)))
                        XCTAssertEqual(CMTimeGetSeconds(CMTimebaseGetTime(renderer.controlTimebase)), 20.0, accuracy: 0.1)
                    }
                    XCTAssertEqual(lifecycleRender(id: id), Data(repeating: 0, count: 1024))
                    renderer.shutdown(completion: {})
                    renderer = nil
                    checked.fulfill()
                }
            }
            self.wait(for: [checked], timeout: 3.0)
        }
    }

    func testRepeatedLowWaterChecksShareSinglePendingFrameRequest() throws {
        let frame = try lifecyclePCMFrame(bytes: 44100 * 4 * 3)
        let sourceQueue = DispatchQueue(label: "lifecycle-pending-frame")
        let gate = DispatchSemaphore(value: 0)
        let taken = self.expectation(description: "one pending frame")
        var renderer: AudioPlayerRendererContext!
        var requests = 0
        audioPlayerRendererQueue.sync {
            renderer = lifecycleRenderer()
            renderer.beginRequestingFrames(queue: sourceQueue, takeFrame: {
                requests += 1
                if requests == 1 { taken.fulfill() }
                gate.wait()
                return .frame(frame)
            })
            for _ in 0 ..< 8 { renderer.checkBuffer() }
        }
        self.wait(for: [taken], timeout: 2.0)
        let checked = self.expectation(description: "only one reply queued")
        // Unblock all erroneous requests as well so a regression doesn't strand IO.
        for _ in 0 ..< 9 { gate.signal() }
        sourceQueue.async {
            audioPlayerRendererQueue.async {
                XCTAssertEqual(requests, 1)
                renderer.shutdown(completion: {})
                renderer = nil
                checked.fulfill()
            }
        }
        self.wait(for: [checked], timeout: 2.0)
    }

    func testBaseRateIsRetainedBeforeGraphAcquisitionAndInvalidRatesAreIgnored() {
        audioPlayerRendererQueue.sync {
            let renderer = lifecycleRenderer()
            renderer.setBaseRate(1.5)
            for rate in [0.0, -1.0, Double.infinity, Double.nan] { renderer.setBaseRate(rate) }
            XCTAssertEqual(renderer.baseRate, 1.5)
            XCTAssertNil(renderer.audioGraph)
            renderer.shutdown(completion: {})
            renderer.setBaseRate(2.0)
            XCTAssertEqual(renderer.baseRate, 1.5)
        }
    }
}
