import Foundation
import UIKit
import CarPlay
import GGCore
import GGAppearanceSettings
import SwiftSignalKit
import AccountContext
import TelegramCore
import Intents

/// The phone's root tab owns the session. A connected CarPlay scene can use
/// that same session without creating a second player or exposing other accounts.
@MainActor
enum GGMusicCarPlayBridge {
    static let didChange = Notification.Name("GGMusicCarPlaySessionDidChange")
    private(set) static weak var session: GGMusicSession?

    static func attach(_ session: GGMusicSession) {
        assert(Thread.isMainThread)
        self.session = session
        NotificationCenter.default.post(name: self.didChange, object: nil)
    }

    static func accountRemoved(id: Int64) {
        assert(Thread.isMainThread)
        guard self.session?.context.account.id.int64 == id else { return }
        self.session = nil
        NotificationCenter.default.post(name: self.didChange, object: nil)
    }
}

@objc(GGMusicCarPlaySceneDelegate)
public final class GGMusicCarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private enum Route {
        case library(downloadedOnly: Bool, page: Int, shortcuts: Bool)
        case playlist(id: String, downloadedOnly: Bool, page: Int)
        case themes(page: Int)
    }

    private final class ListState {
        weak var template: CPListTemplate?
        var route: Route

        init(template: CPListTemplate, route: Route) {
            self.template = template
            self.route = route
        }
    }

    private var interfaceController: CPInterfaceController?
    private var session: GGMusicSession?
    private var accountLocked = true
    private var lists: [ListState] = []
    private var sessionObserver: NSObjectProtocol?
    private let sessionChanges = MetaDisposable()
    private let lockChanges = MetaDisposable()
    private let themeChanges = MetaDisposable()
    private var lastRowsRevision: Int?
    private var playbackRequest = UUID()

    public func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene, didConnect interfaceController: CPInterfaceController) {
        self.interfaceController = interfaceController
        self.sessionObserver = NotificationCenter.default.addObserver(forName: GGMusicCarPlayBridge.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.bindSession() }
        }
        self.themeChanges.set((combineLatest(GGMusicAppearance.style.signal, GGMusicAppearance.followsFlash.signal, GGAppearanceSnapshot.signal)
        |> deliverOnMainQueue).start(next: { [weak self] _, _, _ in
            self?.refreshLists()
        }))

        let root: CPTemplate
        if CPTabBarTemplate.maximumTabCount >= 3 {
            let library = self.makeList(title: GGStrings.Music.playlists, route: .library(downloadedOnly: false, page: 0, shortcuts: false))
            library.tabTitle = GGStrings.Music.playlists
            library.tabImage = UIImage(systemName: "music.note.list")
            let downloads = self.makeList(title: GGStrings.Music.carPlayDownloads, route: .library(downloadedOnly: true, page: 0, shortcuts: false))
            downloads.tabTitle = GGStrings.Music.carPlayDownloads
            downloads.tabImage = UIImage(systemName: "arrow.down.circle")
            let themes = self.makeList(title: GGStrings.Music.carPlayThemes, route: .themes(page: 0))
            themes.tabTitle = GGStrings.Music.carPlayThemes
            themes.tabImage = UIImage(systemName: "paintpalette")
            root = CPTabBarTemplate(templates: [library, downloads, themes])
        } else {
            root = self.makeList(title: GGStrings.Music.playlists, route: .library(downloadedOnly: false, page: 0, shortcuts: true))
        }
        interfaceController.setRootTemplate(root, animated: false, completion: nil)
        self.bindSession()
    }

    public func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene, didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        self.playbackRequest = UUID()
        self.interfaceController = nil
        self.session = nil
        self.accountLocked = true
        self.lists.removeAll()
        self.sessionChanges.set(nil)
        self.lockChanges.set(nil)
        self.themeChanges.set(nil)
        if let observer = self.sessionObserver {
            NotificationCenter.default.removeObserver(observer)
            self.sessionObserver = nil
        }
    }

    private func bindSession() {
        let newSession = GGMusicCarPlayBridge.session
        guard self.session !== newSession else {
            self.refreshLists()
            return
        }
        self.playbackRequest = UUID()
        self.sessionChanges.set(nil)
        self.lockChanges.set(nil)
        self.session = newSession
        self.lastRowsRevision = nil
        self.accountLocked = true
        self.refreshLists()

        guard let session = newSession else { return }
        self.sessionChanges.set((session.changes |> deliverOnMainQueue).start(next: { [weak self, weak session] _ in
            guard let self, let session, self.session === session, self.lastRowsRevision != session.rowsRevision else { return }
            self.lastRowsRevision = session.rowsRevision
            self.refreshLists()
        }))
        // Device screen lock is compatible with playing music. The app's own
        // passcode lock still protects its playlist names and tracks.
        self.lockChanges.set((session.context.sharedContext.appLockContext.isPasscodeLocked
        |> deliverOnMainQueue).start(next: { [weak self, weak session] locked in
            guard let self, let session, self.session === session else { return }
            if locked { self.playbackRequest = UUID() }
            self.accountLocked = locked
            self.refreshLists()
        }))
    }

    private func makeList(title: String, route: Route) -> CPListTemplate {
        let template = CPListTemplate(title: title, sections: [])
        let state = ListState(template: template, route: route)
        self.lists.append(state)
        self.render(state)
        return template
    }

    private func refreshLists() {
        self.lists.removeAll { $0.template == nil }
        for state in self.lists { self.render(state) }
    }

    private func render(_ state: ListState) {
        guard let template = state.template else { return }
        let items: [CPListItem]
        switch state.route {
        case let .themes(page):
            items = self.themeItems(state: state, page: page)
        case let .library(downloadedOnly, page, shortcuts):
            if let session = self.session, !self.accountLocked {
                items = self.libraryItems(session: session, state: state, downloadedOnly: downloadedOnly, page: page, shortcuts: shortcuts)
            } else {
                items = [self.message(self.session == nil ? GGStrings.Music.carPlayAccountUnavailable : GGStrings.Music.carPlayLocked)]
            }
        case let .playlist(id, downloadedOnly, page):
            if let session = self.session, !self.accountLocked,
               let playlist = session.playlists.first(where: { $0.id == id }) {
                items = self.playlistItems(session: session, playlist: playlist, state: state, downloadedOnly: downloadedOnly, page: page)
            } else {
                items = [self.message(self.accountLocked ? GGStrings.Music.carPlayLocked : GGStrings.Music.unavailable)]
            }
        }
        template.updateSections([CPListSection(items: items)])
    }

    private func libraryItems(session: GGMusicSession, state: ListState, downloadedOnly: Bool, page: Int, shortcuts: Bool) -> [CPListItem] {
        let playlists = downloadedOnly ? session.playlists.filter { playlist in
            playlist.tracks.contains { GGMusicLibrary.isOffline($0, context: session.context) }
        } : session.playlists
        var leading: [CPListItem] = []
        if !downloadedOnly {
            leading.append(self.action(GGStrings.Music.nowPlaying, symbol: "play.circle.fill") { [weak self] in self?.showNowPlaying() })
        }
        if shortcuts {
            leading.append(self.action(GGStrings.Music.carPlayDownloads, symbol: "arrow.down.circle") { [weak self] in
                guard let self else { return }
                self.push(self.makeList(title: GGStrings.Music.carPlayDownloads, route: .library(downloadedOnly: true, page: 0, shortcuts: false)))
            })
            leading.append(self.action(GGStrings.Music.carPlayThemes, symbol: "paintpalette") { [weak self] in
                guard let self else { return }
                self.push(self.makeList(title: GGStrings.Music.carPlayThemes, route: .themes(page: 0)))
            })
        }
        if playlists.isEmpty {
            return Array((leading + [self.message(downloadedOnly ? GGStrings.Music.carPlayOfflineEmpty : GGStrings.Music.emptyLibrary)]).prefix(max(1, CPListTemplate.maximumItemCount)))
        }
        return self.pageItems(playlists, page: page, leading: leading, state: state, route: { .library(downloadedOnly: downloadedOnly, page: $0, shortcuts: shortcuts) }) { playlist in
            let offlineCount = playlist.tracks.filter { GGMusicLibrary.isOffline($0, context: session.context) }.count
            let count = downloadedOnly ? offlineCount : playlist.tracks.count
            let detail = GGStrings.Music.trackCount(count: count) + (offlineCount > 0 ? " · " + GGStrings.Music.carPlayDownloadedCount(count: offlineCount) : "")
            return self.action(playlist.title, detail: detail, symbol: "music.note.list") { [weak self, weak session] in
                guard let self, let session, self.session === session, !self.accountLocked,
                      let latest = session.playlists.first(where: { $0.id == playlist.id }) else { return }
                self.push(self.makeList(title: latest.title, route: .playlist(id: latest.id, downloadedOnly: downloadedOnly, page: 0)))
            }
        }
    }

    private func playlistItems(session: GGMusicSession, playlist: GGMusicPlaylist, state: ListState, downloadedOnly: Bool, page: Int) -> [CPListItem] {
        let localOnly = downloadedOnly
        let tracks = localOnly ? playlist.tracks.filter { GGMusicLibrary.isOffline($0, context: session.context) } : playlist.tracks
        guard !tracks.isEmpty else {
            return [self.message(localOnly ? GGStrings.Music.carPlayOfflineEmpty : GGStrings.Music.emptyPlaylist)]
        }
        let playAll = self.action(GGStrings.Music.play, symbol: "play.fill") { [weak self, weak session] in
            guard let self, let session else { return }
            self.playPlaylist(playlist.id, session: session, downloadedOnly: downloadedOnly, shuffled: false)
        }
        let shuffle = self.action(GGStrings.Music.shuffle, symbol: "shuffle") { [weak self, weak session] in
            guard let self, let session else { return }
            self.playPlaylist(playlist.id, session: session, downloadedOnly: downloadedOnly, shuffled: true)
        }
        return self.pageItems(tracks, page: page, leading: [playAll, shuffle], state: state, route: { .playlist(id: playlist.id, downloadedOnly: downloadedOnly, page: $0) }) { track in
            let downloaded = GGMusicLibrary.isOffline(track, context: session.context)
            let detail = [track.performer, downloaded ? GGStrings.Music.offlineLabel : ""].filter { !$0.isEmpty }.joined(separator: " · ")
            return self.action(track.title, detail: detail.isEmpty ? nil : detail, symbol: downloaded ? "arrow.down.circle.fill" : "music.note") { [weak self, weak session] in
                guard let self, let session else { return }
                self.playTrack(track.id, playlistID: playlist.id, session: session, downloadedOnly: downloadedOnly)
            }
        }
    }

    private func themeItems(state: ListState, page: Int) -> [CPListItem] {
        let follows = GGMusicAppearance.followsFlash.value
        let selected = GGMusicAppearance.style.value
        let follow = self.action(GGStrings.Music.followFlashTheme, symbol: follows ? "checkmark.circle.fill" : "bolt.circle") {
            GGMusicAppearance.followsFlash.set(true)
        }
        return self.pageItems(Array(GGMusicThemeStyle.allCases), page: page, leading: [follow], state: state, route: { .themes(page: $0) }) { style in
            self.action(style.title, symbol: !follows && selected == style ? "checkmark.circle.fill" : style.symbol,
                        style: style) { GGMusicAppearance.selectStyle(style) }
        }
    }

    /// CarPlay imposes a runtime item limit depending on the vehicle. Change pages
    /// within the list instead of building nested screens or dropping long playlists.
    private func pageItems<Value>(_ values: [Value], page: Int, leading: [CPListItem], state: ListState,
                                  route: (Int) -> Route, makeItem: (Value) -> CPListItem) -> [CPListItem] {
        let limit = max(1, CPListTemplate.maximumItemCount)
        let leading = Array(leading.prefix(max(0, limit - 1)))
        let available = limit - leading.count
        if values.count <= available {
            return leading + values.map(makeItem)
        }
        let pageSize = max(1, available - 2)
        let lastPage = max(0, (values.count - 1) / pageSize)
        let currentPage = min(max(0, page), lastPage)
        let start = currentPage * pageSize
        var result = leading + values[start..<min(values.count, start + pageSize)].map(makeItem)
        if currentPage > 0, result.count < limit {
            let previous = route(currentPage - 1)
            result.append(self.action(GGStrings.Music.carPlayPreviousPage, symbol: "chevron.left") { [weak self, weak state] in
                guard let self, let state else { return }
                state.route = previous
                self.render(state)
            })
        }
        if currentPage < lastPage, result.count < limit {
            let next = route(currentPage + 1)
            result.append(self.action(GGStrings.Music.carPlayNextPage, symbol: "chevron.right") { [weak self, weak state] in
                guard let self, let state else { return }
                state.route = next
                self.render(state)
            })
        }
        return result
    }

    private func playPlaylist(_ id: String, session: GGMusicSession, downloadedOnly: Bool, shuffled: Bool) {
        guard self.session === session, !self.accountLocked,
              let playlist = session.playlists.first(where: { $0.id == id }) else { return }
        guard let track = session.firstCarTrack(in: playlist, downloadedOnly: downloadedOnly, shuffled: shuffled) else { return }
        self.playTrack(track.id, playlistID: id, session: session, downloadedOnly: downloadedOnly, shuffled: shuffled)
    }

    private func playTrack(_ id: String, playlistID: String, session: GGMusicSession, downloadedOnly: Bool, shuffled: Bool = false) {
        guard self.session === session, !self.accountLocked,
              let playlist = session.playlists.first(where: { $0.id == playlistID }),
              let track = playlist.tracks.first(where: { $0.id == id }) else { return }
        self.playbackRequest = UUID()
        let request = self.playbackRequest
        if track.externalURL == nil {
            if session.playCarPlayTrack(id: id, playlistID: playlistID, downloadedOnly: downloadedOnly, shuffled: shuffled) {
                self.showNowPlaying()
            } else {
                self.showPlaybackError()
            }
        } else if !downloadedOnly {
            // The same recording lookup used on the phone; never open web pages on
            // a vehicle display. A new selection or disconnection cancels this intent.
            let mayStart = { [weak self, weak session] in
                guard let self, let session else { return false }
                return self.session === session && !self.accountLocked && self.interfaceController != nil && self.playbackRequest == request
            }
            session.playRecording(track, mayStart: mayStart) { [weak self] started in
                guard let self, mayStart() else { return }
                if started { self.showNowPlaying() } else { self.showPlaybackError() }
            }
        } else {
            self.showPlaybackError()
        }
    }

    private func showNowPlaying() {
        guard let interfaceController = self.interfaceController,
              interfaceController.topTemplate !== CPNowPlayingTemplate.shared else { return }
        self.push(CPNowPlayingTemplate.shared)
    }

    private func showPlaybackError() {
        let button = CPAlertAction(title: GGStrings.Music.ok, style: .default) { [weak self] _ in
            self?.interfaceController?.dismissTemplate(animated: true, completion: nil)
        }
        let alert = CPAlertTemplate(titleVariants: [GGStrings.Music.networkAudioUnavailable], actions: [button])
        self.interfaceController?.presentTemplate(alert, animated: true, completion: nil)
    }

    private func push(_ template: CPTemplate) {
        self.interfaceController?.pushTemplate(template, animated: true, completion: nil)
    }

    private func message(_ text: String) -> CPListItem {
        let item = CPListItem(text: text, detailText: nil)
        item.isEnabled = false
        return item
    }

    private func action(_ title: String, detail: String? = nil, symbol: String, style: GGMusicThemeStyle? = nil, perform: @escaping () -> Void) -> CPListItem {
        let style = style ?? GGMusicAppearance.current
        var image: UIImage?
        if let glyph = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 25, weight: .semibold)) {
            let asset = UIImageAsset()
            let dark = UITraitCollection(userInterfaceStyle: .dark)
            let light = UITraitCollection(userInterfaceStyle: .light)
            asset.register(glyph.withTintColor(style.accent(dark: true), renderingMode: .alwaysOriginal), with: dark)
            asset.register(glyph.withTintColor(style.accent(dark: false), renderingMode: .alwaysOriginal), with: light)
            image = asset.image(with: dark)
        }
        let item = CPListItem(text: title, detailText: detail, image: image)
        item.handler = { _, completion in
            perform()
            completion()
        }
        return item
    }
}

/// SiriKit's audio intent uses the same currently authorized music library.
public final class GGMusicPlayMediaIntentHandler: NSObject, INPlayMediaIntentHandling {
    public override init() {
        super.init()
    }

    public func handle(intent: INPlayMediaIntent, completion: @escaping @Sendable (INPlayMediaIntentResponse) -> Void) {
        let item = intent.mediaItems?.first
        let itemID = item?.identifier
        let containerID = intent.mediaContainer?.identifier
        let query = item?.title ?? intent.mediaContainer?.title ?? intent.mediaSearch?.mediaName
        let shuffled = intent.playShuffled == true
        DispatchQueue.main.async {
            guard let session = GGMusicCarPlayBridge.session else {
                completion(INPlayMediaIntentResponse(code: .failureRequiringAppLaunch, userActivity: nil))
                return
            }
            let _ = (session.context.sharedContext.appLockContext.isPasscodeLocked
            |> take(1)
            |> deliverOnMainQueue).startStandalone(next: { locked in
                guard !locked, GGMusicCarPlayBridge.session === session else {
                    completion(INPlayMediaIntentResponse(code: .failureRestrictedContent, userActivity: nil))
                    return
                }
                if query == nil && itemID == nil && containerID == nil, session.playerState != nil {
                    session.control(.playback(.play))
                    completion(INPlayMediaIntentResponse(code: .success, userActivity: nil))
                    return
                }
                let playlistMatch = session.playlists.first { playlist in
                    playlist.id == containerID ||
                    playlist.id == itemID ||
                    query.map { playlist.title.localizedCaseInsensitiveCompare($0) == .orderedSame } == true
                }
                let selected: (GGMusicPlaylist, GGMusicTrack)?
                if let playlist = playlistMatch {
                    let track = session.firstCarTrack(in: playlist, preferredID: itemID, shuffled: shuffled)
                    selected = track.map { (playlist, $0) }
                } else {
                    selected = session.playlists.lazy.compactMap { playlist in
                        playlist.tracks.first(where: { track in
                            track.id == itemID || query.map { track.title.localizedCaseInsensitiveCompare($0) == .orderedSame } == true
                        }).map { (playlist, $0) }
                    }.first
                }
                guard let (playlist, track) = selected else {
                    completion(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
                    return
                }
                if track.externalURL == nil {
                    let started = session.playCarPlayTrack(id: track.id, playlistID: playlist.id, downloadedOnly: false, shuffled: shuffled)
                    completion(INPlayMediaIntentResponse(code: started ? .success : .failure, userActivity: nil))
                } else {
                    // Do not leave Siri waiting on a lookup that a different user
                    // selection can supersede. Report that playback is preparing.
                    session.playRecording(track, mayStart: { GGMusicCarPlayBridge.session === session }) { _ in }
                    completion(INPlayMediaIntentResponse(code: .inProgress, userActivity: nil))
                }
            })
        }
    }
}
