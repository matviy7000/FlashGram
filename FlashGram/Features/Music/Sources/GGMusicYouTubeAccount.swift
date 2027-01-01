import AsyncDisplayKit
import Display
import Foundation
import GGCore
import SwiftSignalKit
import UIKit
import WebKit

/// The YouTube account of the listener, for the songs that YouTube gives only to people who have confirmed their age. The
/// listener signs in on Google's own page. Everything else is asked of YouTube without an account, as before.
enum GGMusicYouTubeAccount {
    /// What is known without asking the page's cookies.
    static let isSignedIn = GGSetting<Bool>("music.youtubeSignedIn", default: false)

    /// Somebody has just signed in.
    static let signIns = ValuePipe<Void>()

    /// Apart from every other page that FlashGram shows.
    static let store: WKWebsiteDataStore = {
        if #available(iOS 17.0, *), let id = UUID(uuidString: "5B1C7E0A-64E3-4C0F-9D0A-2F5B7A3C91D4") { return WKWebsiteDataStore(forIdentifier: id) }
        return .default()
    }()

    static func check(_ completion: @escaping (Bool) -> Void) {
        self.store.httpCookieStore.getAllCookies { cookies in
            let isSignedIn = cookies.contains { $0.domain.hasSuffix("youtube.com") && ($0.name == "SAPISID" || $0.name == "__Secure-3PAPISID") && !$0.value.isEmpty }
            let isNew = isSignedIn && !self.isSignedIn.value
            if self.isSignedIn.value != isSignedIn { self.isSignedIn.set(isSignedIn) }
            completion(isSignedIn)
            if isNew { self.signIns.putNext(Void()) }
        }
    }

    static func signOut(_ completion: @escaping () -> Void) {
        self.isSignedIn.set(false)
        self.store.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
            // Older systems have one store for all pages.
            let own = records.filter { ["youtube.com", "google.com"].contains($0.displayName) || $0.displayName.hasPrefix("google.") }
            self.store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: own, completionHandler: completion)
        }
    }

    // MARK: - Songs

    /// The uploads that were the right ones but for the listener's age, by the song.
    private static let restricted = Atomic<[String: String]>(value: [:])

    static func remember(restricted videoID: String, for track: GGMusicTrack) {
        let _ = self.restricted.modify { var known = $0; known[track.id] = videoID; return known }
    }

    static func restrictedUpload(of track: GGMusicTrack) -> String? { return self.restricted.with { $0[track.id] } }

    /// Why the page gave no sound the last time.
    private static let failures = Atomic<[String: GGMusicPageSound.Failure]>(value: [:])

    static func failure(of track: GGMusicTrack) -> GGMusicPageSound.Failure? { return self.failures.with { $0[track.id] } }

    /// Pages are opened one after another.
    private static var waiting: [() -> Void] = []
    private static var isBusy = false

    private static func next() {
        assert(Queue.mainQueue().isCurrent())
        guard !self.isBusy, !self.waiting.isEmpty else { return }
        self.isBusy = true
        self.waiting.removeFirst()()
    }

    private static func sound(_ videoID: String, for track: GGMusicTrack) -> Signal<URL?, NoError> {
        return Signal { subscriber in
            let holder = Atomic<GGMusicPageSound?>(value: nil), isCancelled = Atomic<Bool>(value: false)
            let finish = { self.isBusy = false; self.next() }
            self.waiting.append {
                guard !isCancelled.with({ $0 }), let window = self.window else {
                    subscriber.putNext(nil)
                    subscriber.putCompletion()
                    finish()
                    return
                }
                let page = GGMusicPageSound(videoID: videoID, store: self.store, attach: { view in
                    // Under everything else: a page that is in no window does not play.
                    view.isUserInteractionEnabled = false
                    view.accessibilityElementsHidden = true
                    window.insertSubview(view, at: 0)
                }, completion: { result in
                    let _ = holder.swap(nil)
                    var url: URL?
                    var failure: GGMusicPageSound.Failure?
                    switch result {
                    case let .success(value): url = value
                    case let .failure(value): failure = value
                    }
                    if failure == .signedOut { self.isSignedIn.set(false) }
                    let _ = self.failures.modify { var known = $0; known[track.id] = failure; return known }
                    subscriber.putNext(url)
                    subscriber.putCompletion()
                    finish()
                })
                let _ = holder.swap(page)
            }
            self.next()
            return ActionDisposable {
                let _ = isCancelled.swap(true)
                Queue.mainQueue().async {
                    guard let page = holder.swap(nil) else { return }
                    page.cancel()
                    finish()
                }
            }
        }
        |> runOn(.mainQueue())
    }

    private static var window: UIWindow? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first(where: { !$0.isHidden })
    }

    /// The song as a file of the device, from the page of the upload.
    static func download(_ videoID: String, for track: GGMusicTrack, directory: URL) -> Signal<GGMusicInternetAudio.Prepared?, NoError> {
        return self.sound(videoID, for: track)
        |> mapToSignal { url -> Signal<GGMusicInternetAudio.Prepared?, NoError> in
            guard let url else { return .single(nil) }
            return Signal { subscriber in
                let lease = GGMusicFileLease()
                let task = Task.detached(priority: .utility) {
                    defer { try? FileManager.default.removeItem(at: url) }
                    let plain = (try? await GGMusicPlainSound.make(of: url)) ?? url
                    defer { if plain != url { try? FileManager.default.removeItem(at: plain) } }
                    let imported = try? await GGMusicLocalImport.prepare(plain, directory: directory, lease: lease, catalogTrack: track,
                                                                         internetFilename: GGMusicYouTubeAudio.filename(track.title, extension: "m4a"), verifiesRecording: false)
                    if lease.isActive { subscriber.putNext(imported.map { GGMusicInternetAudio.Prepared(track: $0, directory: directory) }) }
                    subscriber.putCompletion()
                }
                return ActionDisposable { lease.cancel(); task.cancel() }
            }
        }
    }
}

/// Google's page to sign in on, or the page of a song that wants a confirmation first. The address above it says whose it is.
final class GGMusicYouTubePageController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKHTTPCookieStoreObserver {
    enum Subject {
        case signIn
        case song(videoID: String)
    }

    private let subject: Subject
    private let completion: (Bool) -> Void
    private let page: WKWebView
    private let progress = UIProgressView(progressViewStyle: .bar)
    private var observation: NSKeyValueObservation?
    private var isFinished = false

    static func make(_ subject: Subject, completion: @escaping (Bool) -> Void) -> UIViewController {
        let navigation = UINavigationController(rootViewController: GGMusicYouTubePageController(subject, completion: completion))
        navigation.modalPresentationStyle = .pageSheet
        // A half-typed password is not thrown away by a swipe.
        navigation.isModalInPresentation = true
        return navigation
    }

    private init(_ subject: Subject, completion: @escaping (Bool) -> Void) {
        self.subject = subject
        self.completion = completion
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = GGMusicYouTubeAccount.store
        configuration.applicationNameForUserAgent = "Version/18.0 Mobile/15E148 Safari/604.1"
        configuration.allowsInlineMediaPlayback = true
        self.page = WKWebView(frame: .zero, configuration: configuration)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        self.view.backgroundColor = .systemBackground
        self.navigationItem.leftBarButtonItem = UIBarButtonItem(title: GGStrings.Music.cancel, style: .plain, target: self, action: #selector(self.cancelPressed))
        if case .song = self.subject {
            self.navigationItem.rightBarButtonItem = UIBarButtonItem(title: GGStrings.Music.done, style: .done, target: self, action: #selector(self.donePressed))
        }
        self.page.navigationDelegate = self
        self.page.uiDelegate = self
        self.page.allowsBackForwardNavigationGestures = true
        for view in [self.page, self.progress] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            self.view.addSubview(view)
        }
        let area = self.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            self.page.topAnchor.constraint(equalTo: area.topAnchor),
            self.page.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
            self.page.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
            self.page.bottomAnchor.constraint(equalTo: self.view.bottomAnchor),
            self.progress.topAnchor.constraint(equalTo: area.topAnchor),
            self.progress.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
            self.progress.trailingAnchor.constraint(equalTo: self.view.trailingAnchor)
        ])
        self.observation = self.page.observe(\.estimatedProgress) { [weak self] page, _ in
            self?.progress.progress = Float(page.estimatedProgress)
            self?.progress.isHidden = page.estimatedProgress >= 1
        }
        let address: String
        switch self.subject {
        case .signIn:
            GGMusicYouTubeAccount.store.httpCookieStore.add(self)
            address = "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fwww.youtube.com%2Fsignin%3Faction_handle_signin%3Dtrue%26app%3Dm%26next%3D%252F"
        case let .song(videoID):
            address = "https://m.youtube.com/watch?v=\(videoID)"
        }
        if let url = URL(string: address) { self.page.load(URLRequest(url: url)) }
    }

    deinit { GGMusicYouTubeAccount.store.httpCookieStore.remove(self) }

    @objc private func cancelPressed() { self.finish(false) }
    @objc private func donePressed() { self.finish(true) }

    private func finish(_ isDone: Bool) {
        guard !self.isFinished else { return }
        self.isFinished = true
        self.page.stopLoading()
        let completion = self.completion
        self.dismiss(animated: true) { completion(isDone) }
    }

    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) { self.checkSignIn() }

    private func checkSignIn() {
        // Back on YouTube, with the cookies of an account.
        guard case .signIn = self.subject, !self.isFinished, self.page.url?.host?.hasSuffix("youtube.com") == true, !self.page.isLoading else { return }
        GGMusicYouTubeAccount.check { [weak self] isSignedIn in if isSignedIn { self?.finish(true) } }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { self.title = webView.url?.host }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { self.checkSignIn() }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // No other app is opened from here, and nothing is sent unprotected.
        let scheme = navigationAction.request.url?.scheme?.lowercased()
        decisionHandler(scheme == "https" || scheme == "about" || scheme == "blob" ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // A link for a new window opens in this one.
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }
}
