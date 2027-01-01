import Foundation
import GGCore
import SwiftSignalKit

/// What never changes about the sound of an upload.
struct GGMusicSound: Codable, Equatable {
    let videoID: String
    let itag: Int
    let bytes: Int64
    let duration: Int
}

/// Why an upload does not sound.
enum GGMusicRefusal: Error, Equatable {
    /// YouTube gives it only to accounts that have confirmed their age.
    case ageRestricted
    /// Removed, private, or closed for this country.
    case unavailable
    /// No answer, or a request to come back later.
    case network
}

/// Where the sounds of uploads are. An address is good for a few hours; what never changes is kept between launches, so that a
/// song which was played before starts from the media cache at once, also without a connection.
final class GGMusicSoundBook {
    static let shared = GGMusicSoundBook()

    private struct Address {
        let stream: GGMusicYouTubeAudio.Stream
        let date: Date
    }

    private final class Request {
        let askers = Bag<(Result<GGMusicYouTubeAudio.Stream, GGMusicRefusal>) -> Void>()
        let disposable = MetaDisposable()
    }

    /// Googlevideo's addresses expire after about six hours.
    private static let addressLifetime: TimeInterval = 4 * 3_600
    private static let refusalLifetime: TimeInterval = 6 * 3_600
    private static let soundLimit = 6_000

    private let queue = Queue(name: "FlashGram-MusicSounds", qos: .userInitiated)
    private let lock = NSLock()
    private var sounds: [String: GGMusicSound] = [:]
    private var addresses: [String: Address] = [:]
    private var refusals: [String: (refusal: GGMusicRefusal, date: Date)] = [:]
    private var requests: [String: Request] = [:]
    private var isSaving = false
    private let file: URL?

    init(file: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("flashgram-music-sounds.json")) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file), let sounds = try? JSONDecoder().decode([GGMusicSound].self, from: data) {
            self.sounds = Dictionary(sounds.map { ($0.videoID, $0) }, uniquingKeysWith: { $1 })
        }
    }

    /// Without asking anybody.
    func known(_ videoID: String) -> GGMusicSound? {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.sounds[videoID]
    }

    func sound(_ videoID: String) -> Signal<GGMusicSound, GGMusicRefusal> {
        if let sound = self.known(videoID) { return .single(sound) }
        return self.address(videoID)
        |> map { GGMusicSound(videoID: videoID, itag: $0.itag, bytes: $0.length, duration: $0.duration) }
    }

    /// The address of the sound: asked once for everybody who wants it at the same time.
    func address(_ videoID: String, itag: Int? = nil, isRefused: Bool = false) -> Signal<GGMusicYouTubeAudio.Stream, GGMusicRefusal> {
        return Signal { [queue = self.queue] subscriber in
            let disposable = MetaDisposable()
            queue.async {
                if isRefused {
                    self.addresses[videoID] = nil
                } else if let address = self.addresses[videoID], Date().timeIntervalSince(address.date) < Self.addressLifetime {
                    subscriber.putNext(address.stream)
                    subscriber.putCompletion()
                    return
                } else if let known = self.refusals[videoID], Date().timeIntervalSince(known.date) < Self.refusalLifetime {
                    subscriber.putError(known.refusal)
                    return
                }
                let request: Request, isNew: Bool
                if let current = self.requests[videoID] {
                    (request, isNew) = (current, false)
                } else {
                    (request, isNew) = (Request(), true)
                    self.requests[videoID] = request
                }
                let index = request.askers.add { result in
                    switch result {
                    case let .success(stream):
                        subscriber.putNext(stream)
                        subscriber.putCompletion()
                    case let .failure(refusal):
                        subscriber.putError(refusal)
                    }
                }
                disposable.set(ActionDisposable {
                    queue.async {
                        request.askers.remove(index)
                        if request.askers.isEmpty, self.requests[videoID] === request {
                            self.requests[videoID] = nil
                            request.disposable.dispose()
                        }
                    }
                })
                guard isNew else { return }
                request.disposable.set((GGMusicYouTubeAudio.stream(videoID: videoID, preferredItag: itag ?? self.known(videoID)?.itag)
                |> deliverOn(queue)).start(next: { stream in
                    self.finish(videoID, request, .success(stream))
                }, error: { refusal in
                    self.finish(videoID, request, .failure(refusal))
                }))
            }
            return disposable
        }
    }

    private func finish(_ videoID: String, _ request: Request, _ result: Result<GGMusicYouTubeAudio.Stream, GGMusicRefusal>) {
        guard self.requests[videoID] === request else { return }
        self.requests[videoID] = nil
        switch result {
        case let .success(stream):
            self.addresses[videoID] = Address(stream: stream, date: Date())
            self.refusals[videoID] = nil
            self.remember(GGMusicSound(videoID: videoID, itag: stream.itag, bytes: stream.length, duration: stream.duration))
        case let .failure(refusal):
            // Without an answer nothing is known about it.
            if refusal != .network { self.refusals[videoID] = (refusal, Date()) }
        }
        for asker in request.askers.copyItems() { asker(result) }
    }

    private func remember(_ sound: GGMusicSound) {
        self.lock.lock()
        let isNew = self.sounds[sound.videoID] != sound
        if isNew {
            if self.sounds.count >= Self.soundLimit { self.sounds.removeAll() }
            self.sounds[sound.videoID] = sound
        }
        self.lock.unlock()
        guard isNew, !self.isSaving, let file = self.file else { return }
        self.isSaving = true
        self.queue.after(2.0) {
            self.isSaving = false
            self.lock.lock()
            let sounds = Array(self.sounds.values)
            self.lock.unlock()
            if let data = try? JSONEncoder().encode(sounds) { try? data.write(to: file, options: .atomic) }
        }
    }

    /// Asks for the addresses of songs that are likely to be played next.
    func prepare(_ videoIDs: [String]) {
        for videoID in videoIDs {
            let _ = self.address(videoID).start()
        }
    }
}
