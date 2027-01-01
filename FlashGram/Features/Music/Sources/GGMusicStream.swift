import Foundation
import GGCore
import GGHooks
import Postbox
import RangeSet
import SwiftSignalKit
import TelegramCore

/// The sound of an upload as a file of Telegram's player: it plays while it is being fetched, the parts that were fetched stay
/// in the media cache, and a song that was heard to its end plays from there without a connection.
final class GGMusicStreamResource: TelegramMediaResource {
    let sound: GGMusicSound

    init(_ sound: GGMusicSound) { self.sound = sound }

    init(decoder: PostboxDecoder) {
        self.sound = GGMusicSound(videoID: decoder.decodeStringForKey("v", orElse: ""), itag: Int(decoder.decodeInt32ForKey("i", orElse: 0)),
                                  bytes: decoder.decodeInt64ForKey("b", orElse: 0), duration: Int(decoder.decodeInt32ForKey("d", orElse: 0)))
    }

    func encode(_ encoder: PostboxEncoder) {
        encoder.encodeString(self.sound.videoID, forKey: "v")
        encoder.encodeInt32(Int32(clamping: self.sound.itag), forKey: "i")
        encoder.encodeInt64(self.sound.bytes, forKey: "b")
        encoder.encodeInt32(Int32(clamping: self.sound.duration), forKey: "d")
    }

    var id: MediaResourceId { return MediaResourceId("flashgram-music-\(self.sound.videoID)-\(self.sound.itag)-\(self.sound.bytes)") }
    var size: Int64? { return self.sound.bytes }
    var streamable: Bool { return true }

    func isEqual(to: MediaResource) -> Bool { return (to as? GGMusicStreamResource)?.sound == self.sound }
}

enum GGMusicStream {
    /// Uploads whose address was refused while they were playing.
    static let refusals = ValuePipe<String>()

    static func register() {
        declareEncodable(GGMusicStreamResource.self, f: { GGMusicStreamResource(decoder: $0) })
        GGMediaResourceHooks.fetch.register { resource, ranges in
            guard let resource = resource as? GGMusicStreamResource else { return nil }
            return self.fetch(resource.sound, ranges: ranges)
        }
    }

    static func reference(_ sound: GGMusicSound, for track: GGMusicTrack) -> FileMediaReference {
        let resource = GGMusicStreamResource(sound)
        let file = TelegramMediaFile(fileId: MediaId(namespace: Namespaces.Media.LocalFile, id: self.number(sound.videoID)), partialReference: nil,
                                     resource: resource, previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil,
                                     mimeType: "audio/mp4", size: sound.bytes, attributes: [
                                        .FileName(fileName: sound.videoID + ".m4a"),
                                        .Audio(isVoice: false, duration: sound.duration, title: track.title,
                                               performer: track.performer.isEmpty ? nil : track.performer, waveform: nil)
                                     ], alternativeRepresentations: [])
        return .standalone(media: file)
    }

    /// The eleven letters of an identifier are a number of 64 bits.
    private static func number(_ videoID: String) -> Int64 {
        let text = videoID.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "="
        guard let data = Data(base64Encoded: text), data.count == 8 else { return Int64(videoID.hashValue) }
        return data.reduce(Int64(0)) { ($0 << 8) | Int64($1) }
    }

    /// The whole sound is in the media cache.
    static func isCached(_ sound: GGMusicSound, in mediaBox: MediaBox) -> Bool {
        return mediaBox.completedResourcePath(GGMusicStreamResource(sound)) != nil
    }

    /// The first seconds of a song that is likely to be next, so that it starts without a pause.
    static func preload(_ sound: GGMusicSound, for track: GGMusicTrack, mediaBox: MediaBox) -> Signal<Never, NoError> {
        let reference = self.reference(sound, for: track)
        return fetchedMediaResource(mediaBox: mediaBox, userLocation: .other, userContentType: .audio,
                                    reference: reference.resourceReference(reference.media.resource),
                                    range: (0 ..< min(sound.bytes, GGMusicStreamFetcher.opening), .default))
        |> ignoreValues
        |> `catch` { _ in .complete() }
    }

    private static let queue = Queue(name: "FlashGram-MusicStream", qos: .userInitiated)

    private static func fetch(_ sound: GGMusicSound, ranges: GGMediaResourceRanges) -> Signal<MediaResourceDataFetchResult, MediaResourceDataFetchError> {
        return Signal { [queue = self.queue] subscriber in
            let disposable = MetaDisposable()
            queue.async {
                subscriber.putNext(.resourceSizeUpdated(sound.bytes))
                let fetcher = GGMusicStreamFetcher(sound, queue: queue, received: { offset, data in
                    subscriber.putNext(.dataPart(resourceOffset: offset, data: data, range: 0 ..< Int64(data.count), complete: false))
                }, failed: {
                    self.refusals.putNext(sound.videoID)
                    subscriber.putError(.generic)
                })
                let wanted = (ranges |> deliverOn(queue)).start(next: { fetcher.want($0) })
                disposable.set(ActionDisposable {
                    wanted.dispose()
                    queue.async { fetcher.stop() }
                })
            }
            return disposable
        }
    }
}

/// Fetches the parts of one sound the player and the cache ask for, those that are played now first. Runs on its queue.
private final class GGMusicStreamFetcher {
    /// About fifteen seconds of a song: enough to start, small enough to come at once.
    static let opening: Int64 = 256 * 1024
    private static let firstPart: Int64 = 96 * 1024
    private static let part: Int64 = 512 * 1024
    private static let parallelParts = 2

    private let sound: GGMusicSound
    private let queue: Queue
    private let received: (Int64, Data) -> Void
    private let failed: () -> Void
    private var wanted: [Range<Int64>] = []
    private var delivered = RangeSet<Int64>()
    private var running: [Int64: (range: Range<Int64>, disposable: MetaDisposable)] = [:]
    /// The part whose address was refused. A fresh address that is refused as well ends the fetch.
    private var refusedOffset: Int64?
    private var isWaiting = false
    private var attempts = 0
    private var isStopped = false

    init(_ sound: GGMusicSound, queue: Queue, received: @escaping (Int64, Data) -> Void, failed: @escaping () -> Void) {
        self.sound = sound
        self.queue = queue
        self.received = received
        self.failed = failed
    }

    func want(_ ranges: [(Range<Int64>, MediaBoxFetchPriority)]) {
        self.wanted = ranges.sorted {
            $0.1.rawValue != $1.1.rawValue ? $0.1.rawValue > $1.1.rawValue : $0.0.lowerBound < $1.0.lowerBound
        }.compactMap { range, _ in
            let lower = max(0, range.lowerBound), upper = min(self.sound.bytes, range.upperBound)
            return lower < upper ? lower ..< upper : nil
        }
        // A part nobody waits for any more, after a jump to another place of the song, makes room for the wanted one.
        for (offset, part) in self.running where !self.wanted.contains(where: { $0.overlaps(part.range) }) {
            part.disposable.dispose()
            self.running[offset] = nil
        }
        self.next()
    }

    func stop() {
        self.isStopped = true
        for part in self.running.values { part.disposable.dispose() }
        self.running = [:]
    }

    private func next() {
        while !self.isStopped, !self.isWaiting, self.running.count < Self.parallelParts, let range = self.nextRange() {
            let disposable = MetaDisposable()
            self.running[range.lowerBound] = (range, disposable)
            let isRefused = self.refusedOffset == range.lowerBound
            let request = GGMusicSoundBook.shared.address(self.sound.videoID, itag: self.sound.itag, isRefused: isRefused)
            |> mapError { $0 == .network ? GGNetworkError.network : .http(403) }
            |> mapToSignal { [sound = self.sound] stream -> Signal<Data, GGNetworkError> in
                // Another file under the same name would not fit the parts that are here already.
                guard stream.itag == sound.itag, stream.length == sound.bytes else { return .fail(.http(410)) }
                return GGNetwork.shared.fetch(GGMusicYouTubeAudio.rangeRequest(url: stream.url, start: range.lowerBound, end: range.upperBound - 1))
                |> mapToSignal { response -> Signal<Data, GGNetworkError> in
                    guard let data = response.data, Int64(data.count) == range.upperBound - range.lowerBound else { return .fail(.network) }
                    return .single(data)
                }
            }
            disposable.set((request |> deliverOn(self.queue)).start(next: { [weak self] data in
                guard let self, !self.isStopped, self.running.removeValue(forKey: range.lowerBound) != nil else { return }
                self.attempts = 0
                if self.refusedOffset == range.lowerBound { self.refusedOffset = nil }
                self.delivered.insert(contentsOf: range)
                self.received(range.lowerBound, data)
                self.next()
            }, error: { [weak self] error in
                guard let self, !self.isStopped, self.running.removeValue(forKey: range.lowerBound) != nil else { return }
                self.missed(range, error, wasRefused: isRefused)
            }))
        }
    }

    private func missed(_ range: Range<Int64>, _ error: GGNetworkError, wasRefused: Bool) {
        if case .http = error {
            if wasRefused {
                self.stop()
                self.failed()
                return
            }
            self.refusedOffset = range.lowerBound
            self.next()
            return
        }
        // Without a connection the song goes on where it stopped, as soon as there is one.
        self.attempts += 1
        guard !self.isWaiting else { return }
        self.isWaiting = true
        self.queue.after(min(6.0, 0.4 * pow(1.8, Double(self.attempts)))) { [weak self] in
            guard let self, !self.isStopped else { return }
            self.isWaiting = false
            self.next()
        }
    }

    /// The first part of the most wanted range that is neither here nor on its way.
    private func nextRange() -> Range<Int64>? {
        let taken = Array(self.delivered.ranges) + self.running.values.map(\.range)
        for range in self.wanted {
            var start = range.lowerBound
            while start < range.upperBound {
                if let covering = taken.first(where: { $0.contains(start) }) {
                    start = covering.upperBound
                    continue
                }
                // The first part at a new place is small: the song waits for it.
                let isContinued = start > 0 && taken.contains { $0.upperBound == start }
                var end = min(range.upperBound, start + (isContinued ? Self.part : Self.firstPart))
                for other in taken where other.lowerBound > start { end = min(end, other.lowerBound) }
                return start ..< end
            }
        }
        return nil
    }
}
