import AVFoundation
import Foundation
import WebKit

/// The sound of an upload, kept while YouTube's own page plays it, silently, to the person who is signed in on it. Nothing is
/// asked of YouTube but the page: whether this person may hear the song is for the page to decide.
/// The player is given the address of one file, which is then loaded as the page does.
final class GGMusicPageSound: NSObject, WKDownloadDelegate {
    enum Failure: Error, Equatable {
        /// Nobody is signed in on the page.
        case signedOut
        /// The page wants something of the person first, such as a confirmation of their age.
        case needsPerson
        case unavailable
        case network
    }

    /// What the page plays.
    struct State: Decodable {
        let videoID: String?
        let status: String?
        let isSignedIn: Bool?
        let isAd: Bool?
        let duration: Double?
        /// Of the song by its description, in seconds: an advertisement has another.
        let length: String?
        let source: String?

        var isPlayingSong: Bool {
            guard self.isAd != true, let duration = self.duration, duration > 0, let length = self.length.flatMap(Double.init), length > 0 else { return false }
            return abs(duration - length) <= 4
        }

        /// The file of the song, once it is the song that plays.
        var address: URL? {
            guard self.isPlayingSong, let address = self.source.flatMap(URL.init(string:)), address.scheme == "https",
                  address.host?.hasSuffix(".googlevideo.com") == true, address.path == "/videoplayback" else { return nil }
            return address
        }
    }

    private static let hosts = ["music.youtube.com", "www.youtube.com"]
    private static let maximumBytes = GGMusicTrack.LocalAudio.maximumBytes
    private static let pace: TimeInterval = 0.5
    /// For one page that shows nothing of the song. An advertisement before it is waited for, and so is its file.
    private static let patience: TimeInterval = 25
    /// For the song, whatever happens.
    private static let limit: TimeInterval = 150

    private let videoID: String
    private let view: WKWebView
    private let completion: (Result<URL, Failure>) -> Void
    private var hosts = GGMusicPageSound.hosts
    private var timer: Timer?
    private var deadline = Date()
    private let end = Date().addingTimeInterval(GGMusicPageSound.limit)
    private var refusals = 0
    private var refusal: Failure?
    private var isFinished = false
    private var isLoading = false
    private var download: WKDownload?
    private var downloaded: URL?

    /// `attach` shows the page somewhere: one that is nowhere does not play.
    init(videoID: String, store: WKWebsiteDataStore, attach: (WKWebView) -> Void, completion: @escaping (Result<URL, Failure>) -> Void) {
        self.videoID = videoID
        self.completion = completion
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = store
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        configuration.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        #endif
        configuration.userContentController.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        self.view = WKWebView(frame: CGRect(x: 0, y: 0, width: 640, height: 480), configuration: configuration)
        super.init()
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
        self.view.loadHTMLString("", baseURL: nil)
        self.view.removeFromSuperview()
    }

    private func stopDownload() {
        self.download?.delegate = nil
        self.download?.cancel { _ in }
        self.download = nil
        if let downloaded = self.downloaded { try? FileManager.default.removeItem(at: downloaded) }
        self.downloaded = nil
        self.isLoading = false
    }

    // MARK: - The file

    private func load(_ address: URL) {
        guard !self.isLoading else { return }
        self.isLoading = true
        self.deadline = self.end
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
        self.open()
    }

    // MARK: - The page

    private func step() {
        guard !self.isFinished else { return }
        if Date() > self.end {
            self.finish(.failure(.network))
            return
        }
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
        guard state.videoID == self.videoID else { return }
        if state.isAd == true {
            self.deadline = max(self.deadline, Date().addingTimeInterval(Self.patience))
        } else if let address = state.address {
            self.load(address)
        }
    }

    /// Looks at the player, and keeps it silent and playing.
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
        state.source = video.currentSrc || null; state.duration = Number.isFinite(video.duration) ? video.duration : 0;
      }
      return JSON.stringify(state);
    })()
    """

    /// A player that can take its sound in pieces is given no more than the first minute of them on an iPhone. One that cannot,
    /// as in the web views of a Mac, is given the address of the whole file.
    private static let script = "delete window.MediaSource; delete window.ManagedMediaSource; delete window.WebKitMediaSource;"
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
