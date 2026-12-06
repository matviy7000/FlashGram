import Foundation
import XCTest

final class SharedMediaPlayerControlTests: XCTestCase {
    func testStaleDisplayedOwnerCannotControlReplacementOrStopVoicePlayback() {
        let shown = SharedControlTestPlayer(account: 1)
        let replacement = SharedControlTestPlayer(account: 1)
        let harness = SharedControlTestHarness(shown)
        harness.current = replacement

        XCTAssertFalse(harness.perform())
        XCTAssertEqual(harness.preparations, 0)
        XCTAssertEqual(shown.controls, 0)
        XCTAssertEqual(replacement.controls, 0)
    }

    func testSamePlaylistInstanceInAnotherAccountIsNotAuthorized() {
        let shown = SharedControlTestPlayer(account: 1)
        let otherAccount = SharedControlTestPlayer(account: 2, playlist: shown.playlist)
        let harness = SharedControlTestHarness(shown)
        harness.current = otherAccount

        XCTAssertFalse(harness.perform())
        XCTAssertEqual(harness.preparations, 0)
        XCTAssertEqual(otherAccount.controls, 0)
    }

    func testInvalidatedPlaylistCannotPrepareOrControl() {
        let player = SharedControlTestPlayer(account: 1)
        let harness = SharedControlTestHarness(player)
        harness.valid = false

        XCTAssertFalse(harness.perform())
        XCTAssertEqual(harness.preparations, 0)
        XCTAssertEqual(player.controls, 0)
    }

    func testEmptySlotCannotPrepareOrControl() {
        let player = SharedControlTestPlayer(account: 1)
        let harness = SharedControlTestHarness(player)
        harness.current = nil

        XCTAssertFalse(harness.perform())
        XCTAssertEqual(harness.preparations, 0)
        XCTAssertEqual(player.controls, 0)
    }

    func testOwnedPlayerReceivesExactlyOneCommandAfterPreparation() {
        let player = SharedControlTestPlayer(account: 1)
        let harness = SharedControlTestHarness(player)
        let initialGeneration = player.generation
        harness.onControl = { [weak harness] in XCTAssertEqual(harness?.preparations, 1) }

        XCTAssertTrue(harness.perform())
        XCTAssertEqual(harness.preparations, 1)
        XCTAssertEqual(player.controls, 1)
        XCTAssertNotEqual(player.generation, initialGeneration)
    }

    func testPreparationReplacementDoesNotRetargetEvenWithSameAccountAndPlaylist() {
        let player = SharedControlTestPlayer(account: 1)
        let replacement = SharedControlTestPlayer(account: 1, playlist: player.playlist)
        let harness = SharedControlTestHarness(player)
        harness.onPrepare = { [weak harness] in harness?.current = replacement }

        XCTAssertFalse(harness.perform())
        XCTAssertEqual(harness.preparations, 1)
        XCTAssertEqual(player.controls, 0)
        XCTAssertEqual(replacement.controls, 0)
    }

    func testPreparationNestedControlCannotBeOverwrittenByOuterCommand() {
        let player = SharedControlTestPlayer(account: 1)
        let harness = SharedControlTestHarness(player)
        harness.onPrepare = { player.generation = UUID() }

        XCTAssertFalse(harness.perform())
        XCTAssertEqual(player.controls, 0)
    }

    func testPreparationInvalidationRejectsCommandWithoutChangingPlayerIdentity() {
        let player = SharedControlTestPlayer(account: 1)
        let harness = SharedControlTestHarness(player)
        harness.onPrepare = { [weak harness] in harness?.valid = false }

        XCTAssertFalse(harness.perform())
        XCTAssertEqual(player.controls, 0)
    }

    func testAuthorizationReentryCannotPrepareOrControlReplacement() {
        let player = SharedControlTestPlayer(account: 1)
        let replacement = SharedControlTestPlayer(account: 1, playlist: player.playlist)
        let harness = SharedControlTestHarness(player)
        harness.onAuthorize = { [weak harness] in harness?.current = replacement }

        XCTAssertFalse(harness.perform())
        XCTAssertEqual(harness.preparations, 0)
        XCTAssertEqual(player.controls, 0)
        XCTAssertEqual(replacement.controls, 0)
    }

    func testSecondAuthorizationReentryCannotControlReplacement() {
        let player = SharedControlTestPlayer(account: 1)
        let replacement = SharedControlTestPlayer(account: 1, playlist: player.playlist)
        let harness = SharedControlTestHarness(player)
        var authorizations = 0
        harness.onAuthorize = { [weak harness] in
            authorizations += 1
            if authorizations == 2 { harness?.current = replacement }
        }

        XCTAssertFalse(harness.perform())
        XCTAssertEqual(harness.preparations, 1)
        XCTAssertEqual(player.controls, 0)
        XCTAssertEqual(replacement.controls, 0)
    }

    func testControlFailureIsReturnedWithoutRetrying() {
        let player = SharedControlTestPlayer(account: 1)
        let harness = SharedControlTestHarness(player)
        harness.acceptsControl = false

        XCTAssertFalse(harness.perform())
        XCTAssertEqual(player.controls, 1)
    }

    func testReplacementDuringCommandIsNotReportedAsCurrentOrRetried() {
        let player = SharedControlTestPlayer(account: 1)
        let replacement = SharedControlTestPlayer(account: 1, playlist: player.playlist)
        let harness = SharedControlTestHarness(player)
        harness.onControl = { [weak harness] in harness?.current = replacement }

        XCTAssertFalse(harness.perform())
        XCTAssertEqual(player.controls, 1)
        XCTAssertEqual(replacement.controls, 0)
    }

    func testNestedControlDuringCommandIsRejectedByItsOwnGeneration() {
        let player = SharedControlTestPlayer(account: 1)
        let harness = SharedControlTestHarness(player)
        harness.onControl = { player.generation = UUID() }

        XCTAssertFalse(harness.perform())
        XCTAssertEqual(harness.preparations, 1)
        XCTAssertEqual(player.controls, 1)
    }

    func testInvalidationDuringCommandIsNotReportedAsSuccess() {
        let player = SharedControlTestPlayer(account: 1)
        let harness = SharedControlTestHarness(player)
        harness.onControl = { [weak harness] in harness?.valid = false }

        XCTAssertFalse(harness.perform())
        XCTAssertEqual(player.controls, 1)
    }

    func testAuthorizationNestedControlCannotBeOverwrittenByPreparation() {
        let player = SharedControlTestPlayer(account: 1)
        let harness = SharedControlTestHarness(player)
        harness.onAuthorize = { player.generation = UUID() }

        XCTAssertFalse(harness.perform())
        XCTAssertEqual(harness.preparations, 0)
        XCTAssertEqual(player.controls, 0)
    }

    func testSecondAuthorizationNestedControlCannotBeOverwrittenByCommand() {
        let player = SharedControlTestPlayer(account: 1)
        let harness = SharedControlTestHarness(player)
        var authorizations = 0
        harness.onAuthorize = {
            authorizations += 1
            if authorizations == 2 { player.generation = UUID() }
        }

        XCTAssertFalse(harness.perform())
        XCTAssertEqual(harness.preparations, 1)
        XCTAssertEqual(player.controls, 0)
    }

    func testCommandDoesNotRetainHarnessOrPlayerAfterReturn() {
        weak var releasedHarness: SharedControlTestHarness?
        weak var releasedPlayer: SharedControlTestPlayer?
        do {
            let player = SharedControlTestPlayer(account: 1)
            let harness = SharedControlTestHarness(player)
            releasedHarness = harness
            releasedPlayer = player
            harness.onAuthorize = { [weak harness] in XCTAssertNotNil(harness) }
            harness.onPrepare = { [weak harness] in XCTAssertNotNil(harness) }
            harness.onControl = { [weak harness] in XCTAssertNotNil(harness) }
            XCTAssertTrue(harness.perform())
        }

        XCTAssertNil(releasedHarness)
        XCTAssertNil(releasedPlayer)
    }
}

private final class SharedControlTestPlayer {
    let account: Int
    let playlist: NSObject
    var generation = UUID()
    var controls = 0

    init(account: Int, playlist: NSObject = NSObject()) {
        self.account = account
        self.playlist = playlist
    }
}

/// The production handover gate; only player storage and audio-session effects are fake.
private final class SharedControlTestHarness {
    private let account: Int
    private let playlist: NSObject
    var current: SharedControlTestPlayer?
    var valid = true
    var acceptsControl = true
    var preparations = 0
    var onAuthorize: (() -> Void)?
    var onPrepare: (() -> Void)?
    var onControl: (() -> Void)?

    init(_ shown: SharedControlTestPlayer) {
        self.account = shown.account
        self.playlist = shown.playlist
        self.current = shown
    }

    func perform() -> Bool {
        return performSharedMediaPlayerControl(currentPlayer: { self.current }, isAuthorized: { player in
            let authorized = player.account == self.account && player.playlist === self.playlist && self.valid
            self.onAuthorize?()
            return authorized
        }, generation: { $0.generation }, prepare: {
            self.preparations += 1
            self.onPrepare?()
        }, control: { player in
            let token = UUID()
            player.generation = token
            player.controls += 1
            self.onControl?()
            return self.acceptsControl && self.valid && player.generation == token
        })
    }
}
