import Foundation
import GGCore
import SwiftSignalKit

/// What a public catalogue knows about a song of any service: the international code of its recording (ISRC), which is one
/// for all services, and half a minute of its sound. With the code the recording itself is asked for instead of its name,
/// and with the sound a song that is not Spotify's can be listened to as well (`GGMusicEar`).
enum GGMusicRegister {
    struct Entry: Equatable {
        let isrc: String?
        let clip: URL?
        let isExplicit: Bool?
    }

    enum Answer: Equatable {
        /// The link or the song itself names this recording.
        case named(Entry)
        /// Found by the name, the artist and the length, the likeliest first. Different recordings can agree in all three.
        case found([Entry])
        /// The catalogue has no such song. Asking again will not help.
        case absent
        case noAnswer

        var entries: [Entry] {
            switch self {
            case let .named(entry): return [entry]
            case let .found(entries): return entries
            case .absent, .noAnswer: return []
            }
        }
    }

    /// Clips come from "cdnt-preview.dzcdn.net" and its siblings.
    static let clipHost = "*.dzcdn.net"
    private static let host = "api.deezer.com"
    private static let keptTime: TimeInterval = 10 * 60
    private static let kept = Atomic<[String: (answer: Answer, date: Date)]>(value: [:])

    static func entry(_ track: GGMusicTrack) -> Signal<Answer, NoError> {
        guard let key = track.serviceURL, track.hasServiceAudioMetadata else { return .single(.absent) }
        // The address of a clip is good for some minutes only.
        if let kept = self.kept.with({ $0[key] }), Date().timeIntervalSince(kept.date) < self.keptTime { return .single(kept.answer) }
        return self.named(track)
        |> mapToSignal { named -> Signal<Answer, NoError> in
            if let named { return .single(.named(named)) }
            return combineLatest(self.json("/search", ["q": GGMusicYouTubeAudio.searchQuery(track), "limit": "20"]), self.isExplicit(track))
            |> map { answer, isExplicit -> Answer in
                guard let songs = answer?["data"] as? [[String: Any]] else { return .noAnswer }
                let found = self.best(songs, for: track, isExplicit: isExplicit)
                return found.isEmpty ? .absent : .found(found)
            }
        }
        |> beforeNext { answer in
            guard answer != .noAnswer else { return }
            let _ = self.kept.modify { kept in
                var kept = kept.count >= 300 ? [:] : kept
                kept[key] = (answer, Date())
                return kept
            }
        }
    }

    /// Whether the song has rude words, as its own service says.
    static func isExplicit(_ track: GGMusicTrack) -> Signal<Bool?, NoError> {
        if let page = GGMusicSongSearch.spotifyItem(track) {
            return page
            |> map { $0?.isExplicit }
            |> timeout(3.0, queue: .mainQueue(), alternate: .single(nil))
            |> take(1)
        }
        guard track.serviceURL.flatMap(GGMusicServiceLink.init)?.deezerTrackID != nil || track.isrc != nil else { return .single(nil) }
        return self.entry(track)
        |> map { answer in
            guard case let .named(entry) = answer else { return nil }
            return entry.isExplicit
        }
    }

    /// The catalogue's own link names the recording, and so does a code that came with the song.
    private static func named(_ track: GGMusicTrack) -> Signal<Entry?, NoError> {
        let path: String
        if let id = track.serviceURL.flatMap(GGMusicServiceLink.init)?.deezerTrackID {
            path = "/track/\(id)"
        } else if let isrc = track.isrc {
            path = "/track/isrc:\(isrc)"
        } else {
            return .single(nil)
        }
        return self.json(path, [:])
        |> map { song in
            // A code can be wrong in either place: the length has to agree with it.
            guard let song, let seconds = song["duration"] as? Double, track.duration <= 0 || abs(seconds - Double(track.duration)) <= 8 else { return nil }
            return self.entry(song)
        }
    }

    /// The recordings among the answers of a search that are certainly the song by what is written of them, at most three.
    static func best(_ songs: [[String: Any]], for track: GGMusicTrack, isExplicit: Bool? = nil) -> [Entry] {
        let wanted = GGMusicTitle(track.title, artists: GGMusicYouTubeAudio.artistNames(track.performer), credit: track.performer)
        let words = Set(GGMusicWords.of(track.title))
        let found = songs.enumerated().compactMap { index, song -> (entry: Entry, gap: Int, extra: Int, rank: Double)? in
            guard let title = song["title"] as? String, let artist = (song["artist"] as? [String: Any])?["name"] as? String,
                  let seconds = song["duration"] as? Double, let entry = self.entry(song) else { return nil }
            let length = Int(seconds.rounded())
            let row = GGMusicCatalogue.Row(track: GGMusicTrack(url: "https://music.youtube.com/watch?v=00000000000", title: title, performer: artist, duration: length),
                                           album: (song["album"] as? [String: Any])?["title"] as? String ?? "", isRecord: true)
            guard GGMusicLikeness.of(row, to: track, wanted: wanted, index: index)?.level == .same else { return nil }
            // A second more or less is how services round. What the title says of its master ("2009 Remaster") decides next.
            if let isExplicit, let other = entry.isExplicit, other != isExplicit { return nil }
            return (entry, track.duration > 0 ? max(0, abs(length - track.duration) - 1) : 0,
                    words.symmetricDifference(GGMusicWords.of(title)).count, song["rank"] as? Double ?? 0)
        }
        var codes = Set<String?>()
        return Array(found.sorted { lhs, rhs in
            if lhs.gap != rhs.gap { return lhs.gap < rhs.gap }
            return lhs.extra != rhs.extra ? lhs.extra < rhs.extra : lhs.rank > rhs.rank
        }.map(\.entry).filter { codes.insert($0.isrc).inserted }.prefix(3))
    }

    private static func entry(_ song: [String: Any]) -> Entry? {
        let clip = (song["preview"] as? String).flatMap(URL.init(string:)).flatMap { url in
            url.scheme == "https" && url.host?.hasSuffix(self.clipHost.dropFirst()) == true ? url : nil
        }
        let isrc = GGMusicRecordingMatch.normalizeISRC(song["isrc"] as? String)
        return isrc == nil && clip == nil ? nil : Entry(isrc: isrc, clip: clip, isExplicit: song["explicit_lyrics"] as? Bool)
    }

    private static func json(_ path: String, _ query: [String: String]) -> Signal<[String: Any]?, NoError> {
        var url = URLComponents()
        url.scheme = "https"
        url.host = self.host
        url.path = path
        if !query.isEmpty { url.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let address = url.url else { return .single(nil) }
        return GGNetwork.shared.fetch(GGNetworkRequest(url: address, maxBytes: 1_024 * 1_024, allowedHosts: [self.host]))
        |> map { $0.data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } }
        |> `catch` { _ in .single(nil) }
        |> timeout(4.0, queue: .mainQueue(), alternate: .single(nil))
        |> then(.single(nil))
        |> take(1)
    }
}
