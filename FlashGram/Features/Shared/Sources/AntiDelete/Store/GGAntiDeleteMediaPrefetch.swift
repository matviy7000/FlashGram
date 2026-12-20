import Foundation
import Postbox
import SwiftSignalKit
import TelegramCore
import GGCore

/// Downloads newly received ordinary voice and round video messages without opening their chats.
/// The media box deduplicates resource fetches with playback and Telegram's regular auto-download.
final class GGAntiDeleteMediaPrefetch {
    static let shared = GGAntiDeleteMediaPrefetch()

    static var isEnabled: Bool {
        return GGAntiDeleteSettings.enabled.value && GGAntiDeleteSettings.prefetchVoiceAndVideo.value
    }

    private struct Request: Hashable {
        let accountId: AccountRecordId
        let messageId: MessageId
    }

    private let queue = GGAntiDeleteAccounts.shared.queue
    private var pending: ArraySlice<Request> = []
    private var queued = Set<Request>()
    private var active: [Request: MetaDisposable] = [:]
    private let concurrencyLimit = 3

    private init() {
    }

    /// Called inside the replay transaction. Only enqueue identifiers; fetch after commit.
    func enqueue(_ request: GGIncomingMessagesRequest) {
        guard GGAntiDeleteMediaPrefetch.isEnabled, let accountId = request.accountId else {
            return
        }
        let policy = GGAntiDeletePolicy.current(account: accountId)
        var allowedPeers: [PeerId: Bool] = [:]
        var requests: [Request] = []
        for id in request.ids {
            let allowed: Bool
            if let cached = allowedPeers[id.peerId] {
                allowed = cached
            } else {
                let peer = request.transaction.getPeer(id.peerId)
                allowed = !policy.isExcluded(chatPeerId: id.peerId, chatPeer: peer, kind: ggAntiDeleteChatKind(peer))
                allowedPeers[id.peerId] = allowed
            }
            if allowed {
                requests.append(Request(accountId: accountId, messageId: id))
            }
        }
        if requests.isEmpty {
            return
        }
        self.queue.justDispatch {
            for item in requests where self.queued.insert(item).inserted {
                self.pending.append(item)
            }
            self.pump()
        }
    }

    func removeAccount(_ accountId: AccountRecordId) {
        self.queue.justDispatch {
            self.pending = ArraySlice(self.pending.filter { $0.accountId != accountId })
            self.queued = Set(self.queued.filter { $0.accountId != accountId })
            for request in Array(self.active.keys) where request.accountId == accountId {
                self.active.removeValue(forKey: request)?.dispose()
            }
            self.pump()
        }
    }

    private func pump() {
        while self.active.count < self.concurrencyLimit, let request = self.pending.popFirst() {
            guard GGAntiDeleteMediaPrefetch.isEnabled, let postbox = GGAntiDeleteAccounts.shared.postbox(for: request.accountId) else {
                self.queued.remove(request)
                continue
            }

            let disposable = MetaDisposable()
            self.active[request] = disposable
            let signal = postbox.transaction { transaction -> Message? in
                guard GGAntiDeleteMediaPrefetch.isEnabled,
                      let message = transaction.getMessage(request.messageId),
                      message.flags.contains(.Incoming), !message.hasMediaViewTimer else {
                    return nil
                }
                let peer = transaction.getPeer(message.id.peerId)
                let policy = GGAntiDeletePolicy.current(account: request.accountId)
                guard policy.enabled, !policy.isExcluded(chatPeerId: message.id.peerId, chatPeer: peer, kind: ggAntiDeleteChatKind(peer)) else {
                    return nil
                }
                return message
            }
            |> deliverOn(self.queue)
            |> mapToSignal { message -> Signal<Void, NoError> in
                guard let message, GGAntiDeleteMediaPrefetch.isEnabled else {
                    return .single(())
                }
                let fetches = GGAntiDeleteMediaArchive.resources(of: message).compactMap { item -> Signal<Void, NoError>? in
                    guard let file = item.media as? TelegramMediaFile,
                          file.isVoice || file.isInstantVideo,
                          postbox.mediaBox.completedResourcePath(id: item.resource.id) == nil else {
                        return nil
                    }
                    let reference = AnyMediaReference.message(message: MessageReference(message), media: file).resourceReference(item.resource)
                    return Signal<Void, NoError> { subscriber in
                        return fetchedMediaResource(mediaBox: postbox.mediaBox, userLocation: .peer(message.id.peerId), userContentType: item.contentType, reference: reference, continueInBackground: true).start(error: { _ in
                            subscriber.putNext(())
                            subscriber.putCompletion()
                        }, completed: {
                            subscriber.putNext(())
                            subscriber.putCompletion()
                        })
                    }
                }
                if fetches.isEmpty {
                    return .single(())
                }
                return combineLatest(fetches)
                |> map { _ in () }
            }
            |> timeout(120.0, queue: self.queue, alternate: .single(()))
            |> deliverOn(self.queue)

            disposable.set(signal.start(completed: {
                self.queue.justDispatch {
                    guard self.active[request] === disposable else {
                        return
                    }
                    self.active.removeValue(forKey: request)?.dispose()
                    self.queued.remove(request)
                    self.pump()
                }
            }))
        }
        if self.pending.isEmpty {
            self.pending = []
        }
    }
}
