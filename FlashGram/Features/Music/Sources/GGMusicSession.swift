import Foundation
import AccountContext
import SwiftSignalKit
import TelegramUIPreferences
import Postbox
import TelegramCore
import GGCore

/// Owned by one account's root tab. No global account/player cache. Pushed screens share this
/// owner, while Telegram's MediaManager owns the actual audio session and lock-screen controls.
final class GGMusicSession {
    private struct ServiceAudio {
        let track: GGMusicTrack
        let playlist: GGMusicPlaylist?
        let reference: FileMediaReference
    }

    let context: AccountContext
    let downloads: GGMusicDownloads
    private var librarySnapshot: GGAccountSettingSnapshot<[GGMusicPlaylist]>
    var playlists: [GGMusicPlaylist] { return self.librarySnapshot.value }
    private(set) var downloadState = GGMusicDownloadState()
    private(set) var playerState: SharedMediaPlayerItemPlaybackState?
    private(set) var queueState: SharedMediaPlaylistState?
    private(set) var requestedTrack: GGMusicTrack?
    private var playback: GGMusicPlaybackPlaylist?
    var upcomingTracks: [GGMusicTrack] { return self.playback?.upcomingTracks ?? [] }
    private var startShuffled = false
    private var playlistId: String?
    private var queue: MetaDisposable?
    private var sleepTimer: Foundation.Timer?
    var hasSleepTimer: Bool { return self.sleepTimer != nil }
    private let disposables = DisposableSet()
    private let serviceLookup = MetaDisposable()
    private var serviceLookupId: UUID?
    private var generation = UUID()
    private var revision = 0
    private(set) var rowsRevision = 0
    private let promise = GGMusicValue(0)

    init(context: AccountContext) {
        self.context = context
        self.librarySnapshot = GGMusicLibrary.playlists.snapshot(for: context.account.id.gg)
        self.downloads = GGMusicDownloads(context: context)
        self.disposables.add((GGMusicLibrary.playlists.snapshots(for: context.account.id.gg)
        |> deliverOnMainQueue).start(next: { [weak self] snapshot in
            guard let self, snapshot == GGMusicLibrary.playlists.snapshot(for: context.account.id.gg) else { return }
            self.librarySnapshot = snapshot
            let playlists = snapshot.value
            if let id = self.playlistId {
                self.playback?.updateTracks(playlists.first(where: { $0.id == id })?.tracks ?? [])
            }
            // A synchronous playback observer may have saved another snapshot already.
            guard self.librarySnapshot == snapshot, snapshot == GGMusicLibrary.playlists.snapshot(for: context.account.id.gg) else { return }
            self.downloads.updateTracks(playlists.flatMap(\.tracks))
            self.changed(rows: true)
        }))
        self.disposables.add((self.downloads.state |> deliverOnMainQueue).start(next: { [weak self] state in
            guard let self else { return }
            self.downloadState = state
            self.changed(rows: true)
        }))
        self.disposables.add((context.sharedContext.mediaManager.musicMediaPlayerState
        |> deliverOnMainQueue).start(next: { [weak self] value in
            guard let self else { return }
            let hadPlayerState = self.playerState != nil
            self.playerState = nil
            if let (account, state, _) = value, account.id == context.account.id,
               case let .state(state) = state, let playlist = self.playback,
               state.playlistId.isEqual(to: playlist.id) {
                self.playerState = state
                if self.startShuffled {
                    self.startShuffled = false
                    let generation = self.generation
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.generation == generation else { return }
                        self.control(.setOrder(.random))
                    }
                }
            }
            if hadPlayerState || self.playerState != nil {
                self.changed()
            }
        }))
    }

    var changes: Signal<Int, NoError> { return self.promise.signal }
    private func changed(rows: Bool = false) {
        if rows { self.rowsRevision &+= 1 }
        self.revision &+= 1
        self.promise.set(self.revision)
    }

    func play(_ track: GGMusicTrack, in id: String, shuffled: Bool = false) {
        guard let saved = self.playlists.first(where: { $0.id == id }), saved.tracks.contains(track), track.externalURL == nil else { return }
        self.startPlayback(track, tracks: saved.tracks, playlistId: id, shuffled: shuffled)
    }

    @discardableResult
    private func startPlayback(_ track: GGMusicTrack, tracks: [GGMusicTrack], playlistId: String?, shuffled: Bool = false,
                               initialReference: FileMediaReference? = nil) -> Bool {
        self.cancelServiceLookup()
        let action = self.libraryAction()
        guard self.consume(action) else { return false }
        let token = self.detachPlayback()
        guard self.generation == token, self.isCurrent(action) else { return false }
        self.playerState = nil
        self.requestedTrack = track
        self.playlistId = playlistId
        let context = self.context
        var firstReference = initialReference
        let playlist = GGMusicPlaybackPlaylist(id: "\(context.account.id.gg):\(playlistId ?? "direct"):\(UUID().uuidString)", tracks: tracks, startId: track.id, resolver: { selected in
            // Reuse the reference the lookup just checked. Later selections still resolve fresh.
            if let reference = firstReference {
                firstReference = nil
                if selected.id == track.id { return .single(reference) }
            }
            return GGMusicLibrary.playbackReference(selected, context: context)
        })
        guard self.generation == token, self.isCurrent(action) else { playlist.invalidate(); return false }
        self.playback = playlist
        self.startShuffled = shuffled
        let subscription = MetaDisposable()
        self.queue = subscription
        subscription.set((playlist.state |> deliverOnMainQueue).start(next: { [weak self, weak playlist] state in
            guard let self, let playlist, self.playback === playlist else { return }
            self.queueState = state
            if let selected = playlist.selectedTrack { self.requestedTrack = selected }
            self.changed()
        }))
        guard self.generation == token, self.playback === playlist, self.isCurrent(action) else {
            if self.playback === playlist { self.detachPlayback() }
            return false
        }
        context.sharedContext.mediaManager.setPlaylist((context, playlist), type: .music, control: .playback(.play))
        // MediaManager construction/publication can also synchronously change settings.
        if self.playback === playlist, !self.isCurrent(action) { self.detachPlayback() }
        return self.playback === playlist
    }

    func cancelServiceLookup() {
        self.serviceLookupId = nil
        self.serviceLookup.set(nil)
    }

    private static func serviceMatch(for serviceTrack: GGMusicTrack) -> ((GGMusicTrack) -> Bool)? {
        guard serviceTrack.hasServiceAudioMetadata else { return nil }
        func searchKey(_ text: String) -> String {
            return text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
        }
        let title = searchKey(serviceTrack.title)
        let performer = searchKey(serviceTrack.performer)
        guard !title.isEmpty, !performer.isEmpty else { return nil }
        return { candidate in
            candidate.externalURL == nil && searchKey(candidate.title) == title && searchKey(candidate.performer) == performer
                && (candidate.duration <= 0 || serviceTrack.duration <= 0 || abs(candidate.duration - serviceTrack.duration) <= 8)
        }
    }

    private func savedServiceMatch(_ matches: (GGMusicTrack) -> Bool) -> (track: GGMusicTrack, playlist: GGMusicPlaylist)? {
        var online: (GGMusicTrack, GGMusicPlaylist)?
        for playlist in self.playlists {
            for track in playlist.tracks where matches(track) {
                if GGMusicLibrary.isOffline(track, context: self.context) { return (track, playlist) }
                if online == nil { online = (track, playlist) }
            }
        }
        return online
    }

    func playServiceAudioFromChannels(_ serviceTrack: GGMusicTrack, timeoutSeconds: Double = 8,
                                      mayStart: @escaping () -> Bool, completion: @escaping (Bool) -> Void) {
        self.cancelServiceLookup()
        guard mayStart(), let matches = Self.serviceMatch(for: serviceTrack) else { completion(false); return }
        let id = UUID()
        self.serviceLookupId = id
        let location: SearchMessagesLocation = .general(scope: .channels, groupId: nil, tags: .music, minDate: nil, maxDate: nil, folderId: nil, communityId: nil)
        let search = self.context.engine.messages.searchMessages(location: location, query: String(serviceTrack.title.prefix(160)), state: nil, limit: 30)
        |> map { result, _ -> ServiceAudio? in
            return result.messages.lazy.compactMap { message -> ServiceAudio? in
                guard let file = GGMusicLibrary.musicFile(message) else { return nil }
                let track = GGMusicTrack(message: message, file: file)
                guard matches(track) else { return nil }
                return ServiceAudio(track: track, playlist: nil, reference: .message(message: MessageReference(message), media: file))
            }.first
        }
        |> filter { $0 != nil }
        |> then(.single(nil))
        let lookup: Signal<ServiceAudio?, NoError>
        if let saved = self.savedServiceMatch(matches) {
            lookup = GGMusicLibrary.playbackReference(saved.track, context: self.context)
            |> then(.single(nil))
            |> take(1)
            |> mapToSignal { reference in
                if let reference { return .single(ServiceAudio(track: saved.track, playlist: saved.playlist, reference: reference)) }
                return search
            }
        } else {
            lookup = search
        }
        let resolved = lookup
        |> take(1)
        |> timeout(timeoutSeconds, queue: .mainQueue(), alternate: .single(nil))
        |> deliverOnMainQueue
        let request = MetaDisposable()
        self.serviceLookup.set(request)
        request.set(resolved.start(next: { [weak self] audio in
            guard let self, self.serviceLookupId == id else { return }
            self.serviceLookupId = nil
            guard mayStart(), let audio else { completion(false); return }
            completion(self.startPlayback(audio.track, tracks: audio.playlist?.tracks ?? [audio.track],
                                          playlistId: audio.playlist?.id, initialReference: audio.reference))
        }))
    }

    func control(_ action: SharedMediaPlayerControlAction) {
        // Never issue a global command for another account/playlist (including the same
        // account's chat player). Its latest published item must still be this session's.
        guard let state = self.playerState, let playlist = self.playback, playlist.isValidForPlayback, state.playlistId.isEqual(to: playlist.id) else { return }
        // Another synchronous state subscriber can replace the global slot before
        // this session receives the new state. Authorize against the actual slot too.
        self.context.sharedContext.mediaManager.playlistControl(action, accountId: self.context.account.id, playlist: playlist, type: .music)
    }

    func setSleepTimer(minutes: Int?) {
        self.sleepTimer?.invalidate()
        self.sleepTimer = nil
        if let minutes, minutes > 0, self.playback != nil {
            let timer = Foundation.Timer(timeInterval: Double(minutes) * 60, repeats: false) { [weak self] timer in
                guard let self, self.sleepTimer === timer else { return }
                self.sleepTimer = nil
                self.control(.playback(.pause))
                self.changed()
            }
            self.sleepTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        self.changed()
    }

    @discardableResult
    private func detachPlayback() -> UUID {
        self.sleepTimer?.invalidate()
        self.sleepTimer = nil
        self.generation = UUID()
        let token = self.generation
        self.promise.invalidate()
        let previous = self.playback
        let previousQueue = self.queue
        self.playback = nil
        self.startShuffled = false
        self.queue = nil
        self.playerState = nil
        self.queueState = nil
        self.requestedTrack = nil
        self.playlistId = nil
        previous?.invalidate()
        // Dispose only the detached subscription, after stopping owned audio. Either
        // cancellation or disposal can synchronously create a new playback/subscription.
        previousQueue?.dispose()
        return token
    }

    func pauseForExternalPlayback() {
        if self.playerState != nil {
            self.control(.playback(.pause))
        } else {
            // A pending owned load must not start later underneath the embed. Invalidating
            // only this playlist does not issue a global command for somebody else's audio.
            self.detachPlayback()
            self.changed()
        }
    }

    @discardableResult
    func save(_ values: [GGMusicPlaylist]) -> Bool {
        // Accepted settings publication is the one mutation path. A rejected/read-only save
        // has no playback or download side effects.
        return GGMusicLibrary.save(values, context: self.context)
    }

    func libraryAction() -> GGMusicLibraryAction<GGAccountSettingSnapshot<[GGMusicPlaylist]>> {
        let account = self.context.account.id.gg
        // The prompt acts on the displayed list, which can lag a queued store update.
        // The signal's initial value rejects that lag rather than authorizing stale UI.
        // Version identity also catches a nested change/restoration whose intermediate
        // value was superseded before this observer received it.
        return GGMusicLibraryAction(expected: self.librarySnapshot, changes: GGMusicLibrary.playlists.snapshots(for: account))
    }

    func consume(_ action: GGMusicLibraryAction<GGAccountSettingSnapshot<[GGMusicPlaylist]>>) -> Bool {
        return action.consume(if: GGMusicLibrary.playlists.snapshot(for: self.context.account.id.gg))
    }

    func isCurrent(_ action: GGMusicLibraryAction<GGAccountSettingSnapshot<[GGMusicPlaylist]>>) -> Bool {
        return action.isCurrent(if: GGMusicLibrary.playlists.snapshot(for: self.context.account.id.gg))
    }

    func continueAfterNavigation(_ action: GGMusicLibraryAction<GGAccountSettingSnapshot<[GGMusicPlaylist]>>) -> GGMusicLibraryAction<GGAccountSettingSnapshot<[GGMusicPlaylist]>>? {
        return action.continuationAfterNavigation(if: GGMusicLibrary.playlists.snapshot(for: self.context.account.id.gg))
    }

    func startDownloads(_ tracks: [GGMusicTrack], action: GGMusicLibraryAction<GGAccountSettingSnapshot<[GGMusicPlaylist]>>) {
        // The alert already consumed this attempt. Do not create a fresh permission
        // after disposal/publication restores equal content with another identity.
        self.downloads.start(tracks, isAuthorized: { [weak self] in self?.isCurrent(action) == true })
    }

    func removeOffline(_ tracks: [GGMusicTrack]) {
        let saved = self.playlists.flatMap(\.tracks)
        let tracks = tracks.filter { saved.contains($0) && $0.canDownload }
        guard !tracks.isEmpty else { return }
        let action = self.libraryAction()
        guard self.consume(action) else { return }
        if let selected = self.playback?.selectedTrack, tracks.contains(selected) {
            let token = self.detachPlayback()
            guard self.generation == token else { return }
        }
        guard self.isCurrent(action) else { return }
        self.downloads.removeOffline(tracks, completion: { [weak self] in self?.changed(rows: true) })
        self.changed()
    }

    deinit {
        self.serviceLookup.dispose()
        self.sleepTimer?.invalidate()
        self.promise.invalidate()
        self.playback?.invalidate()
        self.queue?.dispose()
        self.disposables.dispose()
    }
}
