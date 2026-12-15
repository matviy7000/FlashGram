import Foundation
import GGCore
import SwiftSignalKit

enum GGMusicInternetAudio {
    private static let apiHost = "api.audius.co"
    private static let audioExtensions: Set<String> = ["aac", "aif", "aiff", "caf", "flac", "m4a", "mp3", "wav"]

    struct Source {
        let url: URL
        let fileExtension: String
        let filename: String
        let allowsURL: (URL) -> Bool
        var duration: Int? = nil
        var isrc: String? = nil
        var match: GGMusicRecordingMatch? = nil
        /// A best-effort rendition found by title when the exact recording is
        /// not on YouTube Music. Its tags and length may differ from the service
        /// row, so the import must not reject it for that.
        var lenient: Bool = false
        /// Set when the bytes are a YouTube rendition that has to be fetched in
        /// ranges; `url` is then only the first of many signed URLs.
        var stream: GGMusicYouTubeAudio.Stream? = nil
    }

    /// Until the library accepts the track, the temporary offline copy belongs to
    /// this object. Cancellation and rejected library writes release it.
    final class Prepared {
        let track: GGMusicTrack
        let directory: URL
        private var adopted = false

        init(track: GGMusicTrack, directory: URL) {
            self.track = track
            self.directory = directory
        }

        func adopt() { self.adopted = true }

        deinit {
            if !self.adopted {
                GGMusicDownloads.discardAudioFile(self.directory.appendingPathComponent(GGMusicLibrary.offlineFileName(self.track)))
            }
        }
    }

    private struct SearchResult: Decodable {
        let data: [Track]
    }

    private struct Track: Decodable {
        struct Account: Decodable { let name: String? }
        struct Access: Decodable { let download: Bool }
        struct Download: Decodable {
            let url: String
            let mirrors: [String]?
        }
        let id: String?
        let title: String?
        let user: Account?
        let duration: Int?
        let isrc: String?
        let isDownloadable: Bool?
        let isDownloadGated: Bool?
        let isUnlisted: Bool?
        let origFilename: String?
        let isOriginalAvailable: Bool?
        let access: Access?
        let download: Download?
    }

    private static func host(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "https", url.port == nil, url.user == nil,
              url.password == nil, url.fragment == nil, let host = url.host?.lowercased(),
              host.contains("."), let tld = host.split(separator: ".").last,
              tld.utf8.contains(where: { (97 ... 122).contains($0) }),
              !host.hasSuffix(".local"), !host.hasSuffix(".localhost") else { return nil }
        return host
    }

    static func directSource(_ text: String) -> Source? {
        guard text.utf8.count <= 4_096, let url = URL(string: text), let host = self.host(url) else { return nil }
        let ext = url.pathExtension.lowercased()
        guard self.audioExtensions.contains(ext) else { return nil }
        return Source(url: url, fileExtension: ext, filename: url.lastPathComponent, allowsURL: { self.host($0) == host })
    }

    static func source(from data: Data, matching catalog: GGMusicTrack) -> Source? {
        return self.bestSource(in: self.tracks(from: data), matching: catalog)
    }

    private static func tracks(from data: Data) -> [Track] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return (try? decoder.decode(SearchResult.self, from: data))?.data ?? []
    }

    private static func bestSource(in tracks: [Track], matching catalog: GGMusicTrack) -> Source? {
        guard catalog.canFindFullAudio else { return nil }
        let matches = tracks.compactMap { track -> (value: Source, key: String, score: GGMusicRecordingMatch)? in
            guard track.isDownloadable == true, track.access?.download == true,
                  track.isDownloadGated != true, track.isUnlisted != true,
                  let id = track.id, !id.isEmpty, id.utf8.count <= 32,
                  id.utf8.allSatisfy({ (48 ... 57).contains($0) || (65 ... 90).contains($0) || (97 ... 122).contains($0) }),
                  let title = track.title, let artist = track.user?.name, let duration = track.duration,
                  let score = GGMusicRecordingMatch.score(reference: catalog, recording: .init(title: title, performer: artist),
                                                          duration: Double(duration), isrc: track.isrc),
                  let link = track.download, let media = URL(string: link.url),
                  let node = self.host(media), media.path.hasPrefix("/tracks/cidstream/"),
                  !media.lastPathComponent.isEmpty,
                  let url = URL(string: "https://\(self.apiHost)/v1/tracks/\(id)/download") else { return nil }
            let mirrors = (link.mirrors ?? []).prefix(12).compactMap { URL(string: $0).flatMap(self.host) }
            let nodes = Set(mirrors + [node])
            let path = media.path
            let ext = (track.origFilename as NSString?)?.pathExtension.lowercased() ?? ""
            let fileExtension = track.isOriginalAvailable == true && self.audioExtensions.contains(ext) ? ext : "mp3"
            let source = Source(url: url, fileExtension: fileExtension, filename: "\(title).\(fileExtension)", allowsURL: { redirected in
                guard let host = self.host(redirected) else { return false }
                return (host == self.apiHost && redirected.path == url.path)
                    || (nodes.contains(host) && redirected.path == path)
            }, duration: duration, isrc: GGMusicRecordingMatch.normalizeISRC(track.isrc), match: score)
            return (source, id, score)
        }
        return GGMusicRecordingMatch.best(matches)
    }

    static func lookup(_ track: GGMusicTrack) -> Signal<Source?, NoError> {
        guard track.canFindFullAudio else { return .single(nil) }
        func request(path: String, query: [URLQueryItem]) -> Signal<[Track], NoError> {
            var url = URLComponents()
            url.scheme = "https"
            url.host = self.apiHost
            url.path = path
            url.queryItems = query + [URLQueryItem(name: "app_name", value: "FlashGram")]
            guard let destination = url.url else { return .single([]) }
            return GGNetwork.shared.fetch(GGNetworkRequest(url: destination, maxBytes: 512 * 1_024, allowedHosts: [self.apiHost]))
            |> map { $0.data.map(self.tracks(from:)) ?? [] }
            |> `catch` { _ -> Signal<[Track], NoError> in .single([]) }
            |> timeout(6, queue: .mainQueue(), alternate: .single([]))
            |> then(.single([]))
            |> take(1)
        }
        func search(_ query: String) -> Signal<[Track], NoError> {
            return request(path: "/v1/tracks/search", query: [
                URLQueryItem(name: "query", value: String(query.prefix(220))),
                URLQueryItem(name: "downloadable", value: "true"),
                URLQueryItem(name: "limit", value: "20"),
            ])
        }
        let exact: Signal<[Track], NoError>
        if let isrc = track.isrc {
            exact = request(path: "/v1/tracks", query: [URLQueryItem(name: "isrc", value: isrc)])
        } else {
            exact = .single([])
        }
        return exact
        |> mapToSignal { candidates -> Signal<Source?, NoError> in
            if let code = track.isrc, let source = self.bestSource(in: candidates.filter({ GGMusicRecordingMatch.normalizeISRC($0.isrc) == code }), matching: track) {
                return .single(source)
            }
            return combineLatest(search(track.title + " " + track.performer), search(track.title))
            |> map { self.bestSource(in: candidates + $0.0 + $0.1, matching: track) }
        }
        |> then(.single(nil))
        |> take(1)
    }

    static func download(_ source: Source, for track: GGMusicTrack, directory: URL, expectedDuration: Int?) -> Signal<Prepared?, NoError> {
        if source.stream != nil {
            return GGMusicYouTubeAudio.download(source, for: track, directory: directory, expectedDuration: expectedDuration)
        }
        let temp = FileManager.default.temporaryDirectory
        let stage = temp.appendingPathComponent(UUID().uuidString)
        let audioFile = temp.appendingPathComponent(UUID().uuidString).appendingPathExtension(source.fileExtension)
        return GGNetwork.shared.downloadFile(url: source.url, to: stage,
                                             maxBytes: Int64(GGMusicTrack.LocalAudio.maximumBytes), allowsURL: source.allowsURL)
        |> mapToSignal { event -> Signal<Prepared?, GGNetworkError> in
            guard case let .complete(staged) = event else { return .complete() }
            return Signal { subscriber in
                let lease = GGMusicFileLease()
                let task = Task.detached(priority: .utility) {
                    defer { try? FileManager.default.removeItem(at: audioFile) }
                    guard lease.isActive, staged.install(to: audioFile) else {
                        subscriber.putNext(nil)
                        subscriber.putCompletion()
                        return
                    }
                    let imported = try? await GGMusicLocalImport.prepare(audioFile, directory: directory, lease: lease,
                                                                         catalogTrack: track, expectedDuration: expectedDuration ?? source.duration,
                                                                         internetFilename: source.filename, expectedISRC: source.isrc,
                                                                         verifiesRecording: !source.lenient)
                    let prepared = imported.map { Prepared(track: $0, directory: directory) }
                    if lease.isActive { subscriber.putNext(prepared) }
                    subscriber.putCompletion()
                }
                return ActionDisposable { lease.cancel(); task.cancel() }
            }
        }
        |> `catch` { _ -> Signal<Prepared?, NoError> in .single(nil) }
        |> timeout(120, queue: .mainQueue(), alternate: .single(nil))
        |> then(.single(nil))
        |> take(1)
    }
}
