import XCTest
import SwiftSignalKit
@testable import TelegramAudio

/// One client of the session, recording what the session did to it.
private final class TestClient {
    let name: String
    private let lock = NSLock()
    private var _events: [String] = []
    private(set) var control: ManagedAudioSessionControl?
    var disposable: Disposable?

    init(_ name: String) {
        self.name = name
    }

    var events: [String] {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self._events
    }

    func record(_ event: String, control: ManagedAudioSessionControl? = nil) {
        self.lock.lock()
        self._events.append(event)
        if let control {
            self.control = control
        }
        self.lock.unlock()
    }

    var activations: Int {
        return self.events.filter({ $0 == "activated" }).count
    }

    var deactivations: Int {
        return self.events.filter({ $0.hasPrefix("deactivated") }).count
    }
}

/// The values a signal delivered, from any thread.
private final class CollectedValues<T> {
    private let lock = NSLock()
    private var _values: [T] = []

    var values: [T] {
        self.lock.lock()
        defer {
            self.lock.unlock()
        }
        return self._values
    }

    func append(_ value: T) {
        self.lock.lock()
        self._values.append(value)
        self.lock.unlock()
    }
}

final class ConcurrentManagedAudioSessionTests: XCTestCase {
    private var clients: [TestClient] = []

    override func tearDown() {
        for client in self.clients {
            client.disposable?.dispose()
        }
        self.clients.removeAll()
        super.tearDown()
    }

    private func makeSession() -> (ConcurrentManagedAudioSession, RecordingAudioSessionBackend) {
        let backend = RecordingAudioSessionBackend()
        return (ConcurrentManagedAudioSession(backend: backend, observesSystemNotifications: false), backend)
    }

    /// Pushes a client that records activations and deactivations. With `requestSession` it asks
    /// for the session on activation the way most clients do (`setupAndActivate`).
    @discardableResult
    private func push(_ session: ManagedAudioSession, _ name: String, _ type: ManagedAudioSessionType, outputMode: AudioSessionOutputMode = .system, once: Bool = false, recordsDuringCalls: Bool = false, restartsAudioOnActivation: Bool = false, keepsSessionWhenIdle: Bool = false, fallbackPlayback: Bool = false, requestSession: Bool = true, synchronousDeactivation: Bool = false) -> TestClient {
        let client = TestClient(name)
        self.clients.append(client)
        client.disposable = session.push(params: ManagedAudioSessionClientParams(audioSessionType: type, outputMode: outputMode, once: once, restartsAudioOnActivation: restartsAudioOnActivation, recordsDuringCalls: recordsDuringCalls, fallbackPlayback: fallbackPlayback, keepsSessionWhenIdle: keepsSessionWhenIdle, manualActivate: { [weak client] control in
            client?.record("activated", control: control)
            if requestSession {
                control.setupAndActivate(synchronous: false, { _ in })
            }
        }, deactivate: { [weak client] temporary in
            client?.record("deactivated temporary=\(temporary)")
            if synchronousDeactivation {
                return .complete()
            }
            return Signal { subscriber in
                DispatchQueue.main.async {
                    subscriber.putCompletion()
                }
                return EmptyDisposable
            }
        }, headsetConnectionStatusChanged: { _ in }, availableOutputsChanged: { _, _ in }))
        return client
    }

    private func settle(_ seconds: Double = 0.3) {
        let settled = self.expectation(description: "settled")
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            settled.fulfill()
        }
        self.wait(for: [settled], timeout: seconds + 2.0)
    }

    // MARK: - Music while nothing sounds (GHOST)

    private func pushSong(_ session: ConcurrentManagedAudioSession, _ name: String) -> TestClient {
        session.setIdlePlayback(.continuing)
        let song = self.push(session, name, .play(mixWithOthers: false), restartsAudioOnActivation: true, keepsSessionWhenIdle: true)
        self.settle()
        return song
    }

    private func isActive(_ session: ConcurrentManagedAudioSession) -> Bool {
        let values = CollectedValues<Bool>()
        let disposable = session.isActive().start(next: { values.append($0) })
        self.settle(0.1)
        disposable.dispose()
        return values.values.last ?? false
    }

    // Giving the session up takes the player from the lock screen, and the headphones' Play finds nobody.
    func testPausedMusicKeepsTheSessionButNotTheAppRunning() {
        let (session, backend) = self.makeSession()
        let song = self.pushSong(session, "song")
        backend.clearLog()
        session.setIdlePlayback(.paused)
        song.disposable?.dispose()
        self.settle(0.6)
        session.dropAll()
        self.settle(1.2)
        XCTAssertFalse(backend.log.contains(where: { $0.contains("deactivate") }), "\(backend.log)")
        XCTAssertFalse(self.isActive(session))
        let again = self.pushSong(session, "again")
        XCTAssertEqual(again.activations, 1)
        XCTAssertTrue(self.isActive(session))
        session.setIdlePlayback(.none)
        again.disposable?.dispose()
        self.settle(1.4)
        XCTAssertTrue(backend.log.contains(where: { $0.contains("deactivate") }), "\(backend.log)")
    }

    func testTheSessionOutlivesTheGapBetweenTwoSongs() {
        let (session, backend) = self.makeSession()
        let song = self.pushSong(session, "one")
        backend.clearLog()
        song.disposable?.dispose()
        self.settle(1.5)
        XCTAssertFalse(backend.log.contains(where: { $0.contains("deactivate") }), "\(backend.log)")
        XCTAssertTrue(self.isActive(session))
        let next = self.pushSong(session, "two")
        XCTAssertEqual(next.activations, 1)
        XCTAssertEqual(next.deactivations, 0)
    }

    func testAVideoAfterPausedMusicReleasesTheSession() {
        let (session, backend) = self.makeSession()
        session.setIdlePlayback(.paused)
        let video = self.push(session, "video", .play(mixWithOthers: false), restartsAudioOnActivation: true)
        self.settle()
        video.disposable?.dispose()
        self.settle(1.4)
        XCTAssertTrue(backend.log.contains(where: { $0.contains("deactivate") }), "\(backend.log)")
    }

    func testPlayAfterAnotherAppTookTheKeptSession() {
        let (session, _) = self.makeSession()
        let song = self.pushSong(session, "one")
        session.setIdlePlayback(.paused)
        song.disposable?.dispose()
        self.settle(1.3)
        session.handleSystemInterruption(began: true, shouldResume: false)
        XCTAssertFalse(self.isActive(session))
        let again = self.pushSong(session, "two")
        XCTAssertEqual(again.activations, 1)
        XCTAssertTrue(self.isActive(session))
    }

    /// The inaudible sound that keeps a sideloaded app connected while it is in the background.
    private func pushDeliverySound(_ session: ConcurrentManagedAudioSession) -> TestClient {
        let sound = self.push(session, "delivery", .play(mixWithOthers: true), restartsAudioOnActivation: true, fallbackPlayback: true)
        self.settle()
        return sound
    }

    private func mixes(_ backend: RecordingAudioSessionBackend) -> Bool? {
        return backend.configuration?.isMixable
    }

    // In a session that mixes, iOS gives the headphones' button to another app.
    func testPausedMusicKeepsItsPlaceBesideTheDeliverySound() {
        let (session, backend) = self.makeSession()
        let delivery = self.pushDeliverySound(session)
        XCTAssertEqual(self.mixes(backend), true)
        let song = self.pushSong(session, "song")
        XCTAssertEqual(self.mixes(backend), false)
        backend.clearLog()
        song.disposable?.dispose()
        session.setIdlePlayback(.paused)
        self.settle(0.6)
        session.dropAll()
        self.settle(1.4)
        XCTAssertEqual(self.mixes(backend), false)
        XCTAssertFalse(backend.log.contains(where: { $0.contains("deactivate") }), "\(backend.log)")
        XCTAssertTrue(self.isActive(session))
        let again = self.pushSong(session, "again")
        XCTAssertEqual(again.activations, 1)
        XCTAssertEqual(self.mixes(backend), false)
        XCTAssertEqual(delivery.deactivations, 1)
    }

    // For a button that iOS chooses by what it hears, the delivery sound stops too. The session stays.
    func testPausedMusicKeepsTheSessionWhenTheDeliverySoundStops() {
        let (session, backend) = self.makeSession()
        let delivery = self.pushDeliverySound(session)
        let song = self.pushSong(session, "song")
        song.disposable?.dispose()
        session.setIdlePlayback(.paused)
        self.settle()
        backend.clearLog()
        delivery.disposable?.dispose()
        self.settle(1.4)
        XCTAssertFalse(backend.log.contains(where: { $0.contains("deactivate") }), "\(backend.log)")
        XCTAssertFalse(self.isActive(session))
        XCTAssertEqual(self.mixes(backend), false)
    }

    // The headphones went away, or the music was closed.
    func testMusicThatGivesWayLeavesASessionThatMixes() {
        let (session, backend) = self.makeSession()
        let delivery = self.pushDeliverySound(session)
        let song = self.pushSong(session, "song")
        song.disposable?.dispose()
        session.setIdlePlayback(.none)
        self.settle()
        XCTAssertEqual(self.mixes(backend), true)
        XCTAssertEqual(delivery.deactivations, 0)
        XCTAssertTrue(self.isActive(session))
    }

    func testAnotherAppTakesThePlaceOfPausedMusicAndMessagesGoOn() {
        let (session, backend) = self.makeSession()
        let delivery = self.pushDeliverySound(session)
        let song = self.pushSong(session, "song")
        song.disposable?.dispose()
        session.setIdlePlayback(.paused)
        self.settle()
        session.handleSystemInterruption(began: true, shouldResume: false)
        self.settle()
        XCTAssertEqual(self.mixes(backend), true)
        XCTAssertEqual(delivery.activations, 2)
        XCTAssertTrue(self.isActive(session))
        // The end of it may come much later, or never.
        session.handleSystemInterruption(began: false, shouldResume: true)
        self.settle()
        XCTAssertEqual(delivery.activations, 2)
        let again = self.pushSong(session, "again")
        XCTAssertEqual(again.activations, 1)
        XCTAssertEqual(self.mixes(backend), false)
    }

    func testTheGapBetweenTwoSongsKeepsItsPlaceBesideTheDeliverySound() {
        let (session, backend) = self.makeSession()
        _ = self.pushDeliverySound(session)
        let song = self.pushSong(session, "one")
        song.disposable?.dispose()
        self.settle(1.4)
        XCTAssertEqual(self.mixes(backend), false)
        XCTAssertEqual(self.pushSong(session, "two").activations, 1)
    }

    // iOS tells a suspended app that its session has ended only when it runs again, which can be after the Play that woke it.
    func testALateSuspensionNoticeDoesNotStopTheSongThatWokeTheApp() {
        let (session, _) = self.makeSession()
        let song = self.pushSong(session, "woken")
        session.handleSystemDeactivation()
        self.settle()
        XCTAssertEqual(song.activations, 2)
        XCTAssertEqual(song.deactivations, 0)
        session.handleSystemDeactivation()
        self.settle()
        XCTAssertEqual(song.deactivations, 1)
    }

    // MARK: - What coexists

    func testPlayerJoinsACallWithoutTouchingTheCallsSession() {
        let (session, backend) = self.makeSession()
        let call = self.push(session, "call", .voiceCall)
        self.settle()
        XCTAssertEqual(call.activations, 1)
        XCTAssertTrue(backend.log.contains("configure playAndRecord voiceChat options=7"), "\(backend.log)")

        backend.clearLog()
        let player = self.push(session, "player", .play(mixWithOthers: false))
        let sound = self.push(session, "sound", .play(mixWithOthers: true))
        self.settle()

        XCTAssertEqual(player.activations, 1, "a player is admitted under a call")
        XCTAssertEqual(sound.activations, 1)
        XCTAssertEqual(call.deactivations, 0, "the call keeps its session")
        XCTAssertEqual(backend.log, [], "nobody but the call writes to the session while the call is active")
    }

    func testPlaybackDoesNotStopARecording() {
        let (session, _) = self.makeSession()
        let recorder = self.push(session, "recorder", .voiceMessageRecording(beginWithTone: false, pauseMusicOnRecording: true))
        self.settle()
        let player = self.push(session, "player", .play(mixWithOthers: false))
        self.settle()
        XCTAssertEqual(recorder.deactivations, 0)
        XCTAssertEqual(player.activations, 1)
        XCTAssertTrue(session.getIsRecordingActive())
    }

    func testMixingRecordingDoesNotBouncePlayback() {
        let (session, backend) = self.makeSession()
        let player = self.push(session, "player", .play(mixWithOthers: false))
        self.settle()
        backend.clearLog()
        let camera = self.push(session, "camera", .record(speaker: false, video: true, withOthers: true))
        self.settle()

        XCTAssertEqual(player.deactivations, 0, "the stack deactivated playback temporarily here")
        XCTAssertEqual(camera.activations, 1)
        XCTAssertFalse(backend.log.contains("deactivate"), "deactivating the session would stop the player's I/O: \(backend.log)")
        // playback + mixing recorder: playAndRecord, video mode, HFP + A2DP, and NOT mixable (the
        // player interrupts other apps).
        XCTAssertTrue(backend.log.contains("configure playAndRecord videoRecording options=6"), "\(backend.log)")
    }

    func testMixableSoundDoesNotDisplaceAnyone() {
        let (session, _) = self.makeSession()
        let player = self.push(session, "player", .play(mixWithOthers: false))
        self.settle()
        let sound = self.push(session, "emoji", .ambient, once: true)
        self.settle()
        XCTAssertEqual(player.deactivations, 0)
        XCTAssertEqual(sound.activations, 1)
    }

    // MARK: - What still displaces or waits (as the stack does)

    func testANewForegroundPlayerSuspendsThePreviousOneUntilItGoes() {
        let (session, _) = self.makeSession()
        let first = self.push(session, "first", .play(mixWithOthers: false))
        self.settle()
        let second = self.push(session, "second", .playWithPossiblePortOverride)
        self.settle()
        XCTAssertEqual(first.events, ["activated", "deactivated temporary=false"])
        XCTAssertEqual(second.activations, 1)

        second.disposable?.dispose()
        self.settle()
        XCTAssertEqual(first.activations, 2, "the suspended player gets the session back, as a stack holder does")
    }

    func testARecorderWaitsBehindACall() {
        let (session, _) = self.makeSession()
        let call = self.push(session, "call", .voiceCall)
        self.settle()
        let recorder = self.push(session, "recorder", .record(speaker: false, video: false, withOthers: true))
        self.settle()
        XCTAssertEqual(call.deactivations, 0)
        XCTAssertEqual(recorder.activations, 0)
        XCTAssertEqual(recorder.deactivations, 0, "waiting is not being suspended: a recorder's deactivate stops its recording")

        call.disposable?.dispose()
        self.settle()
        XCTAssertEqual(recorder.activations, 1)
    }

    func testASecondCallWaitsForTheFirstHolderToGo() {
        // SharedCallAudioContext pushes the next call's holder before it retires the previous
        // context; the new holder must not start while the old one is there.
        let (session, _) = self.makeSession()
        let first = self.push(session, "first", .voiceCall)
        self.settle()
        let second = self.push(session, "second", .voiceCall)
        self.settle()
        XCTAssertEqual(first.deactivations, 0)
        XCTAssertEqual(second.activations, 0)
        first.disposable?.dispose()
        self.settle()
        XCTAssertEqual(second.activations, 1)
    }

    func testACallSuspendsPlaybackAndRecording() {
        let (session, _) = self.makeSession()
        let player = self.push(session, "player", .play(mixWithOthers: false))
        let recorder = self.push(session, "recorder", .record(speaker: false, video: false, withOthers: true))
        self.settle()
        let call = self.push(session, "call", .voiceCall)
        self.settle()
        XCTAssertEqual(player.deactivations, 1)
        XCTAssertEqual(recorder.deactivations, 1)
        XCTAssertEqual(call.activations, 1)
    }

    func testPauseMusicWhileRecordingStillPausesInAppPlayback() {
        let (session, _) = self.makeSession()
        let player = self.push(session, "player", .play(mixWithOthers: false))
        self.settle()
        let _ = self.push(session, "recorder", .voiceMessageRecording(beginWithTone: false, pauseMusicOnRecording: true))
        self.settle()
        XCTAssertEqual(player.events, ["activated", "deactivated temporary=false"])
    }

    func testInterruptionDeactivatesEveryoneButTheCall() {
        let (session, _) = self.makeSession()
        let call = self.push(session, "call", .voiceCall)
        let player = self.push(session, "player", .play(mixWithOthers: false))
        self.settle()
        session.dropAll()
        self.settle()
        XCTAssertEqual(call.deactivations, 0)
        XCTAssertEqual(player.deactivations, 1)
    }

    func testSystemPhoneInterruptionRestartsPlayingMusic() {
        let (session, backend) = self.makeSession()
        let player = self.push(session, "music", .play(mixWithOthers: false), restartsAudioOnActivation: true)
        self.settle()
        backend.clearLog()
        session.handleSystemInterruption(began: true, shouldResume: false)
        self.settle()
        XCTAssertEqual(player.activations, 1)
        XCTAssertEqual(player.deactivations, 0)
        XCTAssertTrue(backend.log.isEmpty)
        session.handleSystemInterruption(began: false, shouldResume: true)
        self.settle()
        XCTAssertEqual(player.activations, 2)
        XCTAssertEqual(player.deactivations, 0)
        XCTAssertTrue(backend.log.contains("activate"))
    }

    func testPausedMusicDoesNotRestartAfterPhoneInterruption() {
        let (session, _) = self.makeSession()
        let player = self.push(session, "music", .play(mixWithOthers: false), restartsAudioOnActivation: true)
        self.settle()
        session.handleSystemInterruption(began: true, shouldResume: false)
        player.disposable?.dispose()
        session.handleSystemInterruption(began: false, shouldResume: true)
        self.settle()
        XCTAssertEqual(player.activations, 1)
        let resumed = self.push(session, "music resumed", .play(mixWithOthers: false), restartsAudioOnActivation: true)
        self.settle()
        XCTAssertEqual(resumed.activations, 1)
    }

    func testSystemInterruptionWithoutResumeRecommendationPausesMusic() {
        let (session, _) = self.makeSession()
        let player = self.push(session, "music", .play(mixWithOthers: false), restartsAudioOnActivation: true)
        self.settle()
        session.handleSystemInterruption(began: true, shouldResume: false)
        session.handleSystemInterruption(began: false, shouldResume: false)
        self.settle()
        XCTAssertEqual(player.activations, 1)
        XCTAssertEqual(player.deactivations, 1)
    }

    // iOS interrupts playback when a car or headphones go away and never reports the end.
    func testPlayAfterAnInterruptionWithoutAnEndTakesTheSessionBack() {
        let (session, backend) = self.makeSession()
        let player = self.push(session, "music", .play(mixWithOthers: false), restartsAudioOnActivation: true)
        self.settle()
        session.handleSystemInterruption(began: true, shouldResume: false)
        self.settle()
        backend.clearLog()
        let next = self.push(session, "next song", .play(mixWithOthers: false), restartsAudioOnActivation: true)
        self.settle()
        XCTAssertEqual(next.activations, 1)
        XCTAssertEqual(player.activations, 1)
        XCTAssertEqual(player.deactivations, 1)
        XCTAssertTrue(backend.log.contains("activate"))
    }

    func testPlayDuringAPhoneCallWaitsForItsEnd() {
        let (session, backend) = self.makeSession()
        let player = self.push(session, "music", .play(mixWithOthers: false), restartsAudioOnActivation: true)
        self.settle()
        session.handleSystemInterruption(began: true, shouldResume: false)
        self.settle()
        player.disposable?.dispose()
        backend.failsActivation = true
        let next = self.push(session, "next song", .play(mixWithOthers: false), restartsAudioOnActivation: true)
        self.settle()
        XCTAssertEqual(next.activations, 0)
        backend.failsActivation = false
        session.handleSystemInterruption(began: false, shouldResume: true)
        self.settle()
        XCTAssertEqual(next.activations, 1)
    }

    func testExplicitPlayGoesOnAfterAnInterruptionWithoutAnEnd() {
        let (session, backend) = self.makeSession()
        let player = self.push(session, "music", .play(mixWithOthers: false), restartsAudioOnActivation: true)
        self.settle()
        session.handleSystemInterruption(began: true, shouldResume: false)
        backend.failsActivation = true
        session.reclaimAfterInterruption()
        self.settle()
        XCTAssertEqual(player.activations, 1)
        backend.failsActivation = false
        session.reclaimAfterInterruption()
        session.reclaimAfterInterruption()
        self.settle()
        XCTAssertEqual(player.activations, 2)
        XCTAssertEqual(player.deactivations, 0)
    }

    func testAShortSoundDoesNotEndTheWaitOfMusic() {
        let (session, _) = self.makeSession()
        let player = self.push(session, "music", .play(mixWithOthers: false), restartsAudioOnActivation: true)
        self.settle()
        session.handleSystemInterruption(began: true, shouldResume: false)
        let _ = self.push(session, "sound", .ambient)
        self.settle()
        XCTAssertEqual(player.deactivations, 0)
        session.handleSystemInterruption(began: false, shouldResume: true)
        self.settle()
        XCTAssertEqual(player.activations, 2)
    }

    func testRecordingWorksAfterAnInterruptionWithoutAnEnd() {
        let (session, _) = self.makeSession()
        let player = self.push(session, "music", .play(mixWithOthers: false), restartsAudioOnActivation: true)
        self.settle()
        session.handleSystemInterruption(began: true, shouldResume: false)
        let recorder = self.push(session, "recorder", .record(speaker: false, video: false, withOthers: true))
        self.settle()
        XCTAssertEqual(recorder.activations, 1)
        XCTAssertEqual(player.activations, 1, "music that another app has replaced must not start over it")
        XCTAssertEqual(player.deactivations, 1)
    }

    func testCarDisconnectionPausesPlaybackAndTheNextPlayStarts() {
        let (session, _) = self.makeSession()
        let player = self.push(session, "music", .play(mixWithOthers: false), restartsAudioOnActivation: true)
        self.settle()
        session.handleCarDisconnection()
        session.handleSystemInterruption(began: true, shouldResume: false)
        self.settle()
        XCTAssertEqual(player.deactivations, 1)
        let again = self.push(session, "music again", .play(mixWithOthers: false), restartsAudioOnActivation: true)
        self.settle()
        XCTAssertEqual(again.activations, 1)
    }

    func testCarDisconnectionLeavesACallAndARecordingAlone() {
        let (session, _) = self.makeSession()
        let call = self.push(session, "call", .voiceCall)
        self.settle()
        session.handleCarDisconnection()
        self.settle()
        XCTAssertEqual(call.deactivations, 0)
        let (otherSession, _) = self.makeSession()
        let recorder = self.push(otherSession, "recorder", .record(speaker: false, video: false, withOthers: false))
        self.settle()
        otherSession.handleCarDisconnection()
        self.settle()
        XCTAssertEqual(recorder.deactivations, 0)
    }

    // MARK: - The session underneath

    func testRelaxingAfterTheRecorderLeavesHappensInPlaceAndReappliesTheRoute() {
        let (session, backend) = self.makeSession()
        let _ = self.push(session, "player", .play(mixWithOthers: false))
        let recorder = self.push(session, "recorder", .record(speaker: false, video: false, withOthers: true))
        self.settle()
        backend.clearLog()
        recorder.disposable?.dispose()
        self.settle()
        XCTAssertEqual(backend.log, [
            "configure playback default options=0",
            "route play(mixWithOthers: false) system"
        ], "back to playback in place, with no deactivation; the category change reset the override")
    }

    func testMixableSetupBouncesOnlyWhenItIsAlone() {
        let (session, backend) = self.makeSession()
        let _ = self.push(session, "sound", .play(mixWithOthers: true))
        self.settle()
        XCTAssertEqual(Array(backend.log.prefix(2)), ["deactivate", "configure playback default options=1"], "alone, it bounces like the stack does")

        let (otherSession, otherBackend) = self.makeSession()
        let _ = self.push(otherSession, "player", .play(mixWithOthers: false))
        self.settle()
        otherBackend.clearLog()
        let _ = self.push(otherSession, "sound", .play(mixWithOthers: true))
        self.settle()
        XCTAssertFalse(otherBackend.log.contains("deactivate"), "next to a running player it must not: \(otherBackend.log)")
    }

    func testTighteningMixabilityReassertsActivation() {
        let (session, backend) = self.makeSession()
        let _ = self.push(session, "camera", .record(speaker: false, video: true, withOthers: true))
        self.settle()
        backend.clearLog()
        let _ = self.push(session, "player", .play(mixWithOthers: false))
        self.settle()
        XCTAssertEqual(Array(backend.log.prefix(2)), ["configure playAndRecord videoRecording options=6", "activate"], "\(backend.log)")
    }

    func testSessionIsReleasedWithNotifyOthersWhenTheLastHolderGoes() {
        let (session, backend) = self.makeSession()
        let recorder = self.push(session, "recorder", .record(speaker: false, video: false, withOthers: false))
        self.settle()
        backend.clearLog()
        recorder.disposable?.dispose()
        self.settle()
        XCTAssertEqual(backend.log, ["deactivate notify", "clear route"], "a recording releases at once")
    }

    /// Releasing at once is decided by the holder whose removal empties the session: a recorder that left
    /// earlier does not take the last player's grace away.
    func testSessionKeepsItsGraceAfterARecorderLeftBeforeTheLastPlayer() {
        let (session, backend) = self.makeSession()
        let player = self.push(session, "player", .play(mixWithOthers: false))
        let recorder = self.push(session, "recorder", .record(speaker: false, video: false, withOthers: true))
        self.settle()
        recorder.disposable?.dispose()
        self.settle()
        backend.clearLog()

        player.disposable?.dispose()
        self.settle()
        XCTAssertFalse(backend.log.contains("deactivate notify"), "a player's session keeps its grace: \(backend.log)")

        let graceOver = self.expectation(description: "grace over")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            graceOver.fulfill()
        }
        self.wait(for: [graceOver], timeout: 3.0)
        XCTAssertEqual(backend.log, ["deactivate notify", "clear route"])
    }

    /// A player admitted under CallKit plays in CallKit's session, which this object never configured.
    func testPlaybackIsReportedActiveUnderCallKit() {
        let (session, _) = self.makeSession()
        session.callKitActivatedAudioSession()
        let _ = self.push(session, "call", .voiceCall, requestSession: false)
        let _ = self.push(session, "player", .play(mixWithOthers: false))
        let values = CollectedValues<Bool>()
        let disposable = session.isPlaybackActive().start(next: { value in
            values.append(value)
        })
        self.settle()
        disposable.dispose()
        XCTAssertEqual(values.values.last, true, "\(values.values)")
    }

    // MARK: - CallKit

    /// Under CallKit the call never writes the session (CallKit configures and activates it), and
    /// the call's holder can go before CallKit's `didDeactivate` arrives.
    func testNobodyWritesTheSessionWhileCallKitOwnsIt() {
        let (session, backend) = self.makeSession()
        session.callKitActivatedAudioSession()
        let call = self.push(session, "call", .voiceCall, requestSession: false)
        let player = self.push(session, "player", .play(mixWithOthers: false))
        self.settle()
        XCTAssertEqual(player.activations, 1)

        call.disposable?.dispose()
        self.settle()
        XCTAssertEqual(backend.log, [], "the call's holder is gone but CallKit still owns the session")

        session.callKitDeactivatedAudioSession()
        self.settle()
        XCTAssertEqual(player.deactivations, 1, "CallKit's deactivation stopped the player's I/O: it pauses")
        XCTAssertEqual(player.activations, 1, "and is not activated again: an AVPlayer client's activation starts playback the user may have paused")
        XCTAssertEqual(backend.log, ["deactivate notify", "clear route"], "released, it lets the session go")
    }

    func testMediaWaitsUntilCallKitActivatesTheCallsSession() {
        // The call's holder exists from ringing (incoming) or from the start action (outgoing);
        // CallKit activates the session only on answer / connect.
        let (session, backend) = self.makeSession()
        let call = self.push(session, "call", .voiceCall, requestSession: false)
        let player = self.push(session, "player", .play(mixWithOthers: false))
        self.settle()
        XCTAssertEqual(call.activations, 1)
        XCTAssertEqual(player.activations, 0, "CallKit has not activated the call's session yet")
        XCTAssertEqual(player.deactivations, 0)

        session.callKitActivatedAudioSession()
        self.settle()
        XCTAssertEqual(player.activations, 1)
        XCTAssertEqual(backend.log, [], "the player joins CallKit's session unchanged")
    }

    func testMediaWaitsUntilACallWithoutCallKitHasSetUpItsSession() {
        let (session, backend) = self.makeSession()
        let call = self.push(session, "call", .voiceCall, requestSession: false)
        let player = self.push(session, "player", .play(mixWithOthers: false))
        self.settle()
        XCTAssertEqual(player.activations, 0)

        call.control?.setupAndActivate(synchronous: false, { _ in })
        self.settle()
        XCTAssertEqual(player.activations, 1)
        XCTAssertTrue(backend.log.contains("configure playAndRecord voiceChat options=7"), "\(backend.log)")
        XCTAssertFalse(backend.log.contains("configure playback default options=0"), "the player joins the call's session unchanged: \(backend.log)")
    }

    func testConfigurationIsRewrittenAfterACallKitCall() {
        // CallKit reconfigured the session underneath; the configuration this object last wrote is
        // no longer what the session has, even when the next one is equal to it.
        let (session, backend) = self.makeSession()
        let player = self.push(session, "player", .play(mixWithOthers: false), restartsAudioOnActivation: true)
        self.settle()
        XCTAssertTrue(backend.log.contains("configure playback default options=0"))
        backend.clearLog()

        session.callKitActivatedAudioSession()
        let call = self.push(session, "call", .voiceCall, requestSession: false)
        self.settle()
        XCTAssertEqual(player.deactivations, 1)
        call.disposable?.dispose()
        session.callKitDeactivatedAudioSession()
        self.settle()

        // Re-admitted when the call's holder goes, and restarted after CallKit's deactivation.
        XCTAssertEqual(player.activations, 3)
        XCTAssertTrue(backend.log.contains("configure playback default options=0"), "\(backend.log)")
    }

    func testSessionIsReleasedAfterACallKitCallThatNeverWroteIt() {
        // The call's output selection (`applyVoiceChatOutputModeInCurrentAudioSession`) pins the
        // preferred input; releasing the session clears it, as the stack always did.
        let (session, backend) = self.makeSession()
        session.callKitActivatedAudioSession()
        let call = self.push(session, "call", .voiceCall, requestSession: false)
        self.settle()
        call.disposable?.dispose()
        session.callKitDeactivatedAudioSession()
        self.settle()
        XCTAssertEqual(backend.log, ["deactivate notify", "clear route"])
    }

    // MARK: - Keeping playback going through a CallKit call's end

    /// A CallKit call with an opted-in player admitted under it. CallKit's deactivation at the call's end
    /// stops the player's I/O, but nothing should have interrupted it: the session is handed straight back.
    private func callKitCallWithRestartingPlayer() -> (ConcurrentManagedAudioSession, RecordingAudioSessionBackend, TestClient, TestClient) {
        let (session, backend) = self.makeSession()
        session.callKitActivatedAudioSession()
        let call = self.push(session, "call", .voiceCall, requestSession: false)
        let player = self.push(session, "player", .play(mixWithOthers: false), restartsAudioOnActivation: true)
        self.settle()
        XCTAssertEqual(player.activations, 1)
        return (session, backend, call, player)
    }

    func testOptedInPlayerIsRestartedNotDeactivatedWhenCallKitCallEnds() {
        let (session, backend, call, player) = self.callKitCallWithRestartingPlayer()
        call.disposable?.dispose()
        self.settle()
        backend.clearLog()

        session.callKitDeactivatedAudioSession()
        self.settle()
        XCTAssertEqual(player.deactivations, 0, "the player is not told it lost the session")
        XCTAssertEqual(player.activations, 2, "its activation runs again, restarting its audio")
        let log = backend.log
        guard let configure = log.firstIndex(of: "configure playback default options=0"), let activate = log.firstIndex(of: "activate") else {
            XCTFail("the session is set up for playback and activated: \(log)")
            return
        }
        XCTAssertLessThan(configure, activate, "\(log)")
    }

    func testRestartWaitsForTheCallsHolderWhenCallKitDeactivatesFirst() {
        let (session, backend, call, player) = self.callKitCallWithRestartingPlayer()
        session.callKitDeactivatedAudioSession()
        self.settle()
        XCTAssertEqual(player.deactivations, 0, "it stays admitted while the call's holder is still there")
        XCTAssertEqual(player.activations, 1)
        XCTAssertEqual(backend.log, [])

        call.disposable?.dispose()
        self.settle()
        XCTAssertEqual(player.activations, 2)
        XCTAssertEqual(player.deactivations, 0)
        XCTAssertTrue(backend.log.contains("configure playback default options=0"), "\(backend.log)")
    }

    /// A call suspends media that is already playing; a player waiting for its restart is no exception.
    func testNextCallSuspendsAPlayerWaitingForItsRestart() {
        let (session, _, call, player) = self.callKitCallWithRestartingPlayer()
        session.callKitDeactivatedAudioSession()
        let _ = self.push(session, "call2", .voiceCall, requestSession: false)
        call.disposable?.dispose()
        self.settle()
        session.callKitActivatedAudioSession()
        self.settle()
        XCTAssertEqual(player.deactivations, 1, "the next call suspends it")
        XCTAssertEqual(player.activations, 1, "it is not restarted into the next call")

        // Another update pass changes nothing.
        let sound = self.push(session, "sound", .play(mixWithOthers: true))
        self.settle()
        sound.disposable?.dispose()
        self.settle()
        XCTAssertEqual(player.deactivations, 1)
        XCTAssertEqual(player.activations, 1)
    }

    /// CallKit activates for the next call while the first call's holder is still there: the player is
    /// admitted next to that call (its session is live), so it restarts in CallKit's session; once the
    /// first call's holder goes, the next call suspends it, as a call suspends any media.
    func testNextCallSuspendsAPlayerRestartedBeforeTheFirstCallsHolderWent() {
        let (session, backend, call, player) = self.callKitCallWithRestartingPlayer()
        session.callKitDeactivatedAudioSession()
        let _ = self.push(session, "call2", .voiceCall, requestSession: false)
        session.callKitActivatedAudioSession()
        self.settle()
        XCTAssertEqual(player.activations, 2, "restarted next to the first call")
        XCTAssertEqual(player.deactivations, 0)
        XCTAssertEqual(backend.log, [], "it joins CallKit's session unchanged")

        call.disposable?.dispose()
        self.settle()
        XCTAssertEqual(player.deactivations, 1, "the next call suspends it")
        XCTAssertEqual(player.activations, 2)
    }

    func testANewerForegroundPlayerSuspendsAPlayerWaitingForItsRestart() {
        let (session, _, call, player) = self.callKitCallWithRestartingPlayer()
        session.callKitDeactivatedAudioSession()
        let newer = self.push(session, "newer", .play(mixWithOthers: false))
        call.disposable?.dispose()
        self.settle()
        XCTAssertEqual(newer.activations, 1)
        XCTAssertEqual(player.deactivations, 1, "the newer foreground player suspends it, as it would any player")
        XCTAssertEqual(player.activations, 1, "and it is not restarted next to it")
    }

    /// If the session cannot be activated again (from the background, a non-mixable session can fail to
    /// interrupt another app), the player pauses as it did before: it must not run against stopped audio.
    func testRestartWhoseActivationFailsPausesThePlayer() {
        let (session, backend, call, player) = self.callKitCallWithRestartingPlayer()
        call.disposable?.dispose()
        self.settle()
        backend.failsActivation = true
        session.callKitDeactivatedAudioSession()
        self.settle()
        XCTAssertEqual(player.deactivations, 1)
    }

    func testInterruptionCancelsAPendingRestart() {
        let (session, _, call, player) = self.callKitCallWithRestartingPlayer()
        session.callKitDeactivatedAudioSession()
        session.dropAll()
        self.settle()
        XCTAssertEqual(player.deactivations, 1, "an interruption deactivates it as usual")

        call.disposable?.dispose()
        self.settle()
        XCTAssertEqual(player.activations, 2, "re-admitted once after its deactivation, not restarted as well")
    }

    func testReleasedPlayerIsNotRestarted() {
        let (session, backend, call, player) = self.callKitCallWithRestartingPlayer()
        session.callKitDeactivatedAudioSession()
        player.disposable?.dispose()
        self.settle()
        backend.clearLog()

        call.disposable?.dispose()
        self.settle()
        XCTAssertEqual(backend.log, ["deactivate notify", "clear route"])
    }

    /// The call's holder can go before CallKit's `didDeactivate`; CallKit still has the session activated
    /// then, and nobody but CallKit may write it. It is released once CallKit is done with it.
    func testSessionIsNotReleasedWhileCallKitStillOwnsIt() {
        let (session, backend) = self.makeSession()
        session.callKitActivatedAudioSession()
        let call = self.push(session, "call", .voiceCall, requestSession: false)
        self.settle()
        call.disposable?.dispose()
        self.settle()
        XCTAssertEqual(backend.log, [], "CallKit still has its session activated")

        session.callKitDeactivatedAudioSession()
        self.settle()
        XCTAssertEqual(backend.log, ["deactivate notify", "clear route"])
    }

    /// After a media-services reset the configuration last written is re-applied, but under CallKit that is
    /// a stale pre-call one: writing it would take the call's microphone away.
    func testMediaServicesResetUnderCallKitDoesNotRewriteTheCallsSession() {
        let (session, backend) = self.makeSession()
        let _ = self.push(session, "player", .play(mixWithOthers: false))
        self.settle()
        session.callKitActivatedAudioSession()
        let _ = self.push(session, "call", .voiceCall, requestSession: false)
        self.settle()
        backend.clearLog()

        session.recoverFromMediaServicesLoss()
        self.settle()
        XCTAssertEqual(backend.log, [], "only CallKit and the call write the session during a CallKit call")
    }

    // MARK: - Recording during calls

    private let voiceMessage: ManagedAudioSessionType = .voiceMessageRecording(beginWithTone: false, pauseMusicOnRecording: false)

    private func recordingDuringCallValues(_ session: ManagedAudioSession) -> (CollectedValues<Bool>, Disposable) {
        let values = CollectedValues<Bool>()
        let disposable = session.isRecordingDuringCall().start(next: { value in
            values.append(value)
        })
        return (values, disposable)
    }

    func testVoiceRecorderRecordsDuringACall() {
        let (session, backend) = self.makeSession()
        let call = self.push(session, "call", .voiceCall)
        self.settle()
        backend.clearLog()

        let recorder = self.push(session, "recorder", self.voiceMessage, recordsDuringCalls: true)
        self.settle()
        XCTAssertEqual(recorder.activations, 1, "a voice message records during the call")
        XCTAssertEqual(call.deactivations, 0)
        XCTAssertEqual(backend.log, [], "it joins the call's session unchanged")
    }

    func testVideoMessageRecorderStillWaitsBehindACall() {
        let (session, _) = self.makeSession()
        let _ = self.push(session, "call", .voiceCall)
        self.settle()
        let (values, disposable) = self.recordingDuringCallValues(session)

        let recorder = self.push(session, "video message", .record(speaker: false, video: false, withOthers: false))
        self.settle()
        disposable.dispose()
        XCTAssertEqual(recorder.activations, 0, "a recorder that did not opt in waits for the call to end")
        XCTAssertEqual(values.values.last, false)
    }

    func testRecordingDuringCallSignal() {
        let (session, _) = self.makeSession()
        let _ = self.push(session, "call", .voiceCall)
        self.settle()
        let (values, disposable) = self.recordingDuringCallValues(session)
        self.settle()
        XCTAssertEqual(values.values.last, false)

        let recorder = self.push(session, "recorder", self.voiceMessage, recordsDuringCalls: true)
        self.settle()
        XCTAssertEqual(values.values.last, true)

        recorder.disposable?.dispose()
        self.settle()
        disposable.dispose()
        XCTAssertEqual(values.values.last, false)
    }

    func testRecordingDuringCallTurnsFalseWhenTheCallEnds() {
        let (session, _) = self.makeSession()
        let call = self.push(session, "call", .voiceCall)
        self.settle()
        let recorder = self.push(session, "recorder", self.voiceMessage, recordsDuringCalls: true)
        self.settle()
        let (values, disposable) = self.recordingDuringCallValues(session)
        self.settle()
        XCTAssertEqual(values.values.last, true)

        call.disposable?.dispose()
        self.settle()
        disposable.dispose()
        XCTAssertEqual(values.values.last, false)
        XCTAssertEqual(recorder.deactivations, 0, "the recording goes on after the call")
    }

    func testOnlyTheConcurrentSessionAdmitsVoiceMessagesDuringCalls() {
        let (session, _) = self.makeSession()
        XCTAssertTrue(session.admitsVoiceMessagesDuringCalls)
        XCTAssertFalse(ManagedAudioSessionImpl().admitsVoiceMessagesDuringCalls)
    }

    func testStackSessionNeverReportsRecordingDuringCall() {
        let session = ManagedAudioSessionImpl()
        var first: Bool?
        let disposable = session.isRecordingDuringCall().start(next: { value in
            if first == nil {
                first = value
            }
        })
        disposable.dispose()
        XCTAssertEqual(first, false)
    }

    func testRouteOwnerIsTheCallsOutputModeNotThePlayers() {
        let (session, backend) = self.makeSession()
        let _ = self.push(session, "call", .voiceCall, outputMode: .custom(.speaker))
        self.settle()
        XCTAssertTrue(backend.log.contains(where: { $0.hasPrefix("route voiceCall custom(") && $0.hasSuffix("speaker)") }), "\(backend.log)")
        backend.clearLog()
        let player = self.push(session, "player", .playWithPossiblePortOverride, outputMode: .custom(.builtin))
        self.settle()
        player.control?.setOutputMode(.custom(.builtin))
        self.settle()
        XCTAssertEqual(backend.log, [], "\(backend.log)")
    }
}
