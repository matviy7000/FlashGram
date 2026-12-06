import Foundation
import XCTest
import Postbox
import SwiftSignalKit
import TelegramCore
@testable import GGMusic

final class GGMusicChannelScanTests: GGMusicTestCase {
    private func page(_ messages: [Message] = [], completed: Bool = true,
        next: (() -> Signal<GGMusicScanPage, NoError>)? = nil) -> GGMusicScanPage {
        return GGMusicScanPage(messages: messages, totalCount: 10, completed: completed, next: next)
    }

    func testCumulativePagesDeduplicateAndNeverImportOtherPeerOrProtectedMedia() {
        ggMusicOnMain {
            let clock = GGMusicTestClock()
            var dispatched: [() -> Void] = []
            let scan = GGMusicChannelScan(scheduleTimeout: clock.schedule, dispatchNext: { dispatched.append($0) })
            let first = GGMusicFixtures.message(id: 1)
            let second = GGMusicFixtures.message(id: 2)
            let otherPeer = PeerId(namespace: Namespaces.Peer.CloudChannel, id: ._internalFromInt64Value(43))
            let last = self.page([first, second, GGMusicFixtures.message(id: 3, peerId: otherPeer),
                GGMusicFixtures.message(id: 4, protectedPeer: true)])
            var results: [([GGMusicTrack], Bool, Bool)] = []
            scan.start(peerId: GGMusicFixtures.peerId, source: {
                .single(self.page([first], completed: false, next: { .single(last) }))
            }, update: { tracks, _, complete, running in results.append((tracks, complete, running)) })
            XCTAssertEqual(results.count, 1)
            XCTAssertEqual(results[0].0.count, 1)
            XCTAssertFalse(results[0].1)
            XCTAssertTrue(results[0].2)
            XCTAssertEqual(dispatched.count, 1)
            dispatched.removeFirst()()
            XCTAssertEqual(results.last?.0.compactMap { $0.message?.id }, [1, 2])
            XCTAssertEqual(results.last?.0.first?.id, results[0].0.first?.id)
            XCTAssertEqual(results.last?.1, true)
            XCTAssertEqual(results.last?.2, false)
        }
    }

    func testStalledPaginationStopsAsIncomplete() {
        ggMusicOnMain {
            let scan = GGMusicChannelScan(scheduleTimeout: { _ in EmptyDisposable }, dispatchNext: { $0() })
            let message = GGMusicFixtures.message()
            var pages = 0
            var complete: Bool?
            scan.start(peerId: GGMusicFixtures.peerId, source: {
                .single(self.page([message], completed: false, next: {
                    pages += 1
                    return .single(self.page([message], completed: false, next: { XCTFail("stalled page repeated"); return .never() }))
                }))
            }, update: { _, _, value, running in if !running { complete = value } })
            XCTAssertEqual(pages, 1)
            XCTAssertEqual(complete, false)
        }
    }

    func testEmptySignalIsIncompleteButCompletedEmptyPageIsSuccess() {
        ggMusicOnMain {
            let scan = GGMusicChannelScan(scheduleTimeout: { _ in EmptyDisposable })
            var results: [Bool] = []
            scan.start(peerId: GGMusicFixtures.peerId, source: { .complete() },
                update: { tracks, _, complete, running in XCTAssertTrue(tracks.isEmpty); XCTAssertFalse(running); results.append(complete) })
            scan.start(peerId: GGMusicFixtures.peerId, source: { .single(self.page()) },
                update: { _, _, complete, running in XCTAssertFalse(running); results.append(complete) })
            XCTAssertEqual(results, [false, true])
        }
    }

    func testCancelDetachesBeforeDisposalStartedReplacement() {
        ggMusicOnMain {
            let clock = GGMusicTestClock()
            let scan = GGMusicChannelScan(scheduleTimeout: clock.schedule)
            let old = GGMusicTestSource<GGMusicScanPage>()
            let replacement = GGMusicTestSource<GGMusicScanPage>()
            var results = 0
            old.onDispose = { [weak scan] in
                scan?.start(peerId: GGMusicFixtures.peerId, source: { replacement.signal }, update: { _, _, _, _ in results += 1 })
            }
            scan.start(peerId: GGMusicFixtures.peerId, source: { old.signal }, update: { _, _, _, _ in XCTFail("cancelled scan published") })
            scan.cancel()
            old.emit(self.page([GGMusicFixtures.message()]))
            clock.fire(0) // Even a stale timer cannot terminate the new run.
            replacement.emit(self.page())
            XCTAssertEqual(results, 1)
            XCTAssertEqual(old.disposals, 1)
            XCTAssertEqual(clock.disposals, 2)
        }
    }

    func testStartDoesNotOverwriteReplacementStartedWhileDisposingPreviousRun() {
        ggMusicOnMain {
            let scan = GGMusicChannelScan(scheduleTimeout: { _ in EmptyDisposable })
            let old = GGMusicTestSource<GGMusicScanPage>()
            let replacement = GGMusicTestSource<GGMusicScanPage>()
            var results = 0
            old.onDispose = { [weak scan] in
                scan?.start(peerId: GGMusicFixtures.peerId, source: { replacement.signal }, update: { _, _, _, _ in results += 1 })
            }
            scan.start(peerId: GGMusicFixtures.peerId, source: { old.signal }, update: { _, _, _, _ in XCTFail("old run published") })
            scan.start(peerId: GGMusicFixtures.peerId, source: { XCTFail("outer restart replaced newer run"); return .never() },
                update: { _, _, _, _ in XCTFail("outer restart published") })
            replacement.emit(self.page())
            XCTAssertEqual(results, 1)
        }
    }

    func testTimeoutDisposalReplacementSuppressesOldIncompletePublication() {
        ggMusicOnMain {
            let clock = GGMusicTestClock()
            let scan = GGMusicChannelScan(scheduleTimeout: clock.schedule)
            let old = GGMusicTestSource<GGMusicScanPage>()
            let replacement = GGMusicTestSource<GGMusicScanPage>()
            var results = 0
            old.onDispose = { [weak scan] in
                scan?.start(peerId: GGMusicFixtures.peerId, source: { replacement.signal }, update: { _, _, _, _ in results += 1 })
            }
            scan.start(peerId: GGMusicFixtures.peerId, source: { old.signal }, update: { _, _, _, _ in XCTFail("superseded timeout published") })
            clock.fire()
            replacement.emit(self.page())
            XCTAssertEqual(results, 1)
        }
    }

    func testQueuedPaginationCannotConstructSourceAfterReplacement() {
        ggMusicOnMain {
            var dispatched: [() -> Void] = []
            let scan = GGMusicChannelScan(scheduleTimeout: { _ in EmptyDisposable }, dispatchNext: { dispatched.append($0) })
            scan.start(peerId: GGMusicFixtures.peerId, source: {
                .single(self.page([GGMusicFixtures.message()], completed: false, next: { XCTFail("stale continuation executed"); return .never() }))
            }, update: { _, _, _, _ in })
            XCTAssertEqual(dispatched.count, 1)
            scan.start(peerId: GGMusicFixtures.peerId, source: { .single(self.page()) }, update: { _, _, _, _ in })
            dispatched.removeFirst()()
        }
    }

    func testTimerDisposalCanReplaceRunWithoutProcessingOldPage() {
        ggMusicOnMain {
            let clock = GGMusicTestClock()
            let scan = GGMusicChannelScan(scheduleTimeout: clock.schedule)
            let old = GGMusicTestSource<GGMusicScanPage>()
            var results = 0
            clock.onDispose = { [weak scan, weak clock] in
                clock?.onDispose = nil
                scan?.start(peerId: GGMusicFixtures.peerId, source: { .single(self.page()) }, update: { _, _, _, _ in results += 1 })
            }
            scan.start(peerId: GGMusicFixtures.peerId, source: { old.signal }, update: { _, _, _, _ in XCTFail("old page published") })
            old.emit(self.page([GGMusicFixtures.message()]))
            XCTAssertEqual(results, 1)
        }
    }

    func testSourceConstructionReplacementIsNotSubscribedByOldRun() {
        ggMusicOnMain {
            let scan = GGMusicChannelScan(scheduleTimeout: { _ in EmptyDisposable })
            let old = GGMusicTestSource<GGMusicScanPage>()
            var results = 0
            scan.start(peerId: GGMusicFixtures.peerId, source: {
                scan.start(peerId: GGMusicFixtures.peerId, source: { .single(self.page()) }, update: { _, _, _, _ in results += 1 })
                return old.signal
            }, update: { _, _, _, _ in XCTFail("old constructed source published") })
            XCTAssertEqual(old.subscriptions, 0)
            XCTAssertEqual(results, 1)
        }
    }
}
