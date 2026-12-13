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
    }

    /// Until the library accepts the track, the temporary offline copy belongs to
    /// this object. Cancellation and rejected library writes release it.
    final class Prepared {
        let track: GGMusicTrack
        private let directory: URL
        private var adopted = false

        init(track: GGMusicTrack, directory: URL) {
            self.track = track
            self.directory = directory
        }

        func adopt() { self.adopted = true }

        deinit {
            if !self.adopted {
                try? FileManager.default.removeItem(at: self.directory.appendingPathComponent(GGMusicLibrary.offlineFileName(self.track)))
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
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard catalog.canFindFullAudio, let recording = catalog.recording,
              let result = try? decoder.decode(SearchResult.self, from: data) else { return nil }
        for track in result.data {
            guard track.isDownloadable == true, track.access?.download == true,
                  track.isDownloadGated != true, track.isUnlisted != true,
                  let id = track.id, !id.isEmpty, id.utf8.count <= 32,
                  id.utf8.allSatisfy({ (48 ... 57).contains($0) || (65 ... 90).contains($0) || (97 ... 122).contains($0) }),
                  let title = track.title, let artist = track.user?.name, let duration = track.duration,
                  duration > 0, duration <= 604_800,
                  abs(duration - catalog.duration) <= 8,
                  GGMusicTrack.Recording(title: title, performer: artist) == recording,
                  let link = track.download, let media = URL(string: link.url),
                  let node = self.host(media), media.path.hasPrefix("/tracks/cidstream/"),
                  !media.lastPathComponent.isEmpty,
                  let url = URL(string: "https://\(self.apiHost)/v1/tracks/\(id)/download") else { continue }
            let mirrors = (link.mirrors ?? []).prefix(12).compactMap { URL(string: $0).flatMap(self.host) }
            let nodes = Set(mirrors + [node])
            let path = media.path
            let ext = (track.origFilename as NSString?)?.pathExtension.lowercased() ?? ""
            let fileExtension = track.isOriginalAvailable == true && self.audioExtensions.contains(ext) ? ext : "mp3"
            return Source(url: url, fileExtension: fileExtension, filename: "\(title).\(fileExtension)", allowsURL: { redirected in
                guard let host = self.host(redirected) else { return false }
                return (host == self.apiHost && redirected.path == url.path)
                    || (nodes.contains(host) && redirected.path == path)
            })
        }
        return nil
    }

    static func lookup(_ track: GGMusicTrack) -> Signal<Source?, NoError> {
        guard track.canFindFullAudio else { return .single(nil) }
        func search(_ query: String) -> Signal<Source?, GGNetworkError> {
            var url = URLComponents()
            url.scheme = "https"
            url.host = self.apiHost
            url.path = "/v1/tracks/search"
            url.queryItems = [
                URLQueryItem(name: "query", value: String(query.prefix(220))),
                URLQueryItem(name: "downloadable", value: "true"),
                URLQueryItem(name: "limit", value: "20"),
                URLQueryItem(name: "app_name", value: "FlashGram"),
            ]
            guard let destination = url.url else { return .fail(.network) }
            return GGNetwork.shared.fetch(GGNetworkRequest(url: destination, maxBytes: 512 * 1_024, allowedHosts: [self.apiHost]))
            |> map { $0.data.flatMap { self.source(from: $0, matching: track) } }
        }
        return search(track.title + " " + track.performer)
        |> mapToSignal { source -> Signal<Source?, GGNetworkError> in
            if let source { return .single(source) }
            return search(track.title)
        }
        |> `catch` { _ -> Signal<Source?, NoError> in .single(nil) }
        |> timeout(12, queue: .mainQueue(), alternate: .single(nil))
        |> then(.single(nil))
        |> take(1)
    }

    static func download(_ source: Source, for track: GGMusicTrack, directory: URL, expectedDuration: Int?) -> Signal<Prepared?, NoError> {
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
                                                                         catalogTrack: track, expectedDuration: expectedDuration,
                                                                         internetFilename: source.filename)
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
