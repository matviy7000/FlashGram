import Foundation
import UIKit
import AccountContext
import SwiftSignalKit
import TelegramUIPreferences
import Postbox
import TelegramAudio
import TelegramCore
import GGCore

/// Owned by one account's root tab. No global account/player cache. Pushed screens share this
/// owner, while Telegram's MediaManager owns the actual audio session and lock-screen controls.
final class GGMusicSession {
    private typealias LibrarySnapshot = GGAccountSettingSnapshot<[GGMusicPlaylist]>
    private typealias ChannelRecording = (track: GGMusicTrack, score: GGMusicRecordingMatch)

    enum OfflineMode {
        case channelOrInternet
        case direct(GGMusicInternetAudio.Source)
        /// From the page of this upload, which plays it to the account of the listener.
        case page(String)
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

    /// Songs with several recordings, the likeliest of which plays until one of them is chosen.
    struct Question: Equatable {
        let track: GGMusicTrack
        let options: [GGMusicTrack]
    }

    /// The song somebody has chosen gives no sound.
    struct Failure {
        let track: GGMusicTrack
        let refusal: GGMusicRefusal?
    }

    let context: AccountContext
    let downloads: GGMusicDownloads
    private let recordings: GGMusicRecordingBook
    let failures = ValuePipe<Failure>()
    private var librarySnapshot: LibrarySnapshot
    var playlists: [GGMusicPlaylist] { return self.librarySnapshot.value }
    private(set) var downloadState = GGMusicDownloadState()
    private var offlineSearch: OfflineSearch?
    private var downloadRequestID = UUID()
    private(set) var unavailableOfflineTracks = 0

    /// The last download found no sound for this song.
    func isDownloadRefused(_ track: GGMusicTrack) -> Bool { return self.recordings.isMissing(track) }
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
    var failedTrackID: String? { return self.playback?.failedTrack?.id }

    enum Activity { case none, loading, playing, paused }

    /// What a row of a list shows about its song.
    func activity(of track: GGMusicTrack) -> Activity {
        guard self.requestedTrack?.id == track.id else { return .none }
        if self.queueState?.loading == true { return .loading }
        guard let state = self.playerState, (state.item as? GGMusicPlaybackItem)?.track.id == track.id else { return .none }
        switch state.status.status {
        case .playing: return .playing
        case let .buffering(_, whilePlaying, _, _): return whilePlaying ? .loading : .paused
        case .paused: return .paused
        }
    }

    /// The same about the song in the player, whichever it is.
    var activity: Activity { return self.requestedTrack.map(self.activity(of:)) ?? .none }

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
    private var offlineSince: Date? = Date()
    /// Not the moment in which a phone changes from one network to another.
    private var hasLostNetwork: Bool { return self.offlineSince.map { Date().timeIntervalSince($0) > 5.0 } ?? false }
    /// While a song is being found, iOS must not suspend the app because the screen was switched off meanwhile.
    private var backgroundTask: GGMusicBackgroundTask?
    private var resignObserver: NSObjectProtocol?
    private var pendingAudioSession: Disposable?
    private var artworkBackfillRunning = false
    private var artworkBackfillGeneration = UUID()
    private var artworkBackfillSnapshot: LibrarySnapshot?
    private var artworkBackfillDate = Date.distantPast
    var isFindingAudio: Bool { return self.queueState?.loading == true }
    /// A file of another service that plays now, or did a moment ago. It is deleted with its last owner.
    private var temporaryAudio: [String: GGMusicInternetAudio.Prepared] = [:]
    private let preloading = MetaDisposable()
    private var preloadedIDs: [String] = []
    private let refusals = MetaDisposable()
    private let signIns = MetaDisposable()
    private var restrictedLoads: [String: MetaDisposable] = [:]
    private var refusedUploads = Set<String>()
    private var generation = UUID()
    private var revision = 0
    private(set) var rowsRevision = 0
    private let promise = GGMusicValue(0)

    init(context: AccountContext) {
        self.context = context
        self.librarySnapshot = GGMusicLibrary.playlists.snapshot(for: context.account.id.gg)
        self.downloads = GGMusicDownloads(context: context)
        self.recordings = GGMusicRecordingBook(directory: GGMusicLibrary.directory(context).deletingLastPathComponent())
        self.resignObserver = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.holdAudioSessionForChosenSong()
        }
        self.disposables.add((context.account.networkState
        |> map { state -> Bool in
            if case .online = state { return true }
            return false
        }
        |> distinctUntilChanged
        |> deliverOnMainQueue).start(next: { [weak self] online in
            guard let self else { return }
            self.artworkOnline = online
            if online { self.offlineSince = nil } else if self.offlineSince == nil { self.offlineSince = Date() }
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
        self.disposables.add((context.account.networkType |> deliverOnMainQueue).start(next: { [weak self] type in
            if case .cellular = type { self?.isMetered = true } else { self?.isMetered = false }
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
            if let id = self.changesOnPlay, self.isPlaying {
                self.changesOnPlay = nil
                if self.requestedTrack?.id == id {
                    // The player is still telling everybody about this state.
                    DispatchQueue.main.async { [weak self] in
                        if self?.requestedTrack?.id == id { self?.changeRecording() }
                    }
                }
            }
        }))
        self.observeRefusals()
    }

    private var isPreparingAudio: Bool { return self.isFindingAudio || self.offlineSearch != nil || self.downloadState.running }

    private func updateBackgroundTime() {
        if self.isPreparingAudio {
            if self.backgroundTask == nil { self.backgroundTask = GGMusicBackgroundTask("Search") }
        } else if self.backgroundTask != nil || self.pendingAudioSession != nil {
            // The player takes the session over a moment after the song has been found.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                guard let self, !self.isPreparingAudio else { return }
                self.endBackgroundTime()
            }
        }
    }

    private func endBackgroundTime() {
        self.pendingAudioSession?.dispose()
        self.pendingAudioSession = nil
        self.backgroundTask?.end()
        self.backgroundTask = nil
    }

    /// The song somebody has just chosen may be found only once the screen is off, and in the background iOS no longer gives
    /// the audio session to an app that is silent. So the session is taken while the app still leaves the screen.
    private func holdAudioSessionForChosenSong() {
        guard self.pendingAudioSession == nil, self.awaitsChosenSong, !self.isPlaying else { return }
        self.pendingAudioSession = self.context.sharedContext.mediaManager.audioSession.push(
            audioSessionType: .play(mixWithOthers: false), activate: { _ in }, deactivate: { _ in .single(Void()) })
    }

    /// A tapped song is on its way, rather than a playlist that is being downloaded.
    private var awaitsChosenSong: Bool { return self.isFindingAudio }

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
        self.updateBackgroundTime()
        self.revision &+= 1
        self.promise.set(self.revision)
    }

    func play(_ track: GGMusicTrack, in id: String, shuffled: Bool = false) {
        guard let saved = self.playlists.first(where: { $0.id == id }), saved.tracks.contains(track), track.isPlayable else { return }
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
            track.isPlayable && (!localOnly || GGMusicLibrary.isOffline(track, context: self.context))
        }
        guard let track = tracks.first(where: { $0.id == id }) else { return false }
        return self.startPlayback(track, tracks: tracks, playlistId: playlistID, shuffled: shuffled, downloadedOnly: localOnly)
    }

    /// The song a car, a widget or Siri starts a playlist with. Without a connection it is one that is on the phone.
    func firstCarTrack(in playlist: GGMusicPlaylist, preferredID: String? = nil, downloadedOnly: Bool = false, shuffled: Bool = false) -> GGMusicTrack? {
        let playable = playlist.tracks.filter(\.isPlayable)
        let local = downloadedOnly ? playable.filter { GGMusicLibrary.isOffline($0, context: self.context) }
            : self.isNetworkAvailable ? [] : playable.filter(self.isOnThisDevice)
        let candidates = downloadedOnly || !local.isEmpty ? local : playable
        if let preferredID, let track = candidates.first(where: { $0.id == preferredID }) { return track }
        return shuffled ? candidates.randomElement() : candidates.first
    }

    /// Downloaded, or heard to its end before.
    private func isOnThisDevice(_ track: GGMusicTrack) -> Bool {
        if GGMusicLibrary.isOffline(track, context: self.context) { return true }
        let track = self.recordings.completed(track)
        guard let videoID = track.recordingURL.flatMap(GGMusicSongSearch.videoID(ofURL:)) ?? GGMusicSongSearch.videoID(of: track),
              let sound = GGMusicSoundBook.shared.known(videoID) else { return false }
        return GGMusicStream.isCached(sound, in: self.context.account.postbox.mediaBox)
    }

    func playNext(_ track: GGMusicTrack, from playlistID: String?) -> Bool {
        let playlist = playlistID.flatMap { id in self.playlists.first { $0.id == id } }
        let queue = self.activeQueue
        guard track.isPlayable, playlist?.tracks.contains(track) == true || playlistID == nil, self.consume(self.libraryAction()) else { return false }
        self.choices += 1
        if let queue { return queue.playNext(track) }
        return self.startPlayback(track, tracks: playlist?.tracks ?? [track], playlistId: playlist?.id)
    }

    /// A song that is not in a playlist: a result of the search, or a recording somebody listens to before choosing it.
    @discardableResult
    func playRecording(_ track: GGMusicTrack) -> Bool {
        if let saved = self.savedRecording(track) {
            return self.startPlayback(saved.track, tracks: saved.playlist.tracks, playlistId: saved.playlist.id)
        }
        return self.startPlayback(track, tracks: [track], playlistId: nil)
    }

    @discardableResult
    private func startPlayback(_ track: GGMusicTrack, tracks: [GGMusicTrack], playlistId: String?, shuffled: Bool = false,
                               downloadedOnly: Bool = false) -> Bool {
        self.choices += 1
        let action = self.libraryAction()
        guard self.consume(action) else { return false }
        let token = self.detachPlayback()
        guard self.generation == token, self.isCurrent(action) else { return false }
        self.playerState = nil
        self.requestedTrack = track
        self.playlistId = playlistId
        self.downloadedPlaybackOnly = downloadedOnly
        let context = self.context
        let playlist = GGMusicPlaybackPlaylist(id: "\(context.account.id.gg):\(playlistId ?? "direct"):\(UUID().uuidString)", tracks: tracks, startId: track.id, session: self, albumArt: { selected, reference in
            GGMusicArtwork.playbackAlbumArt(selected, reference: reference, context: context)
        }, isAvailable: { [weak self] track in
            guard let self, self.hasLostNetwork else { return true }
            return self.isOnThisDevice(track)
        }, resolver: { [weak self] selected in
            if selected.externalURL != nil { return self?.serviceReference(selected) ?? .single(nil) }
            let file = GGMusicLibrary.playbackReference(selected, context: context, requireOffline: downloadedOnly)
            // A downloaded copy that is gone or damaged is no reason for silence: its service still names the song.
            if let self, !downloadedOnly, selected.localAudio?.downloadedFromInternet == true, let song = selected.serviceSong,
               !GGMusicLibrary.isOffline(selected, context: context) {
                return self.serviceReference(song)
            }
            guard let self, !downloadedOnly, let song = self.uncheckedDownload(selected) else { return file }
            return self.hears(song, in: selected)
            |> mapToSignal { [weak self] isRight in isRight ? file : self?.serviceReference(song) ?? file }
        })
        guard self.generation == token, self.isCurrent(action) else { playlist.invalidate(); return false }
        self.playback = playlist
        self.startShuffled = shuffled
        let subscription = MetaDisposable()
        self.queue = subscription
        subscription.set((playlist.state |> deliverOnMainQueue).start(next: { [weak self, weak playlist] state in
            guard let self, let playlist, self.playback === playlist else { return }
            self.queueState = state
            if !state.loading { self.holdsStart = false }
            if let selected = playlist.selectedTrack { self.requestedTrack = selected }
            self.changed()
            if !state.loading, state.item != nil { self.preloadUpcoming() }
            if let track = playlist.failedTrack, !state.loading {
                self.failures.putNext(Failure(track: track, refusal: self.refusalReasons[track.id] ?? (self.hasLostNetwork ? .network : nil)))
            }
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

    // MARK: - Songs of services

    /// Why a song gave no sound the last time it was asked for.
    private var refusalReasons: [String: GGMusicRefusal] = [:]

    /// The sound of a song that is only named by a service: its upload plays while it is being fetched. What YouTube does not
    /// have, or does not give, may still be in the user's channels or on Audius.
    private func serviceReference(_ track: GGMusicTrack) -> Signal<FileMediaReference?, NoError> {
        return self.find(track)
        |> deliverOnMainQueue
        |> mapToSignal { [weak self] found -> Signal<FileMediaReference?, NoError> in
            guard let self else { return .single(nil) }
            self.refusalReasons[track.id] = nil
            if let sound = self.remember(found, for: track) {
                if case .settled(_, _, _, false) = found { self.listen(to: sound, of: track) }
                return .single(GGMusicStream.reference(sound, for: track))
            }
            switch found {
            case let .missing(_, refusal): self.refusalReasons[track.id] = refusal
            case .postponed: self.refusalReasons[track.id] = .network
            case .settled, .choice: break
            }
            return self.pageReference(track)
            |> mapToSignal { [weak self] reference -> Signal<FileMediaReference?, NoError> in
                if let reference { return .single(reference) }
                return self?.otherReference(track) ?? .single(nil)
            }
        }
    }

    private func find(_ track: GGMusicTrack, isPatient: Bool = false, listening: GGMusicFinder.Listening = .inDoubt) -> Signal<GGMusicFinder.Found, NoError> {
        let refused = self.refusedUploads.union(self.strangers[track.id] ?? []), known = self.recordings.completed(track)
        if self.recordings.isSettled(track) {
            return GGMusicFinder.find(known, except: refused, isPatient: isPatient, listening: listening, isTrusted: true)
        }
        return GGMusicFinder.find(track.withoutLegacyRecording, except: refused, isPatient: isPatient, listening: listening)
        |> mapToSignal { found -> Signal<GGMusicFinder.Found, NoError> in
            guard !isPatient, known.recordingURL != nil else { return .single(found) }
            switch found {
            case .settled, .choice: return .single(found)
            // The recording an earlier version has kept is better than silence, unless it is another song's.
            case .missing, .postponed: return GGMusicFinder.find(known, except: refused, listening: listening)
            }
        }
    }

    // MARK: Listening

    /// Uploads that turned out to be another recording than the song that names them.
    private var strangers: [String: Set<String>] = [:]
    private let listening = MetaDisposable()
    /// On a mobile connection only what is doubtful is listened to: a certain song would cost half as much again.
    private var isMetered = false

    /// By its words it was certain, so the song began at once. Now it is listened to as well, and another recording gives way to
    /// the right one.
    private func listen(to sound: GGMusicSound, of track: GGMusicTrack) {
        guard !self.isMetered, !self.recordings.isHeard(track) else { return }
        self.listening.set((Signal<Void, NoError>.single(Void())
        |> delay(1.5, queue: .mainQueue())
        |> mapToSignal { GGMusicEar.hears(track, in: sound.videoID) }
        |> mapToSignal { [weak self] verdict -> Signal<(found: GGMusicFinder.Found?, isWrong: Bool), NoError> in
            guard let self else { return .complete() }
            // Another master of the song is no reason to begin it again. The right one plays the next time.
            var isWrong = true
            switch verdict {
            case .noAnswer: return .complete()
            case .same, .noClip: return .single((nil, false))
            case .near, .other:
                if case let .near(difference) = verdict { isWrong = difference > 0.2 }
                return Signal<Void, NoError>.single(Void())
                |> deliverOnMainQueue
                |> mapToSignal { [weak self] _ -> Signal<(found: GGMusicFinder.Found?, isWrong: Bool), NoError> in
                    guard let self else { return .complete() }
                    // Another copy of the song may turn out to be the nearest there is.
                    if verdict == .other { self.strangers[track.id, default: []].insert(sound.videoID) }
                    return GGMusicFinder.find(track.withoutLegacyRecording, except: self.refusedUploads.union(self.strangers[track.id] ?? []), listening: .always) |> map { [isWrong] in ($0, isWrong) }
                }
            }
        }
        |> deliverOnMainQueue).start(next: { [weak self] found, isWrong in
            guard let self else { return }
            if let found, case let .settled(_, right, _, true) = found, right.videoID != sound.videoID {
                self.recordings.forget([track])
                let _ = self.remember(found, for: track)
                if isWrong, self.requestedTrack?.id == track.id { self.changeRecording() }
                return
            }
            // It is the song, or the closest to it there is.
            self.strangers[track.id] = nil
            self.recordings.remember(sound.videoID, for: track, isChosen: false, isHeard: true)
            if let found, case let .choice(_, options) = found { self.setQuestion(options, for: track) }
        }))
    }

    /// The song in the player got another recording while it was paused. It gets it when it goes on.
    private var changesOnPlay: String?

    /// The song in the player goes on with another recording. The player has a new sound then, which stays silent until it is
    /// told to play.
    private func changeRecording(isWanted: Bool = false) {
        guard let playlist = self.playback, playlist.isValidForPlayback else { return }
        let isPaused = self.holdsStart || (self.playerState != nil && !self.isPlaying)
        self.changesOnPlay = nil
        guard isWanted || !isPaused else {
            self.changesOnPlay = self.requestedTrack?.id
            return
        }
        self.holdsStart = false
        playlist.reloadCurrent()
        guard self.playback === playlist, playlist.isValidForPlayback else { return }
        self.context.sharedContext.mediaManager.playlistControl(.playback(.play), accountId: self.context.account.id, playlist: playlist, type: .music)
    }

    /// The song of a file that was downloaded by its words only, as earlier versions did it.
    private func uncheckedDownload(_ track: GGMusicTrack) -> GGMusicTrack? {
        guard track.externalURL == nil, track.localAudio?.downloadedFromInternet == true, !self.recordings.isHeard(track), self.isNetworkAvailable else { return nil }
        return track.serviceSong
    }

    /// Whether a downloaded file is the song. If nobody can tell in time it is taken for it.
    private func hears(_ song: GGMusicTrack, in download: GGMusicTrack) -> Signal<Bool, NoError> {
        return GGMusicEar.hears(song, in: GGMusicLibrary.offlineURL(download, context: self.context))
        |> timeout(4.0, queue: .mainQueue(), alternate: .single(.noAnswer))
        |> take(1)
        |> deliverOnMainQueue
        |> map { [weak self] verdict in
            switch verdict {
            case .same, .noClip:
                self?.recordings.rememberHeard(download)
                return true
            // Another master is still the song. A duet, or the song in another language, is not.
            case let .near(difference): return difference <= 0.2
            case .other: return false
            case .noAnswer: return true
            }
        }
    }

    /// Keeps what was found, and gives the sound to play now.
    private func remember(_ found: GGMusicFinder.Found, for track: GGMusicTrack) -> GGMusicSound? {
        switch found {
        case let .settled(_, sound, isFinal, isHeard):
            if isFinal {
                self.recordings.remember(sound.videoID, for: track, isChosen: false, isHeard: isHeard)
                self.setQuestion(nil, for: track)
            }
            return sound
        case let .choice(_, options):
            self.setQuestion(options, for: track)
            return options.first.flatMap(GGMusicSongSearch.videoID(of:)).flatMap(GGMusicSoundBook.shared.known)
        case .missing, .postponed:
            return nil
        }
    }

    /// A song that YouTube gives only to the account of the listener comes as a file, which stays in the playlist. Nobody has
    /// to do anything for it after the first sign-in.
    private func pageReference(_ track: GGMusicTrack) -> Signal<FileMediaReference?, NoError> {
        let context = self.context
        // It may have come while another song was playing.
        if let row = self.playlists.lazy.flatMap(\.tracks).first(where: { $0.id == track.id && $0.localAudio != nil }), GGMusicLibrary.isOffline(row, context: context) {
            return GGMusicLibrary.playbackReference(row, context: context)
        }
        guard self.isNetworkAvailable, GGMusicYouTubeAccount.isSignedIn.value, let videoID = GGMusicYouTubeAccount.restrictedUpload(of: track) else { return .single(nil) }
        self.restrictedLoads.removeValue(forKey: track.id)?.dispose()
        return GGMusicYouTubeAccount.download(videoID, for: track, directory: GGMusicLibrary.directory(context))
        |> deliverOnMainQueue
        |> mapToSignal { [weak self] prepared -> Signal<FileMediaReference?, NoError> in
            guard let self, let prepared else { return .single(nil) }
            if !self.adopt(prepared) { self.temporaryAudio[track.id] = prepared }
            self.changed(rows: true)
            return GGMusicLibrary.playbackReference(prepared.track, context: context, localDirectory: prepared.directory)
        }
    }

    /// Puts a loaded song in the place of its row. False when no playlist has it.
    private func adopt(_ audio: GGMusicInternetAudio.Prepared) -> Bool {
        let current = GGMusicLibrary.playlists.snapshot(for: self.context.account.id.gg)
        guard current.value.contains(where: { $0.tracks.contains { $0.id == audio.track.id } }) else { return false }
        let values = current.value.map { playlist -> GGMusicPlaylist in
            var playlist = playlist
            playlist.tracks = playlist.tracks.map { $0.id == audio.track.id ? audio.track : $0 }
            return playlist
        }
        guard GGMusicLibrary.playlists.set(values, matching: current) != nil else { return false }
        audio.adopt()
        // It is the upload that was found for the song: nothing else can be looked for.
        self.recordings.rememberHeard(audio.track)
        return true
    }

    /// The songs of the playlists that had to wait for the account.
    private func loadRestricted() {
        let songs = self.playlists.flatMap(\.tracks).filter { $0.externalURL != nil && GGMusicYouTubeAccount.restrictedUpload(of: $0) != nil }
        for song in songs { self.loadRestricted(song) }
    }

    private func loadRestricted(_ song: GGMusicTrack) {
        guard GGMusicYouTubeAccount.isSignedIn.value, let videoID = GGMusicYouTubeAccount.restrictedUpload(of: song), self.restrictedLoads[song.id] == nil,
              self.requestedTrack?.id != song.id else { return }
        let load = MetaDisposable()
        self.restrictedLoads[song.id] = load
        load.set((GGMusicYouTubeAccount.download(videoID, for: song, directory: GGMusicLibrary.directory(self.context))
        |> deliverOnMainQueue).start(next: { [weak self] prepared in
            guard let self else { return }
            if let prepared, self.requestedTrack?.id != song.id, self.adopt(prepared) { self.changed(rows: true) }
        }, completed: { [weak self] in self?.restrictedLoads[song.id] = nil }))
    }

    private func otherReference(_ track: GGMusicTrack) -> Signal<FileMediaReference?, NoError> {
        guard self.isNetworkAvailable, track.canSearchFullAudio else { return .single(nil) }
        let context = self.context
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("FlashGram-Playback", isDirectory: true)
        return self.channelSource(track, candidates: self.playlists.flatMap(\.tracks).filter(\.canDownload))
        |> mapToSignal { channel -> Signal<FileMediaReference?, NoError> in
            guard let channel else { return .single(nil) }
            return GGMusicLibrary.playbackReference(channel.track, context: context)
        }
        |> mapToSignal { [weak self] reference -> Signal<FileMediaReference?, NoError> in
            if let reference { return .single(reference) }
            return GGMusicInternetAudio.lookup(track)
            |> mapToSignal { source -> Signal<GGMusicInternetAudio.Prepared?, NoError> in
                guard let source else { return .single(nil) }
                return GGMusicInternetAudio.download(source, for: track, directory: directory, expectedDuration: track.duration > 0 ? track.duration : nil)
            }
            |> deliverOnMainQueue
            |> mapToSignal { prepared -> Signal<FileMediaReference?, NoError> in
                guard let self, let prepared else { return .single(nil) }
                if self.temporaryAudio.count > 3 { self.temporaryAudio = self.temporaryAudio.filter { $0.key == self.requestedTrack?.id } }
                self.temporaryAudio[track.id] = prepared
                return GGMusicLibrary.playbackReference(prepared.track, context: context, localDirectory: prepared.directory)
            }
        }
        |> then(.single(nil))
        |> take(1)
    }

    /// The next two songs of the queue are found, and their first seconds fetched, while this one plays.
    private func preloadUpcoming() {
        guard self.isNetworkAvailable, !self.downloadedPlaybackOnly else { return }
        let upcoming = self.upcomingTracks.prefix(2).filter { $0.externalURL != nil }
        let ids = upcoming.map(\.id)
        guard ids != self.preloadedIDs else { return }
        self.preloadedIDs = ids
        let mediaBox = self.context.account.postbox.mediaBox
        // The song that plays now has the connection for itself first.
        self.preloading.set((Signal<Void, NoError>.single(Void())
        |> delay(1.5, queue: .mainQueue())
        |> mapToSignal { [weak self] _ -> Signal<Never, NoError> in
            guard let self else { return .complete() }
            return upcoming.reduce(Signal<Never, NoError>.complete()) { signal, track in
                return signal
                |> then(self.find(track)
                |> deliverOnMainQueue
                |> mapToSignal { [weak self] found -> Signal<Never, NoError> in
                    if case .missing(_, .ageRestricted) = found { self?.loadRestricted(track) }
                    guard let self, let sound = self.remember(found, for: track) else { return .complete() }
                    return GGMusicStream.preload(sound, for: track, mediaBox: mediaBox)
                })
            }
        }).start())
    }

    /// An upload that was refused in the middle of the song gives way to another one.
    private func observeRefusals() {
        self.signIns.set((GGMusicYouTubeAccount.signIns.signal() |> deliverOnMainQueue).start(next: { [weak self] in self?.loadRestricted() }))
        self.refusals.set((GGMusicStream.refusals.signal() |> deliverOnMainQueue).start(next: { [weak self] videoID in
            guard let self, let track = self.requestedTrack, track.externalURL != nil, self.playback != nil,
                  let item = self.playerState?.item as? GGMusicPlaybackItem, item.track.id == track.id,
                  (item.reference?.media.resource as? GGMusicStreamResource)?.sound.videoID == videoID, self.refusedUploads.insert(videoID).inserted else { return }
            self.changeRecording()
        }))
    }

    // MARK: - Recordings

    /// Songs that wait for a choice, by their identifier.
    private(set) var questions: [String: Question] = [:]
    private var uncheckedTracks: [GGMusicTrack] = []
    private var checkingIDs = Set<String>()
    private var checksDone = 0
    private var checksRunning = 0
    private var checkTurn: DispatchWorkItem?
    private var checkedIDs = Set<String>()
    /// Songs without a name whose own pages have been asked.
    private var askedNames = Set<String>()

    private func setQuestion(_ options: [GGMusicTrack]?, for track: GGMusicTrack) {
        let question = options.map { Question(track: track, options: $0) }
        guard self.questions[track.id] != question else { return }
        self.questions[track.id] = question
        self.changed(rows: true)
    }

    func questions(in playlistID: String) -> [Question] {
        guard !self.questions.isEmpty, let playlist = self.playlists.first(where: { $0.id == playlistID }) else { return [] }
        return playlist.tracks.compactMap { self.questions[$0.id] }
    }

    /// The recording that stands for the song now.
    func recordingID(of track: GGMusicTrack) -> String? {
        let completed = self.recordings.completed(track)
        return completed.recordingURL.flatMap(GGMusicSongSearch.videoID(ofURL:)) ?? GGMusicSongSearch.videoID(of: completed)
    }

    /// A service may not say how long a song is. Its recording does, once it is found.
    func duration(of track: GGMusicTrack) -> Int {
        return track.duration > 0 ? track.duration : self.recordingID(of: track).flatMap(GGMusicSoundBook.shared.known)?.duration ?? 0
    }

    /// From now on this recording is the song. It takes over at once when the song plays; otherwise the answer is `false`, also
    /// after the song has failed.
    func choose(_ option: GGMusicTrack, for track: GGMusicTrack) -> Bool {
        guard let videoID = GGMusicSongSearch.videoID(of: option) else { return false }
        self.refusedUploads.remove(videoID)
        self.recordings.remember(videoID, for: track, isChosen: true)
        if self.questions.removeValue(forKey: track.id) == nil { self.changed() } else { self.changed(rows: true) }
        let isCurrent = self.activeQueue != nil && self.requestedTrack?.id == track.id
        if track.externalURL == nil {
            // The downloaded copy is of another recording. The song is started again from its row.
            self.removeOffline([track])
            return false
        }
        if isCurrent { self.changeRecording(isWanted: true) }
        return isCurrent
    }

    /// The listener has chosen recordings for songs that were missing. Where the rest of the playlist is on this device, they
    /// come by themselves.
    func downloadChosen(_ ids: Set<String>, in playlistID: String, attempt: Int = 0) {
        guard self.isNetworkAvailable, let playlist = self.playlists.first(where: { $0.id == playlistID }) else { return }
        let missing = playlist.tracks.filter { !GGMusicLibrary.isOffline($0, context: self.context) }, songs = missing.filter { ids.contains($0.id) }
        guard !songs.isEmpty, missing.count * 2 <= playlist.tracks.count else { return }
        guard !self.isDownloading else {
            guard attempt < 60 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in self?.downloadChosen(ids, in: playlistID, attempt: attempt + 1) }
            return
        }
        self.startDownloads(songs, action: self.libraryAction())
    }

    /// Finds the recordings of a playlist's songs while it is already being listened to. The catalogue is asked slowly; a song
    /// that is tapped does not wait for its turn.
    func checkRecordings(in playlistID: String, again: Bool = false) {
        guard let playlist = self.playlists.first(where: { $0.id == playlistID }) else { return }
        self.nameSongs(in: playlist)
        let songs = playlist.tracks.filter { self.serviceSong($0)?.hasRecordingToCheck == true }
        if again {
            self.recordings.forget(songs)
            self.checkedIDs.subtract(songs.map(\.id))
        }
        let known = Set(self.uncheckedTracks.map(\.id))
        let new = songs.filter { song in
            let isDone = song.externalURL == nil ? self.recordings.isFileSettled(song) : self.recordings.isSettled(song)
            return !isDone && !self.checkedIDs.contains(song.id) && !known.contains(song.id)
        }
        // The playlist that is being looked at comes before the others.
        let ids = Set(songs.map(\.id))
        self.uncheckedTracks = self.uncheckedTracks.filter { ids.contains($0.id) } + new + self.uncheckedTracks.filter { !ids.contains($0.id) }
        guard !new.isEmpty else { return }
        self.changed()
        self.checkNext(after: 0)
    }

    /// How many songs of a playlist need no more checking. Every device counts all of its songs, whatever it has checked before.
    func checking(in playlistID: String) -> (done: Int, total: Int)? {
        guard let playlist = self.playlists.first(where: { $0.id == playlistID }) else { return nil }
        let waiting = Set(self.uncheckedTracks.map(\.id)).union(self.checkingIDs).intersection(playlist.tracks.map(\.id)).count
        return waiting == 0 ? nil : (playlist.tracks.count - waiting, playlist.tracks.count)
    }

    /// Songs that were imported while the page of their playlist was still loading have only an address, by which nothing can be
    /// found. Their own pages name them.
    private func nameSongs(in playlist: GGMusicPlaylist) {
        let nameless = Array(playlist.tracks.filter { $0.externalURL != nil && !$0.hasServiceAudioMetadata && !self.askedNames.contains($0.id) }.prefix(40))
        guard !nameless.isEmpty, !self.isDownloading else { return }
        self.askedNames.formUnion(nameless.map(\.id))
        let _ = (GGMusicSongSearch.named(nameless) |> take(1) |> deliverOnMainQueue).startStandalone(next: { [weak self] named in
            guard let self else { return }
            // A changed row would stop the downloads. It gets its name another time.
            guard !named.isEmpty, !self.isDownloading else {
                self.askedNames.subtract(nameless.map(\.id))
                return
            }
            let named = Dictionary(uniqueKeysWithValues: named.map { ($0.id, $0) })
            var values = GGMusicLibrary.playlists.snapshot(for: self.context.account.id.gg).value
            guard let index = values.firstIndex(where: { $0.id == playlist.id }) else { return }
            values[index].tracks = values[index].tracks.map { $0.hasServiceAudioMetadata ? $0 : named[$0.id] ?? $0 }
            if self.save(values) { self.checkRecordings(in: playlist.id) }
        })
    }

    /// The song as its service names it. An earlier version downloaded songs as they were tapped, also in a wrong recording,
    /// so those copies are checked as well; files the user has added are not.
    private func serviceSong(_ track: GGMusicTrack) -> GGMusicTrack? {
        return track.externalURL != nil ? track : track.serviceSong
    }

    /// The right recording takes the place of a downloaded wrong one, but not while that one is on.
    private func replaceWrongDownload(_ track: GGMusicTrack) {
        guard self.requestedTrack?.id != track.id else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 90.0) { [weak self] in self?.replaceWrongDownload(track) }
            return
        }
        guard self.playlists.contains(where: { $0.tracks.contains(track) }) else { return }
        self.removeOffline([track])
        guard !self.isDownloading, let row = self.playlists.lazy.flatMap(\.tracks).first(where: { $0.id == track.id }), row.externalURL != nil else { return }
        self.startDownloads([row], action: self.libraryAction())
    }

    private func checkNext(after seconds: Double) {
        guard self.checkTurn == nil, !self.uncheckedTracks.isEmpty else { return }
        let turn = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.checkTurn = nil
            guard self.isNetworkAvailable, !GGMusicCatalogue.isPaused, self.checksRunning < 2 else {
                self.checkNext(after: self.checksRunning < 2 ? 20.0 : 1.0)
                return
            }
            let track = self.uncheckedTracks.removeFirst()
            guard let song = self.serviceSong(track) else { self.checkNext(after: 0); return }
            self.checksRunning += 1
            self.checkingIDs.insert(track.id)
            // A file on this device is listened to first. Only a wrong one has to be looked for again.
            let isFile = track.externalURL == nil
            let check: Signal<GGMusicFinder.Found?, NoError> = isFile ? self.hears(song, in: track) |> mapToSignal { [weak self] isRight in
                guard let self else { return .single(nil) }
                if isRight { return self.closerCopy(of: song, than: track) }
                return self.find(song, isPatient: true, listening: .always) |> map { Optional($0) }
            } : self.find(song, isPatient: true, listening: self.isMetered ? .inDoubt : .always) |> map { Optional($0) }
            let _ = (check
            |> timeout(90.0, queue: .mainQueue(), alternate: .single(.postponed(track)))
            |> take(1)
            |> deliverOnMainQueue).startStandalone(next: { [weak self] found in
                guard let self else { return }
                self.checksRunning -= 1
                self.checkingIDs.remove(track.id)
                if case .postponed? = found {
                    self.uncheckedTracks.append(track)
                    self.checkNext(after: 20.0)
                    return
                }
                self.checkedIDs.insert(track.id)
                if let found { let _ = self.remember(found, for: track) }
                if case .missing(_, .ageRestricted)? = found { self.loadRestricted(track) }
                if case .missing? = found, let kept = track.recordingURL.flatMap(GGMusicSongSearch.videoID(ofURL:)) {
                    self.recordings.remember(kept, for: track, isChosen: false)
                }
                if isFile {
                    if case .settled(_, _, true, _)? = found { self.replaceWrongDownload(track) } else if found == nil { self.recordings.rememberHeard(track) }
                }
                self.checksDone = self.uncheckedTracks.isEmpty && self.checkingIDs.isEmpty ? 0 : self.checksDone + 1
                self.changed()
                self.checkNext(after: 0)
            })
            // The first songs soon, the rest as rarely as a person would ask: the catalogue turns away whoever asks faster. It
            // is hardly ever asked about a file.
            self.checkNext(after: isFile || self.checksDone < 8 ? 1.0 : 9.0)
        }
        self.checkTurn = turn
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: turn)
    }

    /// The file sounds like the song and is some seconds longer or shorter: a clip with a scene before the song, or the fade of
    /// another album. There may be a copy of the song's own length. Nil when this one is as good as it gets.
    private func closerCopy(of song: GGMusicTrack, than file: GGMusicTrack) -> Signal<GGMusicFinder.Found?, NoError> {
        return GGMusicSongSearch.resolveDurations([song])
        |> deliverOnMainQueue
        |> mapToSignal { [weak self] songs -> Signal<GGMusicFinder.Found?, NoError> in
            guard let self, let song = songs.first, song.duration > 0 else { return .single(nil) }
            let gap = abs(song.duration - file.duration)
            guard gap > 1 else { return .single(nil) }
            return GGMusicFinder.find(song, except: self.refusedUploads, isPatient: true, listening: .always)
            |> map { found in
                switch found {
                case let .settled(_, sound, _, true): return abs(song.duration - sound.duration) < gap ? found : nil
                case .postponed: return found
                case .settled, .choice, .missing: return nil
                }
            }
        }
    }

    func control(_ action: SharedMediaPlayerControlAction) {
        // Never issue a global command for another account/playlist (including the same
        // account's chat player). Its latest published item must still be this session's.
        // While a song is on its way there is no item yet, and the queue still takes commands.
        guard let playlist = self.playback, playlist.isValidForPlayback,
              self.playerState?.playlistId.isEqual(to: playlist.id) ?? self.isFindingAudio else { return }
        switch action {
        case .next, .previous: self.holdsStart = false
        default: break
        }
        // Another synchronous state subscriber can replace the global slot before
        // this session receives the new state. Authorize against the actual slot too.
        self.context.sharedContext.mediaManager.playlistControl(action, accountId: self.context.account.id, playlist: playlist, type: .music)
    }

    /// The song on its way was paused before it could begin.
    private(set) var holdsStart = false

    func togglePlayPause() {
        guard self.playerState == nil, self.isFindingAudio else { self.control(.playback(.togglePlayPause)); return }
        self.holdsStart.toggle()
        self.control(.playback(self.holdsStart ? .pause : .play))
        self.changed()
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
        self.holdsStart = false
        self.changesOnPlay = nil
        self.requestedTrack = nil
        self.playlistId = nil
        self.downloadedPlaybackOnly = false
        self.preloading.set(nil)
        self.preloadedIDs = []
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
        switch mode {
        case .direct, .page: candidates = Array(tracks.filter { $0.serviceURL != nil }.prefix(1))
        case .channelOrInternet: candidates = tracks.filter(\.hasServiceAudioMetadata)
        }
        self.unavailableOfflineTracks = 0
        self.downloadRequestID = UUID()
        if candidates.isEmpty {
            self.downloads.start(tracks, isAuthorized: { [weak self] in self?.isCurrent(action) == true })
            completion?(nil)
            return
        }
        for track in candidates { self.restrictedLoads.removeValue(forKey: track.id)?.dispose() }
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

    /// The file of a song: its recording, else the same one from a channel of the user, else from Audius.
    private func matchRecording(_ track: GGMusicTrack, channelTracks: [GGMusicTrack], directory: URL) -> Signal<OfflineAudio?, NoError> {
        guard track.canSearchFullAudio else { return .single(nil) }
        func download(_ source: GGMusicInternetAudio.Source?) -> Signal<OfflineAudio?, NoError> {
            guard let source else { return .single(nil) }
            return GGMusicInternetAudio.download(source, for: track, directory: directory,
                                                 expectedDuration: track.duration > 0 ? track.duration : nil)
            |> map { $0.map { OfflineAudio(track: $0.track, prepared: $0) } }
        }
        return GGMusicYouTubeAudio.lookup(track, isTrusted: self.recordings.isHeard(track))
        |> mapToSignal { download($0) }
        |> mapToSignal { audio -> Signal<OfflineAudio?, NoError> in
            if let audio { return .single(audio) }
            return self.restrictedSource(track, directory: directory)
        }
        |> mapToSignal { audio -> Signal<OfflineAudio?, NoError> in
            if let audio { return .single(audio) }
            return self.channelSource(track, candidates: channelTracks)
            |> mapToSignal { channel -> Signal<OfflineAudio?, NoError> in
                if let channel { return .single(OfflineAudio(track: channel.track, prepared: nil)) }
                return GGMusicInternetAudio.lookup(track) |> mapToSignal { download($0) }
            }
        }
    }

    /// What YouTube has given to nobody without an account.
    private func restrictedSource(_ track: GGMusicTrack, directory: URL) -> Signal<OfflineAudio?, NoError> {
        guard GGMusicYouTubeAccount.isSignedIn.value, let videoID = GGMusicYouTubeAccount.restrictedUpload(of: track) else { return .single(nil) }
        return GGMusicYouTubeAccount.download(videoID, for: track, directory: directory)
        |> map { $0.map { OfflineAudio(track: $0.track, prepared: $0) } }
    }

    private func offlineSource(_ track: GGMusicTrack, in batch: OfflineSearch) -> Signal<OfflineAudio?, NoError> {
        let directory = GGMusicLibrary.directory(self.context)
        let result: Signal<OfflineAudio?, NoError>
        switch batch.mode {
        case .channelOrInternet:
            let candidates = track.recording.flatMap { batch.channelTracks[$0] } ?? []
            result = GGMusicSongSearch.resolveDurations([self.recordings.completed(track)])
            |> map { $0.first ?? track }
            |> mapToSignal { track in self.matchRecording(track, channelTracks: candidates, directory: directory) }
        case let .direct(source):
            result = GGMusicInternetAudio.download(source, for: track, directory: directory,
                                                expectedDuration: track.duration > 0 ? track.duration : nil)
            |> map { $0.map { OfflineAudio(track: $0.track, prepared: $0) } }
        case let .page(videoID):
            result = GGMusicYouTubeAccount.download(videoID, for: track, directory: directory)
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
        if self.isNetworkAvailable {
            for track in search.candidates { self.recordings.remember(track, isMissing: resolved[track.id] == nil) }
        }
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
        if let resignObserver = self.resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        self.pendingAudioSession?.dispose()
        if let backgroundTask = self.backgroundTask { DispatchQueue.main.async { backgroundTask.end() } }
        self.artworkBackfill.dispose()
        self.preloading.dispose()
        self.listening.dispose()
        self.refusals.dispose()
        self.signIns.dispose()
        for load in self.restrictedLoads.values { load.dispose() }
        self.checkTurn?.cancel()
        self.sleepTimer?.invalidate()
        self.promise.invalidate()
        self.playback?.invalidate()
        self.queue?.dispose()
        self.disposables.dispose()
    }
}
