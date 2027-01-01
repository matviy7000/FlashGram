import Foundation

struct GGMusicServiceLink {
    enum Service: String { case spotify = "Spotify", apple = "Apple Music", soundCloud = "SoundCloud", youtube = "YouTube Music", deezer = "Deezer" }
    let service: Service
    let original: URL
    let embed: URL

    var isSpotifyPlaylist: Bool {
        self.service == .spotify && self.embed.path.split(separator: "/").dropFirst().first == "playlist"
    }

    /// A single Spotify track or episode: the link names one item, not a list.
    var isSpotifyItem: Bool {
        return self.spotifyTrackPath != nil
    }

    var spotifyTrackPath: String? {
        guard self.service == .spotify else { return nil }
        let parts = self.embed.path.split(separator: "/")
        guard parts.count == 3, parts[1] == "track" || parts[1] == "episode" else { return nil }
        return "/" + parts.dropFirst().joined(separator: "/")
    }

    var isSpotifyEpisode: Bool {
        self.spotifyTrackPath?.hasPrefix("/episode/") == true
    }

    /// What the page of a single song tells. Spotify's embedded entity expresses both track and episode lengths in milliseconds.
    /// `clip` is half a minute of the song, which the service lets everybody hear. `isExplicit`: this is the recording with the
    /// rude words, not the one they are cut out of.
    func spotifyItem(in data: Data) -> (title: String, performer: String, duration: Int, clip: URL?, isExplicit: Bool?)? {
        guard let path = self.spotifyTrackPath, let html = String(data: data, encoding: .utf8),
              let expression = try? NSRegularExpression(pattern: #"<script\b[^>]*\bid=["']__NEXT_DATA__["'][^>]*>(.*?)</script>"#, options: .dotMatchesLineSeparators),
              let match = expression.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html),
              let root = (try? JSONSerialization.jsonObject(with: Data(html[range].utf8))) as? [String: Any],
              let props = root["props"] as? [String: Any], let page = props["pageProps"] as? [String: Any],
              let state = page["state"] as? [String: Any], let payload = state["data"] as? [String: Any],
              let entity = payload["entity"] as? [String: Any],
              entity["uri"] as? String == "spotify:" + path.dropFirst().replacingOccurrences(of: "/", with: ":"),
              let milliseconds = (entity["durationMs"] as? Double) ?? (entity["duration"] as? Double),
              milliseconds.isFinite, milliseconds >= 1000, milliseconds <= 604_800_000 else { return nil }
        let artists = (entity["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        let clip = ((entity["audioPreview"] as? [String: Any])?["url"] as? String).flatMap(URL.init(string:))
        return (entity["name"] as? String ?? entity["title"] as? String ?? "",
                artists.isEmpty ? entity["subtitle"] as? String ?? "" : artists.joined(separator: ", "), Int(milliseconds / 1000),
                clip.flatMap { $0.scheme == "https" && $0.host == GGMusicEar.clipHost ? $0 : nil }, entity["isExplicit"] as? Bool)
    }

    /// "Ray Charles · True Genius · Song · 2021": the page of a song describes it so.
    static func album(inPage data: Data) -> String? {
        guard let html = String(data: data, encoding: .utf8),
              let expression = try? NSRegularExpression(pattern: #"<meta property="og:description" content="([^"]{1,1024})""#),
              let match = expression.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)), let range = Range(match.range(at: 1), in: html) else { return nil }
        var text = String(html[range])
        for (code, character) in [("&#x27;", "'"), ("&#39;", "'"), ("&quot;", "\""), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: code, with: character)
        }
        let parts = text.components(separatedBy: " \u{00B7} ")
        guard parts.count >= 4, let year = parts.last, year.count == 4, Int(year) != nil else { return nil }
        let album = parts[1 ..< parts.count - 2].joined(separator: " \u{00B7} ").trimmingCharacters(in: .whitespacesAndNewlines)
        return album.isEmpty ? nil : album
    }

    var deezerTrackID: String? {
        guard self.service == .deezer else { return nil }
        let parts = self.embed.path.split(separator: "/").suffix(2)
        return parts.first == "track" ? parts.last.map(String.init) : nil
    }

    var youtubePlaylistID: String? {
        guard self.service == .youtube,
              let value = URLComponents(url: self.original, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "list" })?.value,
              (10 ... 128).contains(value.count), Self.isYouTubeID(value) else { return nil }
        return value
    }

    private static func isYouTubeID(_ value: String) -> Bool {
        return value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    init?(_ input: String) {
        guard input.utf8.count <= 4096, let url = URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", url.user == nil, url.password == nil, url.port == nil,
              let host = url.host?.lowercased() else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        var components: URLComponents
        if host == "open.spotify.com" {
            var parts = parts
            if parts.first?.hasPrefix("intl-") == true { parts.removeFirst() }
            if parts.first == "embed" { parts.removeFirst() }
            guard parts.count == 2, ["track", "episode", "playlist", "album"].contains(parts[0]),
                  parts[1].count == 22, parts[1].allSatisfy({ $0.isASCII && $0.isLetter || $0.isASCII && $0.isNumber }) else { return nil }
            self.service = .spotify
            components = URLComponents(string: "https://open.spotify.com/embed/\(parts[0])/\(parts[1])")!
        } else if host == "music.apple.com" {
            guard parts.count >= 3, parts.count <= 5,
                  ["album", "playlist", "song"].contains(parts[1]) else { return nil }
            self.service = .apple
            components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            components.host = "embed.music.apple.com"
            components.queryItems = components.queryItems?.filter { $0.name == "i" }
        } else if host == "soundcloud.com" || host == "www.soundcloud.com" {
            guard parts.count >= 2, parts.count <= 3 else { return nil }
            self.service = .soundCloud
            components = URLComponents(string: "https://w.soundcloud.com/player/")!
            components.queryItems = [URLQueryItem(name: "url", value: url.absoluteString), URLQueryItem(name: "auto_play", value: "false")]
        } else if host == "deezer.com" || host == "www.deezer.com" {
            let item = parts.suffix(2)
            guard parts.count == 2 || (parts.count == 3 && parts[0].count == 2 && parts[0].allSatisfy({ $0.isASCII && $0.isLetter })),
                  let kind = item.first, ["track", "playlist", "album"].contains(kind),
                  let id = item.last, !id.isEmpty, id.count <= 20, id.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            self.service = .deezer
            components = URLComponents(string: "https://widget.deezer.com/widget/auto/\(kind)/\(id)")!
        } else if ["music.youtube.com", "www.youtube.com", "youtube.com", "youtu.be"].contains(host) {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let video = host == "youtu.be" ? parts.first : query.first(where: { $0.name == "v" })?.value
            let playlist = query.first(where: { $0.name == "list" })?.value
            if let video, video.count == 11, Self.isYouTubeID(video) {
                components = URLComponents(string: "https://www.youtube.com/embed/\(video)")!
            } else if let playlist, (10 ... 128).contains(playlist.count), Self.isYouTubeID(playlist) {
                components = URLComponents(string: "https://www.youtube.com/embed/videoseries")!
                components.queryItems = [URLQueryItem(name: "list", value: playlist)]
            } else { return nil }
            self.service = .youtube
        } else { return nil }
        guard let embed = components.url else { return nil }
        self.original = url
        self.embed = embed
    }
}
