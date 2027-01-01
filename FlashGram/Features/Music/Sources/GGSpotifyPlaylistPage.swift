import Foundation
import UIKit
import WebKit

/// Reads the public playlist screen with WebKit so Spotify can load the rest of its rendered rows.
/// Playback stays off and the web view uses an ephemeral browsing session.
final class GGSpotifyPlaylistPage: NSObject, WKNavigationDelegate {
    struct Row: Decodable, Equatable {
        let position: Int?
        let url: String
        let title: String
        let artist: String
        let image: String
        let duration: String
        let isrc: String?
    }

    struct Page: Decodable, Equatable {
        let total: Int
        let rows: [Row]
        let title: String?
        /// The page is at the end of its list.
        var isEnd: Bool? = nil

        var displayTotal: Int { return max(self.total, self.rows.count) }
        var isComplete: Bool { return self.total > 0 && self.rows.count == self.total }

        /// Spotify counts songs that it no longer shows, too: its data said 119 where the list had 118. At the end of a list
        /// without a gap they are not missing. The page for a phone does not number its rows. Nil while some may still come.
        var withoutHiddenSongs: Page? {
            let hidden = self.total - self.rows.count
            guard self.isEnd == true, (1 ... 5).contains(hidden), hidden * 10 <= self.total,
                  self.rows.allSatisfy({ $0.position == nil }) || self.rows.enumerated().allSatisfy({ $0.element.position == $0.offset }) else { return nil }
            return Page(total: self.rows.count, rows: self.rows, title: self.title)
        }

        func merging(_ previous: Page?, limit: Int) -> Page {
            let previous = previous.flatMap { self.total == 0 || $0.total == 0 || self.total == $0.total ? $0 : nil }
            let total = self.total > 0 ? self.total : previous?.total ?? 0
            let count = total > 0 ? min(total, limit) : limit
            var positioned: [Int: Row] = [:]
            var unpositioned: [Row] = []
            for row in (previous?.rows ?? []) + self.rows {
                guard let path = GGMusicServiceLink(row.url)?.spotifyTrackPath else { continue }
                let url = "https://open.spotify.com" + path
                let prior = row.position.flatMap { positioned[$0] }.flatMap { $0.url == url ? $0 : nil }
                let normalized = Row(position: row.position, url: url,
                                     title: row.title, artist: row.artist, image: row.image,
                                     duration: row.duration.isEmpty ? prior?.duration ?? "" : row.duration,
                                     isrc: GGMusicRecordingMatch.normalizeISRC(row.isrc) ?? prior?.isrc)
                if let position = row.position, (0 ..< count).contains(position) {
                    positioned[position] = normalized
                } else if row.position == nil {
                    unpositioned.append(normalized)
                }
            }
            var rows = positioned.keys.sorted().compactMap { positioned[$0] }
            var known = Set(rows.map(\.url))
            for row in unpositioned where rows.count < count && known.insert(row.url).inserted {
                rows.append(row)
            }
            return Page(total: total, rows: rows, title: self.title ?? previous?.title, isEnd: self.isEnd)
        }
    }

    enum Failure: Error {
        case incomplete
        case tooLarge
    }

    private let browser: WKWebView
    private let browserContainer = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    private let url: URL
    private let embedURL: URL?
    private let maximumTracks: Int
    private var complete: ((Result<Page, Error>) -> Void)?
    private var progress: ((Page) -> Void)?
    private var timeout: DispatchWorkItem?
    private var fallback: DispatchWorkItem?
    private var navigation: WKNavigation?
    private var startedPolling = false
    private var bestPage: Page?
    private var lastProgress = CFAbsoluteTimeGetCurrent()

    init(link: GGMusicServiceLink, maximumTracks: Int) {
        // A single track or episode has no list to load: its embed page carries
        // the item's own title, credits, length and cover.
        self.url = link.isSpotifyItem ? link.embed : link.original
        self.embedURL = link.isSpotifyPlaylist && link.original.path != link.embed.path ? link.embed : nil
        self.maximumTracks = maximumTracks
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.addUserScript(WKUserScript(source: Self.lengthsScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        self.browser = WKWebView(frame: CGRect(x: 0, y: 0, width: 1_250, height: 780), configuration: configuration)
        super.init()
        self.browser.navigationDelegate = self
        self.browserContainer.clipsToBounds = true
        self.browserContainer.alpha = 0.02
        self.browserContainer.isUserInteractionEnabled = false
        self.browserContainer.accessibilityElementsHidden = true
        self.browserContainer.addSubview(self.browser)
    }

    func load(in view: UIView, previous: Page?, progress: @escaping (Page) -> Void, completion: @escaping (Result<Page, Error>) -> Void) {
        view.insertSubview(self.browserContainer, at: 0)
        self.bestPage = previous
        self.lastProgress = CFAbsoluteTimeGetCurrent()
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
        if self.embedURL != nil {
            let fallback = DispatchWorkItem { [weak self] in
                guard let self, self.bestPage == nil else { return }
                self.loadEmbed()
            }
            self.fallback = fallback
            DispatchQueue.main.asyncAfter(deadline: .now() + 7, execute: fallback)
        }
        self.navigation = self.browser.load(URLRequest(url: self.url))
        if self.navigation == nil {
            if self.embedURL != nil {
                self.loadEmbed()
            } else {
                self.finish(.failure(Failure.incomplete))
            }
        }
    }

    private func loadEmbed() {
        guard self.complete != nil, let embedURL = self.embedURL, self.fallback != nil else { return }
        self.fallback?.cancel()
        self.fallback = nil
        self.startedPolling = false
        self.lastProgress = CFAbsoluteTimeGetCurrent()
        self.navigation = self.browser.load(URLRequest(url: embedURL))
        if self.navigation == nil { self.finish(.failure(Failure.incomplete)) }
    }

    func cancel() {
        self.complete = nil
        self.progress = nil
        self.timeout?.cancel()
        self.timeout = nil
        self.fallback?.cancel()
        self.fallback = nil
        self.navigation = nil
        self.browser.stopLoading()
        self.browserContainer.removeFromSuperview()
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

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard let navigation, navigation === self.navigation, !self.startedPolling else { return }
        self.startedPolling = true
        self.poll(navigation)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard let navigation, navigation === self.navigation else { return }
        if self.bestPage?.isComplete != true, self.fallback != nil {
            self.loadEmbed()
        } else {
            self.finish(self.bestPage.map(Result.success) ?? .failure(error))
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        self.finish(self.bestPage.map(Result.success) ?? .failure(Failure.incomplete))
    }

    private func poll(_ navigation: WKNavigation) {
        guard self.complete != nil, navigation === self.navigation else { return }
        self.browser.evaluateJavaScript(Self.snapshotScript) { [weak self, weak navigation] result, _ in
            guard let self, let navigation, self.complete != nil, navigation === self.navigation else { return }
            if let object = result as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: object),
               let current = try? JSONDecoder().decode(Page.self, from: data) {
                if current.total > self.maximumTracks {
                    self.finish(.failure(Failure.tooLarge))
                    return
                }
                let merged = current.merging(self.bestPage, limit: self.maximumTracks)
                if !merged.rows.isEmpty, merged != self.bestPage {
                    if merged.rows.count != self.bestPage?.rows.count || merged.total != self.bestPage?.total {
                        self.lastProgress = CFAbsoluteTimeGetCurrent()
                    }
                    self.bestPage = merged
                    self.progress?(merged)
                }
            }
            if let bestPage = self.bestPage {
                if bestPage.isComplete || bestPage.rows.count == self.maximumTracks {
                    self.finish(.success(bestPage))
                    return
                }
                if CFAbsoluteTimeGetCurrent() - self.lastProgress > 4, let page = bestPage.withoutHiddenSongs {
                    self.progress?(page)
                    self.finish(.success(page))
                    return
                }
                if CFAbsoluteTimeGetCurrent() - self.lastProgress > 8 {
                    if self.fallback != nil {
                        self.loadEmbed()
                    } else {
                        self.finish(.success(bestPage))
                    }
                    return
                }
            } else if self.fallback == nil && CFAbsoluteTimeGetCurrent() - self.lastProgress > 10 {
                self.finish(.failure(Failure.incomplete))
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) { [weak self, weak navigation] in
                if let navigation { self?.poll(navigation) }
            }
        }
    }

    /// The page for a phone, which this one is on a Mac as well, shows no lengths, but its data has them: that of the first
    /// songs comes with the page, the rest as it loads more. They are kept by the song's address.
    private static let lengthsScript = #"""
    (() => {
        const lengths = new Map();
        const learn = (value, depth) => {
            if (!value || typeof value !== 'object' || depth > 14) return;
            if (typeof value.uri === 'string' && /^spotify:(track|episode):[A-Za-z0-9]{22}$/.test(value.uri)) {
                const milliseconds = (value.trackDuration ?? value.duration)?.totalMilliseconds;
                const seconds = value.consumptionExperienceTrait?.duration?.seconds ?? milliseconds / 1000;
                if (Number.isFinite(seconds) && seconds >= 1) lengths.set(value.uri, Math.min(604800, Math.floor(seconds)));
            }
            for (const key in value) learn(value[key], depth + 1);
        };
        Object.defineProperty(window, '__flashGramLengths', { value: { lengths, learn } });
        const load = window.fetch;
        window.fetch = function () {
            const reply = load.apply(this, arguments);
            reply.then(response => {
                if (/json/.test(response.headers.get('content-type') ?? '')) return response.clone().json().then(value => learn(value, 0));
            }).catch(() => {});
            return reply;
        };
    })()
    """#

    private static let snapshotScript = #"""
    (() => {
        const parts = location.pathname.split('/').filter(Boolean);
        const id = parts[parts.length - 1];
        const empty = { total: 0, rows: [] };
        // Until the page has come whole, its last row can still be without a name and its data are missing. The list drops the
        // rows that scroll away, so what is read too early would stay like that.
        if (document.readyState === 'loading') return empty;
        const upgradeCover = value => String(value ?? '')
            .replace(/ab67616d0000(?:4851|1e02)/g, 'ab67616d0000b273')
            .slice(0, 512);
        const bestImage = sources => {
            if (!Array.isArray(sources) || sources.length === 0) return '';
            let best = sources[0];
            for (const entry of sources) {
                if ((entry?.width ?? entry?.maxWidth ?? 0) > (best?.width ?? best?.maxWidth ?? 0)) best = entry;
            }
            return best?.url ?? '';
        };
        if (parts[0] === 'embed') {
            try {
                const entity = JSON.parse(document.getElementById('__NEXT_DATA__').textContent)
                    ?.props?.pageProps?.state?.data?.entity;
                if (typeof entity?.uri !== 'string') return empty;
                const entityMatch = /^spotify:(track|episode|playlist|album):([A-Za-z0-9]{22})$/.exec(entity.uri);
                if (!entityMatch || entityMatch[1] !== parts[1] || entityMatch[2] !== id) return empty;
                const kind = entityMatch[1];
                const entityCover = upgradeCover(bestImage(entity.coverArt?.sources ?? entity.visualIdentity?.image ?? entity.images) || entity.image || '');
                if (Array.isArray(entity.trackList)) {
                    const rows = entity.trackList.slice(0, 10000).flatMap((track, position) => {
                        if (typeof track?.uri !== 'string') return [];
                        const match = /^spotify:(track|episode):([A-Za-z0-9]{22})$/.exec(track.uri);
                        if (!match) return [];
                        const seconds = Number.isFinite(track.duration) ? Math.min(604800, Math.max(0, Math.floor(track.duration / 1000))) : 0;
                        const trackCover = upgradeCover(bestImage(track.coverArt?.sources ?? track.images) || track.imageUrl || track.image || (kind === 'album' ? entityCover : ''));
                        return {
                            position,
                            url: 'https://open.spotify.com/' + match[1] + '/' + match[2],
                            title: String(track.title ?? '').slice(0, 512),
                            artist: String(track.subtitle ?? '').slice(0, 512),
                            image: trackCover,
                            isrc: String(track.externalIds?.isrc ?? track.external_ids?.isrc ?? track.isrc ?? '').slice(0, 32),
                            duration: Math.floor(seconds / 3600) + ':' + Math.floor(seconds / 60) % 60 + ':' + seconds % 60
                        };
                    });
                    const total = Number.isSafeInteger(entity.totalCount) && entity.totalCount >= rows.length ? entity.totalCount : 0;
                    return { total, rows, title: String(entity.name ?? entity.title ?? '').slice(0, 256) };
                }
                // Both episode and track embeds report milliseconds. Store seconds.
                const milliseconds = entity.durationMs ?? entity.duration;
                const seconds = Number.isFinite(milliseconds) ? Math.floor(milliseconds / 1000) : 0;
                const image = entityCover;
                const artist = String(entity.artist?.name ?? entity.artists?.[0]?.name ?? entity.publisher ?? entity.subtitle ?? '').slice(0, 512);
                const title = String(entity.name ?? entity.title ?? '').slice(0, 512);
                return {
                    total: 1,
                    title: title.slice(0, 256),
                    rows: [{
                        position: 0,
                        url: 'https://open.spotify.com/' + kind + '/' + id,
                        title,
                        artist,
                        image,
                        isrc: String(entity.externalIds?.isrc ?? entity.external_ids?.isrc ?? entity.isrc ?? '').slice(0, 32),
                        duration: Math.floor(Math.max(0, Math.min(604800, seconds)) / 3600) + ':' + Math.floor(Math.max(0, Math.min(604800, seconds)) / 60) % 60 + ':' + Math.max(0, Math.min(604800, seconds)) % 60
                    }]
                };
            } catch (_) { return empty; }
        }
        const list = document.querySelector('[data-testid="infinite-scroll-list"]') ??
            document.querySelector('[data-testid="playlist-tracklist"], [data-testid="tracklist"], main [role="grid"][aria-rowcount]');
        if (!list) return empty;
        let total = 0;
        let items = {};
        const known = window.__flashGramLengths;
        try {
            const state = JSON.parse(atob(document.getElementById('initialState').textContent));
            items = state.entities?.items ?? {};
            if (known?.lengths.size === 0) known.learn(items, 0);
            const count = items['spotify:playlist:' + id]?.content?.totalCount;
            if (Number.isSafeInteger(count) && count > 0) total = count;
        } catch (_) {}
        if (total === 0) {
            const count = Number(list.closest('[aria-rowcount]')?.getAttribute('aria-rowcount'));
            if (Number.isSafeInteger(count) && count > 1) total = count - 1;
        }
        // The page tells the length in one way or another: by its own mark, in its data, or as the last clock of the row.
        const clock = /^\d{1,3}:[0-5]\d(?::[0-5]\d)?$/;
        const clockOf = seconds => Math.floor(seconds / 3600) + ':' + Math.floor(seconds / 60) % 60 + ':' + seconds % 60;
        const lengthOf = (row, audioTrack, uri) => {
            const marked = (row.querySelector('[data-testid="track-duration"]')?.textContent || '').trim();
            if (clock.test(marked)) return marked;
            const milliseconds = audioTrack?.trackDuration?.totalMilliseconds ?? audioTrack?.duration?.totalMilliseconds;
            if (Number.isFinite(milliseconds) && milliseconds >= 1000) return clockOf(Math.min(604800, Math.floor(milliseconds / 1000)));
            if (known?.lengths.has(uri)) return clockOf(known.lengths.get(uri));
            const texts = Array.from(row.querySelectorAll('div, span, time'), element => element.childElementCount === 0 ? element.textContent.trim() : '');
            return texts.filter(text => clock.test(text)).pop() ?? '';
        };
        const selector = '[data-testid="tracklist-row"], [data-testid="track-row"], [data-testid^="episode-list-row-"]';
        const nodes = Array.from(list.querySelectorAll(selector)).slice(0, 1000);
        const entries = nodes.flatMap(row => {
            if (row.parentElement?.closest(selector)) return [];
            const link = row.querySelector('a[href*="/track/"], a[href*="/episode/"]');
            if (!link) return [];
            const trackId = /\/track\/([A-Za-z0-9]{22})\/?$/.exec(link.pathname)?.[1];
            const audioTrack = trackId ? items['spotify:track:' + trackId]?.content : null;
            const image = row.querySelector('img');
            const index = row.closest('[data-item-index]')?.getAttribute('data-item-index');
            const aria = row.closest('[aria-rowindex]')?.getAttribute('aria-rowindex');
            const position = index != null && /^\d+$/.test(index) ? Number(index) :
                aria != null && /^\d+$/.test(aria) && Number(aria) >= 2 ? Number(aria) - 2 : null;
            const stateCover = bestImage(audioTrack?.albumOfTrack?.coverArt?.sources ?? audioTrack?.coverArt?.sources);
            return [{
                position,
                url: link.href,
                title: (link.textContent || '').trim().slice(0, 512),
                artist: Array.from(row.querySelectorAll('a[href*="/artist/"], a[href*="/show/"]'), artist => artist.textContent.trim()).join(', ').slice(0, 512),
                image: upgradeCover(stateCover || image?.currentSrc || image?.src || ''),
                isrc: String(audioTrack?.externalIds?.isrc ?? audioTrack?.external_ids?.isrc ?? audioTrack?.isrc ?? '').slice(0, 32),
                duration: lengthOf(row, audioTrack, link.pathname.replace(/^.*\/(track|episode)\/([A-Za-z0-9]{22})\/?$/, 'spotify:$1:$2'))
            }];
        });
        let isEnd = false;
        if (total <= 0 || entries.length < total) {
            let scrolled = false;
            for (let element = list; element && element !== document.body; element = element.parentElement) {
                if (element.clientHeight > 0 && element.scrollHeight - element.clientHeight - element.scrollTop > 2 &&
                    /auto|scroll/.test(getComputedStyle(element).overflowY)) {
                    element.scrollTop += Math.max(120, element.clientHeight * 0.75);
                    scrolled = true;
                    break;
                }
            }
            if (!scrolled) {
                const before = window.scrollY;
                window.scrollBy(0, Math.max(120, window.innerHeight * 0.75));
                isEnd = window.scrollY === before;
            }
        }
        const title = document.querySelector('h1')?.textContent?.trim().slice(0, 256) || null;
        return { total, rows: entries, title, isEnd };
    })()
    """#
}
