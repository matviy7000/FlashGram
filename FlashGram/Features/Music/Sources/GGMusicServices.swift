import Foundation
import UIKit
import WebKit
import AsyncDisplayKit
import Display
import AccountContext
import SwiftSignalKit
import TelegramPresentationData
import GGCore

/// Official embeds provide playback according to the provider's rules.
struct GGMusicServiceLink {
    enum Service: String { case spotify = "Spotify", apple = "Apple Music", soundCloud = "SoundCloud", youtube = "YouTube Music", deezer = "Deezer" }
    let service: Service
    let original: URL
    let embed: URL

    var isSpotifyPlaylist: Bool {
        self.service == .spotify && self.embed.path.split(separator: "/").dropFirst().first == "playlist"
    }

    var spotifyTrackPath: String? {
        guard self.service == .spotify else { return nil }
        let parts = self.embed.path.split(separator: "/")
        guard parts.count == 3, parts[1] == "track" || parts[1] == "episode" else { return nil }
        return "/" + parts.dropFirst().joined(separator: "/")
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

    func playbackRequest(bundleIdentifier: String?, autoplay: Bool) -> URLRequest {
        var components = URLComponents(url: self.embed, resolvingAgainstBaseURL: false)!
        switch self.service {
        case .youtube:
            components.queryItems = (components.queryItems ?? []) + [
                URLQueryItem(name: "playsinline", value: "1"),
                URLQueryItem(name: "autoplay", value: autoplay ? "1" : "0")
            ]
        case .soundCloud:
            components.queryItems = components.queryItems?.map {
                $0.name == "auto_play" ? URLQueryItem(name: "auto_play", value: autoplay ? "true" : "false") : $0
            }
        case .spotify, .apple, .deezer:
            break
        }
        var request = URLRequest(url: components.url ?? self.embed)
        if self.service == .youtube, let bundleIdentifier, !bundleIdentifier.isEmpty {
            // YouTube uses the real iOS bundle ID as the embedded player's client identity.
            request.setValue("https://\(bundleIdentifier.lowercased())", forHTTPHeaderField: "Referer")
        }
        return request
    }

    func allowsPlayerFrame(_ url: URL, isMainFrame: Bool) -> Bool {
        if url.scheme == "about" { return !isMainFrame || url.absoluteString == "about:blank" }
        guard url.scheme == "https", url.user == nil, url.password == nil, url.port == nil else { return false }
        return !isMainFrame || (url.host == self.embed.host
            && url.path.split(separator: "/") == self.embed.path.split(separator: "/"))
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

struct GGMusicServiceQueue {
    struct Entry {
        let track: GGMusicTrack
        let link: GGMusicServiceLink
    }

    private let entries: [Entry]
    private(set) var position: Int
    var current: Entry { return self.entries[self.position] }
    var hasPrevious: Bool { return self.position > 0 }
    var hasNext: Bool { return self.position + 1 < self.entries.count }

    init(selected: GGMusicTrack, link: GGMusicServiceLink, playlist: [GGMusicTrack]) {
        let entries = playlist.compactMap { track -> Entry? in
            guard let url = track.externalURL, let item = GGMusicServiceLink(url), item.service == link.service else { return nil }
            return Entry(track: track, link: item)
        }
        if let position = entries.firstIndex(where: { $0.track.id == selected.id }) {
            self.entries = entries
            self.position = position
        } else {
            self.entries = [Entry(track: selected, link: link)]
            self.position = 0
        }
    }

    mutating func move(by offset: Int) -> Bool {
        let (target, overflow) = self.position.addingReportingOverflow(offset)
        guard !overflow, target != self.position, self.entries.indices.contains(target) else { return false }
        self.position = target
        return true
    }
}

final class GGMusicServiceController: ViewController, WKNavigationDelegate, WKUIDelegate {
    private let session: GGMusicSession
    private let context: AccountContext
    private var queue: GGMusicServiceQueue
    private var link: GGMusicServiceLink { return self.queue.current.link }
    private var webView: WKWebView?
    private let notice = UILabel()
    private let findAudioButton = UIButton(type: .system)
    private let previousButton = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)
    private let retryButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var background: Disposable?
    private var isVisible = false
    private var isActive = false
    private var navigation: WKNavigation?
    private var loaded = false
    private var autoplay = true
    private var searchingChannels = false
    private var layout: ContainerViewLayout?

    init(session: GGMusicSession, queue: GGMusicServiceQueue) {
        self.session = session
        let context = session.context
        self.context = context
        self.queue = queue
        let data = context.sharedContext.currentPresentationData.with { $0 }
        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationData: data))
        self.updateSelection()
        self.background = (context.sharedContext.applicationBindings.applicationIsActive |> deliverOnMainQueue).start(next: { [weak self] active in
            guard let self else { return }
            self.isActive = active
            if active {
                self.loadPlayer()
            } else {
                self.cancelChannelSearch()
                self.unload()
            }
        })
    }

    required init(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.displayNodeDidLoad()
        let data = self.context.sharedContext.currentPresentationData.with { $0 }
        let dark = data.theme.overallDarkAppearance
        let style = GGMusicAppearance.current
        self.displayNode.backgroundColor = style.playerBackground(dark: dark)
        self.displayNode.view.tintColor = style.accent(dark: dark)
        self.findAudioButton.setTitle(GGStrings.Music.findAudioInTelegram, for: .normal)
        self.findAudioButton.titleLabel?.adjustsFontSizeToFitWidth = true
        self.findAudioButton.addTarget(self, action: #selector(self.findChannelAudio), for: .touchUpInside)
        self.previousButton.setImage(UIImage(systemName: "backward.end.fill"), for: .normal)
        self.previousButton.accessibilityLabel = GGStrings.Music.previous
        self.previousButton.addTarget(self, action: #selector(self.previousPressed), for: .touchUpInside)
        self.nextButton.setImage(UIImage(systemName: "forward.end.fill"), for: .normal)
        self.nextButton.accessibilityLabel = GGStrings.Music.next
        self.nextButton.addTarget(self, action: #selector(self.nextPressed), for: .touchUpInside)
        for button in [self.previousButton, self.findAudioButton, self.nextButton] { self.displayNode.view.addSubview(button) }
        self.updateSelection()
        self.notice.textColor = data.theme.list.itemSecondaryTextColor
        self.notice.font = UIFont.preferredFont(forTextStyle: .footnote)
        self.notice.numberOfLines = 2
        self.displayNode.view.addSubview(self.notice)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = false
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        self.webView = webView
        self.displayNode.view.addSubview(webView)
        self.retryButton.setTitle(GGStrings.Music.retryPlayback, for: .normal)
        self.retryButton.addTarget(self, action: #selector(self.retryPlayback), for: .touchUpInside)
        self.retryButton.isHidden = true
        self.spinner.hidesWhenStopped = true
        self.displayNode.view.addSubview(self.spinner)
        self.displayNode.view.addSubview(self.retryButton)
        self.resetNotice()
    }

    @objc private func findChannelAudio() {
        guard self.isVisible, self.isActive, !self.searchingChannels else { return }
        let track = self.queue.current.track
        self.unload()
        self.searchingChannels = true
        self.webView?.isHidden = true
        self.spinner.startAnimating()
        self.retryButton.isHidden = true
        self.updateSelection()
        self.session.playServiceAudioFromChannels(track, mayStart: { [weak self] in
            self?.isVisible == true && self?.isActive == true
        }) { [weak self] started in
            guard let self, self.searchingChannels else { return }
            self.searchingChannels = false
            self.spinner.stopAnimating()
            self.updateSelection()
            if started {
                if let navigation = self.navigationController, navigation.topViewController === self {
                    navigation.popViewController(animated: true)
                }
            } else {
                self.loadPlayer()
                if self.loaded {
                    self.notice.text = GGStrings.Music.nativeAudioUnavailable
                    if let layout = self.layout { self.layoutPlayer(layout) }
                }
            }
        }
    }

    private func cancelChannelSearch() {
        guard self.searchingChannels else { return }
        self.searchingChannels = false
        self.session.cancelServiceLookup()
        self.spinner.stopAnimating()
        self.updateSelection()
    }

    @objc private func previousPressed() { self.changeSelection(by: -1) }
    @objc private func nextPressed() { self.changeSelection(by: 1) }

    private func changeSelection(by offset: Int) {
        guard self.queue.move(by: offset) else { return }
        self.cancelChannelSearch()
        self.unload()
        self.autoplay = true
        self.updateSelection()
        self.loadPlayer()
    }

    private func updateSelection() {
        let entry = self.queue.current
        self.title = entry.track.title.isEmpty || entry.track.title == entry.link.original.absoluteString ? entry.link.service.rawValue : entry.track.title
        let hasQueue = self.queue.hasPrevious || self.queue.hasNext
        self.previousButton.isHidden = !hasQueue
        self.nextButton.isHidden = !hasQueue
        self.previousButton.isEnabled = self.queue.hasPrevious
        self.nextButton.isEnabled = self.queue.hasNext
        self.findAudioButton.isHidden = !entry.track.hasServiceAudioMetadata
        self.findAudioButton.isEnabled = !self.searchingChannels
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        self.session.pauseForExternalPlayback()
        self.isVisible = true
        self.loadPlayer()
    }

    @objc private func retryPlayback() {
        self.autoplay = true
        self.loadPlayer()
    }

    private func loadPlayer() {
        guard self.isVisible, self.isActive, !self.loaded, !self.searchingChannels, let webView = self.webView,
              webView.bounds.width > 0, webView.bounds.height > 0 else { return }
        self.loaded = true
        webView.isHidden = false
        self.resetNotice()
        let autoplay = self.autoplay && webView.bounds.width >= 200 && webView.bounds.height >= 200
        self.autoplay = false
        self.retryButton.isHidden = true
        self.spinner.startAnimating()
        if self.link.service == .spotify {
            // Both values are built from the validated Spotify resource kind and ASCII identifier.
            let uri = "spotify:" + self.link.embed.path.split(separator: "/").dropFirst().joined(separator: ":")
            let html = """
            <!doctype html><meta name="viewport" content="width=device-width, initial-scale=1">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' https://open.spotify.com; style-src 'unsafe-inline'; frame-src https://open.spotify.com">
            <style>html,body,#player,iframe{margin:0;width:100%;height:100%;border:0;background:#121212}</style>
            <div id="player"><div id="embed"></div></div>
            <script>
            let ready = false;
            const fallback = setTimeout(() => {
                if (ready) return;
                ready = true;
                const frame = document.createElement('iframe');
                frame.src = '\(self.link.embed.absoluteString)';
                frame.allow = 'autoplay; encrypted-media; fullscreen';
                document.getElementById('player').replaceChildren(frame);
            }, 3000);
            window.onSpotifyIframeApiReady = api => {
                if (ready) return;
                api.createController(document.getElementById('embed'), {
                    uri: '\(uri)', width: window.innerWidth, height: window.innerHeight
                }, controller => {
                    controller.addListener('ready', () => {
                        if (ready) return;
                        ready = true;
                        clearTimeout(fallback);
                        if (\(autoplay ? "true" : "false")) controller.play();
                    });
                });
            };
            </script>
            <script src="https://open.spotify.com/embed/iframe-api/v1" async></script>
            """
            self.navigation = webView.loadHTMLString(html, baseURL: nil)
        } else {
            self.navigation = webView.load(self.link.playbackRequest(bundleIdentifier: Bundle.main.bundleIdentifier, autoplay: autoplay))
        }
        if self.navigation == nil { self.showLoadFailure() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        self.isVisible = false
        self.cancelChannelSearch()
        self.unload()
    }

    private func unload() {
        guard self.loaded else { return }
        self.loaded = false
        self.navigation = nil
        self.webView?.stopLoading()
        self.webView?.loadHTMLString("", baseURL: nil)
        self.spinner.stopAnimating()
    }

    private func showLoadFailure() {
        self.unload()
        self.webView?.isHidden = true
        self.notice.text = GGStrings.Music.serviceLoadFailed
        if let layout = self.layout { self.layoutPlayer(layout) }
        self.retryButton.isHidden = false
    }

    private func resetNotice() {
        switch self.link.service {
        case .spotify: self.notice.text = GGStrings.Music.spotifyPlaybackNotice
        case .apple, .deezer: self.notice.text = GGStrings.Music.servicePreview
        case .soundCloud, .youtube: self.notice.text = GGStrings.Music.serviceOnline
        }
        if let layout = self.layout { self.layoutPlayer(layout) }
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        self.layout = layout
        self.layoutPlayer(layout)
        self.loadPlayer()
    }

    private func layoutPlayer(_ layout: ContainerViewLayout) {
        let top = self.navigationLayout(layout: layout).navigationFrame.maxY
        let width = max(0.0, layout.size.width - layout.intrinsicInsets.left - layout.intrinsicInsets.right)
        let noticeWidth = max(0, width - 60)
        let height = max(20, self.notice.sizeThatFits(CGSize(width: max(1, noticeWidth), height: .greatestFiniteMagnitude)).height)
        self.notice.frame = CGRect(x: layout.intrinsicInsets.left + 16, y: top + 8, width: noticeWidth, height: height)
        let buttonInset: CGFloat = self.previousButton.isHidden ? 16.0 : 54.0
        let buttonsTop = self.notice.frame.maxY
        self.previousButton.frame = CGRect(x: layout.intrinsicInsets.left + 6, y: buttonsTop, width: 44, height: 44)
        self.nextButton.frame = CGRect(x: layout.intrinsicInsets.left + width - 50, y: buttonsTop, width: 44, height: 44)
        self.findAudioButton.frame = CGRect(x: layout.intrinsicInsets.left + buttonInset, y: buttonsTop, width: max(0.0, width - 2 * buttonInset), height: 44.0)
        let hasControls = !self.findAudioButton.isHidden || !self.previousButton.isHidden
        let playerTop = (hasControls ? self.findAudioButton.frame.maxY : buttonsTop) + 4
        let frame = CGRect(x: layout.intrinsicInsets.left, y: playerTop, width: width,
                           height: max(0.0, layout.size.height - playerTop - layout.intrinsicInsets.bottom))
        self.webView?.frame = frame
        self.spinner.center = CGPoint(x: frame.maxX - 20, y: self.notice.frame.midY)
        self.retryButton.frame = CGRect(x: frame.minX, y: frame.midY - 24, width: frame.width, height: 48)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let navigation, navigation === self.navigation else { return }
        self.spinner.stopAnimating()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard let navigation, navigation === self.navigation else { return }
        self.showLoadFailure()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard let navigation, navigation === self.navigation else { return }
        self.showLoadFailure()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if self.loaded { self.showLoadFailure() }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if self.loaded, navigationResponse.isForMainFrame,
           let response = navigationResponse.response as? HTTPURLResponse, response.statusCode >= 400 {
            decisionHandler(.cancel)
            self.showLoadFailure()
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard navigationAction.navigationType != .linkActivated, let url = navigationAction.request.url,
              let targetFrame = navigationAction.targetFrame, self.link.allowsPlayerFrame(url, isMainFrame: targetFrame.isMainFrame) else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        return nil
    }

    deinit { self.background?.dispose(); self.webView?.stopLoading() }
}
