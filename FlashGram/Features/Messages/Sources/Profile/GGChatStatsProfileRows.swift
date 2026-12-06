import Foundation
import ObjectiveC
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import Display
import AccountContext
import GGHooks
import GGCore
import GGFeaturesShared

private var ggChatStatsKey: UInt8 = 0

enum GGChatStatsProfileRows {
    static func register() {
        GGPeerInfoHooks.infoRows.register({ info in self.rows(info) }, order: 120)
    }

    private static func rows(_ info: GGPeerInfoContext) -> [GGPeerInfoRow] {
        guard let controller = info.controller, !info.isSettings else { return [] }
        let context = info.context
        let peer = info.chatPeer ?? info.peer
        guard GGMessagesSettings.chatStats.value,
              peer.id.namespace != Namespaces.Peer.SecretChat,
              !GGContentPrivacyHooks.hidesContent(accountId: context.account.id, peerId: peer.id) else {
            objc_setAssociatedObject(controller, &ggChatStatsKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            return []
        }
        let entry: Entry
        if let existing = objc_getAssociatedObject(controller, &ggChatStatsKey) as? Entry,
           existing.context === context, existing.peerId == peer.id {
            entry = existing
        } else {
            entry = Entry(context: context, peerId: peer.id)
            objc_setAssociatedObject(controller, &ggChatStatsKey, entry, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            entry.subscribe(controller: controller)
        }
        guard let counts = entry.counts else { return [] }
        let list = [
            ("messages", GGStrings.Chats.Stats.messages, counts[0]),
            ("voice", GGStrings.Chats.Stats.voice, counts[1]),
            ("photos", GGStrings.Chats.Stats.photos, counts[2]),
            ("videos", GGStrings.Chats.Stats.videos, counts[3])
        ]
        return list.map { key, label, count in
            GGPeerInfoRow(id: "chats.stats.\(key)", label: label, text: count.formatted())
        }
    }

    private final class Entry {
        weak var context: AccountContext?
        let peerId: EnginePeer.Id
        private let disposable = MetaDisposable()
        var counts: [Int]?

        init(context: AccountContext, peerId: EnginePeer.Id) {
            self.context = context
            self.peerId = peerId
        }

        func subscribe(controller: ViewController) {
            guard let context = self.context else { return }
            typealias Count = TelegramEngine.EngineData.Item.Messages.MessageCount
            let items = [
                Count(peerId: self.peerId, threadId: nil, tag: []),
                Count(peerId: self.peerId, threadId: nil, tag: .voiceOrInstantVideo),
                Count(peerId: self.peerId, threadId: nil, tag: .photo),
                Count(peerId: self.peerId, threadId: nil, tag: .video)
            ]
            self.disposable.set((context.engine.data.subscribe(EngineDataMap(items)) |> deliverOnMainQueue)
                .start(next: { [weak self, weak controller] values in
                    guard let self, let total = values[items[0].mapKey] ?? nil else { return }
                    let updated = [total] + items.dropFirst().map { values[$0.mapKey].flatMap { $0 } ?? 0 }
                    guard self.counts != updated else { return }
                    self.counts = updated
                    DispatchQueue.main.async { [weak controller] in controller?.requestLayout(transition: .immediate) }
                }))
        }

        deinit { self.disposable.dispose() }
    }
}
