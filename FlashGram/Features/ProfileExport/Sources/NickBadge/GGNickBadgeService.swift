import Foundation
import SwiftSignalKit
import TelegramCore
import GGCore
import GGHooks
import GGNickBadgeSlot

// The badge table: who wears which badge. The network side is removed from this build, so the
// table stays empty and no badge is drawn or fetched; the local rendering hooks and the status
// screen remain, so cached bulletins from an older install can still be dismissed.
//
// - Reading (`badge(forUserId:)`) is one lock-protected load of an immutable table: no disk, no
//   JSON, no `UserDefaults`, from any thread.
// - `sync` completes at once without a request; `serverConfig` is empty; the slots are inactive.
// - The machinery below (cache, signature check, install) is kept for reference only and is not
//   reachable from the app.

enum GGNickBadgeSettings {
    static let isEnabled = GGSetting<Bool>("nickBadge.isEnabled", default: true)

    static func declare() {
        let _ = GGNickBadgeSettings.isEnabled
    }
}

final class GGNickBadgeService {
    static let shared = GGNickBadgeService()

    /// The server signs `context + body` (ECDSA P-256 / SHA-256, DER, base64) in this header.
    static let signatureHeader = "X-GTok-Sig"
    static let signatureContext = "GCONNECT-TG-BADGES/1\n"
    /// Public keys (X9.63) the table must be signed with. A new key goes in front; the old one stays
    /// until every client has updated.
    static let signingKeys: [Data] = [
        Data([0x04, 0x98, 0x45, 0x6a, 0x58, 0xf9, 0xd7, 0x7b, 0x7c, 0xd4, 0x39, 0x80, 0x90, 0x48, 0x57, 0x08, 0x57, 0xa8, 0xd1, 0x2a, 0x01, 0xd9, 0x52, 0xe9, 0x0d, 0xf4, 0xa5, 0x82, 0x6e, 0x32, 0xb2, 0x9a, 0x7d, 0xd9, 0xf1, 0xc4, 0x59, 0xad, 0x9e, 0xe4, 0xc7, 0x6d, 0x7f, 0x90, 0x98, 0x4a, 0xfe, 0x0f, 0xdb, 0x88, 0x94, 0xb2, 0x2a, 0xa8, 0x74, 0x90, 0xbb, 0xab, 0x49, 0x3f, 0x96, 0x86, 0x69, 0x10, 0x7a])
    ]
    private static let maxTableBytes = 8 * 1024 * 1024

    private struct CacheFile: Codable {
        let version: Int
        let etag: String?
        let body: Data
    }

    private let queue = Queue(name: "org.ghostgram.nickBadge", qos: .utility)
    private let lock = GGProfileExportLock()
    private var table = GGNickBadgeTable.empty

    // Queue only.
    private var etag: String?
    private var didLoadCache = false
    private let syncDisposable = MetaDisposable()

    // Main thread only.
    private var enabledDisposable: Disposable?
    private let changesPipe = ValuePipe<Void>()

    private init() {
    }

    private var cacheURL: URL? {
        return GGProfileExportPaths.cachesDirectory("nickBadge")?.appendingPathComponent("table.json")
    }

    // MARK: - Reading

    /// The badge of a Telegram user (raw user id). Any thread.
    func badge(forUserId userId: Int64) -> GGNickBadge? {
        return self.lock.withLock {
            return self.table.badges[userId]
        }
    }

    func badge(for peerId: EnginePeer.Id) -> GGNickBadge? {
        guard peerId.namespace == Namespaces.Peer.CloudUser else {
            return nil
        }
        return self.badge(forUserId: peerId.id._internalGetInt64Value())
    }

    // MARK: - Lifecycle

    /// From the module's `register()`, main thread.
    func start() {
        assert(Thread.isMainThread)
        GGNickBadgeImages.shared.onPictureLoaded = {
            GGNickBadgeService.shared.badgesDidChange()
        }
        GGNickBadgeSlot.isActive = false
    }

    /// The user is leaving for the bot to buy a badge.
    func noteWentToBot() {
        assert(Thread.isMainThread)
    }

    /// `GGLifecycleHooks.applicationDidBecomeActive`.
    func applicationDidBecomeActive() {
    }

    /// `GGLifecycleHooks.applicationWillResignActive`: the delayed re-check never runs in the background.
    func applicationWillResignActive() {
    }

    // MARK: - Cache

    private func loadCache() {
        self.queue.async {
            if self.didLoadCache {
                return
            }
            self.didLoadCache = true
            guard let url = self.cacheURL, let data = try? Data(contentsOf: url), let file = try? JSONDecoder().decode(CacheFile.self, from: data), file.version == 1 else {
                return
            }
            guard let table = GGNickBadgeParser.parse(file.body) else {
                return
            }
            self.etag = file.etag
            self.install(table)
        }
    }

    private func saveCache(body: Data, etag: String?) {
        guard let url = self.cacheURL else {
            return
        }
        GGProfileExportPaths.ensureDirectory(url.deletingLastPathComponent(), excludeFromBackup: true)
        if let data = try? JSONEncoder().encode(CacheFile(version: 1, etag: etag, body: body)) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func dropTable() {
        self.syncDisposable.set(nil)
        GGNickBadgeImages.shared.cancelAll()
        self.lock.withLock {
            self.table = .empty
        }
        self.queue.async {
            // The cache stays on disk; it is read again when badges are turned back on.
            self.didLoadCache = false
        }
        self.badgesDidChange()
    }

    // MARK: - Sync

    /// One conditional GET of the table. `completion` is called exactly once (the scheduler counts
    /// a failure as a finished run, so a failure backs off by the same interval).
    func sync(completion: @escaping () -> Void) -> Disposable {
        completion()
        return EmptyDisposable
    }

    private func receive(body: Data, etag: String?) {
        guard let table = GGNickBadgeParser.parse(body) else {
            GGLog.warning("nickBadge", "signed table is not a Telegram table")
            return
        }
        let current = self.lock.withLock { self.table }
        if table.timestamp < current.timestamp {
            // A replayed older table never replaces a newer one.
            return
        }
        self.etag = etag
        self.saveCache(body: body, etag: etag)
        self.install(table)
    }

    private func install(_ table: GGNickBadgeTable) {
        guard GGNickBadgeSettings.isEnabled.value else {
            return
        }
        self.lock.withLock {
            self.table = table
        }
        var imageIds = Set<String>()
        for (_, badge) in table.badges {
            if let imageId = badge.imageId {
                imageIds.insert(imageId)
            }
        }
        GGNickBadgeImages.shared.retain(only: imageIds)
        Queue.mainQueue().async {
            self.badgesDidChange()
        }
    }

    /// Main thread: every visible slot redraws in place, open chats re-lay out their bubbles once
    /// (`redrawAll()` is debounced), the badge screen updates its status.
    func badgesDidChange() {
        assert(Thread.isMainThread)
        GGNickBadgeSlot.refreshVisibleSlots()
        GGMessageDecorationHooks.redrawAll()
        self.changesPipe.putNext(Void())
    }

    /// Fires on the main thread whenever the table or a picture changed.
    var changes: Signal<Void, NoError> {
        return self.changesPipe.signal()
    }

    // MARK: - Server config (the badge screen)

    /// Bot and prices, at most every 5 minutes; only when the badge screen is open.
    func serverConfig() -> Signal<GGNickBadgeServerConfig?, NoError> {
        return .single(nil)
    }
}
