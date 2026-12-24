import Foundation
import QuartzCore
import UIKit
import WidgetKit
import GGCore
import GGMusicCarCore
import SwiftSignalKit

/// Tells the music widget, on the Home Screen and in CarPlay, what plays.
@MainActor
final class GGMusicWidgetPublisher {
    private nonisolated static let queue = DispatchQueue(label: "GGMusicWidget", qos: .utility)

    private let directory = GGMusicWidgetState.directory
    /// Keeps the app awake until the widget has asked for a change (`GGMusicWidgetLink`): a pause lets it fall asleep.
    private var answering = UIBackgroundTaskIdentifier.invalid
    private var published: GGMusicWidgetState?
    /// The last one, also while the passcode hides it.
    private var song: (playlistID: String?, trackID: String, title: String, performer: String)?
    private let cover = MetaDisposable()
    private var coverKey: String?
    private var coverRevision: Int?

    init() {
        self.published = GGMusicWidgetState.read(directory: self.directory)
        self.coverRevision = self.published?.cover
        if let published = self.published, let trackID = published.trackID, let title = published.title {
            self.song = (published.playlistID, trackID, title, published.performer ?? "")
        }
        if let directory = self.directory { GGMusicWidgetState.link?.serve(directory: directory) }
    }

    /// Signed out: the names and the song belong to that account.
    func clear() {
        self.song = nil
        self.cover.set(nil)
        self.coverKey = nil
        self.coverRevision = nil
        self.publish(GGMusicWidgetState(language: GGLocalization.shared.languageCode, look: GGMusicAppearance.widgetVariant.rawValue))
        if let directory = self.directory {
            Self.queue.async { try? FileManager.default.removeItem(at: directory.appendingPathComponent(GGMusicWidgetState.coverName)) }
        }
    }

    /// iOS draws the widget again as soon as a button's action returns, so a command calls this before that.
    /// `session` is `nil` until the account has opened.
    func update(session: GGMusicSession?, playlists: [GGMusicCarPlaylist], locked: Bool) {
        guard self.directory != nil else { return }
        var state = GGMusicWidgetState(language: GGLocalization.shared.languageCode, look: GGMusicAppearance.widgetVariant.rawValue)
        state.playlists = playlists
        self.place(session, in: &state)
        if let session, let track = session.requestedTrack {
            self.song = (session.playlistId, track.id, track.title.isEmpty ? GGStrings.Music.untitled : track.title, track.performer)
            self.loadCover(track, session: session)
        }
        // FlashGram's own passcode hides the names, as in the list of playlists. iOS itself shows the song that plays.
        if let song = self.song, !locked || state.playingUntil != nil {
            state.playlistID = song.playlistID
            state.trackID = song.trackID
            state.title = song.title
            state.performer = song.performer
            state.cover = self.coverRevision
        }
        self.publish(state)
    }

    /// Whether it plays, and where the song stands.
    private func place(_ session: GGMusicSession?, in state: inout GGMusicWidgetState) {
        guard let session else { return }
        guard let status = session.playerState?.status, session.isPlaying || session.queueState?.loading != true else {
            // The next song is on its way: neither a pause nor the end.
            guard session.queueState?.loading == true, session.queueState?.playedToEnd != true, let until = self.published?.playingUntil else { return }
            state.playingUntil = max(until, Date().addingTimeInterval(30))
            return
        }
        state.duration = status.duration > 1 ? status.duration : 0
        guard session.isPlaying else {
            state.position = min(max(0, status.timestamp), state.duration)
            return
        }
        let rate = max(0.25, status.baseRate), now = Date()
        let elapsed = status.generationTimestamp > 0 ? max(0, CACurrentMediaTime() - status.generationTimestamp) * rate : 0
        let position = max(0, status.timestamp + elapsed)
        guard state.duration > 0 else {
            state.playingUntil = now.addingTimeInterval(600)
            return
        }
        // At another speed the song is as long as it takes to hear it.
        state.duration /= rate
        state.startedAt = now.addingTimeInterval(-min(position / rate, state.duration))
        state.playingUntil = now.addingTimeInterval(max(0, state.duration - position / rate) + 15)
    }

    private func publish(_ state: GGMusicWidgetState) {
        guard let directory = self.directory else { return }
        var same = self.published
        // The place moves a little with every report of the player. It matters after a seek or another round of the song.
        if let old = same?.startedAt, let new = state.startedAt, abs(old.timeIntervalSince(new)) < 2 {
            same?.startedAt = new
            same?.playingUntil = state.playingUntil
        }
        if let old = same?.position, abs(old - state.position) < 1 { same?.position = state.position }
        if let old = same?.duration, abs(old - state.duration) < 1 { same?.duration = state.duration }
        if state.startedAt == nil, let old = same?.playingUntil, let new = state.playingUntil, old.timeIntervalSinceNow > 60 { same?.playingUntil = new }
        guard same != state else { return }
        self.published = state
        try? state.write(directory: directory)
        if let link = GGMusicWidgetState.link {
            link.serve(directory: directory)
            self.stayAwake()
        }
        WidgetCenter.shared.reloadTimelines(ofKind: GGMusicWidgetState.kind)
    }

    private func stayAwake() {
        guard self.answering == .invalid else { return }
        self.answering = UIApplication.shared.beginBackgroundTask(withName: "FlashGram.Music.Widget", expirationHandler: { [weak self] in
            MainActor.assumeIsolated { self?.fallAsleep() }
        })
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0) { [weak self] in
            MainActor.assumeIsolated { self?.fallAsleep() }
        }
    }

    private func fallAsleep() {
        guard self.answering != .invalid else { return }
        UIApplication.shared.endBackgroundTask(self.answering)
        self.answering = .invalid
    }

    private func loadCover(_ track: GGMusicTrack, session: GGMusicSession) {
        let key = track.id
        guard self.coverKey != key, let directory = self.directory else { return }
        self.coverKey = key
        self.coverRevision = nil
        self.cover.set((GGMusicArtwork.image(track, context: session.context)
        |> deliverOnMainQueue).start(next: { [weak self] image in
            guard let self, let image, self.coverKey == key else { return }
            Self.write(image, directory: directory) { [weak self] in
                guard let self, self.coverKey == key else { return }
                self.coverRevision = Int(Date().timeIntervalSince1970 * 1000)
                guard var state = self.published, state.trackID == key else { return }
                state.cover = self.coverRevision
                self.publish(state)
            }
        }))
    }

    private nonisolated static func write(_ image: UIImage, directory: URL, completion: @escaping @MainActor () -> Void) {
        self.queue.async {
            let side: CGFloat = 256
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let data = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).jpegData(withCompressionQuality: 0.8) { _ in
                let scale = side / max(1, min(image.size.width, image.size.height))
                let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
            }
            guard (try? data.write(to: directory.appendingPathComponent(GGMusicWidgetState.coverName),
                                   options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { completion() } }
        }
    }
}
