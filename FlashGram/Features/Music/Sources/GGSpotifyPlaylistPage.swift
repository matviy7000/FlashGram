import Foundation
import WebKit

/// Reads the public playlist screen with WebKit so Spotify can load the rest of its rendered rows.
/// Playback stays off and the web view uses an ephemeral browsing session.
final class GGSpotifyPlaylistPage: NSObject, WKNavigationDelegate {
    struct Row: Codable {
        let position: Int
        let url: String
        let title: String
        let artist: String
        let image: String
        let duration: String
    }

    struct Page: Codable {
        let total: Int
        let loaded: Int
        let rows: [Row]
        let title: String?

        func merging(_ previous: Page?) -> Page {
            var matches: [Int: Row] = [:]
            if let previous, previous.total == self.total {
                for row in previous.rows { matches[row.position] = row }
            }
            for row in self.rows where (0 ..< self.total).contains(row.position) {
                guard let link = GGMusicServiceLink(row.url), link.service == .spotify,
                      let kind = link.embed.path.split(separator: "/").dropFirst().first,
                      kind == "track" || kind == "episode" else { continue }
                matches[row.position] = row
            }
            let rows = matches.values.sorted { $0.position < $1.position }
            return Page(total: self.total, loaded: rows.count, rows: rows, title: self.title ?? previous?.title)
        }
    }

    enum Failure: Error {
        case incomplete
        case tooLarge
    }

    private let browser: WKWebView
    private let url: URL
    private let maximumTracks: Int
    private var complete: ((Result<Page, Error>) -> Void)?
    private var progress: ((Int, Int) -> Void)?
    private var timeout: DispatchWorkItem?
    private var startedPolling = false
    private var bestPage: Page?
    private var lastProgress = CFAbsoluteTimeGetCurrent()

    init(url: URL, maximumTracks: Int) {
        self.url = url
        self.maximumTracks = maximumTracks
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        self.browser = WKWebView(frame: CGRect(x: 0, y: 0, width: 1_250, height: 780), configuration: configuration)
        super.init()
        self.browser.navigationDelegate = self
    }

    func load(progress: @escaping (Int, Int) -> Void, completion: @escaping (Result<Page, Error>) -> Void) {
        self.progress = progress
        self.complete = completion
        let timeout = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if let page = self.bestPage {
                self.finish(.success(page))
            } else {
                self.finish(.failure(Failure.incomplete))
            }
        }
        self.timeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 45, execute: timeout)
        self.browser.load(URLRequest(url: self.url))
    }

    func cancel() {
        self.complete = nil
        self.progress = nil
        self.timeout?.cancel()
        self.timeout = nil
        self.browser.stopLoading()
    }

    private func finish(_ result: Result<Page, Error>) {
        let completion = self.complete
        self.cancel()
        completion?(result)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url, url.scheme == "https", url.host == "open.spotify.com",
              url.path.split(separator: "/").suffix(2).elementsEqual(self.url.path.split(separator: "/").suffix(2)) else {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !self.startedPolling else { return }
        self.startedPolling = true
        self.poll()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.finish(.failure(error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        self.finish(.failure(Failure.incomplete))
    }

    private func poll() {
        guard self.complete != nil else { return }
        self.browser.evaluateJavaScript(Self.snapshotScript) { [weak self] result, error in
            guard let self, self.complete != nil else { return }
            if let error {
                self.finish(self.bestPage.map(Result.success) ?? .failure(error))
                return
            }
            guard let object = result as? [String: Any], let total = object["total"] as? Int, let loaded = object["loaded"] as? Int else {
                self.finish(.failure(Failure.incomplete))
                return
            }
            if total > self.maximumTracks {
                self.finish(.failure(Failure.tooLarge))
                return
            }
            if total > 0, loaded > 0 {
                do {
                    let data = try JSONSerialization.data(withJSONObject: object)
                    let current = try JSONDecoder().decode(Page.self, from: data)
                    let merged = current.merging(self.bestPage)
                    if merged.loaded > 0 {
                        if merged.loaded > (self.bestPage?.loaded ?? 0) || merged.total != self.bestPage?.total {
                            self.lastProgress = CFAbsoluteTimeGetCurrent()
                        }
                        self.bestPage = merged
                    }
                } catch {
                    self.finish(.failure(error))
                    return
                }
            }
            self.progress?(self.bestPage?.loaded ?? 0, total)
            if let bestPage = self.bestPage, bestPage.loaded >= bestPage.total || CFAbsoluteTimeGetCurrent() - self.lastProgress > 8 {
                self.finish(.success(bestPage))
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) { [weak self] in self?.poll() }
        }
    }

    private static let snapshotScript = #"""
    (() => {
        const list = document.querySelector('[data-testid="infinite-scroll-list"]');
        const empty = { total: 0, loaded: 0, rows: [] };
        if (!list) return empty;
        let total = 0;
        try {
            const parts = location.pathname.split('/').filter(Boolean);
            const id = parts[parts.length - 1];
            const state = JSON.parse(atob(document.getElementById('initialState').textContent));
            total = state.entities.items['spotify:playlist:' + id].content.totalCount;
        } catch (_) {}
        const slots = Array.from(list.children);
        const entries = slots.flatMap((slot, offset) => {
            const row = slot.querySelector('[data-testid="track-row"], [data-testid^="episode-list-row-"]') ??
                (slot.matches('[data-testid="track-row"], [data-testid^="episode-list-row-"]') ? slot : null);
            if (!row) return [];
            const link = row.querySelector('a[href*="/track/"], a[href*="/episode/"]');
            if (!link) return [];
            const image = row.querySelector('img');
            const index = slot.getAttribute('data-item-index') ?? row.getAttribute('data-item-index');
            const position = index !== null && /^\d+$/.test(index) ? Number(index) : offset;
            return [{
                position,
                url: link.href,
                title: (link.textContent || '').trim().slice(0, 512),
                artist: Array.from(row.querySelectorAll('a[href*="/artist/"], a[href*="/show/"]'), artist => artist.textContent.trim()).join(', ').slice(0, 512),
                image: (image?.currentSrc || image?.src || ''),
                duration: (row.querySelector('[data-testid="track-duration"]')?.textContent || '').trim()
            }];
        });
        if (total <= 0 || entries.length < total) {
            window.scrollBy(0, Math.max(450, window.innerHeight * 0.9));
            for (const element of [list, list.parentElement, list.parentElement?.parentElement].filter(Boolean)) {
                if (element.scrollHeight > element.clientHeight + 250 && /auto|scroll/.test(getComputedStyle(element).overflowY)) {
                    element.scrollTop += Math.max(450, element.clientHeight * 0.9);
                }
            }
        }
        const title = document.querySelector('h1')?.textContent?.trim().slice(0, 256) || null;
        return { total, loaded: entries.length, rows: entries, title };
    })()
    """#
}
