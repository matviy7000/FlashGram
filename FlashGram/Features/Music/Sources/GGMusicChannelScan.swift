import Foundation
import AccountContext
import Postbox
import SwiftSignalKit
import TelegramCore

/// The continuation keeps TelegramCore's opaque cumulative search state in the adapter.
/// Tests supply pages, deadlines and dispatch without constructing an AccountContext.
struct GGMusicScanPage {
    let messages: [Message]
    let totalCount: Int32
    let completed: Bool
    let next: (() -> Signal<GGMusicScanPage, NoError>)?
}

private final class GGMusicScanRequest {
    let signal = MetaDisposable()
    let timeout = MetaDisposable()

    func dispose() {
        self.timeout.dispose()
        self.signal.dispose()
    }
}

private final class GGMusicScanRun {
    let peerId: PeerId
    var request: GGMusicScanRequest?
    var tracks: [GGMusicTrack] = []
    var seen = Set<MessageId>()
    var total: Int32 = 0
    var metadataBytes = 0
    var update: (([GGMusicTrack], Int32, Bool, Bool) -> Void)?

    init(peerId: PeerId, update: @escaping ([GGMusicTrack], Int32, Bool, Bool) -> Void) {
        self.peerId = peerId
        self.update = update
    }

    func detach() -> GGMusicScanRequest? {
        let request = self.request
        self.request = nil
        self.update = nil
        return request
    }
}

/// Main-queue, bounded channel snapshot. Detach each old run/page BEFORE disposing anything:
/// synchronous disposal, publication or source construction may start a replacement scan.
final class GGMusicChannelScan {
    private let scheduleTimeout: (@escaping () -> Void) -> Disposable
    private let dispatchNext: (@escaping () -> Void) -> Void
    private var run: GGMusicScanRun?

    init(scheduleTimeout: @escaping (@escaping () -> Void) -> Disposable = { completion in
        let timer = SwiftSignalKit.Timer(timeout: 60.0, repeat: false, completion: completion, queue: .mainQueue())
        timer.start()
        return ActionDisposable { timer.invalidate() }
    }, dispatchNext: @escaping (@escaping () -> Void) -> Void = { action in
        Queue.mainQueue().justDispatch(action)
    }) {
        self.scheduleTimeout = scheduleTimeout
        self.dispatchNext = dispatchNext
    }

    func cancel() {
        let previous = self.run
        self.run = nil
        previous?.detach()?.dispose()
    }

    func start(context: AccountContext, peerId: PeerId, update: @escaping ([GGMusicTrack], Int32, Bool, Bool) -> Void) {
        self.start(peerId: peerId, source: {
            GGMusicChannelScan.search(context: context, peerId: peerId, state: nil)
        }, update: update)
    }

    func start(peerId: PeerId, source: @escaping () -> Signal<GGMusicScanPage, NoError>, update: @escaping ([GGMusicTrack], Int32, Bool, Bool) -> Void) {
        let run = GGMusicScanRun(peerId: peerId, update: update)
        let previous = self.run
        self.run = run
        previous?.detach()?.dispose()
        guard self.run === run else { return }
        self.page(run: run, source: source)
    }

    private static func search(context: AccountContext, peerId: PeerId, state: SearchMessagesState?) -> Signal<GGMusicScanPage, NoError> {
        return context.engine.messages.searchMessages(location: .peer(peerId: peerId, fromId: nil, tags: .music, reactions: nil, threadId: nil, minDate: nil, maxDate: nil), query: "", state: state, limit: 100)
        |> map { result, nextState in
            GGMusicScanPage(messages: result.messages, totalCount: result.totalCount, completed: result.completed, next: {
                GGMusicChannelScan.search(context: context, peerId: peerId, state: nextState)
            })
        }
    }

    private func isCurrent(_ run: GGMusicScanRun, _ request: GGMusicScanRequest) -> Bool {
        return self.run === run && run.request === request
    }

    private func page(run: GGMusicScanRun, source: () -> Signal<GGMusicScanPage, NoError>) {
        guard self.run === run else { return }
        let request = GGMusicScanRequest()
        let previous = run.request
        run.request = request
        previous?.dispose()
        guard self.isCurrent(run, request) else { return }
        request.timeout.set(self.scheduleTimeout { [weak self, weak run, weak request] in
            guard let self, let run, let request, self.isCurrent(run, request) else { return }
            self.finish(run: run, completed: false)
        })
        guard self.isCurrent(run, request) else { return }
        let signal = source()
        guard self.isCurrent(run, request) else { return }
        // Empty completion is incomplete, not success and not a 60-second spinner.
        request.signal.set((signal |> map { Optional($0) } |> then(.single(nil)) |> take(1)
        |> deliverOnMainQueue).start(next: { [weak self, weak run, weak request] result in
            guard let self, let run, let request, self.isCurrent(run, request) else { return }
            request.timeout.set(nil)
            guard self.isCurrent(run, request) else { return }
            guard let result else { self.finish(run: run, completed: false); return }
            let previousCount = run.seen.count
            var bounded = false
            for message in result.messages where message.id.peerId == run.peerId && !run.seen.contains(message.id) {
                guard run.seen.count < GGMusicLibrary.maximumTracks else { bounded = true; break }
                run.seen.insert(message.id)
                if let file = GGMusicLibrary.musicFile(message) {
                    let track = GGMusicTrack(message: message, file: file)
                    let bytes = (track.fileData?.count ?? 0) + track.title.utf8.count + track.performer.utf8.count
                    guard (track.fileData?.count ?? 0) <= 256 * 1024, track.duration >= 0, track.duration <= 604800,
                          run.metadataBytes + bytes <= GGMusicLibrary.maximumMetadataBytes else { bounded = true; break }
                    run.metadataBytes += bytes
                    run.tracks.append(track)
                }
            }
            run.total = result.totalCount
            guard !bounded, !result.completed, run.seen.count > previousCount,
                  run.seen.count < GGMusicLibrary.maximumTracks, let next = result.next else {
                self.finish(run: run, completed: result.completed && !bounded)
                return
            }
            run.update?(run.tracks, run.total, false, true)
            guard self.isCurrent(run, request) else { return }
            self.dispatchNext { [weak self, weak run, weak request] in
                guard let self, let run, let request, self.isCurrent(run, request) else { return }
                self.page(run: run, source: next)
            }
        }))
    }

    private func finish(run: GGMusicScanRun, completed: Bool) {
        let update = run.update
        let tracks = run.tracks
        let total = run.total
        run.detach()?.dispose()
        // A disposal-started replacement wins; never publish this run over its results.
        guard self.run === run else { return }
        self.run = nil
        update?(tracks, total, completed, false)
    }

    deinit { self.run?.detach()?.dispose() }
}
