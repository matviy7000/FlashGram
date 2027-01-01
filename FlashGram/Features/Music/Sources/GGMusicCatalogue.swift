import Foundation
import GGCore
import SwiftSignalKit

/// YouTube Music's catalogue, asked the way its own app asks. "Songs" are the records themselves, with their artists, album,
/// length and number of plays; the covers, clips and fan uploads an ordinary search mixes in are left out.
enum GGMusicCatalogue {
    enum Kind {
        case songs
        case videos

        fileprivate var filter: String {
            switch self {
            case .songs: return "EgWKAQIIAWoMEA4QChADEAQQCRAF"
            case .videos: return "EgWKAQIQAWoMEA4QChADEAQQCRAF"
            }
        }
    }

    struct Row: Equatable {
        let track: GGMusicTrack
        let album: String
        let plays: Double
        /// The sound of the record itself rather than of a clip or of somebody's upload.
        let isRecord: Bool
        /// With the rude words. The catalogue marks these, and says nothing of the rest.
        let isExplicit: Bool
        /// The answer to the code of a recording, not to its name.
        let code: Code

        enum Code {
            case none
            /// The code was found by the song's name.
            case likely
            /// The code is the song's own.
            case certain
        }

        init(track: GGMusicTrack, album: String = "", plays: Double = 0, isRecord: Bool = false, isExplicit: Bool = false, code: Code = .none) {
            self.track = track
            self.album = album
            self.plays = plays
            self.isRecord = isRecord
            self.isExplicit = isExplicit
            self.code = code
        }

        func coded(_ code: Code) -> Row {
            return Row(track: self.track, album: self.album, plays: self.plays, isRecord: self.isRecord, isExplicit: self.isExplicit, code: code)
        }
    }

    private static let host = "music.youtube.com"
    /// The catalogue turns a network away for a while after several dozen questions in a row, and takes many seconds to say so.
    /// It is then left alone, longer every time, and the ordinary search answers meanwhile.
    private static let pause = GGMusicSongSearch.Pause()
    private static let refusals = Atomic<Int>(value: 0)
    static var isPaused: Bool { return self.pause.isActive }

    private static func rest() {
        guard !self.pause.isActive else { return }
        let count = self.refusals.modify { min($0 + 1, 3) }
        self.pause.start(seconds: 10.0 * 60.0 * pow(2.0, Double(count - 1)))
    }

    /// Nil when nobody has answered.
    static func search(_ query: String, kind: Kind) -> Signal<[Row]?, NoError> {
        let query = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        guard !query.isEmpty else { return .single([]) }
        guard !self.pause.isActive else { return .single(nil) }
        let payload: [String: Any] = [
            "context": ["client": ["clientName": "WEB_REMIX", "clientVersion": "1.20250304.01.00", "hl": "en", "gl": "US"]],
            "query": query,
            "params": kind.filter
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let url = URL(string: "https://\(self.host)/youtubei/v1/search?prettyPrint=false") else { return .single(nil) }
        let request = GGNetworkRequest(url: url, maxBytes: 2 * 1024 * 1024, allowedHosts: [self.host], jsonBody: body, userAgent: GGMusicSongSearch.browserAgent)
        let answer = GGNetwork.shared.fetch(request) |> map { Optional($0) }
        return answer
        |> `catch` { error -> Signal<GGNetworkResponse?, GGNetworkError> in
            // A dropped connection gets one more try.
            return error == .network ? answer |> delay(0.5, queue: .mainQueue()) : .fail(error)
        }
        |> `catch` { error -> Signal<GGNetworkResponse?, NoError> in
            if case let .http(code) = error, code == 403 || code == 429 { self.rest() }
            return .single(nil)
        }
        |> timeout(12.0, queue: .mainQueue(), alternate: .single(nil))
        |> then(.single(nil))
        |> take(1)
        |> map { response in
            guard let rows = response?.data.flatMap({ self.rows($0, kind: kind) }) else { return nil }
            let _ = self.refusals.swap(0)
            return rows
        }
    }

    static func rows(_ data: Data, kind: Kind) -> [Row]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let contents = root["contents"] else { return nil }
        var rows: [Row] = []
        var seen = Set<String>()
        func visit(_ node: Any, depth: Int) {
            guard depth < 32, rows.count < 24 else { return }
            if let dictionary = node as? [String: Any] {
                if let value = dictionary["musicResponsiveListItemRenderer"] as? [String: Any] {
                    if let row = self.row(value, kind: kind), seen.insert(row.track.sourceKey).inserted { rows.append(row) }
                    return
                }
                for child in dictionary.values { visit(child, depth: depth + 1) }
            } else if let children = node as? [Any] {
                for child in children { visit(child, depth: depth + 1) }
            }
        }
        visit(contents, depth: 0)
        let _ = self.notes.modify { notes in
            var notes = notes.count > 4_000 ? [:] : notes
            for row in rows { notes[row.track.sourceKey] = Note(album: row.album, plays: row.plays) }
            return notes
        }
        return rows
    }

    private struct Note {
        let album: String
        let plays: Double
    }

    private static let notes = Atomic<[String: Note]>(value: [:])

    /// What tells one recording of a song from another: "Mercury – Act 1 · ▶ 1.4B".
    static func note(_ track: GGMusicTrack, locale: Locale) -> String? {
        guard let note = self.notes.with({ $0[track.sourceKey] }) else { return nil }
        var parts: [String] = []
        if !note.album.isEmpty, GGMusicWords.of(note.album) != GGMusicWords.of(track.title) { parts.append(note.album) }
        if note.plays > 0 { parts.append("\u{25B6}\u{FE0E} " + note.plays.formatted(.number.notation(.compactName).locale(locale))) }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }

    /// Songs: title | "Artists • Album • 2:54" | "1.7B plays". Videos: title | "Channel • 335M views • 2:54".
    private static func row(_ row: [String: Any], kind: Kind) -> Row? {
        let columns = (row["flexColumns"] as? [[String: Any]] ?? []).compactMap {
            GGMusicSongSearch.label(($0["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])?["text"])
        }
        guard let title = columns.first, columns.count > 1 else { return nil }
        let parts = columns[1].components(separatedBy: " • ").filter { $0 != "Song" && $0 != "Video" }
        let duration = parts.reversed().lazy.compactMap(GGMusicSongSearch.duration).first ?? 0
        let texts = parts.filter { GGMusicSongSearch.duration($0) == nil }
        let overlay = (row["overlay"] as? [String: Any])?["musicItemThumbnailOverlayRenderer"] as? [String: Any]
        let button = (overlay?["content"] as? [String: Any])?["musicPlayButtonRenderer"] as? [String: Any]
        let watch = (button?["playNavigationEndpoint"] as? [String: Any])?["watchEndpoint"] as? [String: Any]
        let music = (watch?["watchEndpointMusicSupportedConfigs"] as? [String: Any])?["watchEndpointMusicConfig"] as? [String: Any]
        let id = (watch?["videoId"] as? String) ?? ((row["playlistItemData"] as? [String: Any])?["videoId"] as? String)
        guard let track = GGMusicSongSearch.track(id: id, title: title, performer: texts.first ?? "", duration: duration,
                                                  artworkURL: GGMusicSongSearch.thumbnailURL(row["thumbnail"])) else { return nil }
        let album: String, plays: Double
        switch kind {
        case .songs:
            album = texts.dropFirst().first ?? ""
            plays = columns.dropFirst(2).lazy.compactMap(self.count).first ?? 0
        case .videos:
            album = ""
            plays = texts.dropFirst().lazy.compactMap(self.count).first ?? 0
        }
        let type = music?["musicVideoType"] as? String
        let isExplicit = (row["badges"] as? [[String: Any]] ?? []).contains { badge in
            let icon = (badge["musicInlineBadgeRenderer"] as? [String: Any])?["icon"] as? [String: Any]
            return icon?["iconType"] as? String == "MUSIC_EXPLICIT_BADGE"
        }
        return Row(track: track, album: album, plays: plays, isRecord: type.map { $0 == "MUSIC_VIDEO_TYPE_ATV" } ?? (kind == .songs), isExplicit: isExplicit)
    }

    /// "1.7B plays", "335M views", "954 plays".
    static func count(_ text: String) -> Double? {
        guard text.hasSuffix("plays") || text.hasSuffix("play") || text.hasSuffix("views") || text.hasSuffix("view"),
              let number = text.split(separator: " ").first else { return nil }
        let scale: Double
        switch number.last {
        case "K": scale = 1_000
        case "M": scale = 1_000_000
        case "B": scale = 1_000_000_000
        default: scale = 1
        }
        let digits = scale == 1 ? number : number.dropLast()
        return Double(digits.replacingOccurrences(of: ",", with: "")).map { $0 * scale }
    }
}
