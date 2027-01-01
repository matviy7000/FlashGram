import Foundation
import GGCore
import SwiftSignalKit

enum GGMusicSongSearch {
    struct PlaylistContents {
        let title: String?
        let tracks: [GGMusicTrack]
        let total: Int
        let complete: Bool
    }

    struct EpisodeVideo {
        let track: GGMusicTrack
        let description: String
        let verified: Bool
    }

    static let browserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

    /// What the search field finds: the records first, in the order of the catalogue, then clips and uploads that are not among
    /// them. Nil when nobody has answered.
    static func search(_ query: String) -> Signal<[GGMusicTrack]?, NoError> {
        let query = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        guard !query.isEmpty else { return .single([]) }
        return combineLatest(GGMusicCatalogue.search(query, kind: .songs), GGMusicCatalogue.search(query, kind: .videos))
        |> take(1)
        |> mapToSignal { songs, videos -> Signal<[GGMusicTrack]?, NoError> in
            guard songs?.isEmpty == false || videos?.isEmpty == false else {
                return self.videos(query) |> map { $0 ?? songs?.map(\.track) }
            }
            return .single(((songs ?? []) + (videos ?? [])).map(\.track))
        }
    }

    /// YouTube Music's search response lists a song row as "Song • Artist" and
    /// the play count, without any length; only video rows carry one. A song
    /// without a duration can neither be matched to a recording nor played, so
    /// the length comes from the player endpoint, which still reports it.
    static func resolveDurations(_ tracks: [GGMusicTrack]) -> Signal<[GGMusicTrack], NoError> {
        let indexes = tracks.indices.filter { index in
            let track = tracks[index]
            if let url = track.externalURL, let link = GGMusicServiceLink(url), link.isSpotifyItem {
                // Previously imported individual items may have stored milliseconds as seconds.
                return link.isSpotifyEpisode || track.duration <= 0 || track.duration > 3_600
            }
            return track.duration <= 0 && self.videoID(of: track) != nil
        }
        guard !indexes.isEmpty else { return .single(tracks) }
        return combineLatest(indexes.map { index in
            return self.duration(for: tracks[index])
            |> map { duration -> (Int, Int) in (index, duration ?? 0) }
        })
        |> map { values -> [GGMusicTrack] in
            var tracks = tracks
            for (index, duration) in values {
                tracks[index] = tracks[index].withDuration(duration) ?? tracks[index]
            }
            return tracks
        }
        |> then(.single(tracks))
        |> take(1)
    }

    /// The song as its own page at the service names it, nil if it is not a song of that service.
    static func spotifyItem(_ track: GGMusicTrack) -> Signal<SpotifyItem?, NoError>? {
        guard let key = track.serviceURL, let link = GGMusicServiceLink(key), link.isSpotifyItem else { return nil }
        // The finder, the register and the ear ask for the same page one after another.
        if let known = self.spotifyItems.with({ $0[key] }) { return .single(known) }
        let request = GGNetworkRequest(url: link.embed, maxBytes: 1024 * 1024, allowedHosts: ["open.spotify.com"], userAgent: self.browserAgent)
        return self.fetch(request)
        |> map { $0.flatMap { link.spotifyItem(in: $0) } }
        |> beforeNext { item in
            guard let item else { return }
            let _ = self.spotifyItems.modify { items in
                var items = items.count >= 200 ? [:] : items
                items[key] = item
                return items
            }
        }
        |> then(.single(nil))
        |> take(1)
    }

    private static let albums = Atomic<[String: String]>(value: [:])

    /// The album that the song was added from. The same song is on many, often in another master or length.
    static func album(of track: GGMusicTrack) -> Signal<String?, NoError> {
        guard let key = track.serviceURL, let link = GGMusicServiceLink(key), link.isSpotifyItem, !link.isSpotifyEpisode else { return .single(nil) }
        if let known = self.albums.with({ $0[key] }) { return .single(known) }
        return self.fetch(GGNetworkRequest(url: link.original, maxBytes: 2 * 1024 * 1024, allowedHosts: ["open.spotify.com"], userAgent: "FlashGram"))
        |> map { $0.flatMap(GGMusicServiceLink.album(inPage:)) }
        |> beforeNext { album in
            guard let album else { return }
            let _ = self.albums.modify { albums in
                var albums = albums.count >= 300 ? [:] : albums
                albums[key] = album
                return albums
            }
        }
    }

    typealias SpotifyItem = (title: String, performer: String, duration: Int, clip: URL?, isExplicit: Bool?)
    private static let spotifyItems = Atomic<[String: SpotifyItem]>(value: [:])

    /// Those of the songs, which have none, that got a name from their own pages.
    static func named(_ tracks: [GGMusicTrack]) -> Signal<[GGMusicTrack], NoError> {
        let requests = tracks.compactMap { track in
            self.spotifyItem(track).map { $0 |> map { $0.flatMap { track.named($0.title, by: $0.performer, duration: $0.duration) } } }
        }
        return requests.isEmpty ? .single([]) : combineLatest(requests) |> map { $0.compactMap { $0 } }
    }

    /// `videoDetails.lengthSeconds` is the only place a song's length appears now.
    private static func duration(for track: GGMusicTrack) -> Signal<Int?, NoError> {
        if let item = self.spotifyItem(track) { return item |> map { $0?.duration } }
        guard let id = self.videoID(of: track) else { return .single(nil) }
        let payload: [String: Any] = [
            "context": ["client": ["clientName": "WEB_REMIX", "clientVersion": "1.20250304.01.00", "hl": "en", "gl": "US"]],
            "videoId": id
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let url = URL(string: "https://music.youtube.com/youtubei/v1/player?prettyPrint=false") else { return .single(nil) }
        let request = GGNetworkRequest(url: url, maxBytes: 2 * 1024 * 1024,
                                       allowedHosts: ["music.youtube.com"], jsonBody: body, userAgent: self.browserAgent)
        return self.fetch(request)
        |> map { data -> Int? in
            guard let data, let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let details = root["videoDetails"] as? [String: Any],
                  let seconds = (details["lengthSeconds"] as? String).flatMap(Int.init),
                  (1 ... 604_800).contains(seconds) else { return nil }
            return seconds
        }
        |> then(.single(nil))
        |> take(1)
    }

    static func videoID(of track: GGMusicTrack) -> String? {
        return track.externalURL.flatMap(self.videoID(ofURL:))
    }

    static func videoID(ofURL url: String) -> String? {
        guard let components = URLComponents(string: url),
              let host = components.host?.lowercased() else { return nil }
        let id: String?
        if host == "youtu.be" {
            id = components.path.split(separator: "/").first.map(String.init)
        } else if ["music.youtube.com", "www.youtube.com", "youtube.com"].contains(host) {
            id = components.queryItems?.first(where: { $0.name == "v" })?.value
        } else {
            return nil
        }
        guard let id, id.count == 11, self.isVideoIdentifier(id) else { return nil }
        return id
    }

    /// Ordinary videos, which YouTube Music leaves out; nil when the search gave no answer.
    static func videos(_ query: String) -> Signal<[GGMusicTrack]?, NoError> {
        return Signal<Double, NoError> { subscriber in
            subscriber.putNext(self.webPace.wait())
            subscriber.putCompletion()
            return EmptyDisposable
        }
        |> mapToSignal { seconds in
            let page = self.webPage(String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160)))
            return seconds > 0 ? page |> delay(seconds, queue: .mainQueue()) : page
        }
        |> map { $0.flatMap(Self.webResults) }
    }

    static func searchPlaylists(_ query: String) -> Signal<[GGMusicTrack]?, NoError> {
        return self.webPage(query, filter: "EgIQAw==") |> map { $0.flatMap(Self.webPlaylistResults) }
    }

    static func loadPlaylist(id: String) -> Signal<PlaylistContents?, NoError> {
        guard (10 ... 128).contains(id.count), self.isVideoIdentifier(id),
              let url = URL(string: "https://www.youtube.com/playlist?list=\(id)&ucbcb=1") else { return .single(nil) }
        let request = GGNetworkRequest(url: url, maxBytes: 4 * 1024 * 1024,
                                       allowedHosts: ["www.youtube.com", "youtube.com"], userAgent: self.browserAgent)
        return self.fetch(request) |> map { $0.flatMap { Self.playlistContents($0, id: id) } }
    }

    private static func webPage(_ query: String, filter: String? = nil) -> Signal<Data?, NoError> {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "www.youtube.com"
        url.path = "/results"
        var items = [URLQueryItem(name: "search_query", value: query), URLQueryItem(name: "ucbcb", value: "1")]
        if let filter { items.append(URLQueryItem(name: "sp", value: filter)) }
        url.queryItems = items
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let address = url.url else { return .single(nil) }
        let request = GGNetworkRequest(url: address, maxBytes: 4 * 1024 * 1024,
                                       allowedHosts: ["www.youtube.com", "youtube.com", "consent.youtube.com"], userAgent: self.browserAgent)
        return self.fetch(request)
    }

    private static func fetch(_ request: GGNetworkRequest) -> Signal<Data?, NoError> {
        let pause = request.url.host == "music.youtube.com" ? self.musicPause : nil
        if let pause, pause.isActive { return .single(nil) }
        let late = Signal<Data?, NoError> { subscriber in
            pause?.start(seconds: 60)
            subscriber.putNext(nil)
            subscriber.putCompletion()
            return EmptyDisposable
        }
        let answer = GGNetwork.shared.fetch(request) |> map { $0.data }
        return answer
        |> `catch` { error -> Signal<Data?, GGNetworkError> in
            // A dropped connection gets one more try; an answer that refuses does not.
            guard error == .network else { return .fail(error) }
            return answer |> delay(1.0, queue: .mainQueue())
        }
        |> `catch` { error -> Signal<Data?, NoError> in
            if case let .http(code) = error {
                if let pause, code == 403 || code == 429 { pause.start(seconds: 15 * 60) }
                // Too many searches in a row lead to a page that asks to prove one is a person.
                if request.url.path == "/results", [302, 403, 429].contains(code) { self.webPace.rest(seconds: 15) }
            }
            return .single(nil)
        }
        |> timeout(7.0, queue: .mainQueue(), alternate: late)
    }

    /// YouTube Music turns a network away when it has had enough requests from it
    /// (403 or 429, after several seconds each time). It is then left alone for a
    /// while and the ordinary search answers at once.
    final class Pause {
        private let lock = NSLock()
        private var end = Date.distantPast

        var isActive: Bool {
            self.lock.lock()
            defer { self.lock.unlock() }
            return Date() < self.end
        }

        func start(seconds: Double) {
            self.lock.lock()
            self.end = max(self.end, Date().addingTimeInterval(seconds))
            self.lock.unlock()
        }
    }

    private static let musicPause = Pause()

    /// Ordinary search turns a network away after a handful of requests in a row, but it answers one every few seconds for
    /// as long as it is asked. A few of them may still go at once: a search somebody has just started does not wait.
    final class Pace {
        private let interval: Double
        private let burst: Double
        private let lock = NSLock()
        private var next = Date.distantPast

        init(interval: Double, burst: Int) {
            self.interval = interval
            self.burst = Double(burst - 1)
        }

        /// Takes a turn and says in how many seconds it comes.
        func wait(now: Date = Date()) -> Double {
            self.lock.lock()
            defer { self.lock.unlock() }
            let turn = max(self.next, now.addingTimeInterval(-self.interval * self.burst))
            self.next = turn.addingTimeInterval(self.interval)
            return max(0, turn.timeIntervalSince(now))
        }

        func rest(seconds: Double, now: Date = Date()) {
            self.lock.lock()
            self.next = max(self.next, now.addingTimeInterval(seconds))
            self.lock.unlock()
        }
    }

    private static let webPace = Pace(interval: 2.5, burst: 3)

    static func musicResults(_ data: Data) -> [GGMusicTrack]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let contents = root["contents"] else { return nil }
        return self.tracks(in: contents) { dictionary in
            if let row = dictionary["musicResponsiveListItemRenderer"] as? [String: Any] {
                return self.musicRow(row)
            }
            if let card = dictionary["musicCardShelfRenderer"] as? [String: Any] {
                return self.musicCard(card)
            }
            return nil
        }
    }

    private static func musicRow(_ row: [String: Any]) -> GGMusicTrack? {
        let thumbnail = (row["overlay"] as? [String: Any])?["musicItemThumbnailOverlayRenderer"] as? [String: Any]
        let content = thumbnail?["content"] as? [String: Any]
        let button = content?["musicPlayButtonRenderer"] as? [String: Any]
        let endpoint = button?["playNavigationEndpoint"] as? [String: Any]
        let watch = endpoint?["watchEndpoint"] as? [String: Any]
        let item = row["playlistItemData"] as? [String: Any]
        let columns = (row["flexColumns"] as? [[String: Any]] ?? []).compactMap {
            ($0["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])?["text"]
        }
        let details = columns.dropFirst().first.flatMap(Self.label) ?? ""
        let parts = details.components(separatedBy: " • ")
        // A search for an artist's own songs omits the artist column and shows
        // "Song • 3:20" instead; the length is not an artist name.
        let performer = parts.first { !$0.isEmpty && $0 != "Song" && $0 != "Video" && Self.duration($0) == nil } ?? ""
        let fixedColumns = (row["fixedColumns"] as? [[String: Any]] ?? []).compactMap {
            let column = $0["musicResponsiveListItemFixedColumnRenderer"] as? [String: Any]
            return Self.label(column?["text"])
        }
        let duration = parts.reversed().lazy.compactMap(Self.duration).first ?? fixedColumns.lazy.compactMap(Self.duration).first ?? 0
        return Self.track(id: (watch?["videoId"] as? String) ?? (item?["videoId"] as? String),
                          title: columns.first.flatMap(Self.label), performer: performer, duration: duration,
                          artworkURL: Self.thumbnailURL(row["thumbnail"]))
    }

    /// The "Top result" card is what YouTube Music shows first for an exact
    /// song query, and for some songs it is the only row that carries the
    /// official upload. An album, playlist or artist card opens a browse page
    /// instead of a video, so only cards naming a video are read as tracks.
    /// A card that names a music video is skipped: the video has its own intro
    /// and outro, so its length differs from the song the service row knows.
    private static func musicCard(_ card: [String: Any]) -> GGMusicTrack? {
        let watch = (card["onTap"] as? [String: Any])?["watchEndpoint"] as? [String: Any]
        let details = Self.label(card["subtitle"]) ?? ""
        let parts = details.components(separatedBy: " • ")
        guard let kind = parts.first, kind == "Song" || kind == "Video" else { return nil }
        let music = ((watch?["watchEndpointMusicSupportedConfigs"] as? [String: Any])?["watchEndpointMusicConfig"] as? [String: Any])?["musicVideoType"] as? String
        guard music != "MUSIC_VIDEO_TYPE_OMV" else { return nil }
        // The subtitle is "Song • Artist • 1:30"; an artist run can join several
        // credits with " & ", which the recording keys split the same way.
        let performer = parts.dropFirst().first { !$0.isEmpty && Self.duration($0) == nil } ?? ""
        let duration = parts.reversed().lazy.compactMap(Self.duration).first ?? 0
        return Self.track(id: watch?["videoId"] as? String, title: Self.label(card["title"]),
                          performer: performer, duration: duration, artworkURL: Self.thumbnailURL(card["thumbnail"]))
    }

    private static func webTrack(_ row: [String: Any]) -> GGMusicTrack? {
        guard let duration = Self.label(row["lengthText"]).flatMap(Self.duration) else { return nil }
        return Self.track(id: row["videoId"] as? String, title: Self.label(row["title"]),
                          performer: Self.label(row["ownerText"]) ?? Self.label(row["longBylineText"]) ?? "", duration: duration)
    }

    static func webResults(_ data: Data) -> [GGMusicTrack]? {
        guard let contents = self.webContents(data) else { return nil }
        return self.tracks(in: contents) { dictionary in
            guard let row = dictionary["videoRenderer"] as? [String: Any] else { return nil }
            return Self.webTrack(row)
        }
    }

    static func episodeVideoSearch(_ query: String) -> Signal<[EpisodeVideo], NoError> {
        let query = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        guard !query.isEmpty else { return .single([]) }
        return self.webPage(query)
        |> map { $0.flatMap(Self.episodeVideoResults) ?? [] }
        |> then(.single([]))
        |> take(1)
    }

    static func episodeVideoResults(_ data: Data) -> [EpisodeVideo]? {
        guard let contents = self.webContents(data) else { return nil }
        var details: [String: EpisodeVideo] = [:]
        let tracks = self.tracks(in: contents) { dictionary in
            guard let row = dictionary["videoRenderer"] as? [String: Any], let track = Self.webTrack(row) else { return nil }
            let snippets = row["detailedMetadataSnippets"] as? [[String: Any]] ?? []
            let description = String(snippets.compactMap { Self.label($0["snippetText"]) }.joined(separator: " ").prefix(1024))
            let badges = row["ownerBadges"] as? [[String: Any]] ?? []
            let verified = badges.contains { ($0["metadataBadgeRenderer"] as? [String: Any])?["style"] as? String == "BADGE_STYLE_TYPE_VERIFIED" }
            if details[track.sourceKey] == nil {
                details[track.sourceKey] = EpisodeVideo(track: track, description: description, verified: verified)
            }
            return track
        }
        return tracks.compactMap { details[$0.sourceKey] }
    }

    static func webPlaylistResults(_ data: Data) -> [GGMusicTrack]? {
        guard let contents = self.webContents(data) else { return nil }
        return self.tracks(in: contents) { dictionary in
            let id: String?
            let title: String?
            if let lockup = dictionary["lockupViewModel"] as? [String: Any],
               lockup["contentType"] as? String == "LOCKUP_CONTENT_TYPE_PLAYLIST" {
                id = lockup["contentId"] as? String
                let metadata = lockup["metadata"] as? [String: Any]
                let viewModel = metadata?["lockupMetadataViewModel"] as? [String: Any]
                title = (viewModel?["title"] as? [String: Any])?["content"] as? String
            } else if let playlist = dictionary["playlistRenderer"] as? [String: Any] {
                id = playlist["playlistId"] as? String
                title = Self.label(playlist["title"])
            } else {
                return nil
            }
            guard let id, (10 ... 128).contains(id.count), Self.isVideoIdentifier(id),
                  let title, !title.isEmpty else { return nil }
            return GGMusicTrack(url: "https://music.youtube.com/playlist?list=\(id)", title: title, performer: "YouTube Music")
        }
    }

    static func playlistContents(_ data: Data, id: String) -> PlaylistContents? {
        guard let root = self.webRoot(data),
              let contents = root["contents"] as? [String: Any],
              let browse = contents["twoColumnBrowseResultsRenderer"] as? [String: Any],
              let tabs = browse["tabs"] as? [[String: Any]] else { return nil }
        let renderers = tabs.compactMap { $0["tabRenderer"] as? [String: Any] }
        guard let tab = renderers.first(where: { $0["selected"] as? Bool == true }) ?? (renderers.count == 1 ? renderers.first : nil),
              let content = tab["content"] as? [String: Any], let list = Self.playlistRows(content) else { return nil }

        let header = (root["header"] as? [String: Any])?["playlistHeaderRenderer"] as? [String: Any]
        let metadata = (root["metadata"] as? [String: Any])?["playlistMetadataRenderer"] as? [String: Any]
        let primary = ((root["sidebar"] as? [String: Any])?["playlistSidebarRenderer"] as? [String: Any])?["items"] as? [[String: Any]]
        let sidebar = primary?.compactMap { $0["playlistSidebarPrimaryInfoRenderer"] as? [String: Any] }.first
        let titleRuns = (sidebar?["title"] as? [String: Any])?["runs"] as? [[String: Any]]
        let watch = (titleRuns?.first?["navigationEndpoint"] as? [String: Any])?["watchEndpoint"] as? [String: Any]
        let indexURL = (metadata?["androidAppindexingLink"] as? String) ?? (metadata?["iosAppindexingLink"] as? String)
        let metadataID = indexURL.flatMap { URLComponents(string: $0)?.queryItems?.first(where: { $0.name == "list" })?.value }
        let pageIDs = [list.id, header?["playlistId"] as? String, watch?["playlistId"] as? String, metadataID].compactMap { $0 }
        guard !pageIDs.isEmpty, pageIDs.allSatisfy({ $0 == id }) else { return nil }

        let maxTracks = GGMusicLibrary.maximumTracks
        let tracks = list.rows.prefix(maxTracks).compactMap(Self.playlistTrack)
        guard !tracks.isEmpty else { return nil }
        let stats = sidebar?["stats"] as? [[String: Any]]
        let stat = (stats?.first?["runs"] as? [[String: Any]])?.first?["text"] as? String
        let count = stat.flatMap { Int($0.filter { $0.isASCII && $0.isNumber }) } ?? 0
        let total = max(tracks.count, count)
        return PlaylistContents(title: (metadata?["title"] as? String) ?? Self.label(header?["title"]), tracks: tracks, total: total,
                                complete: tracks.count == list.rows.count && tracks.count == total)
    }

    private static func playlistRows(_ content: [String: Any]) -> (rows: [[String: Any]], id: String?)? {
        if let list = content["playlistVideoListRenderer"] as? [String: Any], let rows = list["contents"] as? [[String: Any]] {
            return (rows, list["playlistId"] as? String)
        }
        guard let section = content["sectionListRenderer"] as? [String: Any], let sections = section["contents"] as? [[String: Any]] else { return nil }
        for section in sections {
            guard let item = section["itemSectionRenderer"] as? [String: Any], let rows = item["contents"] as? [[String: Any]] else { continue }
            for row in rows {
                if let list = row["playlistVideoListRenderer"] as? [String: Any], let tracks = list["contents"] as? [[String: Any]] {
                    return (tracks, list["playlistId"] as? String)
                }
            }
            if rows.contains(where: { $0["playlistVideoRenderer"] != nil || ($0["lockupViewModel"] as? [String: Any])?["contentType"] as? String == "LOCKUP_CONTENT_TYPE_VIDEO" }) {
                return (rows, nil)
            }
        }
        return nil
    }

    private static func playlistTrack(_ object: [String: Any]) -> GGMusicTrack? {
        if let row = object["playlistVideoRenderer"] as? [String: Any], row["isPlayable"] as? Bool != false {
            let seconds = (row["lengthSeconds"] as? String).flatMap(Int.init) ?? Self.label(row["lengthText"]).flatMap(Self.duration) ?? 0
            return Self.track(id: row["videoId"] as? String, title: Self.label(row["title"]),
                              performer: Self.label(row["shortBylineText"]) ?? "", duration: seconds)
        }
        guard let lockup = object["lockupViewModel"] as? [String: Any],
              lockup["contentType"] as? String == "LOCKUP_CONTENT_TYPE_VIDEO" else { return nil }
        let metadata = (lockup["metadata"] as? [String: Any])?["lockupMetadataViewModel"] as? [String: Any]
        let content = (metadata?["metadata"] as? [String: Any])?["contentMetadataViewModel"] as? [String: Any]
        let rows = content?["metadataRows"] as? [[String: Any]]
        let parts = rows?.first?["metadataParts"] as? [[String: Any]]
        return Self.track(id: lockup["contentId"] as? String, title: Self.label(metadata?["title"]),
                          performer: Self.label(parts?.first?["text"]) ?? "", duration: 0)
    }

    private static func webContents(_ data: Data) -> Any? {
        return self.webRoot(data)?["contents"]
    }

    private static func webRoot(_ data: Data) -> [String: Any]? {
        guard let html = String(data: data, encoding: .utf8),
              let assignment = html.range(of: #"\bytInitialData(?:["']\])?\s*=\s*(?=\{)"#, options: .regularExpression),
              let scriptEnd = html.range(of: "</script>", range: assignment.upperBound ..< html.endIndex),
              let jsonEnd = html[assignment.upperBound ..< scriptEnd.lowerBound].lastIndex(of: "}") else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(html[assignment.upperBound ... jsonEnd].utf8))) as? [String: Any]
    }

    private static func tracks(in contents: Any, parse: ([String: Any]) -> GGMusicTrack?) -> [GGMusicTrack] {
        var results: [GGMusicTrack] = []
        var seen = Set<String>()
        func visit(_ node: Any, depth: Int) {
            guard depth < 48, results.count < 24 else { return }
            if let dictionary = node as? [String: Any] {
                if let track = parse(dictionary), seen.insert(track.sourceKey).inserted {
                    results.append(track)
                }
                for child in dictionary.values { visit(child, depth: depth + 1) }
            } else if let rows = node as? [Any] {
                for row in rows { visit(row, depth: depth + 1) }
            }
        }
        visit(contents, depth: 0)
        return results
    }

    static func track(id: String?, title: String?, performer: String, duration: Int, artworkURL: String? = nil) -> GGMusicTrack? {
        guard let id, id.count == 11, self.isVideoIdentifier(id),
              let title, !title.isEmpty, (0 ... 604_800).contains(duration) else { return nil }
        let resolvedArtwork = artworkURL.flatMap(GGMusicArtwork.allowedURL)?.absoluteString ?? "https://i.ytimg.com/vi/\(id)/hqdefault.jpg"
        return GGMusicTrack(url: "https://music.youtube.com/watch?v=\(id)", title: title, performer: performer, duration: duration,
                            artworkURL: resolvedArtwork)
    }

    static func thumbnailURL(_ value: Any?) -> String? {
        guard let container = value as? [String: Any] else { return nil }
        let renderer = (container["musicThumbnailRenderer"] as? [String: Any]) ?? container
        let inner = (renderer["thumbnail"] as? [String: Any]) ?? renderer
        guard let thumbnails = inner["thumbnails"] as? [[String: Any]], !thumbnails.isEmpty else { return nil }
        let best = thumbnails.max { ($0["width"] as? Int ?? 0) < ($1["width"] as? Int ?? 0) }
        guard let raw = best?["url"] as? String, let url = GGMusicArtwork.allowedURL(raw) else { return nil }
        return url.absoluteString
    }

    private static func isVideoIdentifier(_ value: String) -> Bool {
        return value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    static func label(_ value: Any?) -> String? {
        guard let label = value as? [String: Any] else { return nil }
        if let text = (label["simpleText"] as? String) ?? (label["content"] as? String) { return text }
        return (label["runs"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined()
    }

    static func duration(_ text: String) -> Int? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (2 ... 3).contains(parts.count) else { return nil }
        var seconds = 0
        for (index, part) in parts.enumerated() {
            guard part.utf8.count <= 3,
                  let number = Int(part), number >= 0, index == 0 || number < 60 else { return nil }
            seconds = seconds * 60 + number
        }
        return seconds <= 604_800 ? seconds : nil
    }
}
