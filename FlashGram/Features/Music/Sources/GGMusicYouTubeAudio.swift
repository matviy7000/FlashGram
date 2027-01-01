import AVFoundation
import Foundation
import GGCore
import SwiftSignalKit

/// The sound of an upload: its address, its parts and the whole of it as a file. Which upload stands for a song of a service is
/// found by `GGMusicFinder`.
enum GGMusicYouTubeAudio {
    struct Stream {
        let videoID: String
        let itag: Int
        let length: Int64
        let duration: Int
        let fileExtension: String
        let url: URL
        let mediaID: String?
        /// The same sound in its lowest quality, which is enough to recognize the recording.
        var light: (url: URL, length: Int64, mediaID: String?)? = nil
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

    /// The sound to download for a song: of the recording it names, or of the one that is found for it. When several remain it
    /// is the likeliest one, since nobody can be asked here.
    static func lookup(_ track: GGMusicTrack, isTrusted: Bool = false) -> Signal<GGMusicInternetAudio.Source?, NoError> {
        guard track.canSearchFullAudio else { return .single(nil) }
        return GGMusicFinder.find(track, listening: .always, isTrusted: isTrusted)
        |> mapToSignal { found -> Signal<GGMusicInternetAudio.Source?, NoError> in
            let videoID: String?
            switch found {
            case let .settled(_, sound, _, _): videoID = sound.videoID
            case let .choice(_, options): videoID = options.first.flatMap(GGMusicSongSearch.videoID(of:))
            case .missing, .postponed: videoID = nil
            }
            guard let videoID else { return .single(nil) }
            return self.source(videoID: videoID, matching: track, check: .none)
        }
        |> timeout(40.0, queue: .mainQueue(), alternate: .single(nil))
        |> then(.single(nil))
        |> take(1)
    }

    /// "Enemy (with JID) - from the series Arcane League of Legends" by "Imagine Dragons, JID, Arcane, League of Legends" is
    /// asked for as "Enemy Imagine Dragons JID": the rest finds covers and film scenes.
    static func searchQuery(_ track: GGMusicTrack) -> String {
        return ([self.bareTitle(track.title)] + self.artistNames(track.performer).prefix(2)).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The song and its first artist only.
    static func searchWords(_ track: GGMusicTrack) -> String {
        return ([GGMusicTitle(track.title).name.joined(separator: " ")] + self.artistNames(track.performer).prefix(1)).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func artistNames(_ performer: String) -> [String] {
        return performer.components(separatedBy: CharacterSet(charactersIn: ",&;")).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// The title without what a service adds to it: guests, the film it is from, the year of a new master. What tells one
    /// recording from another (live, remix, acoustic, slowed) stays.
    static func bareTitle(_ title: String) -> String {
        var parts = title.replacingOccurrences(of: " \u{2013} ", with: " - ").replacingOccurrences(of: " \u{2014} ", with: " - ").components(separatedBy: " - ")
        parts = parts.prefix(1) + parts.dropFirst().filter { !self.isLabel($0) && !self.isGuest($0) }
        var result = "", rest = parts.joined(separator: " - ")[...]
        while let open = rest.firstIndex(where: { $0 == "(" || $0 == "[" }) {
            guard let close = rest[open...].firstIndex(of: rest[open] == "(" ? ")" : "]") else { break }
            let inside = String(rest[rest.index(after: open) ..< close])
            result += rest[..<open]
            if !self.isLabel(inside), !self.isGuest(inside) { result += rest[open ... close] }
            rest = rest[rest.index(after: close)...]
        }
        result += rest
        let bare = result.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return bare.isEmpty ? title : bare
    }

    private static func foldedWords(_ text: String) -> [String] {
        return text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    private static func isGuest(_ text: String) -> Bool {
        return self.foldedWords(text).first.map { ["feat", "ft", "featuring", "with"].contains($0) } == true
    }

    /// Says where a recording was published, not which recording it is.
    private static func isLabel(_ text: String) -> Bool {
        let words = self.foldedWords(text)
        guard let first = words.first else { return true }
        if first == "from" || words.contains(where: { $0 == "remaster" || $0 == "remastered" }) || (words.count == 1 && first.count == 4 && Int(first) != nil) { return true }
        let labels: Set<String> = [
            "official audio", "audio", "official lyric video", "lyric video", "lyrics", "official visualizer", "visualizer", "single version", "album version", "original version", "original album version",
            "original mix", "original", "bonus track", "explicit", "clean", "mono", "stereo", "main version", "single", "soundtrack", "original soundtrack", "original motion picture soundtrack",
            "official video", "official music video", "official hd video", "official lyrics video", "music video", "video", "lyric", "lyrics video", "with lyrics", "official clip", "clip officiel",
            "videoclip", "video clip", "official", "hd", "hq", "4k", "visualiser", "audio only", "full song", "topic", "премьера клипа", "премьера песни", "официальное видео", "официальныи клип",
            "офіціине відео", "прем єра", "прем єра кліпу", "клип", "кліп", "текст", "текст песни"
        ]
        return labels.contains(words.joined(separator: " "))
    }

    /// Episodes can be uploads of music performances as well as spoken audio.
    /// Search public video metadata (including the description), since many
    /// such recordings are not present in YouTube Music's song catalogue.
    static func episodeVideo(_ track: GGMusicTrack) -> Signal<String?, NoError> {
        guard track.duration > 0 else { return .single(nil) }
        return GGMusicSongSearch.episodeVideoSearch(track.title)
        |> map { candidates -> String? in
            let ranked = candidates.compactMap { candidate -> (id: String, score: Int)? in
                guard let id = GGMusicSongSearch.videoID(of: candidate.track),
                      let score = self.episodeVideoMatchScore(reference: track, candidate: candidate) else { return nil }
                return (id, score)
            }.sorted { $0.score > $1.score }
            guard let best = ranked.first, ranked.dropFirst().first?.score != best.score else { return nil }
            return best.id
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
        let stream = Stream(videoID: videoID, itag: format.itag, length: format.contentLength, duration: details.duration,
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

    static func allows(_ url: URL, mediaID: String?) -> Bool {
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

    /// The address of an upload's sound, or why it is not given.
    static func stream(videoID: String, preferredItag: Int? = nil) -> Signal<Stream, GGMusicRefusal> {
        guard let request = self.playerRequest(videoID: videoID) else { return .fail(.unavailable) }
        let answer = GGNetwork.shared.fetch(request)
        |> mapError { _ in GGMusicRefusal.network }
        |> mapToSignal { response -> Signal<Stream, GGMusicRefusal> in
            guard let data = response.data else { return .fail(.network) }
            guard let details = self.details(from: data) else { return .fail(self.refusal(in: data)) }
            let format = details.formats.first(where: { $0.itag == preferredItag && $0.mimeType.hasPrefix("audio/mp4") }) ?? self.bestFormat(in: details.formats)
            guard let format, self.allows(format.url, mediaID: format.mediaID) else { return .fail(.unavailable) }
            var stream = Stream(videoID: videoID, itag: format.itag, length: format.contentLength, duration: details.duration,
                                fileExtension: format.fileExtension, url: format.url, mediaID: format.mediaID)
            stream.light = details.formats.filter { $0.mimeType.hasPrefix("audio/mp4") && $0.fileExtension == "m4a" && $0.contentLength > 0 && self.allows($0.url, mediaID: $0.mediaID) }
                .min { $0.contentLength < $1.contentLength }.map { ($0.url, $0.contentLength, $0.mediaID) }
            return .single(stream)
        }
        |> timeout(8.0, queue: .mainQueue(), alternate: .fail(.network))
        return answer
        |> `catch` { refusal -> Signal<Stream, GGMusicRefusal> in
            // A dropped connection gets one more try.
            return refusal == .network ? answer |> delay(0.7, queue: .mainQueue()) : .fail(refusal)
        }
    }

    /// `playabilityStatus` of a response without any sound.
    static func refusal(in data: Data) -> GGMusicRefusal {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let playability = root["playabilityStatus"] as? [String: Any], let status = playability["status"] as? String else { return .network }
        let reason = ((playability["reason"] as? String) ?? "").lowercased()
        switch status {
        case "AGE_CHECK_REQUIRED", "AGE_VERIFICATION_REQUIRED", "CONTENT_CHECK_REQUIRED": return .ageRestricted
        case "LOGIN_REQUIRED":
            // The same status asks a busy network to prove that it is not a robot.
            if reason.contains("bot") { return .network }
            return reason.contains("private") ? .unavailable : .ageRestricted
        default: return reason.contains("age") && !reason.contains("page") ? .ageRestricted : .unavailable
        }
    }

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
        return Stream(videoID: videoID, itag: format.itag, length: format.contentLength, duration: details.duration,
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
                    // The song starts when all of it is here, so its parts are asked for side by side. What is refused is left
                    // to the careful loop below.
                    while offset < stream.length, let parts = await self.fetchChunks(of: current, from: offset) {
                        guard lease.isActive else { throw CancellationError() }
                        for part in parts {
                            try handle.write(contentsOf: part)
                            offset += Int64(part.count)
                        }
                    }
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
        return try await self.fetch(self.rangeRequest(url: url, start: start, end: end))
    }

    /// The next few parts of the file in their order, or nil when one of them was not given.
    private static func fetchChunks(of stream: Stream, from offset: Int64) async -> [Data]? {
        let starts = stride(from: offset, to: min(stream.length, offset + 4 * self.chunkBytes), by: Int64.Stride(self.chunkBytes))
        return await withTaskGroup(of: (Int64, Data?).self) { group in
            for start in starts {
                let end = min(stream.length, start + self.chunkBytes) - 1
                group.addTask {
                    let data = try? await self.fetchChunk(url: stream.url, start: start, end: end, mediaID: stream.mediaID)
                    return (start, data.flatMap { Int64($0.count) == end - start + 1 ? $0 : nil })
                }
            }
            var parts: [Int64: Data] = [:]
            for await (start, data) in group {
                guard let data else {
                    group.cancelAll()
                    return nil
                }
                parts[start] = data
            }
            return parts.sorted { $0.key < $1.key }.map(\.value)
        }
    }

    /// All of the sound in its lowest quality, in a file that the caller deletes.
    static func lightFile(of stream: Stream) async -> URL? {
        guard let light = stream.light, light.length <= 12 * 1_024 * 1_024 else { return nil }
        let sound = Stream(videoID: stream.videoID, itag: 0, length: light.length, duration: stream.duration, fileExtension: "m4a", url: light.url, mediaID: light.mediaID)
        var data = Data()
        while Int64(data.count) < sound.length {
            guard !Task.isCancelled, let parts = await self.fetchChunks(of: sound, from: Int64(data.count)) else { return nil }
            for part in parts { data.append(part) }
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("m4a")
        do { try data.write(to: file) } catch { return nil }
        return file
    }

    static func rangeRequest(url: URL, start: Int64, end: Int64) -> GGNetworkRequest {
        return GGNetworkRequest(url: url, maxBytes: Int(self.chunkBytes), allowedHosts: ["*.googlevideo.com"],
                                userAgent: self.clientUserAgent,
                                headerFields: ["Range": "bytes=\(start)-\(end)", "Accept-Encoding": "identity"])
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
