import Foundation
import UIKit
import Display
import Postbox
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import PresentationDataUtils
import AlertComponent
import OverlayStatusController
import TextFormat
import GGCore
import GGHooks
import GGFeaturesShared

/// «Переводить перед отправкой»: a UI step before the message is enqueued (the core text stages run
/// afterwards on the translated text). One implementation for both old variants: the language set
/// for this chat in the send menu (SG-E3) wins, otherwise the general language of the setting.
/// Secret chats are never sent to a translation service.
enum GGTranslateBeforeSending {
    static func register() {
        GGChatScreenHooks.willSendText.register({ request, proceed in
            return GGTranslateBeforeSending.intercept(request, proceed: proceed)
        })
        GGChatScreenHooks.lifecycle.register({ event, screen in
            if case .willDisappear = event, let owner = screen.composerOwner {
                let key = ObjectIdentifier(owner)
                if let attempt = GGTranslateBeforeSending.pending[key] {
                    GGTranslateBeforeSending.finish(key, attempt: attempt, dismissAlert: true)
                }
            }
        })
        GGLifecycleHooks.applicationDidEnterBackground.register({
            for (key, attempt) in Array(GGTranslateBeforeSending.pending) {
                GGTranslateBeforeSending.finish(key, attempt: attempt, dismissAlert: true)
            }
        })
    }

    static func targetLanguage(context: AccountContext, peerId: PeerId) -> String {
        if let language = GGMessagesPolicy.outgoingLanguage(accountId: context.account.id, peerId: peerId) {
            return language
        }
        return GGMessagesSettings.translateBeforeSendingLanguage.value
    }

    /// One translation on its way, per chat screen. A second press on the same screen is absorbed:
    /// it would send the original text under the translation that is about to replace it. Keyed by
    /// the screen, so two chats can translate at the same time.
    private final class Pending {
        let disposable = MetaDisposable()
        var hasResponse = false
        weak var progress: OverlayStatusController?
        weak var alert: AlertScreen?
    }

    private static var pending: [ObjectIdentifier: Pending] = [:]

    private static func key(for request: GGComposedTextRequest) -> ObjectIdentifier {
        if let screen = request.screen {
            return ObjectIdentifier(screen)
        }
        // No screen to name: the account stands for it, which is only less precise when two chats
        // of one account send at the same moment.
        return ObjectIdentifier(request.context.account)
    }

    /// The entities the services must leave as they are: the composer's formatting plus what the send
    /// path detects itself — links, `/commands`, `#hashtags`, `@mentions`, phone numbers.
    static func protectedEntities(_ inputText: NSAttributedString) -> [MessageTextEntity] {
        return generateTextEntities(inputText.string, enabledTypes: .all, currentEntities: generateChatInputTextEntities(inputText))
    }

    private static func intercept(_ request: GGComposedTextRequest, proceed: @escaping () -> Void) -> Bool {
        let key = GGTranslateBeforeSending.key(for: request)
        if GGTranslateBeforeSending.pending[key] != nil {
            // Also absorb presses while preview/failure is on screen, even if the draft or setting
            // changed meanwhile. Only that attempt's guarded action may send.
            return true
        }
        guard GGMessagesSettings.translateBeforeSending.value else {
            return false
        }
        guard let peerId = request.chatLocation.peerId, peerId.namespace != Namespaces.Peer.SecretChat else {
            return false
        }
        let inputText = request.state.inputText
        let text = inputText.string
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        // Structured composer content (headings, lists, media blocks) can not be rebuilt from
        // translated plain text without losing its structure: such messages are sent as typed.
        if chatInputContent(from: inputText) != request.state.content {
            return false
        }
        guard GGDraftGuard.isCurrent(original: request.state, current: request.currentState?()), request.context.sharedContext.mainWindow != nil else {
            return false
        }
        let context = request.context
        let toLang = GGTranslateBeforeSending.targetLanguage(context: context, peerId: peerId)
        let entities = GGTranslateBeforeSending.protectedEntities(inputText)
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }

        let attempt = Pending()
        GGTranslateBeforeSending.pending[key] = attempt
        let cancel: () -> Void = {
            GGTranslateBeforeSending.finish(key, attempt: attempt)
        }
        let sendOriginal: () -> Void = {
            guard GGTranslateBeforeSending.pending[key] === attempt else {
                return
            }
            let isCurrent = GGDraftGuard.isCurrent(original: request.state, current: request.currentState?())
            cancel()
            if isCurrent {
                proceed()
            }
        }
        let progress = OverlayStatusController(style: presentationData.theme.overallDarkAppearance ? .dark : .light, type: .loading(cancelled: {
            cancel()
        }))
        attempt.progress = progress
        context.sharedContext.mainWindow?.present(progress, on: .root)

        func failed() {
            guard GGDraftGuard.isCurrent(original: request.state, current: request.currentState?()), context.sharedContext.mainWindow != nil else {
                cancel()
                return
            }
            attempt.alert = GGTranslateBeforeSending.presentFailure(context: context, text: text, proceed: sendOriginal, cancelled: cancel)
        }

        attempt.disposable.set((context.engine.messages.translate(text: text, toLang: toLang, entities: entities)
        |> deliverOnMainQueue).start(next: { [weak progress] result in
            guard GGTranslateBeforeSending.pending[key] === attempt, !attempt.hasResponse else {
                return
            }
            attempt.hasResponse = true
            progress?.dismiss()
            guard GGDraftGuard.isCurrent(original: request.state, current: request.currentState?()) else {
                cancel()
                return
            }
            guard let result, !result.0.isEmpty else {
                failed()
                return
            }
            let translated = ChatTextInputState(inputText: chatInputStateStringWithAppliedEntities(result.0, entities: result.1))
            let apply: () -> Void = {
                guard GGTranslateBeforeSending.pending[key] === attempt else {
                    return
                }
                let isCurrent = GGDraftGuard.isCurrent(original: request.state, current: request.currentState?())
                cancel()
                if isCurrent {
                    request.replace(translated)
                    proceed()
                }
            }
            if GGMessagesSettings.translateBeforeSendingPreview.value {
                guard context.sharedContext.mainWindow != nil else {
                    cancel()
                    return
                }
                attempt.alert = GGTranslateBeforeSending.presentPreview(context: context, original: text, translated: result.0, apply: apply, sendOriginal: sendOriginal, cancelled: cancel)
            } else {
                apply()
            }
        }, error: { [weak progress] _ in
            guard GGTranslateBeforeSending.pending[key] === attempt, !attempt.hasResponse else {
                return
            }
            attempt.hasResponse = true
            progress?.dismiss()
            failed()
        }, completed: { [weak progress] in
            if GGTranslateBeforeSending.pending[key] === attempt, !attempt.hasResponse {
                attempt.hasResponse = true
                progress?.dismiss()
                failed()
            }
        }))
        return true
    }

    private static func finish(_ key: ObjectIdentifier, attempt: Pending, dismissAlert: Bool = false) {
        guard GGTranslateBeforeSending.pending[key] === attempt else {
            return
        }
        GGTranslateBeforeSending.pending.removeValue(forKey: key)
        attempt.progress?.dismiss()
        attempt.progress = nil
        if dismissAlert {
            attempt.alert?.dismiss()
        }
        attempt.alert = nil
        // Cancelling from inside the signal's own callback would tear the connection down while it
        // is still delivering: the disposal runs on the next turn of the main queue instead.
        let disposable = attempt.disposable
        DispatchQueue.main.async {
            disposable.dispose()
        }
    }

    /// «Не удалось перевести»: the text is still in the composer; the user either gives up on this
    /// send or sends it untranslated.
    private static func presentFailure(context: AccountContext, text: String, proceed: @escaping () -> Void, cancelled: @escaping () -> Void) -> AlertScreen {
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        // AlertScreen runs the action before its dismissal callback. The context overload of
        // textAlertController returns only ViewController, which has no `dismissed` callback.
        let alert = AlertScreen(context: context, title: GGStrings.Translation.Error.title, text: text, actions: [
            AlertScreen.Action(title: presentationData.strings.Common_Cancel, type: .generic, action: cancelled),
            AlertScreen.Action(title: GGStrings.Translation.Error.sendOriginal, type: .default, action: {
                proceed()
            })
        ])
        alert.dismissed = { _ in cancelled() }
        context.sharedContext.mainWindow?.present(alert, on: .root)
        return alert
    }

    /// The translation in full before it goes out: Send translated, send what was typed, or close the
    /// alert and keep editing (the composer is untouched until one of the first two is chosen).
    private static func presentPreview(context: AccountContext, original: String, translated: String, apply: @escaping () -> Void, sendOriginal: @escaping () -> Void, cancelled: @escaping () -> Void) -> AlertScreen {
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        let alert = AlertScreen(context: context, title: GGStrings.Translation.BeforeSending.Preview.title, text: GGStrings.Translation.BeforeSending.Preview.text(original: original, translated: translated), actions: [
            AlertScreen.Action(title: presentationData.strings.Common_Cancel, type: .generic, action: cancelled),
            AlertScreen.Action(title: GGStrings.Translation.Error.sendOriginal, type: .generic, action: {
                sendOriginal()
            }),
            AlertScreen.Action(title: GGStrings.Translation.BeforeSending.Preview.send, type: .default, action: {
                apply()
            })
        ])
        alert.dismissed = { _ in cancelled() }
        context.sharedContext.mainWindow?.present(alert, on: .root)
        return alert
    }
}
