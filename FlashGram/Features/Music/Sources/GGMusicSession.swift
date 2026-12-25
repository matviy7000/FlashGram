import Foundation
import UIKit
import AccountContext
import SwiftSignalKit
import TelegramUIPreferences
import Postbox
import TelegramCore
import GGCore

/// Owned by one account's root tab. No global account/player cache. Pushed screens share this
/// owner, while Telegram's MediaManager owns the actual audio session and lock-screen controls.
final class GGMusicSession {
    private typealias LibrarySnapshot = GGAccountSettingSnapshot<[GGMusicPlaylist]>
    private typealias ChannelRecording = (track: GGMusicTrack, score: GGMusicRecordingMatch)
    private typealias RecordingPlayback = (audio: OfflineAudio, playlist: GGMusicPlaylist?, reference: FileMediaReference?)

    enum OfflineMode {
        case channelOrInternet
        case direct(GGMusicInternetAudio.Source)
    }

    private struct OfflineAudio {
        let track: GGMusicTrack
        let prepared: GGMusicInternetAudio.Prepared?
    }

    private final class OfflineSearch {
        let tracks: [GGMusicTrack]
        let candidates: [GGMusicTrack]
        let expected: LibrarySnapshot
        let action: GGMusicLibraryAction<LibrarySnapshot>
        let mode: OfflineMode
        let completion: ((GGMusicTrack?) -> Void)?
        var channelTracks: [GGMusicTrack.Recording: [GGMusicTrack]] = [:]
        var scanned = 0
        var resolved: [String: OfflineAudio] = [:]
        let request = MetaDisposable()

        init(tracks: [GGMusicTrack], candidates: [GGMusicTrack], expected: LibrarySnapshot,
             action: GGMusicLibraryAction<LibrarySnapshot>, mode: OfflineMode, completion: ((GGMusicTrack?) -> Void)?) {
            self.tracks = tracks
            self.candidates = candidates
            self.expected = expected
            self.action = action
            self.mode = mode
            self.completion = completion
            guard case .channelOrInternet = mode else { return }
            for playlist in expected.value {
                for track in playlist.tracks where track.canDownload && track.duration > 0 {
                    if let recording = track.recording {
                        self.channelTracks[recording, default: []].append(track)
                    }
                }
            }
        }

        deinit { self.request.dispose() }
    }

    private struct ServiceAudio {
        let track: GGMusicTrack
        let reference: FileMediaReference
    }

    let context: AccountContext
    let downloads: GGMusicDownloads
    private var librarySnapshot: LibrarySnapshot
    var playlists: [GGMusicPlaylist] { return self.librarySnapshot.value }
    private(set) var downloadState = GGMusicDownloadState()
    private var offlineSearch: OfflineSearch?
    private var downloadRequestID = UUID()
    private(set) var unavailableOfflineTracks = 0
    var offlineSearchProgress: (done: Int, total: Int)? {
        return self.offlineSearch.map { ($0.scanned, $0.candidates.count) }
    }
    var isDownloading: Bool { return self.offlineSearch != nil || self.downloadState.running }
    private(set) var playerState: SharedMediaPlayerItemPlaybackState?
    private(set) var queueState: SharedMediaPlaylistState?
    var isPlaying: Bool {
        switch self.playerState?.status.status {
        case .playing: return true
        case let .buffering(_, whilePlaying, _, _): return whilePlaying
        case .paused, nil: return false
        }
    }
    private(set) var requestedTrack: GGMusicTrack?
    /// Grows with every song that is started or looked up, so that music that starts by itself never replaces a choice.
    private(set) var choices = 0
    private var playback: GGMusicPlaybackPlaylist?
    var upcomingTracks: [GGMusicTrack] { return self.playback?.upcomingTracks ?? [] }
    private var activeQueue: GGMusicPlaybackPlaylist? {
        guard let playlist = self.playback, playlist.isValidForPlayback, let state = self.queueState,
              !state.playedToEnd, state.loading || self.playerState != nil else { return nil }
        return playlist
    }

    /// Artwork already rendered by the player is also usable by iOS Now Playing.
    func usePlaybackArtwork(_ image: UIImage, for item: GGMusicPlaybackItem) {
        guard let playlist = self.activeQueue, let state = self.playerState,
              state.playlistId.isEqual(to: playlist.id), let current = state.item as? GGMusicPlaybackItem,
              current.track.id == item.track.id, current.track.sourceKey == item.track.sourceKey,
              current.albumArt?.resolvedImageData == nil, let reference = current.reference,
              let data = image.jpegData(compressionQuality: 0.90), !data.isEmpty else { return }
        playlist.updateArtwork(GGMusicArtwork.resolvedPlaybackAlbumArt(data, track: current.track, reference: reference), trackID: current.track.id)
    }
    private var startShuffled = false
    private(set) var playlistId: String?
    private var downloadedPlaybackOnly = false
    private var queue: MetaDisposable?
    private var sleepTimer: Foundation.Timer?
    var hasSleepTimer: Bool { return self.sleepTimer != nil }
    private let disposables = DisposableSet()
    private let artworkBackfill = MetaDisposable()
    private var artworkRequested = false
    private var artworkOnline = false
    var isNetworkAvailable: Bool { return self.artworkOnline }
    private var artworkBackfillRunning = false
    private var artworkBackfillGeneration = UUID()
    private var artworkBackfillSnapshot: LibrarySnapshot?
    private var artworkBackfillDate = Date.distantPast
    private let serviceLookup = MetaDisposable()
    private var serviceLookupId: UUID?
    var isFindingAudio: Bool { return self.serviceLookupId != nil }
    private var generation = UUID()
    private var revision = 0
    private(set) var rowsRevision = 0
    private let promise = GGMusicValue(0)

    init(context: AccountContext) {
        self.context = context
        self.librarySnapshot = GGMusicLibrary.playlists.snapshot(for: context.account.id.gg)
        self.downloads = GGMusicDownloads(context: context)
        self.disposables.add((context.account.networkState
        |> map { state -> Bool in
            if case .online = state { return true }
            return false
        }
        |> distinctUntilChanged
        |> deliverOnMainQueue).start(next: { [weak self] online in
            guard let self else { return }
            self.artworkOnline = online
            if online {
                self.artworkBackfillDate = .distantPast
                self.refreshOfflineArtwork()
            } else {
                self.artworkBackfillGeneration = UUID()
                self.artworkBackfill.set(nil)
                self.artworkBackfillRunning = false
            }
            self.changed(rows: true)
        }))
        self.disposables.add((GGMusicLibrary.playlists.snapshots(for: context.account.id.gg)
        |> deliverOnMainQueue).start(next: { [weak self] snapshot in
            guard let self, snapshot == GGMusicLibrary.playlists.snapshot(for: context.account.id.gg) else { return }
            self.librarySnapshot = snapshot
            let playlists = snapshot.value
            if let id = self.playlistId {
                let tracks = playlists.first(where: { $0.id == id })?.tracks ?? []
                self.playback?.updateTracks(self.downloadedPlaybackOnly ? tracks.filter { GGMusicLibrary.isOffline($0, context: self.context) } : tracks)
            }
            // A synchronous playback observer may have saved another snapshot already.
            guard self.librarySnapshot == snapshot, snapshot == GGMusicLibrary.playlists.snapshot(for: context.account.id.gg) else { return }
            self.downloads.updateTracks(playlists.flatMap(\.tracks))
            self.refreshOfflineArtwork()
            guard self.librarySnapshot == snapshot, snapshot == GGMusicLibrary.playlists.snapshot(for: context.account.id.gg) else { return }
            if let search = self.offlineSearch, search.expected != snapshot {
                self.cancelDownloads()
            } else {
                self.changed(rows: true)
            }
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

    func prepareOfflineArtwork() {
        self.artworkRequested = true
        self.refreshOfflineArtwork()
    }

    private func refreshOfflineArtwork() {
        guard self.artworkRequested, self.artworkOnline, !self.artworkBackfillRunning else { return }
        let snapshot = self.librarySnapshot
        guard self.artworkBackfillSnapshot != snapshot || Date().timeIntervalSince(self.artworkBackfillDate) >= 300.0 else { return }
        self.artworkBackfillSnapshot = snapshot
        self.artworkBackfillDate = Date()
        self.artworkBackfillRunning = true
        let generation = UUID()
        self.artworkBackfillGeneration = generation
        let request = MetaDisposable()
        self.artworkBackfill.set(request)
        request.set((GGMusicArtwork.backfillOfflineCovers(self.playlists.flatMap(\.tracks), context: self.context)
        |> deliverOnMainQueue).start(completed: { [weak self] in
            guard let self, self.artworkBackfillGeneration == generation else { return }
            self.artworkBackfillRunning = false
            if self.librarySnapshot != snapshot { self.refreshOfflineArtwork() }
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

    /// Both screens use the existing Telegram MediaManager and the same library.
    /// A downloads-only queue never resolves a removed file through the network.
    @discardableResult
    func playCarPlayTrack(id: String, playlistID: String, downloadedOnly: Bool, shuffled: Bool = false) -> Bool {
        guard let playlist = self.playlists.first(where: { $0.id == playlistID }),
              let requested = playlist.tracks.first(where: { $0.id == id }) else { return false }
        let localOnly = downloadedOnly || (!self.isNetworkAvailable && GGMusicLibrary.isOffline(requested, context: self.context))
        let tracks = playlist.tracks.filter { track in
            track.externalURL == nil && (!localOnly || GGMusicLibrary.isOffline(track, context: self.context))
        }
        guard let track = tracks.first(where: { $0.id == id }) else { return false }
        return self.startPlayback(track, tracks: tracks, playlistId: playlistID, shuffled: shuffled, downloadedOnly: localOnly)
    }

    /// The song a car, a widget or Siri starts a playlist with. Without a connection the
    /// downloaded songs are chosen, and saved songs before service links that need a lookup.
    func firstCarTrack(in playlist: GGMusicPlaylist, preferredID: String? = nil, downloadedOnly: Bool = false, shuffled: Bool = false) -> GGMusicTrack? {
        let downloads = playlist.tracks.filter { GGMusicLibrary.isOffline($0, context: self.context) }
        let tracks = downloadedOnly || (!self.isNetworkAvailable && !downloads.isEmpty) ? downloads : playlist.tracks
        let native = tracks.filter { $0.externalURL == nil }
        let candidates = native.isEmpty ? tracks : native
        if let preferredID, let track = candidates.first(where: { $0.id == preferredID }) { return track }
        return shuffled ? candidates.randomElement() : candidates.first
    }

    /// Shows a row in the player before its recording has been found, so opening
    /// the player on tap has a title and cover instead of the previous song.
    func preview(_ track: GGMusicTrack) {
        self.requestedTrack = track
        self.changed()
    }

    func playNext(_ track: GGMusicTrack, from playlistID: String?) -> Bool {
        let playlist = playlistID.flatMap { id in self.playlists.first { $0.id == id } }
        let queue = self.activeQueue
        guard track.externalURL == nil,
              playlist?.tracks.contains(track) == true || (playlistID == nil && queue?.upcomingTracks.contains(track) == true),
              self.consume(self.libraryAction()) else { return false }
        let wasFinding = self.isFindingAudio
        self.cancelServiceLookup()
        defer { if wasFinding { self.changed(rows: true) } }
        if let queue { return queue.playNext(track) }
        guard let playlist else { return false }
        return self.startPlayback(track, tracks: playlist.tracks, playlistId: playlist.id)
    }

    @discardableResult
    private func startPlayback(_ track: GGMusicTrack, tracks: [GGMusicTrack], playlistId: String?, shuffled: Bool = false,
                               initialReference: FileMediaReference? = nil,
                               temporaryAudio: GGMusicInternetAudio.Prepared? = nil, downloadedOnly: Bool = false) -> Bool {
        self.choices += 1
        let wasFinding = self.isFindingAudio
        self.cancelServiceLookup()
        defer { if wasFinding { self.changed(rows: true) } }
        let action = self.libraryAction()
        guard self.consume(action) else { return false }
        let token = self.detachPlayback()
        guard self.generation == token, self.isCurrent(action) else { return false }
        self.playerState = nil
        self.requestedTrack = track
        self.playlistId = playlistId
        self.downloadedPlaybackOnly = downloadedOnly
        let context = self.context
        var firstReference = initialReference
        let playlist = GGMusicPlaybackPlaylist(id: "\(context.account.id.gg):\(playlistId ?? "direct"):\(UUID().uuidString)", tracks: tracks, startId: track.id, session: self, albumArt: { selected, reference in
            GGMusicArtwork.playbackAlbumArt(selected, reference: reference, context: context)
        }, resolver: { selected in
            // Reuse the reference the lookup just checked. Later selections still resolve fresh.
            if let reference = firstReference {
                firstReference = nil
                if selected.id == track.id { return .single(reference) }
            }
            // The resolver keeps temporary audio alive for as long as the native
            // player can resolve or repeat it.
            let directory = selected.id == track.id ? temporaryAudio?.directory : nil
            return GGMusicLibrary.playbackReference(selected, context: context, localDirectory: directory, requireOffline: downloadedOnly)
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

    private func cancelServiceLookup() {
        self.serviceLookupId = nil
        self.serviceLookup.set(nil)
    }

    private func savedRecording(_ reference: GGMusicTrack) -> (track: GGMusicTrack, playlist: GGMusicPlaylist)? {
        guard let source = reference.serviceURL else { return nil }
        for playlist in self.playlists {
            if let track = playlist.tracks.first(where: {
                $0.externalURL == nil && $0.catalogURL == source && GGMusicLibrary.isOffline($0, context: self.context)
            }) {
                return (track, playlist)
            }
        }
        return nil
    }

    private func searchChannelAudio(_ serviceTrack: GGMusicTrack) -> Signal<ServiceAudio?, NoError> {
        let location: SearchMessagesLocation = .general(scope: .channels, groupId: nil, tags: .music, minDate: nil, maxDate: nil, folderId: nil, communityId: nil)
        return self.context.engine.messages.searchMessages(location: location, query: String(serviceTrack.title.prefix(160)), state: nil, limit: 30)
        |> map { result, _ -> ServiceAudio? in
            let candidates = result.messages.compactMap { message -> (value: ServiceAudio, key: String, score: GGMusicRecordingMatch)? in
                guard let file = GGMusicLibrary.musicFile(message) else { return nil }
                let track = GGMusicTrack(message: message, file: file)
                guard let score = serviceTrack.recordingMatch(track) else { return nil }
                let audio = ServiceAudio(track: track, reference: .message(message: MessageReference(message), media: file))
                return (audio, String(file.fileId.id), score)
            }
            // The same title, artist and length: several channels have posted this one song.
            return GGMusicRecordingMatch.best(candidates) ?? candidates.min { $0.score < $1.score }?.value
        }
        |> filter { $0 != nil }
        |> then(.single(nil))
    }

    func playRecording(_ track: GGMusicTrack, next: Bool = false, mayStart: @escaping () -> Bool, completion: @escaping (Bool) -> Void) {
        self.choices += 1
        let wasFinding = self.isFindingAudio
        self.cancelServiceLookup()
        let action = self.libraryAction()
        guard mayStart(), self.consume(action) else {
            if wasFinding { self.changed(rows: true) }
            completion(false)
            return
        }
        let id = UUID()
        self.serviceLookupId = id
        let queue = next ? self.activeQueue : nil
        let channelTracks = self.playlists.flatMap(\.tracks).filter(\.canDownload)
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("FlashGram-Playback", isDirectory: true)
        let search = GGMusicSongSearch.resolveDurations([track])
        |> map { $0.first ?? track }
        |> mapToSignal { track in
            // A URL-track without a length must not be routed to the music
            // session (no Telegram file: it would fail silently). If the length
            // could not be resolved, still hand it to the lookup so YouTube
            // Music can play the exact recording by its ID.
            self.matchRecording(track, channelTracks: channelTracks, directory: temporary)
            |> map { audio -> RecordingPlayback? in audio.map { ($0, nil, nil) } }
        }
        let lookup: Signal<RecordingPlayback?, NoError>
        if let saved = self.savedRecording(track) {
            lookup = GGMusicLibrary.playbackReference(saved.track, context: self.context)
            |> then(.single(nil))
            |> take(1)
            |> mapToSignal { reference in
                if let reference { return .single((OfflineAudio(track: saved.track, prepared: nil), saved.playlist, reference)) }
                return search
            }
        } else {
            lookup = search
        }
        let request = MetaDisposable()
        self.serviceLookup.set(request)
        // The player shows the row the user chose while the recording is being found.
        self.requestedTrack = track
        self.changed(rows: true)
        guard self.serviceLookupId == id else { return }
        request.set((lookup |> then(.single(nil)) |> take(1) |> deliverOnMainQueue).start(next: { [weak self, weak queue] result in
            guard let self, self.serviceLookupId == id else { return }
            self.serviceLookupId = nil
            defer { self.changed(rows: true) }
            guard mayStart(), self.isCurrent(action), let result else { completion(false); return }
            let audio = result.audio
            if let queue, self.activeQueue === queue {
                if queue.selectedTrack?.id == audio.track.id { completion(true); return }
                let context = self.context
                completion(queue.playNext(audio.track, resolve: {
                    GGMusicLibrary.playbackReference(audio.track, context: context, localDirectory: audio.prepared?.directory)
                }))
                return
            }
            completion(self.startPlayback(audio.track, tracks: result.playlist?.tracks ?? [audio.track],
                                          playlistId: result.playlist?.id, initialReference: result.reference,
                                          temporaryAudio: audio.prepared))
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
        self.downloadedPlaybackOnly = false
        previous?.invalidate()
        // Dispose only the detached subscription, after stopping owned audio. Either
        // cancellation or disposal can synchronously create a new playback/subscription.
        previousQueue?.dispose()
        return token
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

    func startDownloads(_ tracks: [GGMusicTrack], action: GGMusicLibraryAction<GGAccountSettingSnapshot<[GGMusicPlaylist]>>,
                        mode: OfflineMode = .channelOrInternet, completion: ((GGMusicTrack?) -> Void)? = nil) {
        let account = self.context.account.id.gg
        let expected = GGMusicLibrary.playlists.snapshot(for: account)
        guard !self.isDownloading, action.isCurrent(if: expected) else { completion?(nil); return }
        let saved = Dictionary(uniqueKeysWithValues: expected.value.flatMap(\.tracks).map { ($0.id, $0) })
        let tracks = tracks.filter { saved[$0.id] == $0 }
        let candidates: [GGMusicTrack]
        if case .direct = mode { candidates = Array(tracks.filter { $0.serviceURL != nil }.prefix(1)) }
        else { candidates = tracks.filter(\.hasServiceAudioMetadata) }
        self.unavailableOfflineTracks = 0
        self.downloadRequestID = UUID()
        if candidates.isEmpty {
            self.downloads.start(tracks, isAuthorized: { [weak self] in self?.isCurrent(action) == true })
            completion?(nil)
            return
        }
        let search = OfflineSearch(tracks: tracks, candidates: candidates, expected: expected, action: action, mode: mode, completion: completion)
        self.downloadState = GGMusicDownloadState()
        self.offlineSearch = search
        self.changed(rows: true)
        self.resolveOfflineBatch(search)
    }

    private func channelSource(_ track: GGMusicTrack, candidates: [GGMusicTrack]) -> Signal<ChannelRecording?, NoError> {
        let matches = candidates.compactMap { candidate -> (value: GGMusicTrack, key: String, score: GGMusicRecordingMatch)? in
            guard let score = track.recordingMatch(candidate) else { return nil }
            return (candidate, candidate.sourceKey, score)
        }
        let saved = GGMusicRecordingMatch.best(matches)
        let search = self.searchChannelAudio(track)
        let lookup: Signal<ServiceAudio?, NoError>
        if let saved {
            // Confirm the channel and its current copy-protection settings before binding.
            lookup = GGMusicLibrary.onlineReference(saved, context: self.context)
            |> timeout(3.0, queue: .mainQueue(), alternate: .single(nil))
            |> mapToSignal { reference in
                if let reference { return .single(ServiceAudio(track: saved, reference: reference)) }
                return search
            }
        } else {
            lookup = search
        }
        let context = self.context
        return lookup
        |> take(1)
        |> mapToSignal { audio -> Signal<ChannelRecording?, NoError> in
            guard let audio, let bound = track.withChannelAudio(audio.track),
                  let score = track.recordingMatch(audio.track),
                  case let .message(message, _) = audio.reference, let peer = message.peer else { return .single(nil) }
            let result: ChannelRecording = (bound, score)

            // Global message search renders temporary peers. The downloader and the offline
            // player both need the channel in Postbox after the search window has gone away.
            return context.account.postbox.transaction { $0.getPeer(peer.id) as? TelegramChannel }
            |> mapToSignal { cached -> Signal<ChannelRecording?, NoError> in
                if let cached, PeerReference(cached) == peer {
                    return .single(GGMusicLibrary.peerIsProtected(cached) ? nil : result)
                }
                return context.engine.peers.updatedRemotePeer(peer: peer)
                |> map { peer -> ChannelRecording? in
                    return GGMusicLibrary.peerIsProtected(peer._asPeer()) ? nil : result
                }
                |> `catch` { _ -> Signal<ChannelRecording?, NoError> in .single(nil) }
            }
        }
        |> timeout(8.0, queue: .mainQueue(), alternate: .single(nil))
        |> then(.single(nil))
        |> take(1)
    }

    private func matchRecording(_ track: GGMusicTrack, channelTracks: [GGMusicTrack], directory: URL) -> Signal<OfflineAudio?, NoError> {
        guard track.canSearchFullAudio else { return .single(nil) }
        func download(_ source: GGMusicInternetAudio.Source?) -> Signal<OfflineAudio?, NoError> {
            guard let source else { return .single(nil) }
            return GGMusicInternetAudio.download(source, for: track, directory: directory,
                                                 expectedDuration: track.duration > 0 ? track.duration : nil)
            |> map { $0.map { OfflineAudio(track: $0.track, prepared: $0) } }
        }
        func choose(_ channel: ChannelRecording?, _ internet: GGMusicInternetAudio.Source?) -> Signal<OfflineAudio?, NoError> {
            // The exact YouTube Music rendition is preferred: it is the same
            // recording, while an Audius entry may be a remix or a cover.
            guard let channel else { return download(internet) }
            let posted = OfflineAudio(track: channel.track, prepared: nil)
            guard let internet, let score = internet.match, score < channel.score else { return .single(posted) }
            // Within the rounding of the lengths they are the same recording, and Telegram already has this one.
            if score.sameISRC == channel.score.sameISRC, channel.score.durationDifference - score.durationDifference < 1 {
                return .single(posted)
            }
            return download(internet) |> map { $0 ?? posted }
        }
        // Audius is asked only when YouTube Music has no exact rendition, so its
        // lookup never delays a track YouTube Music already answered for.
        return combineLatest(self.channelSource(track, candidates: channelTracks), GGMusicYouTubeAudio.lookup(track))
        |> mapToSignal { channel, youtube -> Signal<OfflineAudio?, NoError> in
            if let youtube { return choose(channel, youtube) }
            return GGMusicInternetAudio.lookup(track)
            |> mapToSignal { audius in choose(channel, audius) }
        }
    }

    private func offlineSource(_ track: GGMusicTrack, in batch: OfflineSearch) -> Signal<OfflineAudio?, NoError> {
        let directory = GGMusicLibrary.directory(self.context)
        let result: Signal<OfflineAudio?, NoError>
        switch batch.mode {
        case .channelOrInternet:
            let candidates = track.recording.flatMap { batch.channelTracks[$0] } ?? []
            result = GGMusicSongSearch.resolveDurations([track])
            |> map { $0.first ?? track }
            |> mapToSignal { track in self.matchRecording(track, channelTracks: candidates, directory: directory) }
        case let .direct(source):
            result = GGMusicInternetAudio.download(source, for: track, directory: directory,
                                                expectedDuration: track.duration > 0 ? track.duration : nil)
            |> map { $0.map { OfflineAudio(track: $0.track, prepared: $0) } }
        }
        return result |> mapToSignal { [context = self.context] audio in
            guard let audio, audio.prepared != nil else { return .single(audio) }
            return GGMusicArtwork.cacheOfflineCover(audio.track, context: context)
            |> map { _ in Optional(audio) }
        }
    }

    private func resolveOfflineBatch(_ search: OfflineSearch) {
        guard self.offlineSearch === search else { return }
        guard self.isCurrent(search.action) else { self.cancelDownloads(); return }
        let batch = search.candidates.dropFirst(search.scanned).prefix(4)
        guard !batch.isEmpty else { self.finishOfflineSearch(search); return }
        let request = MetaDisposable()
        search.request.set(request)
        request.set((combineLatest(batch.map { self.offlineSource($0, in: search) })
        |> take(1)
        |> deliverOnMainQueue).start(next: { [weak self, weak search] results in
            guard let self, let search, self.offlineSearch === search else { return }
            for case let audio? in results { search.resolved[audio.track.id] = audio }
            search.scanned += results.count
            self.changed(rows: true)
            // A cached result may arrive synchronously, including during disposable installation.
            DispatchQueue.main.async { [weak self, weak search] in
                guard let search else { return }
                self?.resolveOfflineBatch(search)
            }
        }))
    }

    private func finishOfflineSearch(_ search: OfflineSearch) {
        let id = self.downloadRequestID
        let account = self.context.account.id.gg
        let setting = GGMusicLibrary.playlists
        self.offlineSearch = nil
        var accepted = search.expected
        var resolved = search.resolved
        if !resolved.isEmpty {
            let values = accepted.value.map { playlist -> GGMusicPlaylist in
                var playlist = playlist
                playlist.tracks = playlist.tracks.map { resolved[$0.id]?.track ?? $0 }
                return playlist
            }
            if let snapshot = setting.set(values, matching: accepted) {
                accepted = snapshot
                let current = setting.snapshot(for: account)
                for track in current.value.flatMap(\.tracks) {
                    if let audio = resolved[track.id], audio.track == track { audio.prepared?.adopt() }
                }
            } else {
                resolved.removeAll()
            }
        }
        guard self.downloadRequestID == id else { return }
        guard setting.snapshot(for: account) == accepted else { self.changed(rows: true); search.completion?(nil); return }
        let authorization = accepted
        self.unavailableOfflineTracks = search.candidates.count - resolved.count
        let tracks = search.tracks.map { resolved[$0.id]?.track ?? $0 }
        if case .channelOrInternet = search.mode {
            self.downloads.start(tracks, isAuthorized: { [weak self] in
                self?.downloadRequestID == id && setting.snapshot(for: account) == authorization
            })
        }
        self.changed(rows: true)
        guard self.downloadRequestID == id, setting.snapshot(for: account) == authorization else { return }
        search.completion?(search.candidates.first.flatMap { resolved[$0.id]?.track })
    }

    func cancelDownloads() {
        self.downloadRequestID = UUID()
        let search = self.offlineSearch
        self.offlineSearch = nil
        self.unavailableOfflineTracks = 0
        self.downloads.cancel()
        search?.request.dispose()
        self.changed(rows: true)
    }

    func removeOffline(_ tracks: [GGMusicTrack]) {
        let setting = GGMusicLibrary.playlists
        let expected = setting.snapshot(for: self.context.account.id.gg)
        let saved = expected.value.flatMap(\.tracks)
        let tracks = tracks.filter { saved.contains($0) && ($0.canDownload || $0.localAudio?.downloadedFromInternet == true) }
        guard !tracks.isEmpty else { return }
        let action = self.libraryAction()
        guard self.consume(action) else { return }
        if let selected = self.playback?.selectedTrack, tracks.contains(selected) {
            let token = self.detachPlayback()
            guard self.generation == token else { return }
        }
        guard self.isCurrent(action) else { return }
        if tracks.contains(where: \.canDownload) {
            self.downloads.removeOffline(tracks, completion: { [weak self] in self?.changed(rows: true) })
        }
        let restored = Dictionary(uniqueKeysWithValues: tracks.compactMap { track in
            track.removingInternetDownload().map { (track.id, $0) }
        })
        if !restored.isEmpty, self.isCurrent(action) {
            let values = expected.value.map { playlist -> GGMusicPlaylist in
                var playlist = playlist
                playlist.tracks = playlist.tracks.map { restored[$0.id] ?? $0 }
                return playlist
            }
            let _ = setting.set(values, matching: expected)
        }
        self.changed()
    }

    deinit {
        self.artworkBackfill.dispose()
        self.serviceLookup.dispose()
        self.sleepTimer?.invalidate()
        self.promise.invalidate()
        self.playback?.invalidate()
        self.queue?.dispose()
        self.disposables.dispose()
    }
}
