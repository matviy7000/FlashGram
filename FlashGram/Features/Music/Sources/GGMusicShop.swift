import Foundation
import GGCore
import SwiftSignalKit

/// Where a song can be bought as a file. The iTunes Store sells songs without protection: such a file is attached to the song
/// and plays like every other, also without a connection. This is the way to a song that YouTube does not give.
enum GGMusicShop {
    struct Offer: Equatable {
        let url: URL
        /// "0.99 USD", as the shop says it.
        let price: String
    }

    private static let shop = "itunes.apple.com"
    private static let catalogue = "api.deezer.com"

    static func offer(_ track: GGMusicTrack) -> Signal<Offer?, NoError> {
        guard track.canSearchFullAudio else { return .single(nil) }
        let country = (Locale.current as NSLocale).countryCode ?? "US"
        let words = GGMusicYouTubeAudio.searchQuery(track)
        return self.json(self.shop, "/search", ["term": words, "entity": "song", "limit": "25", "country": country])
        |> mapToSignal { answer -> Signal<Offer?, NoError> in
            if let offer = self.offer(in: answer, for: track) { return .single(offer) }
            // The shop hides the letters of a rude title, so it is found by the code of its release instead.
            return self.release(of: track)
            |> mapToSignal { code -> Signal<Offer?, NoError> in
                guard let code else { return .single(nil) }
                return self.json(self.shop, "/lookup", ["upc": code, "entity": "song", "country": country])
                |> map { self.offer(in: $0, for: track, isRelease: true) }
            }
        }
    }

    /// The code on the back of the record, from a catalogue that names songs in full.
    private static func release(of track: GGMusicTrack) -> Signal<String?, NoError> {
        return self.json(self.catalogue, "/search", ["q": GGMusicYouTubeAudio.searchQuery(track), "limit": "25"])
        |> mapToSignal { answer -> Signal<String?, NoError> in
            let songs = answer?["data"] as? [[String: Any]] ?? []
            let album = songs.lazy.compactMap { song -> Int? in
                guard let title = song["title"] as? String, let artist = (song["artist"] as? [String: Any])?["name"] as? String,
                      self.isSong(title, artist, seconds: song["duration"] as? Double, track) else { return nil }
                return (song["album"] as? [String: Any])?["id"] as? Int
            }.first
            guard let album else { return .single(nil) }
            return self.json(self.catalogue, "/album/\(album)", [:])
            |> map { ($0?["upc"] as? String).flatMap { code in code.count >= 8 && code.allSatisfy(\.isNumber) ? code : nil } }
        }
    }

    static func offer(in answer: [String: Any]?, for track: GGMusicTrack, isRelease: Bool = false) -> Offer? {
        let songs = (answer?["results"] as? [[String: Any]] ?? []).filter { $0["kind"] as? String == "song" }
        for song in songs {
            guard let price = song["trackPrice"] as? Double, price > 0, let currency = song["currency"] as? String,
                  let address = song["trackViewUrl"] as? String, var url = URLComponents(string: address), url.scheme == "https", url.host == "music.apple.com" else { continue }
            let seconds = (song["trackTimeMillis"] as? Double).map { $0 / 1000 }
            // On the right release the length is enough: its title can be written with asterisks.
            let isRight = isRelease ? seconds.map { track.duration <= 0 || abs($0 - Double(track.duration)) <= 2 } == true
                : self.isSong(song["trackName"] as? String ?? "", song["artistName"] as? String ?? "", seconds: seconds, track)
            guard isRight else { continue }
            // The page of the shop, not of the subscription.
            url.queryItems = (url.queryItems ?? []).filter { $0.name == "i" } + [URLQueryItem(name: "app", value: "itunes")]
            return url.url.map { Offer(url: $0, price: String(format: "%.2f ", price) + currency) }
        }
        return nil
    }

    private static func isSong(_ title: String, _ artist: String, seconds: Double?, _ track: GGMusicTrack) -> Bool {
        let row = GGMusicCatalogue.Row(track: GGMusicTrack(url: "https://music.youtube.com/watch?v=00000000000", title: title, performer: artist, duration: Int((seconds ?? 0).rounded())), isRecord: true)
        let wanted = GGMusicTitle(track.title, artists: GGMusicYouTubeAudio.artistNames(track.performer), credit: track.performer)
        return GGMusicLikeness.of(row, to: track, wanted: wanted)?.level == .same
    }

    private static func json(_ host: String, _ path: String, _ query: [String: String]) -> Signal<[String: Any]?, NoError> {
        var url = URLComponents()
        url.scheme = "https"
        url.host = host
        url.path = path
        if !query.isEmpty { url.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let address = url.url else { return .single(nil) }
        return GGNetwork.shared.fetch(GGNetworkRequest(url: address, maxBytes: 1_024 * 1_024, allowedHosts: [host]))
        |> map { $0.data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } }
        |> `catch` { _ in .single(nil) }
        |> timeout(8.0, queue: .mainQueue(), alternate: .single(nil))
        |> then(.single(nil))
        |> take(1)
    }
}
