import Foundation
import UIKit
import SwiftSignalKit
import Postbox
import TelegramCore
import AccountContext
import GGCore
import GGFeaturesShared

/// The same read state on every device of an account while ghost mode keeps reading from the server.
///
/// The reads that stay on this device (`GGGhostReadLedger`) are written to one note in Saved Messages (`GGGhostReadNote`);
/// Telegram delivers an edited message to the account's other devices at once, and they move their own read marks. Nothing
/// is sent to a chat. A mark that came this way is recorded as a local read, so that a device without ghost mode does not
/// tell the server about it either.
///
/// Main thread only.
final class GGGhostReadSync {
    /// Reading a chat moves the mark many times.
    private static let settleDelay = 2.5
    private static let minimumInterval = 6.0
    private static let retryDelay = 60.0

    private weak var context: AccountContext?
    private let account: GGAccountID
    private let settingDisposable = MetaDisposable()
    private let ledgerDisposable = MetaDisposable()
    private let topMessageDisposable = MetaDisposable()
    private let searchDisposable = MetaDisposable()
    private let noteDisposable = MetaDisposable()
    private let writeDisposable = MetaDisposable()

    private var isOn = false
    private var noteId: MessageId?
    /// The first note while it is being sent.
    private var sending: MessageId?
    private var createdAt = -GGGhostReadSync.retryDelay
    /// What the note says now.
    private var note = GGGhostReadNote()
    /// Notes that could not be edited.
    private var abandoned = Set<MessageId>()
    private var failures = 0
    private var isWriting = false
    private var writtenAt = 0.0
    private var timer: SwiftSignalKit.Timer?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    init(context: AccountContext) {
        self.account = context.account.id.gg
        self.restart(context: context)
    }

    deinit {
        for disposable in [self.settingDisposable, self.ledgerDisposable, self.topMessageDisposable, self.searchDisposable, self.noteDisposable, self.writeDisposable] {
            disposable.dispose()
        }
        self.timer?.invalidate()
    }

    func restart(context: AccountContext) {
        self.context = context
        self.isOn = false
        self.settingDisposable.set((GGGhostSettings.syncReads.signal(for: self.account)
        |> distinctUntilChanged
        |> deliverOnMainQueue).start(next: { [weak self] isOn in
            self?.setOn(isOn)
        }))
    }

    private func setOn(_ isOn: Bool) {
        guard isOn != self.isOn else { return }
        self.isOn = isOn
        guard isOn, let context = self.context else {
            for disposable in [self.ledgerDisposable, self.topMessageDisposable, self.searchDisposable, self.noteDisposable, self.writeDisposable] { disposable.set(nil) }
            self.timer?.invalidate()
            self.timer = nil
            self.noteId = nil
            self.note = GGGhostReadNote()
            self.finishWriting()
            return
        }
        let account = self.account
        self.ledgerDisposable.set((GGGhostReadLedger.shared.keptReadsChanged.signal()
        |> filter { $0 == account }
        |> deliverOnMainQueue).start(next: { [weak self] _ in
            self?.schedule()
        }))
        // Another device has just written the first note.
        self.topMessageDisposable.set((context.engine.data.subscribe(TelegramEngine.EngineData.Item.Messages.TopMessage(id: context.account.peerId))
        |> deliverOnMainQueue).start(next: { [weak self] message in
            if let message { self?.found(id: message.id, text: message.text) }
        }))
        self.search { [weak self] in self?.schedule() }
    }

    /// For the chats this device has loaded since: their read state came from the server, which knows nothing of the marks.
    func applyAgain() {
        guard self.isOn else { return }
        self.apply(self.note)
        self.schedule()
    }

    // MARK: The note

    private func search(_ completion: @escaping () -> Void) {
        guard let context = self.context else { return }
        let location: SearchMessagesLocation = .peer(peerId: context.account.peerId, fromId: nil, tags: nil, reactions: nil, threadId: nil, minDate: nil, maxDate: nil)
        self.searchDisposable.set((context.engine.messages.searchMessages(location: location, query: GGGhostReadNote.tag, state: nil, limit: 20)
        |> take(1)
        |> deliverOnMainQueue).start(next: { [weak self] result, _ in
            guard let self, self.isOn else { return }
            for message in result.messages { self.found(id: message.id, text: message.text) }
            completion()
        }))
    }

    private func found(id: MessageId, text: String) {
        guard let context = self.context, id.peerId == context.account.peerId, id.namespace == Namespaces.Message.Cloud, !self.abandoned.contains(id),
              let note = GGGhostReadNote(text: text) else { return }
        self.apply(note)
        // Two devices may write a first note at once: all of them keep to the newest.
        if let noteId = self.noteId, noteId.id >= id.id { return }
        self.noteId = id
        self.note = note
        // The message is fetched anew: the stored one may be from before a long time without a connection. Later versions
        // come as ordinary edits, and only a stored message receives them.
        let load = context.engine.messages.getMessagesLoadIfNecessary([id], strategy: .cloud(skipLocal: true))
        |> map { result -> Bool in
            if case .result = result { return true }
            return false
        }
        |> `catch` { _ -> Signal<Bool, NoError> in .single(true) }
        |> filter { $0 }
        |> take(1)
        var isStored = false
        self.noteDisposable.set((load
        |> mapToSignal { [weak context] _ -> Signal<EngineMessage?, NoError> in
            return context?.engine.data.subscribe(TelegramEngine.EngineData.Item.Messages.Message(id: id)) ?? .complete()
        }
        |> deliverOnMainQueue).start(next: { [weak self] message in
            guard let self, self.noteId == id else { return }
            if let message {
                isStored = true
                guard let note = GGGhostReadNote(text: message.text) else { return }
                self.note = note
                self.apply(note)
                // Another device wrote over the marks of this one.
                self.schedule()
            } else if isStored {
                self.noteId = nil
                self.note = GGGhostReadNote()
            }
        }))
    }

    // MARK: Writing

    private func schedule(after delay: Double? = nil) {
        guard self.isOn, self.timer == nil else { return }
        let wait = delay ?? max(GGGhostReadSync.settleDelay, self.writtenAt + GGGhostReadSync.minimumInterval - CACurrentMediaTime())
        let timer = SwiftSignalKit.Timer(timeout: wait, repeat: false, completion: { [weak self] in
            self?.timer = nil
            self?.write()
        }, queue: Queue.mainQueue())
        self.timer = timer
        timer.start()
    }

    /// The app leaves the screen, and the phone may stop it in a few seconds.
    func publishNow() {
        guard self.isOn, self.timer != nil, self.failures == 0 else { return }
        self.timer?.invalidate()
        self.timer = nil
        if self.backgroundTask == .invalid {
            self.backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "ghost-reads", expirationHandler: { [weak self] in self?.endBackgroundTask() })
        }
        self.write()
    }

    private func endBackgroundTask() {
        guard self.backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(self.backgroundTask)
        self.backgroundTask = .invalid
    }

    private func finishWriting() {
        self.isWriting = false
        self.endBackgroundTask()
    }

    private func write() {
        guard self.isOn, let context = self.context else { return self.endBackgroundTask() }
        guard !self.isWriting else { return self.schedule() }
        let kept = GGGhostReadLedger.shared.keptReads(account: self.account)
        let mentions = GGGhostReadSync.mentions(GGGhostReadLedger.shared.seenMentions(account: self.account))
        guard !kept.isEmpty || !mentions.isEmpty else { return self.endBackgroundTask() }
        self.isWriting = true
        let accountPeerId = context.account.peerId, sending = self.sending
        self.writeDisposable.set((context.account.postbox.transaction { transaction -> (GGGhostReadNote, Bool) in
            let marks = kept.compactMap { GGGhostReadSync.mark(key: $0.key, read: $0.value, accountPeerId: accountPeerId, transaction: transaction) }
            // Once sent, a message is stored under the server's number.
            return (GGGhostReadNote(marks, mentions: mentions), sending.flatMap(transaction.getMessage) != nil)
        }
        |> deliverOnMainQueue).start(next: { [weak self] own, isSending in
            guard let self else { return }
            if self.noteId == nil, isSending || CACurrentMediaTime() - self.createdAt < GGGhostReadSync.retryDelay {
                self.finishWriting()
                self.schedule(after: GGGhostReadSync.retryDelay)
            } else {
                self.write(own)
            }
        }))
    }

    private func write(_ own: GGGhostReadNote) {
        guard let context = self.context else { return self.finishWriting() }
        let merged = self.note.merged(with: own)
        guard merged.isAhead(of: self.note) else { return self.finishWriting() }
        guard let noteId = self.noteId else {
            // Another device may have written one since the last look.
            self.search { [weak self] in
                guard let self else { return }
                if self.noteId != nil {
                    self.write(own)
                } else {
                    self.create(merged, context: context)
                }
            }
            return
        }
        let (text, entities) = GGGhostReadSync.message(merged)
        self.writeDisposable.set((context.engine.messages.requestEditMessage(messageId: noteId, text: text, media: .keep, entities: entities, richText: nil, inlineStickers: [:], disableUrlPreview: true)
        |> deliverOnMainQueue).start(error: { [weak self] _ in
            guard let self else { return }
            self.failures += 1
            // It is too old to be edited, or damaged: another note takes its place.
            if self.failures >= 3 {
                self.failures = 0
                self.abandoned.insert(noteId)
                self.noteId = nil
                self.note = GGGhostReadNote()
                self.noteDisposable.set(nil)
            }
            self.finishWriting()
            self.schedule(after: GGGhostReadSync.retryDelay)
        }, completed: { [weak self] in
            guard let self else { return }
            self.failures = 0
            if self.noteId == noteId { self.note = merged }
            self.didWrite(context)
        }))
    }

    private func create(_ note: GGGhostReadNote, context: AccountContext) {
        let (text, entities) = GGGhostReadSync.message(note)
        let message: EnqueueMessage = .message(text: text, attributes: [entities, NotificationInfoMessageAttribute(flags: .muted)], inlineStickers: [:], mediaReference: nil, threadId: nil, replyToMessageId: nil, replyToStoryId: nil, localGroupingKey: nil, correlationId: nil, bubbleUpEmojiOrStickersets: [])
        self.writeDisposable.set((enqueueMessages(account: context.account, peerId: context.account.peerId, messages: [message])
        |> take(1)
        |> deliverOnMainQueue).start(next: { [weak self] ids in
            guard let self else { return }
            // It becomes `noteId` once it is sent (`topMessageDisposable`); until then no other one is written.
            self.sending = ids.first ?? nil
            self.createdAt = CACurrentMediaTime()
            self.didWrite(context, isFirst: true)
        }))
    }

    private func didWrite(_ context: AccountContext, isFirst: Bool = false) {
        self.writtenAt = CACurrentMediaTime()
        self.finishWriting()
        GGGhostAccounts.shared.scheduleOfflineAfterSend(context: context)
        self.schedule(after: isFirst ? GGGhostReadSync.retryDelay : nil)
    }

    private static func message(_ note: GGGhostReadNote) -> (String, TextEntitiesMessageAttribute) {
        let title = GGStrings.GhostMode.ReadNote.title, head = title + "\n" + GGStrings.GhostMode.ReadNote.info + "\n" + GGGhostReadNote.tag + "\n"
        let payload = note.payload, length = (head as NSString).length
        let tag = (head as NSString).range(of: GGGhostReadNote.tag)
        return (head + payload, TextEntitiesMessageAttribute(entities: [
            MessageTextEntity(range: 0 ..< (title as NSString).length, type: .Bold),
            MessageTextEntity(range: tag.location ..< tag.location + tag.length, type: .Hashtag),
            MessageTextEntity(range: length ..< length + (payload as NSString).length, type: .BlockQuote(isCollapsed: true))
        ]))
    }

    // MARK: Marks

    private static func mentions(_ seen: GGGhostSeenMentions) -> [GGGhostReadNote.Mention] {
        return seen.chats.flatMap { key, mentions -> [GGGhostReadNote.Mention] in
            guard let peer = GGPeerKey(string: key).map({ PeerId(ggKey: $0) }), peer.namespace != Namespaces.Peer.SecretChat else { return [] }
            return mentions.filter { $0.isGone != true }.map { GGGhostReadNote.Mention(peer: peer.toInt64(), threadId: $0.threadId, id: $0.id, date: $0.date) }
        }
    }

    private static func mark(key: String, read: GGGhostKeptRead, accountPeerId: PeerId, transaction: Transaction) -> GGGhostReadNote.Mark? {
        let parts = key.split(separator: "#", maxSplits: 1)
        guard read.maxId > 0, let peerPart = parts.first, let peerKey = GGPeerKey(string: String(peerPart)) else { return nil }
        let peerId = PeerId(ggKey: peerKey)
        guard peerId != accountPeerId, peerId.namespace != Namespaces.Peer.SecretChat else { return nil }
        if parts.count == 2 {
            guard let threadId = Int64(parts[1]), let data = transaction.getMessageHistoryThreadInfo(peerId: peerId, threadId: threadId)?.data.get(MessageHistoryThreadData.self) else { return nil }
            let top = transaction.getMessageHistoryThreadTopMessage(peerId: peerId, threadId: threadId, namespaces: Set([Namespaces.Message.Cloud]))?.id.id ?? 0
            return GGGhostReadNote.Mark(peer: peerId.toInt64(), threadId: threadId, maxId: max(read.maxId, data.maxIncomingReadId), unread: data.incomingUnreadCount, topId: top, date: read.date)
        }
        guard case let .idBased(maxId, _, _, count, _)? = transaction.getPeerReadStates(peerId)?.first(where: { $0.0 == Namespaces.Message.Cloud })?.1 else { return nil }
        let top = transaction.getTopPeerMessageId(peerId: peerId, namespace: Namespaces.Message.Cloud)?.id ?? 0
        return GGGhostReadNote.Mark(peer: peerId.toInt64(), threadId: nil, maxId: max(read.maxId, maxId), unread: count, topId: top, date: read.date)
    }

    private func apply(_ note: GGGhostReadNote) {
        guard let context = self.context, !note.marks.isEmpty || !note.mentions.isEmpty else { return }
        let account = self.account, accountPeerId = context.account.peerId
        let seen = GGGhostReadLedger.shared.seenMentions(account: account)
        let mentions = note.mentions.compactMap { mention -> (id: MessageId, threadId: Int64?)? in
            let peerId = PeerId(mention.peer)
            return seen.isKnown(peerId.ggGhostKey, id: mention.id) ? nil : (MessageId(peerId: peerId, namespace: Namespaces.Message.Cloud, id: mention.id), mention.threadId)
        }
        let _ = context.account.postbox.transaction { transaction -> Void in
            GGMentions.applySeenElsewhere(transaction: transaction, accountPeerId: accountPeerId, ids: mentions)
            for mark in note.marks {
                let peerId = PeerId(mark.peer)
                guard peerId != accountPeerId, peerId.namespace != Namespaces.Peer.SecretChat, transaction.getPeer(peerId) != nil else { continue }
                if let threadId = mark.threadId {
                    GGGhostReadSync.applyToThread(mark, peerId: peerId, threadId: threadId, account: account, transaction: transaction)
                } else {
                    GGGhostReadSync.applyToChat(mark, peerId: peerId, account: account, transaction: transaction)
                }
            }
        }.start()
    }

    private static func applyToChat(_ mark: GGGhostReadNote.Mark, peerId: PeerId, account: GGAccountID, transaction: Transaction) {
        let namespace = Namespaces.Message.Cloud
        guard case let .idBased(maxIncomingReadId, maxOutgoingReadId, maxKnownId, count, _)? = transaction.getPeerReadStates(peerId)?.first(where: { $0.0 == namespace })?.1,
              mark.maxId > maxIncomingReadId else { return }
        // First of all: from here on nothing tells the server of this reading.
        GGGhostReadLedger.shared.addLocalReads(account: account, [peerId.ggGhostKey: mark.maxId])
        let unread = GGGhostReadSync.unread(now: count, mark: mark, topId: transaction.getTopPeerMessageId(peerId: peerId, namespace: namespace)?.id ?? 0, peerId: peerId, transaction: transaction)
        transaction.resetIncomingReadStates([peerId: [namespace: .idBased(maxIncomingReadId: mark.maxId, maxOutgoingReadId: maxOutgoingReadId, maxKnownId: maxKnownId, count: unread, markedUnread: false)]])
    }

    private static func applyToThread(_ mark: GGGhostReadNote.Mark, peerId: PeerId, threadId: Int64, account: GGAccountID, transaction: Transaction) {
        guard let info = transaction.getMessageHistoryThreadInfo(peerId: peerId, threadId: threadId), var data = info.data.get(MessageHistoryThreadData.self),
              mark.maxId > data.maxIncomingReadId else { return }
        GGGhostReadLedger.shared.addLocalReads(account: account, [peerId.ggGhostReadKey(threadId: threadId): mark.maxId])
        let top = transaction.getMessageHistoryThreadTopMessage(peerId: peerId, threadId: threadId, namespaces: Set([Namespaces.Message.Cloud]))?.id.id ?? 0
        let unread = GGGhostReadSync.unread(now: data.incomingUnreadCount, mark: mark, topId: top, peerId: peerId, transaction: transaction)
        data.incomingUnreadCount = unread
        data.isMarkedUnread = false
        data.maxIncomingReadId = mark.maxId
        data.maxKnownMessageId = max(mark.maxId, data.maxKnownMessageId)
        guard let entry = CodableEntry(data) else { return }
        var summary = info.summary
        summary.totalUnreadCount = unread
        summary.isMarkedUnread = false
        transaction.setMessageHistoryThreadInfo(peerId: peerId, threadId: threadId, info: StoredMessageHistoryThreadInfo(data: entry, summary: summary))
    }

    private static func unread(now: Int32, mark: GGGhostReadNote.Mark, topId: Int32, peerId: PeerId, transaction: Transaction) -> Int32 {
        guard now > 0 else { return 0 }
        var newer: Int32 = 0, above: Int32 = 0
        if topId > mark.maxId, topId != mark.topId {
            // `scanTopMessages` does not stop on `false`.
            transaction.scanTopMessages(peerId: peerId, namespace: Namespaces.Message.Cloud, limit: 300, { message in
                guard message.id.id > mark.maxId else { return false }
                if message.flags.contains(.Incoming), mark.threadId == nil || message.threadId == mark.threadId {
                    above += 1
                    if message.id.id > mark.topId { newer += 1 }
                }
                return true
            })
        }
        return GGGhostReadCounter.unread(now: now, mark: mark, localTopId: topId, newer: newer, above: above)
    }
}
