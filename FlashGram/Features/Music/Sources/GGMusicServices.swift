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

    var youtubePlaylistID: String? {
        guard self.service == .youtube, self.embed.path == "/embed/videoseries" else { return nil }
        return URLComponents(url: self.embed, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "list" })?.value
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
            func valid(_ value: String) -> Bool { return value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") } }
            if let video, video.count == 11, valid(video) {
                components = URLComponents(string: "https://www.youtube.com/embed/\(video)")!
            } else if let playlist, playlist.count <= 128, playlist.count >= 10, valid(playlist) {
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
        let id: String
        let title: String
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
            return Entry(id: track.id, title: track.title, link: item)
        }
        if let position = entries.firstIndex(where: { $0.id == selected.id }) {
            self.entries = entries
            self.position = position
        } else {
            self.entries = [Entry(id: selected.id, title: selected.title, link: link)]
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

final class GGMusicServiceController: ViewController, WKNavigationDelegate {
    private let session: GGMusicSession
    private let context: AccountContext
    private var queue: GGMusicServiceQueue
    private var link: GGMusicServiceLink { return self.queue.current.link }
    private var webView: WKWebView?
    private let notice = UILabel()
    private let serviceButton = UIButton(type: .system)
    private let previousButton = UIButton(type: .system)
    private let nextButton = UIButton(type: .system)
    private let retryButton = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var background: Disposable?
    private var isVisible = false
    private var isActive = false
    private var navigation: WKNavigation?
    private var loaded = false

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
            if active { self.loadPlayer() } else { self.unload() }
        })
    }

    required init(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.displayNodeDidLoad()
        let data = self.context.sharedContext.currentPresentationData.with { $0 }
        self.displayNode.backgroundColor = data.theme.list.plainBackgroundColor
        switch self.link.service {
        case .spotify:
            self.notice.text = GGStrings.Music.spotifyPlaybackNotice
            self.serviceButton.setTitle(GGStrings.Music.openSpotify, for: .normal)
        case .apple, .deezer:
            self.notice.text = GGStrings.Music.servicePreview
        case .soundCloud:
            self.notice.text = GGStrings.Music.serviceOnline
        case .youtube:
            self.notice.text = GGStrings.Music.serviceOnline
            self.serviceButton.setTitle(GGStrings.Music.openYouTubeMusic, for: .normal)
        }
        if self.serviceButton.currentTitle == nil {
            self.serviceButton.setTitle(GGStrings.Music.openService(service: self.link.service.rawValue), for: .normal)
        }
        self.serviceButton.addTarget(self, action: #selector(self.openOriginalLink), for: .touchUpInside)
        self.previousButton.setImage(UIImage(systemName: "backward.end.fill"), for: .normal)
        self.previousButton.accessibilityLabel = GGStrings.Music.previous
        self.previousButton.addTarget(self, action: #selector(self.previousPressed), for: .touchUpInside)
        self.nextButton.setImage(UIImage(systemName: "forward.end.fill"), for: .normal)
        self.nextButton.accessibilityLabel = GGStrings.Music.next
        self.nextButton.addTarget(self, action: #selector(self.nextPressed), for: .touchUpInside)
        for button in [self.previousButton, self.serviceButton, self.nextButton] { self.displayNode.view.addSubview(button) }
        self.updateSelection()
        self.notice.textColor = data.theme.list.itemSecondaryTextColor
        self.notice.font = UIFont.preferredFont(forTextStyle: .footnote)
        self.notice.numberOfLines = 0
        self.displayNode.view.addSubview(self.notice)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        self.webView = webView
        self.displayNode.view.addSubview(webView)
        self.retryButton.setTitle(GGStrings.Music.retryPlayback, for: .normal)
        self.retryButton.addTarget(self, action: #selector(self.loadPlayer), for: .touchUpInside)
        self.retryButton.isHidden = true
        self.spinner.hidesWhenStopped = true
        self.displayNode.view.addSubview(self.spinner)
        self.displayNode.view.addSubview(self.retryButton)
    }

    @objc private func openOriginalLink() {
        self.context.sharedContext.applicationBindings.openUrl(self.link.original.absoluteString)
    }

    @objc private func previousPressed() { self.changeSelection(by: -1) }
    @objc private func nextPressed() { self.changeSelection(by: 1) }

    private func changeSelection(by offset: Int) {
        guard self.queue.move(by: offset) else { return }
        self.unload()
        self.updateSelection()
        self.loadPlayer()
    }

    private func updateSelection() {
        let entry = self.queue.current
        self.title = entry.title.isEmpty || entry.title == entry.link.original.absoluteString ? entry.link.service.rawValue : entry.title
        let hasQueue = self.queue.hasPrevious || self.queue.hasNext
        self.previousButton.isHidden = !hasQueue
        self.nextButton.isHidden = !hasQueue
        self.previousButton.isEnabled = self.queue.hasPrevious
        self.nextButton.isEnabled = self.queue.hasNext
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        self.session.pauseForExternalPlayback()
        self.isVisible = true
        self.loadPlayer()
    }

    @objc private func loadPlayer() {
        guard self.isVisible, self.isActive, !self.loaded, let webView = self.webView else { return }
        self.loaded = true
        self.retryButton.isHidden = true
        self.spinner.startAnimating()
        if self.link.service == .spotify {
            // The embed URL is assembled from a fixed host, an allowed kind and an ASCII ID.
            let html = """
            <!doctype html><meta name="viewport" content="width=device-width, initial-scale=1">
            <style>html,body,iframe{margin:0;width:100%;height:100%;border:0;background:#121212}</style>
            <iframe src="\(self.link.embed.absoluteString)" allow="autoplay; clipboard-write; encrypted-media; fullscreen; picture-in-picture"></iframe>
            """
            self.navigation = webView.loadHTMLString(html, baseURL: nil)
        } else {
            var request = URLRequest(url: self.link.embed)
            if self.link.service == .youtube, let bundleId = Bundle.main.bundleIdentifier {
                request.setValue("https://\(bundleId.lowercased())", forHTTPHeaderField: "Referer")
            }
            self.navigation = webView.load(request)
        }
        if self.navigation == nil { self.showLoadFailure() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        self.isVisible = false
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
        self.navigation = nil
        self.loaded = false
        self.spinner.stopAnimating()
        self.retryButton.isHidden = false
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        let top = self.navigationLayout(layout: layout).navigationFrame.maxY
        let width = max(0.0, layout.size.width - layout.intrinsicInsets.left - layout.intrinsicInsets.right)
        let height = self.notice.sizeThatFits(CGSize(width: max(1.0, width - 32.0), height: .greatestFiniteMagnitude)).height
        self.notice.frame = CGRect(x: layout.intrinsicInsets.left + 16.0, y: top + 12.0, width: max(0.0, width - 32.0), height: height)
        let buttonInset: CGFloat = self.previousButton.isHidden ? 16.0 : 54.0
        let buttonsTop = self.notice.frame.maxY
        self.previousButton.frame = CGRect(x: layout.intrinsicInsets.left + 6, y: buttonsTop, width: 44, height: 44)
        self.nextButton.frame = CGRect(x: layout.intrinsicInsets.left + width - 50, y: buttonsTop, width: 44, height: 44)
        self.serviceButton.frame = CGRect(x: layout.intrinsicInsets.left + buttonInset, y: buttonsTop, width: max(0.0, width - 2 * buttonInset), height: 44.0)
        let playerTop = self.serviceButton.frame.maxY + 4.0
        let frame = CGRect(x: layout.intrinsicInsets.left, y: playerTop, width: width,
                           height: max(0.0, layout.size.height - playerTop - layout.intrinsicInsets.bottom))
        self.webView?.frame = frame
        self.spinner.center = CGPoint(x: frame.midX, y: frame.midY)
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

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // Provider subframes load normally. Never automatically open apps, unknown schemes or an
        // external top-level destination from the embed; the user can use the original service link.
        guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        if url.scheme == "about" { decisionHandler(.allow); return }
        guard url.scheme == "https" else { decisionHandler(.cancel); return }
        if navigationAction.targetFrame?.isMainFrame == true {
            guard url.host == self.link.embed.host else { decisionHandler(.cancel); return }
        }
        decisionHandler(.allow)
    }

    deinit { self.background?.dispose(); self.webView?.stopLoading() }
}
