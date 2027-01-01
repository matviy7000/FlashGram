import AVFoundation
import Foundation
import WebKit

/// Puts together the sound that a page has handed to its player piece by piece.
enum GGMusicFragments {
    private struct Box {
        let name: String
        let range: Range<Int>
        let body: Range<Int>
    }

    private static func number(_ data: Data, _ at: Int, _ count: Int) -> UInt64? {
        guard at >= 0, count > 0, at + count <= data.count else { return nil }
        return data[(data.startIndex + at) ..< (data.startIndex + at + count)].reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// A box that is cut off ends the list.
    private static func boxes(_ data: Data, in range: Range<Int>) -> [Box] {
        var result: [Box] = [], at = range.lowerBound
        while at + 8 <= range.upperBound, let short = self.number(data, at, 4) {
            let name = String(decoding: data[(data.startIndex + at + 4) ..< (data.startIndex + at + 8)], as: UTF8.self)
            var size = Int(clamping: short), header = 8
            if short == 1 {
                guard let long = self.number(data, at + 8, 8) else { break }
                size = Int(clamping: long)
                header = 16
            }
            guard size >= header, size <= range.upperBound - at else { break }
            result.append(Box(name: name, range: at ..< at + size, body: at + header ..< at + size))
            at += size
        }
        return result
    }

    private static func box(_ path: [String], in data: Data, _ range: Range<Int>) -> Box? {
        guard let name = path.first, let found = self.boxes(data, in: range).first(where: { $0.name == name }) else { return nil }
        return path.count == 1 ? found : self.box(Array(path.dropFirst()), in: data, found.body)
    }

    /// Where a fragment begins, in the units of its track.
    private static func start(of fragment: Box, in data: Data) -> UInt64? {
        guard let time = self.box(["traf", "tfdt"], in: data, fragment.body), let version = self.number(data, time.body.lowerBound, 1) else { return nil }
        return self.number(data, time.body.lowerBound + 4, version == 1 ? 8 : 4)
    }

    /// The files that came, the largest first: an advertisement before the song is one of its own. `parts` begin anew wherever
    /// the player has given up on a piece. The same fragment can come twice, and a later one before an earlier one. What lacks
    /// its beginning, or something in its middle, is none.
    static func files(from parts: [Data]) -> [Data] {
        var streams: [(head: Data, fragments: [UInt64: Data])] = []
        for part in parts {
            let boxes = self.boxes(part, in: 0 ..< part.count)
            func bytes(_ range: Range<Int>) -> Data { return Data(part[(part.startIndex + range.lowerBound) ..< (part.startIndex + range.upperBound)]) }
            for (index, box) in boxes.enumerated() {
                if box.name == "moov" {
                    let head = (boxes[..<index].last(where: { $0.name == "ftyp" }).map { bytes($0.range) } ?? Data()) + bytes(box.range)
                    // What follows belongs to the last one.
                    if let known = streams.firstIndex(where: { $0.head == head }) {
                        streams.append(streams.remove(at: known))
                    } else {
                        streams.append((head, [:]))
                    }
                } else if box.name == "moof", !streams.isEmpty, boxes.indices.contains(index + 1), boxes[index + 1].name == "mdat",
                          let start = self.start(of: box, in: part) {
                    streams[streams.count - 1].fragments[start] = bytes(box.range) + bytes(boxes[index + 1].range)
                }
            }
        }
        return streams.compactMap { stream -> Data? in
            let starts = stream.fragments.keys.sorted()
            guard starts.first == 0 else { return nil }
            let steps = zip(starts.dropFirst(), starts).map { $0 - $1 }
            // All fragments are about as long as each other.
            if let usual = steps.sorted().dropFirst(steps.count / 2).first, steps.contains(where: { $0 > usual * 2 }) { return nil }
            return starts.reduce(into: stream.head) { $0.append(stream.fragments[$1] ?? Data()) }
        }.sorted { $0.count > $1.count }
    }
}

/// The sound of an upload, kept while YouTube's own page plays it, silently, to the person who is signed in on it. Nothing is
/// asked of YouTube but the page: whether this person may hear the song is for the page to decide.
///
/// Some players are given their sound in pieces, and others the address of one file, which is then loaded as the page does.
final class GGMusicPageSound: NSObject, WKScriptMessageHandler, WKDownloadDelegate {
    enum Failure: Error, Equatable {
        /// Nobody is signed in on the page.
        case signedOut
        /// The page wants something of the person first, such as a confirmation of their age.
        case needsPerson
        case unavailable
        case network
    }

    private struct State: Decodable {
        let videoID: String?
        let status: String?
        let isSignedIn: Bool?
        let isAd: Bool?
        let time: Double?
        let end: Double?
        let duration: Double?
        /// Of the song by its description, in seconds: an advertisement has another.
        let length: String?
        let source: String?

        var isPlayingSong: Bool {
            guard self.isAd != true, let duration = self.duration, duration > 0, let length = self.length.flatMap(Double.init), length > 0 else { return false }
            return abs(duration - length) <= 4
        }
    }

    private static let hosts = ["music.youtube.com", "www.youtube.com"]
    private static let maximumBytes = GGMusicTrack.LocalAudio.maximumBytes
    private static let pace: TimeInterval = 0.5
    /// For one page. A whole song takes some seconds, and an advertisement before it half a minute.
    private static let patience: TimeInterval = 60

    private let videoID: String
    private let view: WKWebView
    private let completion: (Result<URL, Failure>) -> Void
    private var hosts = GGMusicPageSound.hosts
    private var parts: [String: [Data]] = [:]
    private var bytes = 0
    private var timer: Timer?
    private var deadline = Date()
    private var refusals = 0
    private var refusal: Failure?
    private var isFinished = false
    private var isJoining = false
    private var download: WKDownload?
    private var downloaded: URL?

    /// `attach` shows the page somewhere: one that is nowhere does not play.
    init(videoID: String, store: WKWebsiteDataStore, attach: (WKWebView) -> Void, completion: @escaping (Result<URL, Failure>) -> Void) {
        self.videoID = videoID
        self.completion = completion
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        configuration.mediaTypesRequiringUserActionForPlayback = []
        // The page for computers is the one that hands its sound over in pieces.
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        configuration.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        #endif
        configuration.userContentController.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        self.view = WKWebView(frame: CGRect(x: 0, y: 0, width: 640, height: 480), configuration: configuration)
        super.init()
        configuration.userContentController.add(GGMusicPageListener(self), name: "ggSound")
        attach(self.view)
        self.open()
        let timer = Timer(timeInterval: Self.pace, repeats: true) { [weak self] _ in self?.step() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    deinit { self.timer?.invalidate() }

    func cancel() {
        guard !self.isFinished else { return }
        self.isFinished = true
        self.close()
    }

    private func open() {
        guard !self.hosts.isEmpty, let url = URL(string: "https://\(self.hosts.removeFirst())/watch?v=\(self.videoID)") else {
            self.finish(.failure(self.refusal ?? .network))
            return
        }
        self.stopDownload()
        self.parts = [:]
        self.bytes = 0
        self.refusals = 0
        self.deadline = Date().addingTimeInterval(Self.patience)
        self.view.load(URLRequest(url: url))
    }

    private func finish(_ result: Result<URL, Failure>) {
        guard !self.isFinished else { return }
        self.isFinished = true
        self.close()
        self.completion(result)
    }

    private func close() {
        self.timer?.invalidate()
        self.timer = nil
        self.stopDownload()
        self.view.stopLoading()
        self.view.configuration.userContentController.removeScriptMessageHandler(forName: "ggSound")
        self.view.loadHTMLString("", baseURL: nil)
        self.view.removeFromSuperview()
        self.parts = [:]
    }

    private func stopDownload() {
        self.download?.delegate = nil
        self.download?.cancel { _ in }
        self.download = nil
        if let downloaded = self.downloaded { try? FileManager.default.removeItem(at: downloaded) }
        self.downloaded = nil
    }

    // MARK: - One file

    private func load(_ address: URL) {
        guard self.download == nil, !self.isJoining else { return }
        self.isJoining = true
        self.deadline = Date().addingTimeInterval(Self.patience * 2)
        var request = URLRequest(url: address)
        request.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")
        self.view.startDownload(using: request) { [weak self] download in
            guard let self, !self.isFinished else { download.cancel { _ in }; return }
            self.download = download
            download.delegate = self
        }
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let isGiven = (response as? HTTPURLResponse).map { (200 ..< 300).contains($0.statusCode) } ?? true
        guard download === self.download, isGiven, response.expectedContentLength <= Int64(Self.maximumBytes) else { completionHandler(nil); return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")
        self.downloaded = url
        completionHandler(url)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard download === self.download, let url = self.downloaded else { return }
        self.downloaded = nil
        self.finish(.success(url))
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard download === self.download else { return }
        self.isJoining = false
        self.open()
    }

    // MARK: - Pieces

    /// The pieces that are as long as the song.
    private func join(length: Double) {
        guard !self.isJoining else { return }
        self.isJoining = true
        let sounds = Array(self.parts.values)
        Task.detached(priority: .userInitiated) { [weak self] in
            var found: URL?
            for data in sounds.flatMap(GGMusicFragments.files(from:)).sorted(by: { $0.count > $1.count }) where found == nil {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("m4a")
                guard (try? data.write(to: url, options: .atomic)) != nil else { continue }
                // Its own header can tell twice the length, so it is made plain before it is measured.
                if let plain = try? await GGMusicPlainSound.make(of: url) {
                    if let duration = try? await AVURLAsset(url: plain).load(.duration).seconds, abs(duration - length) <= 4 {
                        found = plain
                    } else {
                        try? FileManager.default.removeItem(at: plain)
                    }
                }
                try? FileManager.default.removeItem(at: url)
            }
            await self?.joined(found)
        }
    }

    @MainActor private func joined(_ url: URL?) {
        self.isJoining = false
        if let url { self.finish(.success(url)) }
    }

    // MARK: - The page

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !self.isFinished, message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.host.hasSuffix(".youtube.com"),
              let body = message.body as? [String: Any], let id = body["id"] as? String, id.utf8.count <= 64 else { return }
        guard let text = body["data"] as? String else {
            self.parts[id, default: []].append(Data())
            return
        }
        guard let data = Data(base64Encoded: text), self.bytes + data.count <= Self.maximumBytes else { return }
        self.bytes += data.count
        var pieces = self.parts.removeValue(forKey: id) ?? []
        if pieces.isEmpty { pieces.append(Data()) }
        pieces[pieces.count - 1].append(data)
        self.parts[id] = pieces
    }

    private func step() {
        guard !self.isFinished else { return }
        if Date() > self.deadline {
            self.open()
            return
        }
        self.view.evaluateJavaScript(Self.look) { [weak self] value, _ in
            guard let self, !self.isFinished, let text = value as? String,
                  let state = try? JSONDecoder().decode(State.self, from: Data(text.utf8)) else { return }
            self.take(state)
        }
    }

    private func take(_ state: State) {
        if let status = state.status, status != "OK", state.videoID == nil || state.videoID == self.videoID {
            // While it loads, the page may say so about what it is about to play.
            self.refusals += 1
            guard self.refusals >= 4 else { return }
            let asksPerson = status.hasPrefix("LOGIN") || status.hasPrefix("AGE") || status.hasPrefix("CONTENT")
            self.refusal = asksPerson ? (state.isSignedIn == true ? .needsPerson : .signedOut) : .unavailable
            self.open()
            return
        }
        self.refusals = 0
        guard state.videoID == self.videoID, state.isPlayingSong, let end = state.end, let duration = state.duration else { return }
        if self.parts.isEmpty, let address = state.source.flatMap(URL.init(string:)), address.scheme == "https",
           address.host?.hasSuffix(".googlevideo.com") == true, address.path == "/videoplayback" {
            self.load(address)
        } else if end >= duration - 0.3 {
            self.join(length: duration)
        }
    }

    /// Looks at the player, keeps it silent and moves it on to where its sound has come to.
    private static let look = """
    (function () {
      const player = document.querySelector('#movie_player'), data = player && player.getVideoData ? player.getVideoData() : null;
      const answer = player && player.getPlayerResponse ? player.getPlayerResponse() : window.ytInitialPlayerResponse;
      const state = {
        videoID: data && data.video_id || null,
        status: answer && answer.playabilityStatus && answer.playabilityStatus.status || null,
        isSignedIn: !!(window.ytcfg && ytcfg.get && ytcfg.get('LOGGED_IN')),
        isAd: !!(player && player.classList.contains('ad-showing')),
        length: answer && answer.videoDetails && answer.videoDetails.lengthSeconds || null
      };
      const video = [...document.querySelectorAll('video')].sort((a, b) => (b.duration || 0) - (a.duration || 0))[0];
      if (video) {
        video.muted = true;
        if (video.paused && !video.ended) video.play().catch(() => {});
        const count = video.buffered.length, end = count ? video.buffered.end(count - 1) : 0;
        if (!state.isAd && end > video.currentTime + 2 && end < video.duration - 0.3) video.currentTime = end - 1;
        state.time = video.currentTime; state.end = end; state.source = video.currentSrc || null; state.duration = Number.isFinite(video.duration) ? video.duration : 0;
      }
      return JSON.stringify(state);
    })()
    """

    /// Every piece of sound that the page gives to its player is given to us as well. Only kinds that this device can keep as
    /// a file are said to be known.
    private static let script = """
    (function () {
      if (window.__ggSound) return;
      window.__ggSound = true;
      const sounds = new WeakMap(), page = Math.random().toString(36).slice(2);
      let count = 0;
      const tell = message => { try { window.webkit.messageHandlers.ggSound.postMessage(message); } catch (error) {} };
      const text = bytes => {
        let result = '';
        for (let index = 0; index < bytes.length; index += 32768) result += String.fromCharCode.apply(null, bytes.subarray(index, index + 32768));
        return btoa(result);
      };
      for (const name of ['MediaSource', 'ManagedMediaSource']) {
        const Source = window[name];
        if (!Source) continue;
        const isKnown = Source.isTypeSupported.bind(Source), add = Source.prototype.addSourceBuffer;
        Source.isTypeSupported = type => !(/^audio/i.test(type) && !/mp4a/i.test(type)) && isKnown(type);
        Source.prototype.addSourceBuffer = function (type) {
          const buffer = add.apply(this, arguments);
          if (/^audio\\/mp4/i.test(type)) sounds.set(buffer, page + '-' + (++count));
          return buffer;
        };
      }
      for (const name of ['SourceBuffer', 'ManagedSourceBuffer']) {
        const prototype = window[name] && window[name].prototype;
        if (!prototype || !Object.prototype.hasOwnProperty.call(prototype, 'appendBuffer')) continue;
        const append = prototype.appendBuffer, abort = prototype.abort;
        prototype.appendBuffer = function (data) {
          const id = sounds.get(this);
          if (id) tell({ id: id, data: text(data instanceof ArrayBuffer ? new Uint8Array(data) : new Uint8Array(data.buffer, data.byteOffset, data.byteLength)) });
          return append.apply(this, arguments);
        };
        prototype.abort = function () {
          const id = sounds.get(this);
          if (id) tell({ id: id });
          return abort.apply(this, arguments);
        };
      }
    })();
    """
}

/// The sound of a file without anything else in it, as it is: nothing is encoded anew.
enum GGMusicPlainSound {
    enum Failure: Error { case noSound }

    static func make(of url: URL) async throws -> URL {
        let asset = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)])
        let composition = AVMutableComposition()
        guard let track = try await asset.loadTracks(withMediaType: .audio).first,
              let sound = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw Failure.noSound }
        try sound.insertTimeRange(try await track.load(.timeRange), of: track, at: .zero)
        for preset in [AVAssetExportPresetPassthrough, AVAssetExportPresetAppleM4A] {
            let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("m4a")
            guard let session = AVAssetExportSession(asset: composition, presetName: preset) else { continue }
            session.outputURL = destination
            session.outputFileType = .m4a
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in session.exportAsynchronously { continuation.resume() } }
            if session.status == .completed { return destination }
            try? FileManager.default.removeItem(at: destination)
        }
        throw Failure.noSound
    }
}

/// The page keeps its listeners for as long as it lives.
private final class GGMusicPageListener: NSObject, WKScriptMessageHandler {
    private weak var target: GGMusicPageSound?

    init(_ target: GGMusicPageSound) { self.target = target }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        self.target?.userContentController(controller, didReceive: message)
    }
}
