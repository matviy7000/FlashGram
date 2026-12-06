import Foundation
import UIKit
import Display
import Postbox
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import PresentationDataUtils
import AccountContext
import ContextUI
import AppBundle
import TextFormat
import TranslateUI
import GGCore
import GGHooks
import GGFeaturesShared

/// Translation shortcuts in the Send menu. The list is configurable per account.
///
/// The items reach the menu through `GGChatScreenHooks.sendMenuItems`
/// (ChatSendMessageContextScreen shows them as `additionalItems`).
enum GGOutgoingLanguageMenu {
    static func register() {
        // A chat's translation shows without Premium (always since W6-SGD, as in Swiftgram).
        GGChatScreenHooks.translatesChatsWithoutPremium.register({
            return GGMessagesPolicy.translatesChatsWithoutPremium
        })
        GGChatScreenHooks.sendMenuItems.register({ menu in
            return GGOutgoingLanguageMenu.items(menu)
        })
    }

    static func items(_ menu: GGSendMenuContext) -> [ContextMenuItem] {
        let context = menu.context
        let peerId = menu.peerId
        let inputText = menu.inputState.inputText
        if peerId.namespace == Namespaces.Peer.SecretChat {
            return []
        }
        let text = inputText.string
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return []
        }
        let canTranslate = chatInputContent(from: inputText) == menu.inputState.content
        let language = GGMessagesPolicy.outgoingLanguage(accountId: context.account.id, peerId: peerId) ?? menu.predictedLanguage
        let languages = self.quickLanguages(context: context)
        var items: [ContextMenuItem] = []
        if let language, languages.contains(language), canTranslate {
            items.append(.action(ContextMenuActionItem(text: GGStrings.Translation.Send.translateTo(language: GGTranslationMenu.languageName(language)), icon: { theme in
                return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Translate"), color: theme.contextMenu.primaryColor)
            }, action: { _, _ in
                menu.dismiss()
                GGOutgoingLanguageMenu.translateInput(menu, toLang: language)
            })))
        }
        if canTranslate, menu.sendTranslatedInput != nil {
            for code in languages {
                items.append(.action(ContextMenuActionItem(
                    text: GGStrings.Translation.Send.translateAndSend(language: GGTranslationMenu.languageName(code)),
                    icon: { theme in
                        generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Translate"), color: theme.contextMenu.primaryColor)
                    },
                    action: { _, _ in
                        menu.dismiss()
                        GGOutgoingLanguageMenu.translateInput(menu, toLang: code, send: true)
                    }
                )))
            }
        }
        items.append(.action(ContextMenuActionItem(text: GGStrings.Translation.Send.manageLanguages, icon: { theme in
            return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Globe"), color: theme.contextMenu.primaryColor)
        }, action: { _, _ in
            menu.dismiss()
            self.manageLanguages(context: context, present: menu.present)
        })))
        return items
    }

    static func translateInput(_ menu: GGSendMenuContext, toLang: String, send: Bool = false) {
        guard GGDraftGuard.isCurrent(original: menu.inputState, current: menu.currentInputState()) else {
            return
        }
        let inputText = menu.inputState.inputText
        // Language can still be remembered for this chat, but translating a flattened heading,
        // list or attachment would destroy it. Leave such a draft untouched.
        guard chatInputContent(from: inputText) == menu.inputState.content else {
            return
        }
        let entities = GGTranslateBeforeSending.protectedEntities(inputText)
        let _ = (menu.context.engine.messages.translate(text: inputText.string, toLang: toLang, entities: entities)
        |> `catch` { _ -> Signal<(String, [MessageTextEntity])?, NoError> in .single(nil) }
        |> deliverOnMainQueue).startStandalone(next: { result in
            guard GGDraftGuard.isCurrent(original: menu.inputState, current: menu.currentInputState()) else { return }
            guard let result, !result.0.isEmpty else {
                if send {
                    let data = menu.context.sharedContext.currentPresentationData.with { $0 }
                    menu.present(textAlertController(context: menu.context, title: nil, text: GGStrings.Translation.Error.title, actions: [
                        TextAlertAction(type: .defaultAction, title: data.strings.Common_OK, action: {})
                    ]))
                }
                return
            }
            let translated = ChatTextInputState(inputText: chatInputStateStringWithAppliedEntities(result.0, entities: result.1))
            if send {
                menu.sendTranslatedInput?(menu.inputState, translated)
            } else {
                menu.updateInput { current in
                    return GGDraftGuard.isCurrent(original: menu.inputState, current: current) ? translated : current
                }
            }
        })
    }

    private static let availableLanguages: [String] = {
        var seen = Set<String>()
        return (popularTranslationLanguages + supportedTranslationLanguages.sorted()).filter { seen.insert($0).inserted }
    }()

    private static func quickLanguages(context: AccountContext) -> [String] {
        let supported = Set(self.availableLanguages)
        var seen = Set<String>()
        return GGMessagesSettings.quickSendLanguages.value(for: context.account.id.gg)
            .filter { supported.contains($0) && seen.insert($0).inserted }
    }

    private static func manageLanguages(context: AccountContext, present: @escaping (ViewController) -> Void) {
        let active = self.quickLanguages(context: context)
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        let sheet = ActionSheetController(presentationData: presentationData)
        let addable = self.availableLanguages.filter { !active.contains($0) }
        var directions: [ActionSheetItem] = []
        if !addable.isEmpty {
            directions.append(ActionSheetButtonItem(title: GGStrings.Translation.Send.addLanguage, color: .accent, action: { [weak sheet] in
                guard let sheet else { return }
                self.pickLanguage(context: context, sheet: sheet, presentationData: presentationData, languages: addable, adding: true)
            }))
        }
        if !active.isEmpty {
            directions.append(ActionSheetButtonItem(title: GGStrings.Translation.Send.removeLanguage, color: .accent, action: { [weak sheet] in
                guard let sheet else { return }
                self.pickLanguage(context: context, sheet: sheet, presentationData: presentationData, languages: active, adding: false)
            }))
        }
        sheet.setItemGroups([ActionSheetItemGroup(items: directions), self.cancelGroup(sheet, presentationData: presentationData)])
        present(sheet)
    }

    private static func pickLanguage(context: AccountContext, sheet: ActionSheetController, presentationData: PresentationData, languages: [String], adding: Bool) {
        let items: [ActionSheetItem] = languages.map { code in
            ActionSheetButtonItem(title: GGTranslationMenu.languageName(code), color: .accent, action: { [weak sheet] in
                let current = self.quickLanguages(context: context).filter { $0 != code }
                GGMessagesSettings.quickSendLanguages.set(adding ? current + [code] : current, for: context.account.id.gg)
                sheet?.dismissAnimated()
            })
        }
        sheet.setItemGroups([ActionSheetItemGroup(items: items), self.cancelGroup(sheet, presentationData: presentationData)])
    }

    private static func cancelGroup(_ sheet: ActionSheetController, presentationData: PresentationData) -> ActionSheetItemGroup {
        return ActionSheetItemGroup(items: [
            ActionSheetButtonItem(title: presentationData.strings.Common_Cancel, color: .accent, font: .bold, action: { [weak sheet] in
                sheet?.dismissAnimated()
            })
        ])
    }
}

/// SG-E2, the translate button next to a message in another language: the decision is here
/// (registered in GGInputAndGestures); the bubble draws the button and opens Telegram's translation.
enum GGQuickTranslateButton {
    /// The language to translate from when the button should be shown; nil = no button.
    static func sourceLanguage(message: Message, context: AccountContext) -> String? {
        guard GGMessagesSettings.quickTranslateButton.value else {
            return nil
        }
        if message.id.peerId.namespace == Namespaces.Peer.SecretChat || message.text.count < 4 {
            return nil
        }
        if message.isCopyProtected() {
            return nil
        }
        guard let language = GGSystemTranslate.detectLanguage(message.text) else {
            return nil
        }
        var interfaceLanguage = context.sharedContext.currentPresentationData.with { $0 }.strings.baseLanguageCode
        if interfaceLanguage.hasSuffix("-raw") {
            interfaceLanguage = String(interfaceLanguage.dropLast(4))
        }
        if normalizeTranslationLanguage(language) == normalizeTranslationLanguage(interfaceLanguage) {
            return nil
        }
        if !supportedTranslationLanguages.contains(normalizeTranslationLanguage(language)) {
            return nil
        }
        return language
    }
}
