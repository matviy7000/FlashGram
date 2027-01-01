import AVFoundation
import Foundation
import MediaPlayer
import UIKit
import GGCore
import SwiftSignalKit
import AccountContext
import GGAppearanceSettings
import GGMusicCarCore

/// Starts music when the phone connects to a car: by itself while FlashGram is running, and for
/// the widget, Shortcuts and Siri, whose actions iOS can run in the background when it is not.
/// Neither needs the CarPlay capability that Apple grants per developer.
@MainActor
final class GGMusicCarRemote {
    static let shared = GGMusicCarRemote()

    private var observers: [NSObjectProtocol] = []
    private weak var session: GGMusicSession?
    /// `nil` until the account has told: the saved names stay as they are.
    private var locked: Bool?
    private let sessionChanges = MetaDisposable()
    private let lockChanges = MetaDisposable()
    private let themeChanges = MetaDisposable()
    private let cardChanges = MetaDisposable()
    private let card = GGMusicCarActivity()
    private let openMusicChanges = MetaDisposable()
    /// Any music of the app is open, also one from a chat. Its player answers the headphones itself.
    private var isMusicOpen = false
    private var wasConnectedToCar = false

    private var published: GGMusicCarState?
    private var state = GGMusicCarState()
    private var rowsRevision: Int?
    private var publishScheduled = false
    private let widget = GGMusicWidgetPublisher()

    private var command = UUID()
    /// One start per connection: a pause chosen by the driver is final until the next drive.
    private var startedForConnection = false
    /// While the car connects, iOS may still take the music away from the Bluetooth it began with.
    private var connectionSettles = Date.distantPast

    private init() {}

    func start() {
        guard self.observers.isEmpty else { return }
        if let saved = GGMusicCarState.read(directory: GGMusicCarState.defaultDirectory) {
            self.published = saved
            self.state = saved
        }
        self.observers.append(GGMusicCarBus.observe { [weak self] command, completion in
            guard let self else { completion(false); return }
            self.perform(command, completion: completion)
        })
        let center = NotificationCenter.default
        self.observers.append(center.addObserver(forName: GGMusicCarPlayBridge.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.bindSession() }
        })
        // The route is also read on activation: a suspended app misses the change itself.
        for name in [AVAudioSession.routeChangeNotification, UIApplication.didBecomeActiveNotification] {
            self.observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let reason = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
                MainActor.assumeIsolated { self?.carRouteChanged(deviceLeft: reason == .oldDeviceUnavailable) }
            })
        }
        // Play on the headphones, in the car or on the lock screen after iOS has ended the app: the last song goes on.
        let commands = MPRemoteCommandCenter.shared()
        for command in [commands.playCommand, commands.togglePlayPauseCommand] {
            command.addTarget { [weak self] _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, !self.isMusicOpen, self.session?.queueState?.loading != true else { return }
                        self.perform(.play(playlistID: nil, shuffled: false)) { _ in }
                    }
                }
                return .success
            }
        }
        // Another theme redraws the widget at once, not with the next song.
        self.themeChanges.set((combineLatest(GGMusicAppearance.style.signal, GGMusicAppearance.followsFlash.signal, GGAppearanceSnapshot.signal)
        |> map { _, _, _ in GGMusicAppearance.widgetVariant }
        |> distinctUntilChanged
        |> deliverOnMainQueue).start(next: { [weak self] _ in
            self?.schedulePublish()
        }))
        self.cardChanges.set((combineLatest(GGMusicAppearance.showsInCar.signal, GGMusicAppearance.carTeam.signal)
        |> deliverOnMainQueue).start(next: { [weak self] _, _ in
            self?.card.allowAgain()
            self?.updateCard()
        }))
        self.bindSession()
        self.carRouteChanged()
        // Nothing plays yet, whatever the widget has kept from a run that iOS ended.
        self.schedulePublish()
    }

    // MARK: - Car connection

    private static var isConnectedToCar: Bool {
        return AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .carAudio }
    }

    /// The turning car beside the map.
    private func updateCard() {
        self.card.update(isConnected: Self.isConnectedToCar)
    }

    private func carRouteChanged(deviceLeft: Bool = false) {
        self.updateCard()
        guard Self.isConnectedToCar else {
            self.startedForConnection = false
            if self.wasConnectedToCar {
                self.wasConnectedToCar = false
                self.awaitReconnection()
            }
            return
        }
        self.wasConnectedToCar = true
        guard GGMusicAppearance.playsInCar.value else {
            self.startedForConnection = true
            return
        }
        if !self.startedForConnection {
            self.startedForConnection = true
            self.connectionSettles = Date().addingTimeInterval(12.0)
            // Give CarPlay a moment to finish connecting.
            self.playInCar(after: 1.5, attempts: 6)
        } else if deviceLeft, Date() < self.connectionSettles {
            // The Bluetooth of the same car went away, and iOS paused what played through it.
            self.playInCar(after: 1.0, attempts: 1)
        }
    }

    /// Wireless CarPlay drops for a moment and comes back. iOS would suspend the paused app before that and never tell it.
    private func awaitReconnection() {
        guard self.isMusicOpen else { return }
        let task = GGMusicBackgroundTask("CarReconnection")
        DispatchQueue.main.asyncAfter(deadline: .now() + 25.0) { task.end() }
    }

    /// Leaves a call and another player alone. A sound of the car itself is over within a few seconds.
    private func playInCar(after delay: TimeInterval, attempts: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            MainActor.assumeIsolated {
                let audio = AVAudioSession.sharedInstance()
                guard Self.isConnectedToCar else { return }
                if audio.isOtherAudioPlaying || audio.mode == .voiceChat {
                    if attempts > 1 { self.playInCar(after: 1.0, attempts: attempts - 1) }
                    return
                }
                let id = UUID()
                self.perform(.play(playlistID: nil, shuffled: false), id: id, byItself: true) { started in
                    // A phone that has just left the garage or the house may still be without a connection.
                    guard !started, attempts > 1, self.command == id, GGMusicCarPlayBridge.session?.playerState == nil else { return }
                    self.playInCar(after: 3.0, attempts: attempts - 1)
                }
            }
        }
    }

    // MARK: - Saved state

    private func bindSession() {
        let session = GGMusicCarPlayBridge.session
        guard self.session !== session else { return }
        self.session = session
        self.locked = nil
        self.rowsRevision = nil
        self.sessionChanges.set(nil)
        self.lockChanges.set(nil)
        self.openMusicChanges.set(nil)
        self.isMusicOpen = false
        guard let session else {
            // Signed out: the names and the last song belong to that account.
            self.state = GGMusicCarState()
            self.schedulePublish()
            self.widget.clear()
            return
        }
        self.sessionChanges.set((session.changes |> deliverOnMainQueue).start(next: { [weak self, weak session] _ in
            guard let self, let session, self.session === session else { return }
            self.schedulePublish()
        }))
        self.openMusicChanges.set((session.context.sharedContext.mediaManager.musicMediaPlayerState
        |> map { $0 != nil }
        |> distinctUntilChanged
        |> deliverOnMainQueue).start(next: { [weak self] isOpen in
            self?.isMusicOpen = isOpen
        }))
        self.lockChanges.set((session.context.sharedContext.appLockContext.isPasscodeLocked
        |> deliverOnMainQueue).start(next: { [weak self, weak session] locked in
            guard let self, let session, self.session === session else { return }
            self.locked = locked
            self.schedulePublish()
        }))
    }

    private func schedulePublish() {
        guard !self.publishScheduled else { return }
        self.publishScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            MainActor.assumeIsolated {
                self.publishScheduled = false
                self.publish()
            }
        }
    }

    private func publish() {
        defer { self.widget.update(session: self.session, playlists: self.state.playlists, locked: self.locked == true) }
        if let session = self.session {
            if let track = session.requestedTrack, let playlistID = session.playlistId {
                self.state.playlistID = playlistID
                self.state.trackID = track.id
            }
            // The app's own passcode hides the names; a shortcut that already uses a playlist keeps working.
            if self.locked == true {
                self.state.playlists = []
                self.rowsRevision = nil
            } else if self.locked == false, self.rowsRevision != session.rowsRevision {
                self.rowsRevision = session.rowsRevision
                self.state.playlists = session.playlists.prefix(GGMusicCarState.maximumPlaylists).map { playlist in
                    GGMusicCarPlaylist(id: playlist.id, title: playlist.title, detail: GGStrings.Music.trackCount(count: playlist.tracks.count))
                }
            }
        }
        guard self.state != self.published, let directory = GGMusicCarState.defaultDirectory else { return }
        self.published = self.state
        try? self.state.write(directory: directory)
    }

    // MARK: - Commands

    /// iOS keeps a woken app running for a command only until the action returns, and for as
    /// long as audio plays after it. Every path below therefore reports once audio has started.
    /// What starts by itself never replaces a song that somebody has chosen meanwhile.
    func perform(_ command: GGMusicCarCommand, id: UUID = UUID(), byItself: Bool = false, completion: @escaping @MainActor (Bool) -> Void) {
        self.command = id
        if case .pause = command, GGMusicCarPlayBridge.session == nil {
            // Tapped in a widget that is older than this run of the app: nothing plays.
            self.publish()
            completion(true)
            return
        }
        let task = GGMusicBackgroundTask("Car")
        let finish: @MainActor (Bool) -> Void = { success in
            self.publish()
            // Before the intent returns: only until then may an app in the background begin a Live Activity.
            self.updateCard()
            completion(success)
            task.end()
        }
        self.wait(id, seconds: 20.0, until: { GGMusicCarPlayBridge.session != nil }) { ready in
            guard ready, let session = GGMusicCarPlayBridge.session else { finish(false); return }
            self.bindSession()
            var command = command
            if case let .toggle(playlistID) = command {
                command = session.isPlaying ? .pause : .play(playlistID: playlistID, shuffled: false)
            }
            switch command {
            case .pause, .toggle:
                self.connectionSettles = .distantPast
                session.control(.playback(.pause))
                self.wait(id, seconds: 3.0, until: { !session.isPlaying }) { finish($0) }
            case let .play(playlistID, shuffled):
                if byItself, session.isFindingAudio {
                    // The song somebody has just chosen is on its way.
                    finish(true)
                } else if session.playerState != nil, !shuffled, playlistID == nil || playlistID == session.playlistId {
                    session.control(.playback(.play))
                    self.awaitPlayback(id, session: session, finish: finish)
                } else {
                    self.startPlaylist(playlistID, id: id, session: session, shuffled: shuffled, byItself: byItself, finish: finish)
                }
            case .next, .previous:
                if session.playerState != nil {
                    // The song that is left still plays for a moment, and the widget would show it once more.
                    // "Previous" may also begin the same song again.
                    let left = session.requestedTrack?.id
                    session.control(command == .next ? .next : .previous)
                    self.wait(id, seconds: command == .next ? 2.0 : 0.8, until: { session.requestedTrack?.id != left }) { _ in
                        self.awaitPlayback(id, session: session, finish: finish)
                    }
                } else {
                    self.startPlaylist(nil, id: id, session: session, shuffled: false, finish: finish)
                }
            }
        }
    }

    private func startPlaylist(_ requestedID: String?, id: UUID, session: GGMusicSession, shuffled: Bool, byItself: Bool = false, finish: @escaping @MainActor (Bool) -> Void) {
        let available = session.playlists.filter { !$0.tracks.isEmpty }
        let playlist: GGMusicPlaylist?
        if let requestedID {
            playlist = available.first { $0.id == requestedID }
        } else {
            playlist = available.first { $0.id == self.state.playlistID } ?? available.first
        }
        guard let playlist else { finish(false); return }
        let preferredID = requestedID == nil && !shuffled ? self.state.trackID : nil
        // A cold start has no connection yet. Give it a moment before settling for downloads.
        let downloaded = playlist.tracks.allSatisfy { GGMusicLibrary.isOffline($0, context: session.context) }
        let choices = session.choices
        self.wait(id, seconds: 4.0, until: { downloaded || session.isNetworkAvailable }) { _ in
            guard self.command == id, GGMusicCarPlayBridge.session === session, !byItself || session.choices == choices,
                  let latest = session.playlists.first(where: { $0.id == playlist.id }),
                  let track = session.firstCarTrack(in: latest, preferredID: preferredID, shuffled: shuffled) else { finish(false); return }
            guard session.playCarPlayTrack(id: track.id, playlistID: latest.id, downloadedOnly: false, shuffled: shuffled) else { finish(false); return }
            self.awaitPlayback(id, session: session, finish: finish)
        }
    }

    private func awaitPlayback(_ id: UUID, session: GGMusicSession, finish: @escaping @MainActor (Bool) -> Void) {
        self.wait(id, seconds: 15.0, until: { session.isPlaying || session.queueState?.playedToEnd == true }) { _ in
            // A song that is still loading starts once its first bytes arrive.
            finish(session.isPlaying || session.queueState?.loading == true)
        }
    }

    /// Polls: readiness depends on several independent owners (the account, the network, the
    /// player). A later command supersedes the one that is waiting.
    private func wait(_ id: UUID, seconds: TimeInterval, until condition: @escaping @MainActor () -> Bool, then: @escaping @MainActor (Bool) -> Void) {
        let deadline = Date().addingTimeInterval(seconds)
        func check() {
            let met = condition()
            if met || self.command != id || Date() >= deadline {
                then(met)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { MainActor.assumeIsolated { check() } }
            }
        }
        check()
    }
}
