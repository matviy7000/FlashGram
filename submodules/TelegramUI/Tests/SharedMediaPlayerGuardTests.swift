import Foundation
import XCTest

final class SharedMediaPlayerGuardTests: XCTestCase {
    func testTerminalTeardownRevokesCallbacksThenStopsBeforeDisposal() {
        let player = SharedMediaPlayerGuard()
        let item = SharedMediaPlayerGuard()
        var events: [String] = []
        XCTAssertTrue(player.terminate(revoke: {
            XCTAssertFalse(player.isValid)
            item.invalidate()
            events.append("revoke")
        }, stop: {
            XCTAssertFalse(item.perform({ XCTFail("old EOF resumed playback") }))
            events.append("pause")
        }, dispose: {
            XCTAssertEqual(events, ["revoke", "pause"])
            events.append("source disposal / file cleanup")
        }))
        XCTAssertEqual(events, ["revoke", "pause", "source disposal / file cleanup"])
    }

    func testReentrantTerminalTeardownDoesNotRepeatOrTouchReplacement() {
        let old = SharedMediaPlayerGuard()
        let replacement = SharedMediaPlayerGuard()
        var events: [String] = []
        XCTAssertTrue(old.terminate(revoke: {}, stop: {
            events.append("old pause")
            XCTAssertFalse(old.terminate(revoke: { XCTFail("double revoke") },
                stop: { XCTFail("double pause") }, dispose: { XCTFail("double disposal") }))
            replacement.perform({ events.append("replacement play") })
        }, dispose: {
            XCTAssertTrue(replacement.isValid)
            events.append("old disposal")
        }))
        XCTAssertFalse(old.terminate(revoke: { XCTFail("deinit repeated teardown") },
            stop: { XCTFail("deinit repeated pause") }, dispose: { XCTFail("deinit repeated disposal") }))
        XCTAssertEqual(events, ["old pause", "replacement play", "old disposal"])
    }

    func testCurrentStartupAppliesOrderThenLooping() {
        var effects: [String] = []
        let guardValue = SharedMediaPlayerGuard()
        XCTAssertTrue(guardValue.perform({ effects.append("order") }, { effects.append("looping") }))
        XCTAssertEqual(effects, ["order", "looping"])
    }

    func testReentrantReplacementDuringOrderNeverAppliesObsoleteLooping() {
        var current = UUID()
        let token = current
        var effects: [String] = []
        let guardValue = SharedMediaPlayerGuard()
        XCTAssertFalse(guardValue.perform(isCurrent: { current == token }, {
            effects.append("order")
            current = UUID()
        }, {
            effects.append("obsolete looping")
        }))
        XCTAssertEqual(effects, ["order"])
    }

    func testReplacementDuringLoopingRejectsRemainingStartup() {
        var current = true
        var effects: [String] = []
        let guardValue = SharedMediaPlayerGuard()
        XCTAssertFalse(guardValue.perform(isCurrent: { current }, {
            effects.append("order")
        }, {
            effects.append("looping")
            current = false
        }))
        XCTAssertEqual(effects, ["order", "looping"])
    }

    func testObsoleteStartupDoesNotTouchPlaylist() {
        let guardValue = SharedMediaPlayerGuard()
        XCTAssertFalse(guardValue.perform(isCurrent: { false }, { XCTFail("obsolete startup") }))
    }

    func testQueuedEndOfReplacedItemCannotAdvanceOrRestartNewItem() {
        let oldItem = SharedMediaPlayerGuard()
        let newItem = SharedMediaPlayerGuard()
        var effects: [String] = []
        let queuedEnd = { oldItem.perform({ effects.append("next") }) }
        oldItem.invalidate()
        XCTAssertFalse(queuedEnd())
        XCTAssertTrue(newItem.perform({ effects.append("new item") }))
        XCTAssertEqual(effects, ["new item"])
    }

    func testReentrantReplacementDuringRepeatSeekDoesNotPlayNewItem() {
        let item = SharedMediaPlayerGuard()
        var effects: [String] = []
        XCTAssertFalse(item.perform({
            effects.append("seek")
            item.invalidate()
        }, {
            effects.append("play")
        }))
        XCTAssertEqual(effects, ["seek"])
    }

    func testPlayerStopRejectsOtherwiseCurrentItemEnd() {
        let player = SharedMediaPlayerGuard()
        let item = SharedMediaPlayerGuard()
        player.invalidate()
        XCTAssertFalse(item.perform(isCurrent: { player.isValid }, { XCTFail("stopped player EOF") }))
        XCTAssertFalse(player.perform({ XCTFail("stopped player control") }))
    }
}
