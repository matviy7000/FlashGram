import Foundation
import AccountContext
import Postbox
import SwiftSignalKit
import TelegramCore
import UniversalMediaPlayer
import GGCore

struct GGMusicDownloadState: Equatable {
    var running = false
    var finished = 0
    var total = 0
    var failed = 0
    var currentId: String?
}

/// Effects of the real queue, injectable for lifecycle regressions without networking or
/// an AccountContext. Copy/removal adapters must enqueue on the same serial IO queue.
struct GGMusicDownloadDependencies {
    let savedTracks: () -> [GGMusicTrack]
    let onlineReference: (GGMusicTrack) -> Signal<FileMediaReference?, NoError>
    let fetch: (MessageId, FileMediaReference) -> Signal<FetchResourceSourceType, FetchResourceError>
    let resourceData: (TelegramMediaFile) -> Signal<MediaResourceData, NoError>
    let copy: (String, GGMusicTrack, GGMusicFileLease, @escaping (Bool) -> Void) -> Void
    let remove: ([GGMusicTrack], (() -> Void)?) -> Void
    let scheduleTimeout: (@escaping () -> Void) -> Disposable
    var dispatchNext: (@escaping () -> Void) -> Void = { Queue.mainQueue().justDispatch($0) }
    var cacheArtwork: (GGMusicTrack, FileMediaReference, GGMusicFileLease) -> Signal<Bool, NoError> = { _, _, _ in .single(true) }
}

/// Only the synchronous startup owns the confirmation. Signal generators may
/// deliver/reenter before start() returns; their later callbacks keep this empty
/// gate, not the action or its settings subscription. Confined to the main queue.
private final class GGMusicDownloadAdmission {
    private var check: (() -> Bool)?

    init(_ check: @escaping () -> Bool) { self.check = check }
    func isAuthorized() -> Bool { return self.check?() ?? true }
    func finish() { self.check = nil }
}

/// Detach a job before disposing it: synchronous completion/disposal cannot cancel the
/// handles of a newer job that an observer started in the meantime.
private final class GGMusicDownloadJob {
    let token = UUID()
    let track: GGMusicTrack
    let lease = GGMusicFileLease()
    let fetch = MetaDisposable()
    let data = MetaDisposable()
    let resolve = MetaDisposable()
    let artwork = MetaDisposable()
    let timeout = MetaDisposable()
    var audioCopied = false

    init(track: GGMusicTrack) { self.track = track }
    func cancel() {
        self.lease.cancel()
        self.timeout.dispose()
        self.fetch.dispose()
        self.data.dispose()
        self.resolve.dispose()
        self.artwork.dispose()
    }
    deinit { self.cancel() }
}

/// One foreground queue per root/account. Offline copies live outside MediaBox's evictable cache.
/// All copies and removals share a serial queue; cancelling only disposes this queue's fetch handles.
final class GGMusicDownloads {
    static let io = Queue(name: "GGMusicOfflineFiles")
    private let dependencies: GGMusicDownloadDependencies
    private var generation = UUID()
    // A job may finish synchronously during start(). Keep the whole run's owner
    // separate so late signal-handle installation still checks that confirmation.
    private var runGeneration = UUID()
    private var pending: [GGMusicTrack] = []
    private var progress = GGMusicDownloadState()
    private let promise = GGMusicValue(GGMusicDownloadState())
    private var job: GGMusicDownloadJob?
    private var savedTracks: [GGMusicTrack] = []

    convenience init(context: AccountContext) {
        self.init(dependencies: GGMusicDownloadDependencies(savedTracks: {
            GGMusicLibrary.playlists.value(for: context.account.id.gg).flatMap(\.tracks)
        }, onlineReference: {
            GGMusicLibrary.onlineReference($0, context: context)
        }, fetch: { messageId, reference in
            fetchedMediaResource(mediaBox: context.account.postbox.mediaBox, userLocation: .peer(messageId.peerId), userContentType: .audio, reference: reference.resourceReference(reference.media.resource))
        }, resourceData: {
            context.account.postbox.mediaBox.resourceData($0.resource)
        }, copy: { path, track, lease, completion in
            GGMusicDownloads.io.async {
                let success = GGMusicDownloads.copy(path: path, track: track, directory: GGMusicLibrary.directory(context), lease: lease)
                Queue.mainQueue().async { completion(success) }
            }
        }, remove: { tracks, completion in
            GGMusicDownloads.io.async {
                for track in tracks where UUID(uuidString: track.id) != nil && track.externalURL == nil {
                    let url = GGMusicLibrary.offlineURL(track, context: context)
                    GGMusicDownloads.removeAudioFile(url)
                }
                if let completion { Queue.mainQueue().async(completion) }
            }
        }, scheduleTimeout: { completion in
            let timer = SwiftSignalKit.Timer(timeout: 600.0, repeat: false, completion: completion, queue: .mainQueue())
            timer.start()
            return ActionDisposable { timer.invalidate() }
        }, cacheArtwork: { track, reference, lease in
            GGMusicArtwork.cacheOfflineCover(track, context: context, reference: reference, lease: lease)
        }))
    }

    init(dependencies: GGMusicDownloadDependencies) {
        self.dependencies = dependencies
        self.savedTracks = dependencies.savedTracks()
    }
    var state: Signal<GGMusicDownloadState, NoError> { return self.promise.signal |> distinctUntilChanged }

    /// The session applies an accepted snapshot after invalidating affected playback.
    /// start() also reconciles before enqueueing work, including a reentrant observer start.
    func updateTracks(_ tracks: [GGMusicTrack]) {
        guard tracks == self.dependencies.savedTracks() else { return }
        let removed = self.savedTracks.filter { !tracks.contains($0) }
        self.savedTracks = tracks
        let affected = self.progress.running && (self.pending.contains(where: { !tracks.contains($0) }) ||
            (self.job.map { !tracks.contains($0.track) } ?? false))
        let remove = self.dependencies.remove
        let cleanup = {
            guard !removed.isEmpty else { return }
            // Queue cleanup before publishing cancellation: an observer may immediately
            // start a replacement with the same UUID. Its copy must come AFTER this removal.
            remove(removed, nil)
        }
        // Disposal can also reenter start(), not only progress publication. First revoke
        // the old lease, then enqueue deletion, and only then dispose its request handles.
        let token: UUID
        if affected { token = self.reset(beforeDisposal: cleanup) }
        else { token = self.generation; cleanup() }
        if affected, self.generation == token { self.promise.set(self.progress) }
    }

    /// The confirmation's original permission must survive every startup effect.
    /// Once admitted, later accepted edits are reconciled by updateTracks, not by
    /// retaining a prompt or pinning the entire library for a long-running download.
    func start(_ tracks: [GGMusicTrack], isAuthorized: @escaping () -> Bool = { true }) {
        let admission = GGMusicDownloadAdmission(isAuthorized)
        defer { admission.finish() }
        // A stale/empty confirmation must not cancel a newer active download queue.
        // Reconcile again after reset, since disposing the old job can reenter settings.
        let previousGeneration = self.generation
        let accepted = self.dependencies.savedTracks()
        guard self.generation == previousGeneration,
              tracks.contains(where: { accepted.contains($0) && $0.canDownload }) else { return }
        let authorized = admission.isAuthorized()
        guard self.generation == previousGeneration, authorized else { return }
        let token = self.reset()
        guard self.authorizeStart(token, admission: admission) else { return }
        let runToken = self.runGeneration
        var ids = Set<String>()
        let saved = self.dependencies.savedTracks()
        guard self.authorizeStart(token, admission: admission) else { return }
        self.updateTracks(saved)
        guard self.authorizeStart(token, admission: admission) else { return }
        // The serial copy checks existing files AFTER queued removals. Checking isOffline
        // here would skip a reentrant restart while the old file is still awaiting deletion.
        self.pending = tracks.filter { saved.contains($0) && $0.canDownload && ids.insert($0.id).inserted }
        self.progress = GGMusicDownloadState(running: !self.pending.isEmpty, finished: 0, total: self.pending.count, failed: 0, currentId: nil)
        self.promise.set(self.progress)
        guard self.authorizeStart(token, admission: admission) else { return }
        self.next(admission: admission)
        // next() can already have retired the first job (and changed generation).
        // Its source's returned disposable may reenter after finish() returns.
        // Reject only this run, never a replacement created by that reentry.
        guard self.runGeneration == runToken else { return }
        let _ = self.authorizeStart(self.generation, admission: admission)
    }

    private func authorizeStart(_ token: UUID, admission: GGMusicDownloadAdmission?) -> Bool {
        guard self.generation == token else { return false }
        let runToken = self.runGeneration
        let authorized = admission?.isAuthorized() ?? true
        // A synchronous observer may already own a replacement. Never cancel it
        // while rejecting the older confirmation, even if its tracks look equal.
        guard self.runGeneration == runToken else { return false }
        guard authorized else {
            // The authorizer may finish/advance a job without replacing the run.
            // Revocation still owns that run, including its newly queued copy.
            self.cancel()
            return false
        }
        return self.generation == token
    }

    func cancel() {
        let token = self.reset()
        guard self.generation == token else { return }
        self.promise.set(self.progress)
    }

    private func reset(beforeDisposal: () -> Void = {}) -> UUID {
        self.runGeneration = UUID()
        self.generation = UUID()
        let token = self.generation
        self.promise.invalidate()
        let previous = self.job
        self.job = nil
        self.pending.removeAll()
        self.progress.running = false
        self.progress.currentId = nil
        previous?.lease.cancel()
        beforeDisposal()
        previous?.cancel()
        return token
    }

    private func next(admission: GGMusicDownloadAdmission? = nil) {
        guard self.progress.running, self.job == nil else { return }
        guard !self.pending.isEmpty else {
            self.progress.running = false
            self.progress.currentId = nil
            self.promise.set(self.progress)
            return
        }
        let track = self.pending.removeFirst()
        let job = GGMusicDownloadJob(track: track)
        self.job = job
        let token = job.token
        self.generation = token
        guard self.authorizeStart(token, admission: admission) else { return }
        guard let messageId = track.message else { self.finish(failed: true, admission: admission); return }
        self.progress.currentId = track.id
        self.promise.set(self.progress)
        guard self.authorizeStart(token, admission: admission) else { return }
        job.timeout.set(self.dependencies.scheduleTimeout { [weak self, weak job] in
            guard let self, let job, self.job === job, self.authorizeStart(token, admission: admission) else { return }
            self.finish(failed: !job.audioCopied, admission: admission)
        })
        guard self.authorizeStart(token, admission: admission) else { return }
        let lease = job.lease
        let resolution = MetaDisposable()
        job.resolve.set(resolution)
        guard self.authorizeStart(token, admission: admission) else { return }
        let signal = self.dependencies.onlineReference(track)
        guard self.authorizeStart(token, admission: admission) else { return }
        resolution.set((signal |> then(.single(nil)) |> take(1) |> deliverOnMainQueue).start(next: { [weak self, weak job] reference in
            guard let self, let job, self.job === job, self.authorizeStart(token, admission: admission) else { return }
            guard let reference else { self.finish(failed: true, admission: admission); return }
            let file = reference.media
            let fetch = MetaDisposable()
            job.fetch.set(fetch)
            guard self.authorizeStart(token, admission: admission) else { return }
            let fetchSignal = self.dependencies.fetch(messageId, reference)
            guard self.authorizeStart(token, admission: admission) else { return }
            fetch.set((fetchSignal
            |> deliverOnMainQueue).start(error: { [weak self, weak job] _ in
                guard let self, let job, self.job === job, self.authorizeStart(token, admission: admission) else { return }
                self.finish(failed: !job.audioCopied, admission: admission)
            }))
            guard self.authorizeStart(token, admission: admission) else { return }
            let data = MetaDisposable()
            job.data.set(data)
            guard self.authorizeStart(token, admission: admission) else { return }
            let dataSignal = self.dependencies.resourceData(file)
            guard self.authorizeStart(token, admission: admission) else { return }
            data.set((dataSignal
            |> filter { $0.complete }
            |> map { Optional($0) }
            |> then(.single(nil))
            |> take(1)
            |> deliverOnMainQueue).start(next: { [weak self, weak job] value in
                guard let self, let job, self.job === job, self.authorizeStart(token, admission: admission) else { return }
                guard let value else { self.finish(failed: true, admission: admission); return }
                // A large download may outlive an edit/protection change. Check the server again
                // before the owned copy; no cached message fallback is allowed here either.
                let check = MetaDisposable()
                job.resolve.set(check)
                guard self.authorizeStart(token, admission: admission) else { return }
                let checkSignal = self.dependencies.onlineReference(track)
                guard self.authorizeStart(token, admission: admission) else { return }
                check.set((checkSignal
                |> then(.single(nil))
                |> take(1)
                |> deliverOnMainQueue).start(next: { [weak self, weak job] current in
                    guard let self, let job, self.job === job, self.authorizeStart(token, admission: admission) else { return }
                    let saved = self.dependencies.savedTracks()
                    guard self.authorizeStart(token, admission: admission) else { return }
                    guard current != nil, saved.contains(track) else {
                        self.finish(failed: true, admission: admission)
                        return
                    }
                    self.dependencies.copy(value.path, track, lease) { [weak self, weak job] success in
                        guard let self, let job, self.job === job, self.authorizeStart(token, admission: admission) else { return }
                        guard success, let current else { self.finish(failed: true, admission: admission); return }
                        job.audioCopied = true
                        let artwork = MetaDisposable()
                        job.artwork.set(artwork)
                        guard self.authorizeStart(token, admission: admission) else { return }
                        let signal = self.dependencies.cacheArtwork(track, current, lease)
                        guard self.authorizeStart(token, admission: admission) else { return }
                        artwork.set((signal |> then(.single(false)) |> take(1) |> deliverOnMainQueue).start(next: { [weak self] _ in
                            guard let self, self.authorizeStart(token, admission: admission) else { return }
                            // An audio file without artwork is still a successful download.
                            self.finish(failed: false, admission: admission)
                        }))
                    }
                }))
                let _ = self.authorizeStart(token, admission: admission)
            }))
            let _ = self.authorizeStart(token, admission: admission)
        }))
        // A source can reenter without delivering anything, or copy can enqueue IO
        // synchronously. Revoke the old lease before releasing startup permission.
        let _ = self.authorizeStart(token, admission: admission)
    }

    private func finish(failed: Bool, admission: GGMusicDownloadAdmission? = nil) {
        guard let previous = self.job else { return }
        self.generation = UUID()
        let token = self.generation
        self.promise.invalidate()
        self.job = nil
        self.progress.finished += 1
        if failed { self.progress.failed += 1 }
        self.progress.currentId = nil
        previous.cancel()
        guard self.authorizeStart(token, admission: admission) else { return }
        self.promise.set(self.progress)
        guard self.authorizeStart(token, admission: admission) else { return }
        self.dependencies.dispatchNext { [weak self] in
            guard let self, self.progress.running, self.authorizeStart(token, admission: admission) else { return }
            self.next(admission: admission)
        }
        let _ = self.authorizeStart(token, admission: admission)
    }

    static func discardAudioFile(_ url: URL) {
        self.io.async { self.removeAudioFile(url) }
    }

    private static func removeAudioFile(_ url: URL) {
        // Player shutdown crosses renderer queues. Unlink on the file worker
        // only after every player using the resource has released it.
        try? MediaPlayerResourceFile.remove(path: url.path) {
            defer { GGMusicOfflineArtwork.remove(forAudio: url) }
            try FileManager.default.removeItem(at: url)
        }
    }

    static func copy(path: String, track: GGMusicTrack, directory: URL, lease: GGMusicFileLease) -> Bool {
        guard lease.isActive, track.externalURL == nil, UUID(uuidString: track.id) != nil else { return false }
        let destination = directory.appendingPathComponent(GGMusicLibrary.offlineFileName(track))
        let partial = directory.appendingPathComponent(UUID().uuidString + ".partial")
        let manager = FileManager.default
        defer { try? manager.removeItem(at: partial) }
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            var folder = directory
            var excluded = URLResourceValues()
            excluded.isExcludedFromBackup = true
            try folder.setResourceValues(excluded)
            if GGMusicLibrary.isOffline(track, directory: directory) { return true }
            try manager.copyItem(at: URL(fileURLWithPath: path), to: partial)
            let values = try partial.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize, size > 0 else { return false }
            if let expected = track.offlineBytes, expected > 0, Int64(size) != expected { return false }
            var file = partial
            try file.setResourceValues(excluded)
            // Only an invalid file owned by this track can be replaced; never clear MediaBox.
            return try lease.commit {
                if manager.fileExists(atPath: destination.path) { try manager.removeItem(at: destination) }
                try manager.moveItem(at: partial, to: destination)
            }
        } catch { return false }
    }

    func removeOffline(_ tracks: [GGMusicTrack], completion: (() -> Void)? = nil) {
        let saved = self.dependencies.savedTracks()
        let tracks = tracks.filter { saved.contains($0) && $0.canDownload }
        guard !tracks.isEmpty else { return }
        let token = self.reset(beforeDisposal: {
            self.dependencies.remove(tracks, completion)
        })
        guard self.generation == token else { return }
        // Do not let a synchronous progress observer schedule a copy ahead of removal.
        self.promise.set(self.progress)
    }

    deinit {
        self.promise.invalidate()
        self.job?.cancel()
    }
}
