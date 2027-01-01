import Foundation
import Display
import AccountContext
import SwiftSignalKit
import TelegramCore
import TelegramUIPreferences
import MusicAlbumArtResources

final class GGMusicPlaylistSessionBox {
    weak var session: GGMusicSession?

    init(_ session: GGMusicSession? = nil) {
        self.session = session
    }
}

struct GGMusicPlaylistIdentity: SharedMediaPlaylistId, InteractiveSharedMediaPlaylistLocation {
    let value: String
    let sessionBox: GGMusicPlaylistSessionBox

    init(value: String, session: GGMusicSession? = nil) {
        self.value = value
        self.sessionBox = GGMusicPlaylistSessionBox(session)
    }

    func isEqual(to: SharedMediaPlaylistId) -> Bool { return (to as? GGMusicPlaylistIdentity)?.value == self.value }
    func isEqual(to: SharedMediaPlaylistLocation) -> Bool { return (to as? GGMusicPlaylistIdentity)?.value == self.value }

    func openPlaylistPlayer(context: AccountContext, navigationController: NavigationController?, present: (ViewController) -> Void) -> Bool {
        guard let session = self.sessionBox.session else { return false }
        return ggPresentMusicNowPlaying(session: session, navigationController: navigationController, present: present)
    }
}

private struct GGMusicItemIdentity: SharedMediaPlaylistItemId {
    let value: String
    func isEqual(to: SharedMediaPlaylistItemId) -> Bool { return (to as? GGMusicItemIdentity)?.value == self.value }
}

final class GGMusicPlaybackItem: SharedMediaPlaylistItem {
    let track: GGMusicTrack
    let reference: FileMediaReference?
    let albumArt: SharedMediaPlaybackAlbumArt?

    init(track: GGMusicTrack, reference: FileMediaReference?, albumArt: SharedMediaPlaybackAlbumArt? = nil) {
        self.track = track
        self.reference = reference
        if let albumArt {
            self.albumArt = albumArt
        } else if let reference {
            let title = track.title.isEmpty ? "FlashGram" : track.title
            let performer = track.performer.isEmpty ? title : track.performer
            self.albumArt = SharedMediaPlaybackAlbumArt(
                thumbnailResource: ExternalMusicAlbumArtResource(file: reference, title: title, performer: performer, isThumbnail: true),
                fullSizeResource: ExternalMusicAlbumArtResource(file: reference, title: title, performer: performer, isThumbnail: false)
            )
        } else {
            self.albumArt = nil
        }
    }

    var stableId: AnyHashable { return self.track.id }
    var id: SharedMediaPlaylistItemId { return GGMusicItemIdentity(value: self.track.id) }
    var playbackData: SharedMediaPlaybackData? {
        guard let reference = self.reference else { return nil }
        return SharedMediaPlaybackData(type: .music, source: .telegramFile(reference: reference, isCopyProtected: false, isViewOnce: false))
    }
    var displayData: SharedMediaPlaybackDisplayData? {
        return .music(title: self.track.title, performer: self.track.performer, albumArt: self.albumArt, long: self.track.duration > 600, caption: nil)
    }
}

/// Uses Telegram's audio session, lock-screen controls and background player, not a second AVPlayer.
final class GGMusicPlaybackPlaylist: SharedMediaPlaylist {
    private let identity: GGMusicPlaylistIdentity
    private var tracks: [GGMusicTrack]
    private let resolver: (GGMusicTrack) -> Signal<FileMediaReference?, NoError>
    private let albumArtResolver: ((GGMusicTrack, FileMediaReference) -> Signal<SharedMediaPlaybackAlbumArt?, NoError>)?
    /// Whether a song can sound now. Without a connection the queue goes on with the downloaded songs.
    private let isAvailable: (GGMusicTrack) -> Bool
    private var addedTracks: [GGMusicTrack] = []
    private var addedResolvers: [String: () -> Signal<FileMediaReference?, NoError>] = [:]
    private var playNextIDs: [String] = []
    private let resolution = MetaDisposable()
    private let artworkResolution = MetaDisposable()
    private var generation = UUID()
    private var current: GGMusicPlaybackItem?
    private var loading = false
    private var indices: [Int]
    private var position: Int
    private var order: MusicPlaybackSettingsOrder = .regular
    private(set) var looping: MusicPlaybackSettingsLooping = .none
    private var ended = false
    private var invalidated = false
    private let promise = GGMusicValue<SharedMediaPlaylistState>()
    var currentItemDisappeared: (() -> Void)?
    /// The song somebody has chosen, when it gives no sound.
    private(set) var failedTrack: GGMusicTrack?

    init(id: String, tracks: [GGMusicTrack], startId: String, session: GGMusicSession? = nil,
         albumArt: ((GGMusicTrack, FileMediaReference) -> Signal<SharedMediaPlaybackAlbumArt?, NoError>)? = nil,
         isAvailable: @escaping (GGMusicTrack) -> Bool = { _ in true },
         resolver: @escaping (GGMusicTrack) -> Signal<FileMediaReference?, NoError>) {
        self.identity = GGMusicPlaylistIdentity(value: id, session: session)
        self.tracks = tracks.filter(\.isPlayable)
        self.albumArtResolver = albumArt
        self.isAvailable = isAvailable
        self.resolver = resolver
        self.indices = Array(self.tracks.indices)
        self.position = self.tracks.firstIndex(where: { $0.id == startId }) ?? 0
        self.loadCurrent()
    }

    var id: SharedMediaPlaylistId { return self.identity }
    var location: SharedMediaPlaylistLocation { return self.identity }
    var isValidForPlayback: Bool { return !self.invalidated }
    var state: Signal<SharedMediaPlaylistState, NoError> { return self.promise.signal }
    var selectedTrack: GGMusicTrack? { return self.track(at: self.position) }
    var upcomingTracks: [GGMusicTrack] {
        guard !self.ended else { return [] }
        let remaining = self.indices.dropFirst(self.position + 1)
        let wrapped = self.looping == .all ? self.indices.prefix(self.position) : self.indices.prefix(0)
        return (remaining + wrapped).map { self.tracks[$0] }
    }

    private func track(at position: Int) -> GGMusicTrack? {
        guard !self.indices.isEmpty else { return nil }
        var position = position
        if self.looping == .all { position = (position % self.indices.count + self.indices.count) % self.indices.count }
        guard self.indices.indices.contains(position) else { return nil }
        return self.tracks[self.indices[position]]
    }

    @discardableResult
    func playNext(_ track: GGMusicTrack, resolve: (() -> Signal<FileMediaReference?, NoError>)? = nil) -> Bool {
        guard !self.invalidated, !self.ended, track.isPlayable,
              let current = self.selectedTrack, current.id != track.id else { return false }
        if !self.tracks.contains(where: { $0.id == track.id }) {
            self.indices.append(self.tracks.count)
            self.tracks.append(track)
            self.addedTracks.append(track)
            self.addedResolvers[track.id] = resolve
        }
        self.playNextIDs.removeAll { $0 == track.id }
        self.playNextIDs.insert(track.id, at: 0)
        self.prioritizeNextTracks(after: current.id)
        if self.looping == .item { self.looping = .none }
        self.publish()
        return true
    }

    private func prioritizeNextTracks(after currentID: String) {
        guard !self.playNextIDs.isEmpty else { return }
        let byID = Dictionary(uniqueKeysWithValues: self.indices.map { (self.tracks[$0].id, $0) })
        self.playNextIDs.removeAll { byID[$0] == nil || $0 == currentID }
        let pending = Set(self.playNextIDs)
        let remaining = self.indices.filter { !pending.contains(self.tracks[$0].id) }
        guard let position = remaining.firstIndex(where: { self.tracks[$0].id == currentID }) else { return }
        self.indices = remaining
        self.position = position
        self.indices.insert(contentsOf: self.playNextIDs.compactMap { byID[$0] }, at: self.position + 1)
    }

    private func publish() {
        // Neighbours are display-only until selected. Each selection resolves a fresh reference;
        // otherwise a prefetched, edited channel message could be played from the saved snapshot.
        self.promise.set(SharedMediaPlaylistState(loading: self.loading, playedToEnd: self.ended, item: self.current, nextItem: self.track(at: self.position + 1).map { GGMusicPlaybackItem(track: $0, reference: nil) }, previousItem: self.track(at: self.position - 1).map { GGMusicPlaybackItem(track: $0, reference: nil) }, order: self.order, looping: self.looping))
    }

    /// `skipped` counts the songs in a row that could not be played while the queue goes on by itself. It is `nil` for the
    /// song somebody has chosen: that one never turns into another.
    private func loadCurrent(skipped: Int? = nil) {
        guard !self.invalidated else { return }
        self.generation = UUID()
        let token = self.generation
        self.promise.invalidate()
        let request = MetaDisposable()
        self.resolution.set(request)
        self.artworkResolution.set(nil)
        guard self.generation == token, !self.invalidated else { return }
        self.current = nil
        guard let track = self.track(at: self.position) else {
            self.loading = false
            self.ended = true
            self.publish()
            return
        }
        self.loading = true
        self.ended = false
        self.failedTrack = nil
        self.playNextIDs.removeAll { $0 == track.id }
        self.publish()
        // Promise and main-queue delivery can call back synchronously. A subscriber
        // may select another track or invalidate this playlist during publication/resolution.
        guard self.generation == token, !self.invalidated else { return }
        let signal = self.addedResolvers[track.id]?() ?? self.resolver(track)
        guard self.generation == token, !self.invalidated else { return }
        request.set((signal |> then(.single(nil)) |> take(1)
        |> timeout(skipped == nil ? 90.0 : 15.0, queue: .mainQueue(), alternate: .single(nil))
        |> deliverOnMainQueue).start(next: { [weak self] reference in
            guard let self, self.generation == token, !self.invalidated else { return }
            // One deleted post or a poor connection must not end the music.
            if reference == nil, let skipped, skipped + 1 < self.indices.count, let next = self.nextPosition(from: self.position) {
                self.position = next
                self.loadCurrent(skipped: skipped + 1)
                return
            }
            self.loading = false
            self.ended = reference == nil
            self.current = reference.map { GGMusicPlaybackItem(track: track, reference: $0) }
            if reference == nil, skipped == nil { self.failedTrack = track }
            self.publish()
            guard self.generation == token, !self.invalidated,
                  let reference, let albumArtResolver = self.albumArtResolver else { return }
            let artRequest = MetaDisposable()
            self.artworkResolution.set(artRequest)
            guard self.generation == token, !self.invalidated else { return }
            artRequest.set((albumArtResolver(track, reference)
            |> then(.single(nil))
            |> take(1)
            |> deliverOnMainQueue).start(next: { [weak self] albumArt in
                guard let self, self.generation == token, !self.invalidated, let albumArt else { return }
                self.updateArtwork(albumArt, trackID: track.id)
            }))
        }))
    }

    /// The song after `position`, or the first one after it that can sound now.
    private func nextPosition(from position: Int) -> Int? {
        guard self.track(at: position + 1) != nil else { return nil }
        let count = self.indices.count
        let candidates = self.looping == .all ? Array(position + 1 ..< position + count) : Array(position + 1 ..< count)
        let next = candidates.first { self.track(at: $0).map(self.isAvailable) == true } ?? position + 1
        return (next + count) % count
    }

    func updateArtwork(_ albumArt: SharedMediaPlaybackAlbumArt, trackID: String) {
        guard !self.invalidated, let current = self.current, current.track.id == trackID,
              let reference = current.reference, current.albumArt != albumArt,
              current.albumArt?.resolvedImageData == nil || albumArt.resolvedImageData != nil else { return }
        self.current = GGMusicPlaybackItem(track: current.track, reference: reference, albumArt: albumArt)
        self.publish()
    }

    func control(_ action: SharedMediaPlaylistControlAction) {
        guard !self.invalidated else { return }
        let delta: Int
        switch action { case .next: delta = 1; case .previous: delta = -1 }
        if delta > 0, let next = self.nextPosition(from: self.position) {
            self.position = next
            self.loadCurrent(skipped: 0)
        } else if delta < 0, self.track(at: self.position + delta) != nil {
            self.position = (self.position + delta + self.indices.count) % self.indices.count
            self.loadCurrent()
        } else if delta > 0 {
            // A next-at-end command can arrive while the last reference is loading.
            // Its late delivery must not revive a queue that already reached its end.
            self.generation = UUID()
            let token = self.generation
            self.promise.invalidate()
            self.loading = false
            self.ended = true
            self.resolution.set(nil)
            self.artworkResolution.set(nil)
            guard self.generation == token, !self.invalidated else { return }
            self.publish()
        }
    }

    /// The same song from another recording.
    func reloadCurrent() {
        guard !self.invalidated, !self.ended else { return }
        self.loadCurrent()
    }

    func setOrder(_ order: MusicPlaybackSettingsOrder) {
        guard !self.invalidated, self.order != order else { return }
        let current = self.track(at: self.position)?.id
        self.order = order
        self.indices = Array(self.tracks.indices)
        switch order { case .regular: break; case .reversed: self.indices.reverse(); case .random: self.indices.shuffle() }
        self.position = self.indices.firstIndex(where: { self.tracks[$0].id == current }) ?? 0
        if let current { self.prioritizeNextTracks(after: current) }
        self.publish()
    }

    func setLooping(_ looping: MusicPlaybackSettingsLooping) {
        guard !self.invalidated, self.looping != looping else { return }
        self.looping = looping
        self.publish()
    }
    func onItemPlaybackStarted(_ item: SharedMediaPlaylistItem) {}

    func updateTracks(_ tracks: [GGMusicTrack]) {
        guard !self.invalidated else { return }
        let libraryTracks = tracks.filter(\.isPlayable)
        let ids = Set(libraryTracks.map(\.id))
        let tracks = libraryTracks + self.addedTracks.filter { !ids.contains($0.id) }
        guard self.tracks != tracks else { return }
        let selected = self.track(at: self.position)
        let previousOrder = self.indices.map { self.tracks[$0].id }
        self.tracks = tracks
        self.indices = Array(self.tracks.indices)
        switch self.order {
        case .regular: break
        case .reversed: self.indices.reverse()
        case .random:
            // Keep the shuffled journey on rename/reorder/removal; append only new items.
            let byId = Dictionary(uniqueKeysWithValues: self.tracks.enumerated().map { ($0.element.id, $0.offset) })
            let retained = previousOrder.compactMap { byId[$0] }
            let previousIds = Set(previousOrder)
            self.indices = retained + self.tracks.indices.filter { !previousIds.contains(self.tracks[$0].id) }.shuffled()
        }
        // The row may have been downloaded, renamed or given a cover meanwhile. Only its removal ends the music.
        guard let selected, let position = self.indices.firstIndex(where: { self.tracks[$0].id == selected.id && self.tracks[$0].message == selected.message }) else {
            self.invalidate()
            return
        }
        self.position = position
        self.prioritizeNextTracks(after: selected.id)
        self.publish()
    }

    /// Terminal cancellation, including a pending reference. Notify MediaManager's
    /// identity-gated cancellation before publishing UI callbacks or deleting offline files.
    func invalidate() {
        guard !self.invalidated else { return }
        self.invalidated = true
        self.generation = UUID()
        self.promise.invalidate()
        self.tracks = []
        self.addedTracks = []
        self.addedResolvers = [:]
        self.playNextIDs = []
        self.indices = []
        self.position = 0
        self.current = nil
        self.loading = false
        self.ended = true
        let disappeared = self.currentItemDisappeared
        self.currentItemDisappeared = nil
        // Stop the owned player before request disposal can reenter a download/removal.
        disappeared?()
        self.resolution.set(nil)
        self.artworkResolution.set(nil)
        self.publish()
    }

    deinit {
        self.promise.invalidate()
        self.resolution.dispose()
        self.artworkResolution.dispose()
    }
}
