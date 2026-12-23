import AVFoundation
import Foundation
import UIKit
import GGCore
import SwiftSignalKit
import AccountContext
import GGMusicCarCore

/// Starts music when the phone connects to a car: by itself while FlashGram is running, and for
/// the Shortcuts and Siri actions, which iOS can run in the background when it is not.
/// Neither needs the CarPlay capability that Apple grants per developer.
@MainActor
final class GGMusicCarRemote {
    static let shared = GGMusicCarRemote()

    private var observers: [NSObjectProtocol] = []
    private weak var session: GGMusicSession?
    private var locked = true
    private let sessionChanges = MetaDisposable()
    private let lockChanges = MetaDisposable()

    private var published: GGMusicCarState?
    private var state = GGMusicCarState()
    private var rowsRevision: Int?
    private var publishScheduled = false

    private var command = UUID()
    /// One start per connection: a pause chosen by the driver is final until the next drive.
    private var startedForConnection = false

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
            self.observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.carRouteChanged() }
            })
        }
        self.bindSession()
        self.carRouteChanged()
    }

    // MARK: - Car connection

    private static var isConnectedToCar: Bool {
        return AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .carAudio }
    }

    private func carRouteChanged() {
        guard Self.isConnectedToCar else {
            self.startedForConnection = false
            return
        }
        guard !self.startedForConnection else { return }
        self.startedForConnection = true
        guard GGMusicAppearance.playsInCar.value else { return }
        // Give CarPlay a moment to finish connecting, then leave a call or another player alone.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            MainActor.assumeIsolated {
                guard Self.isConnectedToCar, !AVAudioSession.sharedInstance().isOtherAudioPlaying,
                      AVAudioSession.sharedInstance().mode != .voiceChat else { return }
                self.perform(.play(playlistID: nil, shuffled: false)) { _ in }
            }
        }
    }

    // MARK: - Saved state

    private func bindSession() {
        let session = GGMusicCarPlayBridge.session
        guard self.session !== session else { return }
        self.session = session
        self.locked = true
        self.rowsRevision = nil
        self.sessionChanges.set(nil)
        self.lockChanges.set(nil)
        guard let session else {
            // Signed out: the names and the last song belong to that account.
            self.state = GGMusicCarState()
            self.schedulePublish()
            return
        }
        self.sessionChanges.set((session.changes |> deliverOnMainQueue).start(next: { [weak self, weak session] _ in
            guard let self, let session, self.session === session,
                  self.rowsRevision != session.rowsRevision || self.state.trackID != session.requestedTrack?.id else { return }
            self.rowsRevision = session.rowsRevision
            self.schedulePublish()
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
        if let session = self.session {
            if let track = session.requestedTrack, let playlistID = session.playlistId {
                self.state.playlistID = playlistID
                self.state.trackID = track.id
            }
            // The app's own passcode hides the names; a shortcut that already uses a playlist keeps working.
            self.state.playlists = self.locked ? [] : session.playlists.prefix(GGMusicCarState.maximumPlaylists).map { playlist in
                GGMusicCarPlaylist(id: playlist.id, title: playlist.title, detail: GGStrings.Music.trackCount(count: playlist.tracks.count))
            }
        }
        guard self.state != self.published, let directory = GGMusicCarState.defaultDirectory else { return }
        self.published = self.state
        try? self.state.write(directory: directory)
    }

    // MARK: - Commands

    /// iOS keeps a woken app running for a command only until the action returns, and for as
    /// long as audio plays after it. Every path below therefore reports once audio has started.
    private func perform(_ command: GGMusicCarCommand, completion: @escaping @MainActor (Bool) -> Void) {
        let id = UUID()
        self.command = id
        let task = UIApplication.shared.beginBackgroundTask(withName: "FlashGram.Music.Car", expirationHandler: nil)
        let finish: @MainActor (Bool) -> Void = { success in
            completion(success)
            if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        }
        self.wait(id, seconds: 20.0, until: { GGMusicCarPlayBridge.session != nil }) { ready in
            guard ready, let session = GGMusicCarPlayBridge.session else { finish(false); return }
            self.bindSession()
            switch command {
            case let .play(playlistID, shuffled):
                if session.playerState != nil, !shuffled, playlistID == nil || playlistID == session.playlistId {
                    session.control(.playback(.play))
                    self.awaitPlayback(id, session: session, finish: finish)
                } else {
                    self.startPlaylist(playlistID, id: id, session: session, shuffled: shuffled, finish: finish)
                }
            case .next:
                if session.playerState != nil {
                    session.control(.next)
                    self.awaitPlayback(id, session: session, finish: finish)
                } else {
                    self.startPlaylist(nil, id: id, session: session, shuffled: false, finish: finish)
                }
            }
        }
    }

    private func startPlaylist(_ requestedID: String?, id: UUID, session: GGMusicSession, shuffled: Bool, finish: @escaping @MainActor (Bool) -> Void) {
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
        self.wait(id, seconds: 4.0, until: { downloaded || session.isNetworkAvailable }) { _ in
            guard self.command == id, GGMusicCarPlayBridge.session === session,
                  let latest = session.playlists.first(where: { $0.id == playlist.id }),
                  let track = session.firstCarTrack(in: latest, preferredID: preferredID, shuffled: shuffled) else { finish(false); return }
            if track.externalURL == nil {
                guard session.playCarPlayTrack(id: track.id, playlistID: latest.id, downloadedOnly: false, shuffled: shuffled) else { finish(false); return }
                self.awaitPlayback(id, session: session, finish: finish)
            } else {
                session.playRecording(track, mayStart: { self.command == id }) { started in
                    guard started else { finish(false); return }
                    self.awaitPlayback(id, session: session, finish: finish)
                }
            }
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
