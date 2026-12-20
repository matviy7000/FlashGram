import Foundation
import XCTest
import Postbox
import SwiftSignalKit
import TelegramCore
@testable import GGMusic

private final class DownloadHarness {
    var saved: [GGMusicTrack]
    let clock = GGMusicTestClock()
    var online: ((GGMusicTrack) -> Signal<FileMediaReference?, NoError>)?
    var fetch: ((MessageId, FileMediaReference) -> Signal<FetchResourceSourceType, FetchResourceError>)?
    var data: ((TelegramMediaFile) -> Signal<MediaResourceData, NoError>)?
    var artwork: ((GGMusicTrack) -> Signal<Bool, NoError>)?
    var events: [String] = []
    var copies: [(GGMusicTrack, GGMusicFileLease, (Bool) -> Void)] = []
    var removals: [[GGMusicTrack]] = []
    var dispatched: [() -> Void] = []
    private(set) var resolutions: [GGMusicTrack] = []
    lazy var queue = GGMusicDownloads(dependencies: self.dependencies)

    init(_ saved: [GGMusicTrack]) { self.saved = saved }

    var dependencies: GGMusicDownloadDependencies {
        return GGMusicDownloadDependencies(savedTracks: { [weak self] in self?.saved ?? [] },
            onlineReference: { [weak self] track in
                guard let self else { return .single(nil) }
                self.resolutions.append(track)
                return self.online?(track) ?? .single(.standalone(media: GGMusicFixtures.file()))
            }, fetch: { [weak self] messageId, reference in self?.fetch?(messageId, reference) ?? .never() },
            resourceData: { [weak self] file in self?.data?(file) ?? .never() },
            copy: { [weak self] _, track, lease, completion in
                self?.events.append("copy")
                self?.copies.append((track, lease, completion))
            }, remove: { [weak self] tracks, completion in
                self?.events.append("remove")
                self?.removals.append(tracks)
                completion?()
            }, scheduleTimeout: { [weak self] completion in self?.clock.schedule(completion) ?? EmptyDisposable },
            dispatchNext: { [weak self] in self?.dispatched.append($0) },
            cacheArtwork: { [weak self] track, _, _ in self?.artwork?(track) ?? .single(true) })
    }

    func completeData() {
        self.data = { _ in .single(MediaResourceData(path: "/fixture.audio", offset: 0, size: 4, complete: true)) }
    }

    func drain() {
        while !self.dispatched.isEmpty { self.dispatched.removeFirst()() }
    }
}

final class GGMusicDownloadTests: GGMusicTestCase {
    func testAudioDownloadWaitsForArtworkButMissingCoverDoesNotFailTheTrack() {
        ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let harness = DownloadHarness([track])
            let artwork = Promise<Bool>()
            harness.artwork = { _ in artwork.get() }
            harness.completeData()
            var state = GGMusicDownloadState()
            let observer = harness.queue.state.start(next: { state = $0 })
            defer { observer.dispose(); harness.queue.cancel() }
            harness.queue.start([track])
            XCTAssertEqual(harness.copies.count, 1)
            harness.copies[0].2(true)
            XCTAssertTrue(state.running)
            XCTAssertEqual(state.finished, 0)
            artwork.set(.single(false))
            harness.drain()
            XCTAssertFalse(state.running)
            XCTAssertEqual(state.finished, 1)
            XCTAssertEqual(state.failed, 0)
        }
    }
    func testNestedCancelSkipsObsoleteRunningStateForRemainingObservers() {
        ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let harness = DownloadHarness([track])
            let trigger = harness.queue.state.start(next: { state in
                if state.running { harness.queue.cancel() }
            })
            var received: [GGMusicDownloadState] = []
            let observer = harness.queue.state.start(next: { received.append($0) })
            defer { trigger.dispose(); observer.dispose(); harness.queue.cancel() }
            received.removeAll()

            harness.queue.start([track])
            XCTAssertEqual(received.count, 1)
            XCTAssertEqual(received.last?.running, false)
            XCTAssertEqual(received.last?.total, 1)
            XCTAssertTrue(harness.resolutions.isEmpty)
        }
    }

    func testNestedRestartSkipsOldCurrentTrackAndKeepsNewestCachedState() {
        ggMusicOnMain {
            let first = GGMusicFixtures.track(1)
            let second = GGMusicFixtures.track(2)
            let harness = DownloadHarness([first, second])
            harness.online = { _ in .never() }
            let trigger = harness.queue.state.start(next: { state in
                if state.currentId == first.id { harness.queue.start([second]) }
            })
            var received: [GGMusicDownloadState] = []
            let observer = harness.queue.state.start(next: { received.append($0) })
            defer { trigger.dispose(); observer.dispose(); harness.queue.cancel() }
            received.removeAll()

            harness.queue.start([first])
            XCTAssertFalse(received.contains(where: { $0.currentId == first.id }))
            XCTAssertEqual(received.last?.currentId, second.id)
            XCTAssertEqual(harness.resolutions, [second])
            var cached: GGMusicDownloadState?
            let late = harness.queue.state.start(next: { cached = $0 })
            defer { late.dispose() }
            XCTAssertEqual(cached?.currentId, second.id)
        }
    }

    func testFinishPublicationRestartSkipsOldProgressAndDoesNotDispatchOldNext() {
        ggMusicOnMain {
            let first = GGMusicFixtures.track(1)
            let second = GGMusicFixtures.track(2)
            let harness = DownloadHarness([first, second])
            harness.completeData()
            harness.online = { $0 == second ? .never() : .single(.standalone(media: GGMusicFixtures.file())) }
            let trigger = harness.queue.state.start(next: { state in
                if state.finished == 1 { harness.queue.start([second]) }
            })
            var received: [GGMusicDownloadState] = []
            let observer = harness.queue.state.start(next: { received.append($0) })
            defer { trigger.dispose(); observer.dispose(); harness.queue.cancel() }
            harness.queue.start([first])
            received.removeAll()

            harness.copies[0].2(true)
            XCTAssertFalse(received.contains(where: { $0.finished == 1 }))
            XCTAssertEqual(received.last?.currentId, second.id)
            XCTAssertTrue(harness.dispatched.isEmpty)
            XCTAssertEqual(harness.resolutions, [first, first, second])
        }
    }

    func testResetAndFinishRevokeCacheBeforeSourceDisposal() {
        ggMusicOnMain {
            for finish in [false, true] {
                let track = GGMusicFixtures.track()
                let harness = DownloadHarness([track])
                harness.completeData()
                let late = MetaDisposable()
                var received: [GGMusicDownloadState] = []
                harness.fetch = { [weak harness] _, _ in
                    Signal { _ in
                        ActionDisposable {
                            guard let harness else { return }
                            late.set(harness.queue.state.start(next: { received.append($0) }))
                            XCTAssertTrue(received.isEmpty, "old running cache replayed during disposal")
                        }
                    }
                }
                harness.queue.start([track])
                if finish { harness.copies[0].2(true) }
                else { harness.queue.cancel() }
                XCTAssertEqual(received.count, 1)
                XCTAssertNil(received.last?.currentId)
                XCTAssertEqual(received.last?.finished, finish ? 1 : 0)
                harness.queue.cancel()
                late.dispose()
                harness.fetch = nil
            }
        }
    }

    func testStaleConfirmationExternalTracksAndDuplicateIdsDoNotEnqueueExtraWork() throws {
        try ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let stale = try GGMusicFixtures.changed(track, ["title": "stale"])
            let external = GGMusicTrack(url: "https://music.youtube.com/watch?v=abcdefghijk")
            let harness = DownloadHarness([track, external])
            var latest: GGMusicDownloadState?
            let subscription = harness.queue.state.start(next: { latest = $0 })
            defer { harness.queue.cancel(); subscription.dispose() }
            harness.online = { _ in .never() }
            harness.queue.start([stale, external, track, track])
            XCTAssertEqual(latest?.total, 1)
            XCTAssertEqual(latest?.currentId, track.id)
            XCTAssertEqual(harness.resolutions, [track])
        }
    }

    func testDownloadRechecksServerAfterResourceCompletionBeforeCopy() {
        ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let harness = DownloadHarness([track])
            harness.completeData()
            harness.queue.start([track])
            defer { harness.queue.cancel() }
            XCTAssertEqual(harness.resolutions, [track, track])
            XCTAssertEqual(harness.copies.count, 1)
            XCTAssertEqual(harness.copies.first?.0, track)
            XCTAssertEqual(harness.copies.first?.1.isActive, true)
        }
    }

    func testStaleEmptyAndExternalStartsDoNotCancelActiveCopy() throws {
        try ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let stale = try GGMusicFixtures.changed(track, ["title": "old confirmation"])
            let external = GGMusicTrack(url: "https://music.youtube.com/watch?v=abcdefghijk")
            let harness = DownloadHarness([track, external])
            harness.completeData()
            var latest: GGMusicDownloadState?
            let subscription = harness.queue.state.start(next: { latest = $0 })
            defer { harness.queue.cancel(); subscription.dispose() }
            harness.queue.start([track])
            let state = latest
            for selection in [[], [stale], [external]] {
                harness.queue.start(selection)
                XCTAssertEqual(latest, state)
                XCTAssertTrue(harness.copies[0].1.isActive)
            }
            XCTAssertEqual(harness.copies.count, 1)
            XCTAssertEqual(harness.resolutions, [track, track])
        }
    }

    func testStaleEmptyAndExternalRemovalsDoNotCancelActiveCopy() throws {
        try ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let stale = try GGMusicFixtures.changed(track, ["title": "old confirmation"])
            let external = GGMusicTrack(url: "https://music.youtube.com/watch?v=abcdefghijk")
            let harness = DownloadHarness([track, external])
            harness.completeData()
            var latest: GGMusicDownloadState?
            let subscription = harness.queue.state.start(next: { latest = $0 })
            defer { harness.queue.cancel(); subscription.dispose() }
            harness.queue.start([track])
            let state = latest
            for selection in [[], [stale], [external]] {
                harness.queue.removeOffline(selection)
                XCTAssertEqual(latest, state)
                XCTAssertTrue(harness.copies[0].1.isActive)
            }
            XCTAssertTrue(harness.removals.isEmpty)
            XCTAssertEqual(harness.copies.count, 1)
        }
    }

    func testRevokedSecondReferenceFailsWithoutCopy() {
        ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let harness = DownloadHarness([track])
            harness.completeData()
            var calls = 0
            harness.online = { _ in
                calls += 1
                return .single(calls == 1 ? .standalone(media: GGMusicFixtures.file()) : nil)
            }
            var latest: GGMusicDownloadState?
            let subscription = harness.queue.state.start(next: { latest = $0 })
            defer { subscription.dispose() }
            harness.queue.start([track])
            harness.drain()
            XCTAssertEqual(calls, 2)
            XCTAssertTrue(harness.copies.isEmpty)
            XCTAssertEqual(latest?.failed, 1)
            XCTAssertEqual(latest?.finished, 1)
            XCTAssertEqual(latest?.running, false)
        }
    }

    func testEmptyReferenceAndEmptyResourceCompletionFailWithoutWaitingForTimeout() {
        ggMusicOnMain {
            for emptyReference in [true, false] {
                let track = GGMusicFixtures.track()
                let harness = DownloadHarness([track])
                if emptyReference { harness.online = { _ in .complete() } }
                else { harness.data = { _ in .complete() } }
                var latest: GGMusicDownloadState?
                let subscription = harness.queue.state.start(next: { latest = $0 })
                harness.queue.start([track])
                harness.drain()
                XCTAssertEqual(latest?.running, false)
                XCTAssertEqual(latest?.failed, 1)
                XCTAssertEqual(harness.clock.disposals, 1)
                XCTAssertTrue(harness.copies.isEmpty)
                subscription.dispose()
            }
        }
    }

    func testCancelRevokesCopyLeaseAndIgnoresLateCompletionAndDeadline() {
        ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let harness = DownloadHarness([track])
            harness.completeData()
            var latest: GGMusicDownloadState?
            let subscription = harness.queue.state.start(next: { latest = $0 })
            defer { subscription.dispose() }
            harness.queue.start([track])
            XCTAssertEqual(harness.copies.count, 1)
            harness.queue.cancel()
            XCTAssertFalse(harness.copies[0].1.isActive)
            harness.copies[0].2(true)
            harness.clock.fire()
            harness.drain()
            XCTAssertEqual(latest?.running, false)
            XCTAssertEqual(latest?.finished, 0)
            XCTAssertEqual(latest?.failed, 0)
        }
    }

    func testFinishDisposalRestartWinsWithoutOldProgressOrNextJob() {
        ggMusicOnMain {
            let first = GGMusicFixtures.track(1)
            let second = GGMusicFixtures.track(2)
            let harness = DownloadHarness([first, second])
            harness.completeData()
            harness.online = { $0 == second ? .never() : .single(.standalone(media: GGMusicFixtures.file())) }
            harness.fetch = { [weak harness] id, _ in
                return Signal { _ in
                    ActionDisposable {
                        guard id == first.message, let harness else { return }
                        XCTAssertFalse(harness.copies[0].1.isActive)
                        harness.queue.start([second])
                    }
                }
            }
            var latest: GGMusicDownloadState?
            let subscription = harness.queue.state.start(next: { latest = $0 })
            defer { harness.queue.cancel(); subscription.dispose() }
            harness.queue.start([first])
            harness.copies[0].2(true)
            harness.drain()
            XCTAssertEqual(latest?.running, true)
            XCTAssertEqual(latest?.currentId, second.id)
            XCTAssertEqual(latest?.finished, 0)
            XCTAssertEqual(harness.resolutions, [first, first, second])
        }
    }

    func testAcceptedReplacementQueuesCleanupBeforeDisposalCanRestartSameIdCopy() throws {
        try ggMusicOnMain {
            let first = GGMusicFixtures.track()
            let replacement = try GGMusicFixtures.changed(first, ["title": "accepted replacement"])
            let harness = DownloadHarness([first])
            harness.completeData()
            var disposed = false
            harness.fetch = { [weak harness] _, _ in
                Signal { _ in
                    ActionDisposable {
                        guard !disposed, let harness else { return }
                        disposed = true
                        harness.events.append("dispose")
                        XCTAssertFalse(harness.copies[0].1.isActive)
                        harness.queue.start([replacement])
                    }
                }
            }
            harness.queue.start([first])
            harness.events = []
            harness.saved = [replacement]
            harness.queue.updateTracks([replacement])
            defer { harness.queue.cancel() }
            XCTAssertEqual(harness.events, ["remove", "dispose", "copy"])
            XCTAssertEqual(harness.removals, [[first]])
            XCTAssertEqual(harness.copies.count, 2)
            XCTAssertFalse(harness.copies[0].1.isActive)
            XCTAssertTrue(harness.copies[1].1.isActive)
            XCTAssertNotEqual(GGMusicLibrary.offlineFileName(first), GGMusicLibrary.offlineFileName(replacement))
            harness.copies[0].2(true)
            XCTAssertTrue(harness.copies[1].1.isActive)
        }
    }

    func testRejectedSnapshotHasNoCleanupOrCancellationSideEffects() throws {
        try ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let unaccepted = try GGMusicFixtures.changed(track, ["title": "rejected"])
            let harness = DownloadHarness([track])
            harness.completeData()
            harness.queue.start([track])
            defer { harness.queue.cancel() }
            harness.queue.updateTracks([unaccepted])
            XCTAssertTrue(harness.removals.isEmpty)
            XCTAssertTrue(harness.copies[0].1.isActive)
        }
    }

    func testOfflineRemovalEnqueuesBeforeProgressObserverRestart() {
        ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let harness = DownloadHarness([track])
            harness.completeData()
            var restart = false
            let subscription = harness.queue.state.start(next: { state in
                if restart && !state.running {
                    restart = false
                    harness.queue.start([track])
                }
            })
            defer { harness.queue.cancel(); subscription.dispose() }
            harness.queue.start([track])
            harness.events = []
            restart = true
            harness.queue.removeOffline([track])
            XCTAssertEqual(harness.events, ["remove", "copy"])
            XCTAssertEqual(harness.removals, [[track]])
            XCTAssertFalse(harness.copies[0].1.isActive)
            XCTAssertTrue(harness.copies[1].1.isActive)
        }
    }

    func testDroppingOwnerCancelsPendingCopyWithoutRetainingAccountOwner() {
        ggMusicOnMain {
            let track = GGMusicFixtures.track()
            let harness = DownloadHarness([track])
            harness.completeData()
            var owner: GGMusicDownloads? = GGMusicDownloads(dependencies: harness.dependencies)
            weak var weakOwner = owner
            owner?.start([track])
            let retainedState = owner!.state
            XCTAssertEqual(harness.copies.count, 1)
            owner = nil
            XCTAssertNil(weakOwner)
            XCTAssertFalse(harness.copies[0].1.isActive)
            harness.copies[0].2(true)
            var received = 0
            let late = retainedState.start(next: { _ in received += 1 })
            defer { late.dispose() }
            XCTAssertEqual(received, 0)
        }
    }
}
