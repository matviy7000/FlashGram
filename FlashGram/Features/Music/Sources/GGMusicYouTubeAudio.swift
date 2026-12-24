import AVFoundation
import Foundation
import GGCore
import SwiftSignalKit

/// Plays the exact recording a service row names by asking YouTube Music for
/// that video's audio. A Spotify/Apple row is first matched against YouTube
/// Music's own rows: only a row with the same title, the same artist and the
/// same length is accepted, so a live version, remix or cover never stands in
/// for the original.
enum GGMusicYouTubeAudio {
    struct Stream {
        let videoID: String
        let itag: Int
        let length: Int64
        let fileExtension: String
        let url: URL
        let mediaID: String?
    }

    private struct Format {
        let itag: Int
        let mimeType: String
        let bitrate: Int
        let contentLength: Int64
        let url: URL
        let fileExtension: String
        let mediaID: String?
    }

    private struct Details {
        let duration: Int
        let formats: [Format]
    }

    private enum Failure: Error {
        case unavailable
        case truncated
        case unsafeURL
    }

    private static let playerHost = "www.youtube.com"
    // The iOS producer client is served complete googlevideo audio streams;
    // the plain player clients are refused past the first megabyte once the
    // server demands a proof-of-origin token.
    private static let clientName = "IOS_PRODUCER"
    private static let clientVersion = "0.147.945"
    private static let clientNumber = "92"
    private static let clientUserAgent = "com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"
    private static let deviceMake = "Apple"
    private static let deviceModel = "iPhone16,2"
    private static let osName = "iPhone"
    private static let osVersion = "18.3.2.22D82"
    private static let chunkBytes: Int64 = 1_024 * 1_024
    private static let maximumChunks = 512

    // MARK: - Lookup

    /// The exact rendition is preferred, but a service row whose exact upload
    /// is not on YouTube Music still plays: the closest row of the same song is
    /// used only when no verified recording exists. The row itself is chosen by
    /// title, artist and length, so an unrelated video is not picked.
    static func lookup(_ track: GGMusicTrack) -> Signal<GGMusicInternetAudio.Source?, NoError> {
        guard track.canSearchFullAudio else { return .single(nil) }
        if let url = track.externalURL, GGMusicServiceLink(url)?.isSpotifyEpisode == true {
            return self.lookupEpisode(track)
        }
        if let videoID = GGMusicSongSearch.videoID(of: track) {
            // The row already names the exact video: no length veto.
            return self.source(videoID: videoID, matching: track, check: .none)
            |> timeout(9.0, queue: .mainQueue(), alternate: .single(nil))
            |> then(.single(nil))
            |> take(1)
        }
        let verified: Signal<String?, NoError>
        if track.duration > 0 {
            verified = self.verifiedVideo(track.title + " " + track.performer, matching: track)
            |> mapToSignal { videoID in
                guard let videoID else { return self.verifiedVideo(track.title, matching: track) }
                return .single(videoID)
            }
        } else {
            // A row without a length cannot be verified by length; the
            // best-effort search below is the only way it can play.
            verified = .single(nil)
        }
        return verified
        |> mapToSignal { videoID -> Signal<GGMusicInternetAudio.Source?, NoError> in
            if let videoID { return self.source(videoID: videoID, matching: track, check: .strict) }
            return self.bestVideo(track.title + " " + track.performer, matching: track)
            |> mapToSignal { videoID in
                if let videoID { return self.source(videoID: videoID, matching: track, check: .bestEffort) }
                return self.bestVideo(track.title, matching: track)
                |> mapToSignal { videoID in
                    guard let videoID else { return .single(nil) }
                    return self.source(videoID: videoID, matching: track, check: .bestEffort)
                }
            }
        }
        |> timeout(40.0, queue: .mainQueue(), alternate: .single(nil))
        |> then(.single(nil))
        |> take(1)
    }

    /// Episodes can be uploads of music performances as well as spoken audio.
    /// Search public video metadata (including the description), since many
    /// such recordings are not present in YouTube Music's song catalogue.
    private static func lookupEpisode(_ track: GGMusicTrack) -> Signal<GGMusicInternetAudio.Source?, NoError> {
        guard track.duration > 0 else { return .single(nil) }
        return GGMusicSongSearch.episodeVideoSearch(track.title)
        |> mapToSignal { candidates -> Signal<GGMusicInternetAudio.Source?, NoError> in
            let ranked = candidates.compactMap { candidate -> (id: String, score: Int)? in
                guard let id = GGMusicSongSearch.videoID(of: candidate.track),
                      let score = self.episodeVideoMatchScore(reference: track, candidate: candidate) else { return nil }
                return (id, score)
            }.sorted { $0.score > $1.score }
            guard let best = ranked.first, ranked.dropFirst().first?.score != best.score else { return .single(nil) }
            return self.source(videoID: best.id, matching: track, check: .strict)
        }
        |> timeout(30.0, queue: .mainQueue(), alternate: .single(nil))
        |> then(.single(nil))
        |> take(1)
    }

    static func episodeVideoMatchScore(reference: GGMusicTrack, candidate: GGMusicSongSearch.EpisodeVideo) -> Int? {
        guard reference.duration > 0, candidate.track.duration > 0 else { return nil }
        let difference = abs(reference.duration - candidate.track.duration)
        guard Double(difference) <= GGMusicRecordingMatch.durationTolerance(Double(reference.duration)) else { return nil }

        func words(_ value: String) -> Set<String> {
            Set(value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        }
        let parts = reference.title.components(separatedBy: " - ")
        let expectedTitle = words(parts[0])
        guard !expectedTitle.isEmpty else { return nil }
        let videoTitle = words(candidate.track.title)
        let videoMetadata = videoTitle.union(words(candidate.track.performer)).union(words(candidate.description))
        guard expectedTitle.isSubset(of: videoMetadata) else { return nil }

        let alternateVersions: Set<String> = ["remix", "slowed", "sped", "reverb", "instrumental", "karaoke", "extended"]
        if !videoTitle.intersection(alternateVersions).subtracting(words(reference.title)).isEmpty { return nil }

        // Music published as a podcast often puts the performer in the title,
        // while the subtitle names the show. Keep the explicit performance
        // credits as well as the episode title and the verified duration.
        let credits = words(parts.dropFirst().joined(separator: " "))
        let sharedCredits = credits.intersection(videoMetadata).count
        if !credits.isEmpty {
            guard sharedCredits >= min(2, credits.count) else { return nil }
        } else if expectedTitle.count <= 2 {
            let publisher = words(reference.performer).subtracting(expectedTitle)
            guard publisher.isEmpty || !publisher.isDisjoint(with: videoMetadata) else { return nil }
        }
        return expectedTitle.intersection(videoTitle).count * 2 + sharedCredits * 2
            + (candidate.verified ? 12 : 0) - difference
    }

    /// The closest song row when the exact recording is missing. A remix, live
    /// version or cover is a different recording, so the title has to name the
    /// same song and the length, when both sides know it, has to be close.
    private static func bestVideo(_ query: String, matching track: GGMusicTrack) -> Signal<String?, NoError> {
        let query = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        guard !query.isEmpty else { return .single(nil) }
        return GGMusicSongSearch.rawMusicSearch(query)
        |> mapToSignal { GGMusicSongSearch.resolveDurations($0) }
        |> mapToSignal { rows -> Signal<String?, NoError> in
            if let videoID = self.closestVideo(rows, to: track) { return .single(videoID) }
            // The catalogue answers with the original when it does not know a cover, which is often only a video.
            return GGMusicSongSearch.videoSearch(query) |> map { self.closestVideo($0, to: track) }
        }
        |> then(.single(nil))
        |> take(1)
    }

    private static func closestVideo(_ rows: [GGMusicTrack], to track: GGMusicTrack) -> String? {
        var seen = Set<String>()
        var best: (videoID: String, score: Int, difference: Double)?
        for row in rows {
            guard let videoID = GGMusicSongSearch.videoID(of: row), seen.insert(videoID).inserted,
                  let candidate = self.candidateScore(reference: track, candidate: row) else { continue }
            // A row whose length is outside the tolerance is a different
            // recording (live, remix, another song with the same title):
            // it must not be picked just because its title matches best.
            if track.duration > 0, let difference = candidate.difference,
               difference > GGMusicRecordingMatch.durationTolerance(Double(track.duration)) { continue }
            let score = candidate.title * 2 + candidate.artist
            let difference = candidate.difference ?? .infinity
            if let current = best {
                if score > current.score || (score == current.score && difference < current.difference) {
                    best = (videoID, score, difference)
                }
            } else {
                best = (videoID, score, difference)
            }
        }
        return best?.videoID
    }

    private static func candidateScore(reference: GGMusicTrack, candidate: GGMusicTrack)
        -> (title: Int, artist: Int, difference: Double?)? {
        guard reference.recording != nil, candidate.recording != nil else { return nil }
        let referenceCredits = self.credits(title: reference.title, performer: reference.performer)
        let candidateCredits = self.credits(title: candidate.title, performer: candidate.performer)
        guard !referenceCredits.title.isEmpty, !candidateCredits.title.isEmpty else { return nil }
        let title: Int
        if referenceCredits.title == candidateCredits.title {
            title = 2
        } else if candidateCredits.title.hasPrefix(referenceCredits.title + " ")
            || referenceCredits.title.hasPrefix(candidateCredits.title + " ")
            || candidateCredits.title.contains(" " + referenceCredits.title) {
            title = 1
        } else {
            return nil
        }
        // A service row without an artist is matched by title alone; when both
        // sides carry credits they must share at least one artist so another
        // artist's song with the same title is never substituted.
        let artist: Int
        if referenceCredits.artists.isEmpty || candidateCredits.artists.isEmpty {
            artist = 0
        } else {
            let shared = referenceCredits.artists.intersection(candidateCredits.artists).count
            guard shared > 0 else { return nil }
            artist = referenceCredits.artists == candidateCredits.artists ? 2 : 1
        }
        var difference: Double?
        if reference.duration > 0, candidate.duration > 0 {
            let delta = abs(Double(reference.duration - candidate.duration))
            guard delta <= max(20, Double(reference.duration) * 0.25) else { return nil }
            difference = delta
        }
        return (title, artist, difference)
    }

    /// The video whose YouTube Music row is the same recording as `track`.
    private static func verifiedVideo(_ query: String, matching track: GGMusicTrack) -> Signal<String?, NoError> {
        guard track.recording != nil else { return .single(nil) }
        return GGMusicSongSearch.rawMusicSearch(query)
        |> map { rows in
            var seen = Set<String>()
            return rows.compactMap { row -> (videoID: String, track: GGMusicTrack)? in
                guard let videoID = GGMusicSongSearch.videoID(of: row), seen.insert(videoID).inserted,
                      row.recording != nil, self.creditsMatch(track, row) else { return nil }
                return (videoID, row)
            }
        }
        |> mapToSignal { rows -> Signal<String?, NoError> in
            guard !rows.isEmpty else { return .single(nil) }
            return GGMusicSongSearch.resolveDurations(rows.map(\.track))
            |> map { resolved in
                // YouTube Music orders results by relevance (Top Result Song card first,
                // then Explicit/Clean/Album rows that often share the exact same length).
                // Pick the closest duration, keeping the higher-ranked row on < 1s ties.
                var best: (videoID: String, score: GGMusicRecordingMatch)?
                for (row, candidate) in zip(rows, resolved) {
                    guard let score = self.score(duration: candidate.duration, reference: track) else { continue }
                    if let current = best {
                        if current.score.durationDifference - score.durationDifference >= 1.0 {
                            best = (row.videoID, score)
                        }
                    } else {
                        best = (row.videoID, score)
                    }
                }
                return best?.videoID
            }
        }
        |> then(.single(nil))
        |> take(1)
    }

    /// Services disagree about where a featured artist or soundtrack tag is
    /// written: Spotify writes "Lose My Mind (feat. Doja Cat) [From F1® The Movie]"
    /// or puts guests in the artist column, while YouTube Music writes "Lose My
    /// Mind" with "Don Toliver & Doja Cat". Musical qualifiers (live, remix,
    /// acoustic, slowed, etc.) remain part of `title` so different versions do
    /// not collide.
    static func creditsMatch(_ reference: GGMusicTrack, _ candidate: GGMusicTrack) -> Bool {
        let referenceParts = self.credits(title: reference.title, performer: reference.performer)
        let candidateParts = self.credits(title: candidate.title, performer: candidate.performer)
        guard !referenceParts.title.isEmpty, referenceParts.title == candidateParts.title else { return false }
        // A row without an artist credit is compared by its title; when both
        // sides name artists they still have to describe the same credit set.
        if referenceParts.artists.isEmpty || candidateParts.artists.isEmpty { return true }
        return referenceParts.artists == candidateParts.artists
    }

    private static func credits(title rawTitle: String, performer rawPerformer: String) -> (title: String, artists: Set<String>) {
        func foldWords(_ text: String) -> [String] {
            return text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map(String.init)
        }
        var extraArtists: [String] = []
        var strippedTitle = ""
        var index = rawTitle.startIndex
        while index < rawTitle.endIndex {
            let ch = rawTitle[index]
            if ch == "(" || ch == "[" {
                let closing: Character = ch == "(" ? ")" : "]"
                if let end = rawTitle[rawTitle.index(after: index)...].firstIndex(of: closing) {
                    let inside = String(rawTitle[rawTitle.index(after: index) ..< end])
                    let words = foldWords(inside)
                    if let first = words.first, ["feat", "ft", "featuring", "with"].contains(first) {
                        extraArtists.append(contentsOf: words.dropFirst())
                    } else if words.first == "from"
                        || words == ["official", "audio"]
                        || words == ["audio"]
                        || words == ["official", "lyric", "video"]
                        || words == ["lyric", "video"]
                        || words == ["lyrics"]
                        || words == ["official", "visualizer"]
                        || words == ["visualizer"] {
                        // Drop pure soundtrack / upload labels while preserving musical qualifiers.
                    } else {
                        strippedTitle.append(" ")
                        strippedTitle.append(inside)
                    }
                    index = rawTitle.index(after: end)
                    continue
                }
            }
            strippedTitle.append(ch)
            index = rawTitle.index(after: index)
        }
        var titleTokens = foldWords(strippedTitle)
        if let featIndex = titleTokens.firstIndex(where: { ["feat", "ft", "featuring"].contains($0) }) {
            extraArtists.append(contentsOf: titleTokens[(featIndex + 1)...])
            titleTokens = Array(titleTokens[..<featIndex])
        }
        let performerTokens = foldWords(rawPerformer)
        return (titleTokens.joined(separator: " "), Set(performerTokens + extraArtists))
    }

    private static func score(duration: Int, reference: GGMusicTrack) -> GGMusicRecordingMatch? {
        guard reference.duration > 0, duration > 0 else { return nil }
        let difference = abs(Double(reference.duration - duration))
        guard difference <= GGMusicRecordingMatch.durationTolerance(Double(reference.duration)) else { return nil }
        return GGMusicRecordingMatch(sameISRC: false, durationDifference: difference)
    }

    /// Other recordings of the same song, for the listener to choose from when
    /// the exact one is not found. They are never substituted silently.
    static func suggestions(_ track: GGMusicTrack) -> Signal<[GGMusicTrack], NoError> {
        guard track.canSearchFullAudio, track.recording != nil else { return .single([]) }
        let query = String((track.title + " " + track.performer).trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        let catalogue = GGMusicSongSearch.rawMusicSearch(query) |> mapToSignal { GGMusicSongSearch.resolveDurations($0) }
        return combineLatest(catalogue, GGMusicSongSearch.videoSearch(query))
        |> map { self.similarRecordings($0 + $1, to: track) }
        |> timeout(11.0, queue: .mainQueue(), alternate: .single([]))
        |> then(.single([]))
        |> take(1)
    }

    /// The same song comes first by its artist, then by the words that describe
    /// the version ("1950s Soul"), then by its length.
    static func similarRecordings(_ rows: [GGMusicTrack], to track: GGMusicTrack) -> [GGMusicTrack] {
        func words(_ title: String) -> [String] {
            return self.credits(title: title, performer: "").title.split(separator: " ").map(String.init)
        }
        let own = words(track.title)
        // "Song - 1950s Soul" and "Song (1950s Soul)" both name the song first.
        var name = own
        for mark in [" - ", " \u{2013} ", " \u{2014} ", "(", "["] {
            guard let range = track.title.range(of: mark) else { continue }
            let start = words(String(track.title[..<range.lowerBound]))
            if !start.isEmpty, start.count < name.count { name = start }
        }
        guard !name.isEmpty else { return [] }
        let version = Set(own).subtracting(name)
        let artists = self.credits(title: track.title, performer: track.performer).artists
        let otherThanSongs = Set(["reaction", "karaoke", "tutorial", "mashup"]).subtracting(own)

        var seen = Set<String>()
        let similar = rows.enumerated().compactMap { index, row -> (row: GGMusicTrack, score: Int, difference: Int, index: Int)? in
            guard let videoID = GGMusicSongSearch.videoID(of: row), seen.insert(videoID).inserted, row.duration > 0 else { return nil }
            let title = words(row.title)
            guard (" " + title.joined(separator: " ") + " ").contains(" " + name.joined(separator: " ") + " "),
                  otherThanSongs.isDisjoint(with: title) else { return nil }
            if track.duration > 0, row.duration * 2 < track.duration || row.duration > track.duration * 2 { return nil }
            let sameArtist = !artists.isDisjoint(with: self.credits(title: row.title, performer: row.performer).artists)
            return (row, version.intersection(title).count + (sameArtist ? 2 : 0), abs(row.duration - track.duration), index)
        }
        return similar.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if track.duration > 0, $0.difference != $1.difference { return $0.difference < $1.difference }
            return $0.index < $1.index
        }.prefix(5).map(\.row)
    }

    /// How strictly to enforce the service row's length against YouTube's own
    /// `lengthSeconds`: an explicitly named video always plays; a close match
    /// must be within tolerance; a loose best-effort match is only allowed when
    /// the row carries no length at all.
    private enum LengthCheck {
        /// Named by the row's own link: play without length validation.
        case none
        /// Length must be within `durationTolerance` when both sides know it.
        case strict
        /// Loose best-effort match: valid only when the service row has no
        /// length, otherwise rejected.
        case bestEffort
    }

    private static func source(videoID: String, matching track: GGMusicTrack,
                               check: LengthCheck) -> Signal<GGMusicInternetAudio.Source?, NoError> {
        return self.player(videoID: videoID)
        |> map { details in
            guard let details else { return nil }
            return self.source(details, videoID: videoID, matching: track, check: check)
        }
    }

    /// Builds a playable source from a `player` response. The response's
    /// `lengthSeconds` is the only independent length signal for a YouTube
    /// rendition, so a row whose length differs is not the recording the
    /// service row names and is rejected here.
    static func source(from data: Data, videoID: String, matching track: GGMusicTrack) -> GGMusicInternetAudio.Source? {
        guard let details = self.details(from: data) else { return nil }
        return self.source(details, videoID: videoID, matching: track, check: .strict)
    }

    private static func source(_ details: Details, videoID: String, matching track: GGMusicTrack,
                               check: LengthCheck) -> GGMusicInternetAudio.Source? {
        guard let format = self.bestFormat(in: details.formats) else { return nil }
        let score = GGMusicRecordingMatch.score(reference: track, recording: track.recording,
                                                duration: Double(details.duration), isrc: nil)
        let mustReject: Bool
        switch check {
        case .none:
            mustReject = false
        case .strict:
            // Never play a rendition whose YouTube length is outside tolerance
            // of the service row's length.
            mustReject = score == nil
        case .bestEffort:
            // A loose match stands in only when the service row itself has no
            // length to validate against.
            mustReject = track.duration > 0 && score == nil
        }
        guard !mustReject else { return nil }
        let stream = Stream(videoID: videoID, itag: format.itag, length: format.contentLength,
                            fileExtension: format.fileExtension, url: format.url, mediaID: format.mediaID)
        return GGMusicInternetAudio.Source(url: format.url, fileExtension: format.fileExtension,
                                           filename: self.filename(track.title, extension: format.fileExtension),
                                           allowsURL: { self.allows($0, mediaID: format.mediaID) },
                                           duration: details.duration, isrc: nil, match: score, lenient: check != .strict,
                                           stream: stream)
    }

    private static func filename(_ title: String, extension fileExtension: String) -> String {
        let name = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\u{0}", with: "-")
        return "\(String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))).\(fileExtension)"
    }

    private static func allows(_ url: URL, mediaID: String?) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              host == "googlevideo.com" || host.hasSuffix(".googlevideo.com"),
              url.path == "/videoplayback", let mediaID,
              let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "id" })?.value else {
            return false
        }
        return value == mediaID
    }

    private static func bestFormat(in formats: [Format]) -> Format? {
        // The native player decodes AAC/MP4 only; a WebM/Opus rendition has no
        // file AVFoundation can play, so it is not offered as a download.
        return formats.filter { $0.mimeType.hasPrefix("audio/mp4") && $0.fileExtension == "m4a"
            && $0.contentLength > 0 && $0.contentLength <= Int64(GGMusicTrack.LocalAudio.maximumBytes) }
            .max { $0.bitrate < $1.bitrate }
    }

    // MARK: - Player

    private static func player(videoID: String) -> Signal<Details?, NoError> {
        guard let request = self.playerRequest(videoID: videoID) else { return .single(nil) }
        return GGNetwork.shared.fetch(request)
        |> map { response -> Details? in
            return response.data.flatMap(self.details(from:))
        }
        |> `catch` { _ -> Signal<Details?, NoError> in .single(nil) }
        |> timeout(7.0, queue: .mainQueue(), alternate: .single(nil))
        |> then(.single(nil))
        |> take(1)
    }

    private static func playerRequest(videoID: String) -> GGNetworkRequest? {
        guard videoID.count == 11 else { return nil }
        let payload: [String: Any] = [
            "context": ["client": [
                "clientName": self.clientName,
                "clientVersion": self.clientVersion,
                "deviceMake": self.deviceMake,
                "deviceModel": self.deviceModel,
                "osName": self.osName,
                "osVersion": self.osVersion,
                "userAgent": self.clientUserAgent,
                "hl": "en",
                "gl": "US",
            ]],
            "videoId": videoID,
            "contentCheckOk": true,
            "racyCheckOk": true
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let url = URL(string: "https://\(self.playerHost)/youtubei/v1/player?prettyPrint=false") else { return nil }
        return GGNetworkRequest(url: url, maxBytes: 2 * 1_024 * 1_024, allowedHosts: [self.playerHost],
                                jsonBody: body, userAgent: self.clientUserAgent,
                                headerFields: ["X-YouTube-Client-Name": self.clientNumber,
                                               "X-YouTube-Client-Version": self.clientVersion])
    }

    private static func details(from data: Data) -> Details? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let details = root["videoDetails"] as? [String: Any],
              let seconds = (details["lengthSeconds"] as? String).flatMap(Int.init),
              (1 ... 604_800).contains(seconds),
              let streaming = root["streamingData"] as? [String: Any],
              let adaptive = streaming["adaptiveFormats"] as? [[String: Any]] else { return nil }
        let formats = adaptive.compactMap { value -> Format? in
            guard let mime = value["mimeType"] as? String, mime.hasPrefix("audio/"),
                  let text = value["url"] as? String, let url = URL(string: text),
                  let length = (value["contentLength"] as? String).flatMap(Int64.init), length > 0,
                  let itag = value["itag"] as? Int else { return nil }
            let ext = mime.hasPrefix("audio/mp4") ? "m4a" : (mime.hasPrefix("audio/webm") ? "webm" : "m4a")
            let mediaID = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "id" })?.value
            return Format(itag: itag, mimeType: mime, bitrate: (value["bitrate"] as? Int) ?? 0,
                          contentLength: length, url: url, fileExtension: ext, mediaID: mediaID)
        }
        guard !formats.isEmpty else { return nil }
        return Details(duration: seconds, formats: formats)
    }

    private static func resolveStream(videoID: String, preferredItag: Int) async throws -> Stream? {
        guard let request = self.playerRequest(videoID: videoID) else { return nil }
        guard let data = try? await self.fetch(request), let details = self.details(from: data) else { return nil }
        let format = details.formats.first(where: { $0.itag == preferredItag && $0.mimeType.hasPrefix("audio/mp4") })
            ?? self.bestFormat(in: details.formats)
        guard let format else { return nil }
        return Stream(videoID: videoID, itag: format.itag, length: format.contentLength,
                      fileExtension: format.fileExtension, url: format.url, mediaID: format.mediaID)
    }

    // MARK: - Download

    static func download(_ source: GGMusicInternetAudio.Source, for track: GGMusicTrack, directory: URL,
                         expectedDuration: Int?) -> Signal<GGMusicInternetAudio.Prepared?, NoError> {
        guard let stream = source.stream, stream.length > 0,
              stream.length <= Int64(GGMusicTrack.LocalAudio.maximumBytes) else { return .single(nil) }
        let stage = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(stream.fileExtension)
        return Signal { subscriber in
            let lease = GGMusicFileLease()
            let task = Task.detached(priority: .utility) {
                defer { try? FileManager.default.removeItem(at: stage) }
                do {
                    guard lease.isActive else { throw CancellationError() }
                    let handle = try self.createFile(at: stage)
                    var closed = false
                    defer { if !closed { try? handle.close() } }
                    // A signed URL is bound to its minting client and expires;
                    // each chunk failure re-resolves one instead of restarting.
                    var current = stream
                    var offset: Int64 = 0
                    var refreshes = 0
                    var failedOffset: Int64?
                    var chunks = 0
                    while offset < stream.length {
                        guard lease.isActive else { throw CancellationError() }
                        guard chunks < self.maximumChunks else { throw Failure.truncated }
                        chunks += 1
                        let end = min(stream.length, offset + self.chunkBytes) - 1
                        do {
                            let data = try await self.fetchChunk(url: current.url, start: offset, end: end, mediaID: current.mediaID)
                            guard Int64(data.count) == end - offset + 1 else { throw Failure.truncated }
                            try handle.write(contentsOf: data)
                            offset += Int64(data.count)
                        } catch {
                            guard refreshes < 6, !(error is CancellationError) else { throw error }
                            // A fresh URL is minted once per offset. When the same
                            // offset is refused again the server will not serve the
                            // rest of this rendition at all, so waiting for five
                            // more refreshes only delays the fallback.
                            guard failedOffset != offset else { throw error }
                            failedOffset = offset
                            refreshes += 1
                            guard let fresh = try await self.resolveStream(videoID: stream.videoID, preferredItag: stream.itag),
                                  fresh.length == stream.length else {
                                throw error
                            }
                            current = fresh
                        }
                    }
                    guard lease.isActive, offset == stream.length else { throw Failure.truncated }
                    try handle.synchronize()
                    try handle.close()
                    closed = true
                    guard lease.isActive else { throw CancellationError() }
                    let remuxed = (try? await self.remuxedAudio(stage)) ?? stage
                    defer { if remuxed != stage { try? FileManager.default.removeItem(at: remuxed) } }
                    let imported = try await GGMusicLocalImport.prepare(remuxed, directory: directory, lease: lease,
                                                                        catalogTrack: track,
                                                                        expectedDuration: expectedDuration ?? source.duration,
                                                                        internetFilename: source.filename,
                                                                        expectedISRC: source.isrc,
                                                                        verifiesRecording: !source.lenient,
                                                                        verifiesRecordingTags: track.externalURL.flatMap(GGMusicServiceLink.init)?.isSpotifyEpisode != true)
                    if lease.isActive {
                        subscriber.putNext(GGMusicInternetAudio.Prepared(track: imported, directory: directory))
                    }
                } catch {
                    if lease.isActive {
                        subscriber.putNext(nil)
                    }
                }
                subscriber.putCompletion()
            }
            return ActionDisposable {
                lease.cancel()
                task.cancel()
            }
        }
        |> timeout(180.0, queue: .mainQueue(), alternate: .single(nil))
        |> then(.single(nil))
        |> take(1)
    }

    private static func createFile(at url: URL) throws -> FileHandle {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw Failure.unavailable }
        return try FileHandle(forWritingTo: url)
    }

    private static func fetchChunk(url: URL, start: Int64, end: Int64, mediaID: String?) async throws -> Data {
        guard self.allows(url, mediaID: mediaID) else { throw Failure.unsafeURL }
        let request = GGNetworkRequest(url: url, maxBytes: Int(self.chunkBytes), allowedHosts: ["*.googlevideo.com"],
                                       userAgent: self.clientUserAgent,
                                       headerFields: ["Range": "bytes=\(start)-\(end)", "Accept-Encoding": "identity"])
        return try await self.fetch(request)
    }

    /// DASH audio arrives as a fragmented `.m4a` whose `moov` repeats the track
    /// duration in an edit list next to the fragment durations, so AVFoundation
    /// reports twice the real length and `prepare` would reject every verified
    /// download. A lossless passthrough remux into a plain `.m4a` keeps the
    /// samples and normalises the duration without re-encoding.
    private static func remuxedAudio(_ source: URL) async throws -> URL {
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("m4a")
        let asset = AVURLAsset(url: source, options: [
            AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue),
        ])
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw Failure.unavailable
        }
        if #available(iOS 18.0, macOS 15.0, *) {
            try await session.export(to: destination, as: .m4a)
        } else {
            session.outputURL = destination
            session.outputFileType = .m4a
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously {
                    continuation.resume()
                }
            }
            guard session.status == .completed else { throw session.error ?? Failure.unavailable }
        }
        return destination
    }

    private static func fetch(_ request: GGNetworkRequest) async throws -> Data {
        let gate = FetchGate()
        let disposable = MetaDisposable()
        return try await withTaskCancellationHandler(operation: {
            return try await withCheckedThrowingContinuation { continuation in
                gate.install(continuation)
                disposable.set(GGNetwork.shared.fetch(request).start(next: { response in
                    gate.finish(.success(response.data ?? Data()))
                }, error: { error in
                    gate.finish(.failure(error))
                }))
            }
        }, onCancel: {
            disposable.dispose()
            gate.finish(.failure(CancellationError()))
        })
    }
}

/// A checked continuation may be resumed once. Cancellation and a late network
/// callback race, so both go through this gate.
private final class FetchGate {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?
    private var pending: Result<Data, Error>?

    func install(_ continuation: CheckedContinuation<Data, Error>) {
        self.lock.lock()
        if let pending = self.pending {
            self.pending = nil
            self.lock.unlock()
            continuation.resume(with: pending)
        } else {
            self.continuation = continuation
            self.lock.unlock()
        }
    }

    func finish(_ result: Result<Data, Error>) {
        self.lock.lock()
        guard let continuation = self.continuation else {
            if self.pending == nil {
                self.pending = result
            }
            self.lock.unlock()
            return
        }
        self.continuation = nil
        self.lock.unlock()
        continuation.resume(with: result)
    }
}
