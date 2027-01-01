import Foundation
import UIKit
import UniformTypeIdentifiers
import AccountContext
import Display
import GGCore
import GGHooks
import GGShareLink
import OverlayStatusController
import ShareItems
import ShareItemsImpl
import SwiftSignalKit
import TelegramCore
import UndoUI

/// Receives what the share extension hands over and asks for the chats, as Telegram's own extension does.
public enum GGShareModule {
    private static var receiver: GGShareReceiver?

    private static var root: URL {
        return FileManager.default.temporaryDirectory.appendingPathComponent("FlashGram-Share", isDirectory: true)
    }

    public static func register() {
        assert(Thread.isMainThread)
        // What an earlier run has received was sent or given up long ago.
        let root = self.root
        DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: root) }
        GGLifecycleHooks.openURL.register({ url, context, _ in
            guard GGCore.isFlashGramURL(url), url.host?.lowercased() == GGShareLink.host else { return false }
            if let link = GGShareLink.parse(url) { self.receive(id: link.id, port: link.port, context: context) }
            return true
        }, order: 10)
    }

    private static func receive(id: UUID, port: UInt16, context: AccountContext) {
        self.receiver?.cancel()
        let data = context.sharedContext.currentPresentationData.with { $0 }
        let receiver = GGShareReceiver(id: id, port: port, key: GGShareLink.key(), directory: self.root.appendingPathComponent(id.uuidString, isDirectory: true))
        self.receiver = receiver
        let status = OverlayStatusController(style: data.theme.overallDarkAppearance ? .dark : .light, type: .loading(cancelled: { receiver.cancel() }))
        // A photo is here before anybody could read a status.
        var isWaiting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if isWaiting { context.sharedContext.mainWindow?.present(status, on: .root) }
        }
        receiver.start { result in
            DispatchQueue.main.async {
                isWaiting = false
                status.dismiss()
                guard self.receiver === receiver else { return }
                self.receiver = nil
                switch result {
                case let .success(items):
                    self.chooseChats(items, context: context)
                case .failure:
                    let data = context.sharedContext.currentPresentationData.with { $0 }
                    context.sharedContext.mainWindow?.present(UndoOverlayController(
                        presentationData: data,
                        content: .info(title: nil, text: GGStrings.Share.receiveFailed, timeout: nil, customUndoText: nil),
                        action: { _ in return false }
                    ), on: .root)
                }
            }
        }
    }

    private static func provider(for item: GGShareReceiver.Item) -> NSItemProvider? {
        switch item.manifest.kind {
        case .text:
            return NSItemProvider(item: item.manifest.text as NSString, typeIdentifier: UTType.plainText.identifier)
        case .url:
            return URL(string: item.manifest.text).map { NSItemProvider(item: $0 as NSURL, typeIdentifier: UTType.url.identifier) }
        case .file:
            guard let url = item.url else { return nil }
            // A type `TGItemProviderSignals` looks for: a video, music and a picture are sent as such, the rest as a file.
            let type = UTType(item.manifest.type) ?? UTType(filenameExtension: url.pathExtension) ?? .data
            if type.conforms(to: .movie) || type.conforms(to: .audio) || type.conforms(to: .image) {
                return NSItemProvider(item: url as NSURL, typeIdentifier: type.identifier)
            }
            return NSItemProvider(item: url as NSURL, typeIdentifier: UTType.fileURL.identifier)
        }
    }

    private static func chooseChats(_ items: [GGShareReceiver.Item], context: AccountContext) {
        // An item each: `TGItemProviderSignals` keeps only the link of an item that has one.
        let inputItems = items.compactMap(self.provider(for:)).map { provider -> NSExtensionItem in
            let item = NSExtensionItem()
            item.attachments = [provider]
            return item
        }
        guard !inputItems.isEmpty else { return }
        let subject = ShareControllerSubject.fromExternal(inputItems.count, { peerIds, threadIds, requireStars, additionalText, account, silently in
            guard let peerId = peerIds.first, let account = account as? ShareControllerAppAccountContext,
                  let signals = TGItemProviderSignals.itemSignals(forInputItems: inputItems) else { return .single(.done) }
            return preparedShareItems(postbox: account.stateManager.postbox, network: account.stateManager.network, to: peerId, dataItems: signals)
            |> mapError { error -> ShareControllerError in
                switch error {
                case .generic: return .generic
                case let .fileTooBig(size): return .fileTooBig(size)
                }
            }
            |> mapToSignal { state -> Signal<ShareControllerExternalStatus, ShareControllerError> in
                switch state {
                case let .preparing(long): return .single(.preparing(long))
                case let .progress(value): return .single(.progress(value))
                // A contact arrives as a file, so nothing has to be asked about it.
                case .userInteractionRequired: return .single(.done)
                case let .done(contents):
                    return sentShareItems(accountPeerId: account.accountPeerId, postbox: account.stateManager.postbox, network: account.stateManager.network,
                                          stateManager: account.stateManager, auxiliaryMethods: account.context.account.auxiliaryMethods, to: peerIds,
                                          threadIds: threadIds, requireStars: requireStars, items: contents, silently: silently, additionalText: additionalText)
                    |> map { value -> ShareControllerExternalStatus in .progress(value) }
                    |> `catch` { _ -> Signal<ShareControllerExternalStatus, NoError> in .complete() }
                    |> then(.single(.done))
                    |> castError(ShareControllerError.self)
                }
            }
        })
        let controller = context.sharedContext.makeShareScreen(context: context, params: ShareControllerParams(subject: subject, externalShare: false))
        context.sharedContext.applicationBindings.dismissNativeController()
        context.sharedContext.mainWindow?.present(controller, on: .root)
    }
}
