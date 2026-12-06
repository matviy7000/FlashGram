import Foundation
import UIKit
import Display
import Postbox
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import AsyncDisplayKit
import ChatTextInputActionButtonsNode
import ChatTextInputPanelNode
import ObjectiveC
import ContextUI
import AppBundle
import PromptUI
import GGCore
import GGHooks
import GGSettingsUI
import GGFeaturesShared

/// «Шаблоны ответов»: a local list of ready replies that goes into the long-press menu of the
/// Send button (no Telegram Business account needed, nothing is uploaded). The list itself is a
/// setting; the menu only inserts the text into the input field, it never sends anything.
private var ggTemplateButtonKey: UInt8 = 0

enum GGReplyTemplates {
    /// The list is a convenience, not a database: enough for a few answers, small in the settings file.
    static let maximumCount = GGReplyTemplateLimits.maximumCount
    /// A menu with every template would be unusable; the rest stay reachable from the list screen.
    static let maximumMenuItems = 10

    static func register() {
        GGChatScreenHooks.sendMenuItems.register({ menu in
            return GGReplyTemplates.items(menu)
        })
        GGInputBarHooks.bottomAccessory.register({ request, offset in
            return GGReplyTemplates.layoutButton(request, offset: offset)
        }, order: 300)
    }

    private static func layoutButton(_ request: GGInputBarAccessoryRequest, offset: CGFloat) -> CGFloat {
        let host = request.hostView
        let previous = objc_getAssociatedObject(host, &ggTemplateButtonKey) as? UIButton
        let templates = GGMessagesSettings.replyTemplates.value
        guard request.isFocused, request.allowsQuoteAndSpoiler, !templates.isEmpty,
              let panel = host.asyncdisplaykit_node as? ChatTextInputPanelNode else {
            previous?.removeFromSuperview()
            objc_setAssociatedObject(host, &ggTemplateButtonKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            return 0
        }
        let button = previous ?? UIButton(type: .system)
        if previous == nil {
            button.setImage(UIImage(systemName: "text.bubble"), for: .normal)
            button.showsMenuAsPrimaryAction = true
            button.layer.cornerRadius = 12
            host.addSubview(button)
            objc_setAssociatedObject(host, &ggTemplateButtonKey, button, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        let title = GGStrings.Sending.Templates.title
        button.accessibilityLabel = title
        button.backgroundColor = request.theme.chat.inputPanel.inputBackgroundColor
        button.tintColor = request.theme.chat.inputPanel.panelControlColor
        button.menu = UIMenu(title: title, children: templates.map { template in
            UIAction(title: GGReplyTemplates.menuTitle(template)) { [weak panel] _ in
                panel?.interfaceInteraction?.updateTextInputStateAndMode { state, mode in
                    (GGReplyTemplateInsertion.inserting(template, into: state), mode)
                }
            }
        })
        request.transition.updateFrame(view: button, frame: CGRect(x: request.contentFrame.minX + 8, y: request.contentFrame.maxY + offset + 4, width: 44, height: 40))
        return 48
    }

    // MARK: Send button's menu

    static func items(_ menu: GGSendMenuContext) -> [ContextMenuItem] {
        // Keep the local-template convenience out of secret chats.
        if menu.peerId.namespace == Namespaces.Peer.SecretChat {
            return []
        }
        let templates = GGMessagesSettings.replyTemplates.value
        if templates.isEmpty {
            return []
        }
        var items: [ContextMenuItem] = []
        for template in templates.prefix(GGReplyTemplates.maximumMenuItems) {
            items.append(.action(ContextMenuActionItem(text: GGReplyTemplates.menuTitle(template), icon: { theme in
                return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Reply"), color: theme.contextMenu.primaryColor)
            }, action: { _, _ in
                menu.dismiss()
                menu.updateInput { state in
                    return GGReplyTemplateInsertion.inserting(template, into: state)
                }
            })))
        }
        return items
    }

    /// One line for the context menu; the item draws it with an ellipsis if it does not fit.
    private static func menuTitle(_ template: String) -> String {
        let line = template
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if line.count > 120 {
            return String(line.prefix(120))
        }
        return line
    }

    // MARK: Screen

    static func makeScreen(menuContext: GGMenuContext) -> ViewController {
        let context = menuContext.context
        func edit(index: Int?) {
            let templates = GGMessagesSettings.replyTemplates.value
            let current = index.flatMap { $0 < templates.count ? templates[$0] : nil }
            menuContext.present(promptController(context: context, text: GGStrings.Sending.Templates.prompt, value: current, characterLimit: GGReplyTemplateLimits.maximumCharacters, apply: { value in
                guard let template = value?.trimmingCharacters(in: .whitespacesAndNewlines), !template.isEmpty else {
                    return
                }
                var updated = GGMessagesSettings.replyTemplates.value
                if let index, index < updated.count {
                    updated[index] = template
                } else {
                    guard updated.count < GGReplyTemplates.maximumCount else {
                        menuContext.presentToast(GGStrings.Sending.Templates.limit(count: GGReplyTemplates.maximumCount))
                        return
                    }
                    updated.append(template)
                }
                GGMessagesSettings.replyTemplates.set(updated)
            }))
        }
        return ggMakeEditableListScreen(context: context, content: {
            let items = GGMessagesSettings.replyTemplates.value.enumerated().map { index, template in
                return GGEditableListItem(id: "\(index)", title: GGReplyTemplates.menuTitle(template))
            }
            return GGEditableListContent(
                title: GGStrings.Sending.Templates.title,
                addTitle: GGStrings.Sending.Templates.add,
                emptyText: GGStrings.Sending.Templates.empty,
                footer: GGStrings.Sending.Templates.footer,
                items: items
            )
        }, add: {
            edit(index: nil)
        }, select: { id in
            guard let index = Int(id) else {
                return
            }
            ggPresentActionSheet(context: context, title: nil, actions: [
                (GGStrings.Sending.Templates.edit, false, {
                    edit(index: index)
                }),
                (GGStrings.Sending.Templates.delete, true, {
                    var templates = GGMessagesSettings.replyTemplates.value
                    if index < templates.count {
                        templates.remove(at: index)
                        GGMessagesSettings.replyTemplates.set(templates)
                    }
                })
            ], present: { menuContext.present($0) })
        })
    }
}
