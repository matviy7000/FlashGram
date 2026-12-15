import Foundation
import AVFoundation
import UIKit
import UserNotifications
import SwiftSignalKit
import TelegramCore
import TelegramAudio
import TelegramUIPreferences
import TelegramPresentationData
import AccountContext
import GGHooks
import GGFeaturesShared

final class FlashGramBackgroundAudio: NSObject, AVAudioPlayerDelegate {
    private let audioSession: ManagedAudioSession
    private let playbackChanged: () -> Void
    private var holder: Disposable?
    private var control: ManagedAudioSessionControl?
    private var player: AVAudioPlayer?
    private var retryTimer: Foundation.Timer?
    private var generation = 0

    private(set) var isPlaying = false {
        didSet {
            if self.isPlaying != oldValue {
                DispatchQueue.main.async { [playbackChanged] in
                    playbackChanged()
                }
            }
        }
    }

    init(audioSession: ManagedAudioSession, playbackChanged: @escaping () -> Void) {
        self.audioSession = audioSession
        self.playbackChanged = playbackChanged
        super.init()
    }

    deinit {
        self.retryTimer?.invalidate()
        self.player?.stop()
        self.holder?.dispose()
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != (self.holder != nil) else {
            return
        }
        self.generation += 1
        let generation = self.generation
        if enabled {
            self.holder = self.audioSession.push(params: ManagedAudioSessionClientParams(
                audioSessionType: .play(mixWithOthers: true),
                restartsAudioOnActivation: true,
                fallbackPlayback: true,
                manualActivate: { [weak self] control in
                    control.setupAndActivate { _ in
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.generation == generation else {
                                return
                            }
                            self.control = control
                            self.startPlayback(forceRestart: true)
                            self.schedulePlaybackCheck()
                        }
                    }
                },
                deactivate: { [weak self] _ in
                    return Signal { subscriber in
                        DispatchQueue.main.async {
                            if let self, self.generation == generation {
                                self.stopPlayback()
                            }
                            subscriber.putCompletion()
                        }
                        return EmptyDisposable
                    }
                },
                headsetConnectionStatusChanged: { _ in },
                availableOutputsChanged: { [weak self] _, _ in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.generation == generation, self.control != nil,
                              self.player?.isPlaying != true else {
                            return
                        }
                        self.schedulePlaybackCheck(after: 0.5)
                    }
                }
            ))
        } else {
            self.stopPlayback()
            self.holder?.dispose()
            self.holder = nil
        }
    }

    private func startPlayback(forceRestart: Bool = false) {
        if let existing = self.player {
            if !forceRestart && (existing.isPlaying || existing.play()) {
                self.isPlaying = true
                return
            }
            existing.delegate = nil
            existing.stop()
            self.player = nil
        }
        do {
            let player = try AVAudioPlayer(data: Self.loopData, fileTypeHint: AVFileType.wav.rawValue)
            player.delegate = self
            player.numberOfLoops = -1
            self.player = player
            self.isPlaying = player.play()
        } catch {
            Logger.shared.log("BackgroundDelivery", "Could not prepare audio: \(error)")
            self.isPlaying = false
        }
    }

    private func stopPlayback() {
        self.control = nil
        self.retryTimer?.invalidate()
        self.retryTimer = nil
        self.player?.delegate = nil
        self.player?.stop()
        self.player = nil
        self.isPlaying = false
    }

    private func schedulePlaybackCheck(after delay: TimeInterval? = nil) {
        let generation = self.generation
        let interval = delay ?? (self.isPlaying ? 30.0 : 3.0)
        self.retryTimer?.invalidate()
        let timer = Foundation.Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            guard let self, self.generation == generation, let control = self.control else {
                return
            }
            self.retryTimer = nil
            if self.player?.isPlaying == true {
                self.schedulePlaybackCheck()
                return
            }
            self.isPlaying = false
            control.activate { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == generation, self.control === control else {
                        return
                    }
                    self.startPlayback()
                    self.schedulePlaybackCheck()
                }
            }
        }
        timer.tolerance = interval * 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.retryTimer = timer
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        self.audioPlaybackEnded(player)
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        self.audioPlaybackEnded(player)
    }

    private func audioPlaybackEnded(_ player: AVAudioPlayer) {
        DispatchQueue.main.async { [weak self, weak player] in
            guard let self, let player, self.player === player, self.control != nil else {
                return
            }
            player.delegate = nil
            self.player = nil
            self.isPlaying = false
            self.schedulePlaybackCheck(after: 0.5)
        }
    }

    private static let loopData: Data = {
        let sampleRate: UInt32 = 8_000
        let payloadLength = sampleRate * 2
        var data = Data()
        data.reserveCapacity(Int(payloadLength) + 44)
        func append<T: FixedWidthInteger>(_ value: T) {
            var littleEndian = value.littleEndian
            Swift.withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        append(payloadLength + 36)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(sampleRate)
        append(sampleRate * 2)
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(payloadLength)
        // A single least-significant bit of dither keeps the loop active at an inaudible level.
        for _ in 0 ..< sampleRate {
            append(Int16.random(in: -1 ... 1))
        }
        return data
    }()
}

final class FlashGramBackgroundNotifier {
    static func messageRequestIdentifier(accountId: Int64, peerId: Int64, namespace: Int32, messageId: Int32) -> String {
        return "m\(peerId):\(namespace):\(messageId)_\(accountId)"
    }

    static func isMessageRequest(_ request: UNNotificationRequest) -> Bool {
        let payload = request.content.userInfo
        guard request.content.categoryIdentifier == "unknown",
              let accountId = FlashGramNotificationValue.integer(Int64.self, payload["accountId"], allowsString: false),
              let peerId = FlashGramNotificationValue.integer(Int64.self, payload["peerId"], allowsString: false),
              FlashGramNotificationValue.packedPeer(peerId) != nil,
              let namespace = FlashGramNotificationValue.integer(Int32.self, payload["messageId.namespace"], allowsString: false), namespace >= 0,
              let messageId = FlashGramNotificationValue.integer(Int32.self, payload["messageId.id"], allowsString: false), messageId > 0 else {
            return false
        }
        return request.identifier == self.messageRequestIdentifier(accountId: accountId, peerId: peerId, namespace: namespace, messageId: messageId)
    }

    private let center = UNUserNotificationCenter.current()
    private let presentationData: () -> PresentationData?
    private let subscriptions = MetaDisposable()
    private let preferences = DisposableSet()
    private var contexts: [AccountRecordId: (AccountContext, Bool)] = [:]
    private var settings = InAppNotificationSettings.defaultSettings
    private var isEnabled = false
    private var isLocked = true
    private var recentRequests: [String] = []

    init(
        enabled: Signal<Bool, NoError>,
        accounts: Signal<[(AccountContext, Bool)], NoError>,
        settings: Signal<InAppNotificationSettings, NoError>,
        isLocked: Signal<Bool, NoError>,
        presentationData: @escaping () -> PresentationData?
    ) {
        self.presentationData = presentationData
        self.preferences.add((settings |> deliverOnMainQueue).start(next: { [weak self] settings in
            self?.settings = settings
        }))
        self.preferences.add((isLocked |> deliverOnMainQueue).start(next: { [weak self] locked in
            self?.isLocked = locked
        }))
        self.preferences.add((combineLatest(queue: .mainQueue(), enabled, accounts)
        |> deliverOnMainQueue).start(next: { [weak self] enabled, accounts in
            guard let self else {
                return
            }
            let turnedOn = enabled && !self.isEnabled
            self.isEnabled = enabled
            self.contexts = Dictionary(uniqueKeysWithValues: accounts.map { ($0.0.account.id, $0) })
            if turnedOn {
                self.requestPermissionIfNeeded()
            }
            let subscriptions = DisposableSet()
            if enabled {
                for (context, _) in accounts {
                    subscriptions.add((context.account.stateManager.notificationMessages
                    |> deliverOnMainQueue).start(next: { [weak self, weak context] batch in
                        guard let self, let context else {
                            return
                        }
                        let ids = batch.compactMap { messages, _, notify, _ in
                            notify ? messages.first?.id : nil
                        }
                        self.process(ids, context: context)
                    }))
                }
            }
            self.subscriptions.set(subscriptions)
        }))
    }

    deinit {
        self.subscriptions.dispose()
        self.preferences.dispose()
    }

    private func requestPermissionIfNeeded() {
        self.center.getNotificationSettings { [weak self] settings in
            guard settings.authorizationStatus == .notDetermined else {
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isEnabled, UIApplication.shared.applicationState == .active else {
                    return
                }
                self.center.requestAuthorization(options: [.alert, .sound, .badge]) { _, error in
                    if let error {
                        Logger.shared.log("BackgroundDelivery", "Could not request notification permission: \(error)")
                    }
                }
            }
        }
    }

    private func canNotify(context: AccountContext) -> Bool {
        guard self.isEnabled, UIApplication.shared.applicationState == .background,
              let (currentContext, isPrimary) = self.contexts[context.account.id],
              currentContext === context else {
            return false
        }
        return isPrimary || self.settings.displayNotificationsFromAllAccounts
    }

    private func process(_ ids: [EngineMessage.Id], context: AccountContext) {
        guard !ids.isEmpty, self.canNotify(context: context) else {
            return
        }
        let _ = (context.engine.messages.unreadMessagesForNotifications(ids: ids)
        |> deliverOnMainQueue).start(next: { [weak self, weak context] items in
            guard let self, let context, self.canNotify(context: context) else {
                return
            }
            for (message, sound, _) in items {
                self.deliver(message, sound: sound, context: context)
            }
        })
    }

    private func deliver(_ message: EngineMessage, sound: PeerMessageSound, context: AccountContext) {
        let accountId = context.account.id
        let id = message.id
        let peerId = id.peerId.toInt64()
        let rawMessage = message._asMessage()
        let decision = GGNotificationFilter.inAppDecision(message: rawMessage, accountId: accountId)
        let contentSettings = context.currentContentSettings.with { $0 }
        let peer = message.peers[id.peerId].map(EnginePeer.init)
        guard decision != .disabled,
              !GGContentPrivacyHooks.hidesContent(accountId: accountId, peerId: id.peerId),
              rawMessage.restrictionReason(platform: "ios", contentSettings: contentSettings) == nil,
              peer?.restrictionText(platform: "ios", contentSettings: contentSettings) == nil else {
            return
        }
        if id.peerId.isReplies, let sourcePeerId = rawMessage.sourceReference?.messageId.peerId,
           GGContentPrivacyHooks.hidesContent(accountId: accountId, peerId: sourcePeerId) {
            return
        }

        let identifier = Self.messageRequestIdentifier(accountId: accountId.int64, peerId: peerId, namespace: id.namespace, messageId: id.id)
        guard !self.recentRequests.contains(identifier), let presentationData = self.presentationData() else {
            return
        }
        self.recentRequests.append(identifier)
        if self.recentRequests.count > 256 {
            self.recentRequests.removeFirst()
        }

        let content = UNMutableNotificationContent()
        content.title = "FlashGram"
        content.body = presentationData.strings.Watch_MessageView_Title
        if self.settings.displayNameOnLockscreen && !self.isLocked && id.peerId.namespace != Namespaces.Peer.SecretChat {
            let titlePeer: EnginePeer?
            if id.peerId.isReplies {
                let sourcePeer = rawMessage.sourceReference.flatMap { message.peers[$0.messageId.peerId] }.map(EnginePeer.init)
                titlePeer = message.forwardInfo?.author.map(EnginePeer.init)
                    ?? rawMessage.effectiveAuthor.map(EnginePeer.init)
                    ?? sourcePeer
            } else {
                titlePeer = peer ?? rawMessage.effectiveAuthor.map(EnginePeer.init)
            }
            if let titlePeer,
               !titlePeer.id.isReplies,
               titlePeer.restrictionText(platform: "ios", contentSettings: contentSettings) == nil {
                content.title = titlePeer.displayTitle(strings: presentationData.strings, displayOrder: presentationData.nameDisplayOrder)
            }
        }
        if sound != .none && decision != .silent {
            content.sound = .default
        }
        content.categoryIdentifier = "unknown"
        content.threadIdentifier = "\(accountId.int64):\(peerId)"
        content.userInfo = [
            "accountId": accountId.int64,
            "peerId": peerId,
            "messageId.namespace": id.namespace,
            "messageId.id": id.id,
        ]
        let includesThreadId: Bool
        switch peer {
        case let .channel(channel):
            includesThreadId = channel.isForumOrMonoForum
        case let .user(user):
            includesThreadId = user.isForumOrMonoForum || user.id == context.account.peerId
        default:
            includesThreadId = false
        }
        if includesThreadId, let threadId = message.threadId {
            content.userInfo["threadId"] = threadId
        }
        self.center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) { [weak self] error in
            if let error {
                Logger.shared.log("BackgroundDelivery", "Could not schedule notification: \(error)")
                DispatchQueue.main.async { [weak self] in
                    self?.recentRequests.removeAll(where: { $0 == identifier })
                }
            }
        }
    }
}
