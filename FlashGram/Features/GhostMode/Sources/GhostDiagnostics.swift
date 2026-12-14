import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import ItemListUI
import PresentationDataUtils
import GGCore
import GGSettingsUI
import GGFeaturesShared

/// «Проверка приватности» in «Приватность» › «Следы»: every switch that decides what other people
/// see, in one list, with what it does right now. The screen aggregates the settings of ghost mode,
/// messages and security; it reads switches and counters only — never message texts, chats or
/// contacts — so it is safe to open at any time and adds no content to the settings file.
enum GGGhostDiagnostics {
    static let tab = GGMenuTabID("privacy.diagnostics")
    static let rowId = "ghostMode.diagnostics"

    static func register() {
        GGMenuRegistry.register(tab: GGMenuTabDescriptor(
            id: GGGhostDiagnostics.tab,
            parent: .category(.privacy),
            title: { GGStrings.GhostMode.Diagnostics.title },
            makeScreen: { context in
                return ggGhostDiagnosticsController(menuContext: context)
            },
            searchKeywords: { [GGStrings.GhostMode.Diagnostics.info] }
        ))
        // Order 400: the section's own rows are 100/200/300 (GGGhostTraces).
        GGMenuRegistry.register(GGMenuRow(
            id: GGGhostDiagnostics.rowId,
            section: .privacyTraces,
            order: 400,
            title: { GGStrings.GhostMode.Diagnostics.title },
            subtitle: { GGStrings.GhostMode.Diagnostics.info },
            icon: .bundle("Chat/Context Menu/Privacy"),
            kind: .tab(GGGhostDiagnostics.tab),
            label: { context in
                return GGGhostSettings.isEnabled.value(for: context.accountID) ? GGStrings.GhostMode.Diagnostics.stateOn : GGStrings.GhostMode.Diagnostics.stateOff
            }
        ))
    }

    /// What the list shows; computed from the settings of the account the menu is open for.
    static func entries(account: GGAccountID) -> [GGGhostDiagnosticsEntry] {
        let ghost = GGGhostSettings.isEnabled.value(for: account)
        let hidden = GGStrings.GhostMode.Diagnostics.stateHidden
        let visible = GGStrings.GhostMode.Diagnostics.stateVisible
        let on = GGStrings.GhostMode.Diagnostics.stateOn
        let off = GGStrings.GhostMode.Diagnostics.stateOff

        func ghostState(_ setting: GGAccountSetting<Bool>) -> String {
            // Without ghost mode the switch does nothing, and the check must say what really happens.
            return ghost && setting.value(for: account) ? hidden : visible
        }

        var rows: [(String, String)] = []
        rows.append((GGStrings.GhostMode.Menu.group, ghost ? on : off))
        rows.append((GGStrings.GhostMode.Menu.hideReadReceipts, ghostState(GGGhostSettings.hideReadReceipts)))
        rows.append((GGStrings.GhostMode.Menu.hideStoryViews, ghostState(GGGhostSettings.hideStoryViews)))
        rows.append((GGStrings.GhostMode.Menu.hideOnline, ghostState(GGGhostSettings.hideOnline)))
        rows.append((GGStrings.GhostMode.Menu.hideTyping, ghostState(GGGhostSettings.hideTyping)))
        rows.append((GGStrings.GhostMode.Menu.readOnAction, ghost && GGGhostSettings.readOnAction.value(for: account) ? on : off))
        rows.append((GGStrings.GhostMode.SendDelay.toggle, GGGhostSettings.sendDelayEnabled.value(for: account) ? on : off))
        rows.append((GGStrings.GhostMode.Blocked.toggle, GGGhostSettings.hideBlockedMessages.value(for: account) ? hidden : visible))
        rows.append((GGStrings.Security.Folder.protectChats, GGSecuritySettings.secretFolderProtectChats.value(for: account) ? on : off))
        rows.append((GGStrings.Security.Screenshot.toggle, GGSecuritySettings.screenshotPrivacy.value ? hidden : visible))
        rows.append((GGStrings.GhostMode.Traces.hidePhone, GGGhostSettings.hidePhoneInSettings.value ? hidden : visible))
        let exceptions = ghost ? GGGhostSettings.exceptions.value(for: account).count : 0
        rows.append((GGStrings.GhostMode.Diagnostics.exceptions, "\(exceptions)"))

        var entries: [GGGhostDiagnosticsEntry] = [.text(GGStrings.GhostMode.Diagnostics.info)]
        for (index, row) in rows.enumerated() {
            entries.append(.row(index, row.0, row.1))
        }
        entries.append(.footer(GGStrings.GhostMode.Diagnostics.footer))
        return entries
    }
}

enum GGGhostDiagnosticsEntry: ItemListNodeEntry {
    case text(String)
    case row(Int, String, String)
    case footer(String)

    /// The intro text, the rows and the footer are separate blocks, as on the exception screens.
    var section: ItemListSectionId {
        switch self {
        case .text:
            return 0
        case .row:
            return 1
        case .footer:
            return 2
        }
    }

    var stableId: Int {
        switch self {
        case .text:
            return 0
        case let .row(index, _, _):
            return 100 + index
        case .footer:
            return Int.max
        }
    }

    static func ==(lhs: GGGhostDiagnosticsEntry, rhs: GGGhostDiagnosticsEntry) -> Bool {
        switch lhs {
        case let .text(text):
            if case let .text(rhsText) = rhs {
                return text == rhsText
            }
            return false
        case let .row(index, title, value):
            if case let .row(rhsIndex, rhsTitle, rhsValue) = rhs {
                return index == rhsIndex && title == rhsTitle && value == rhsValue
            }
            return false
        case let .footer(text):
            if case let .footer(rhsText) = rhs {
                return text == rhsText
            }
            return false
        }
    }

    static func <(lhs: GGGhostDiagnosticsEntry, rhs: GGGhostDiagnosticsEntry) -> Bool {
        return lhs.stableId < rhs.stableId
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        switch self {
        case let .text(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .row(_, title, value):
            // Read-only: nothing to open, and a tap must not flash the row.
            let item = ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: value, sectionId: self.section, style: .blocks, disclosureStyle: .none, action: nil)
            item.selectable = false
            return item
        case let .footer(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        }
    }
}

func ggGhostDiagnosticsController(menuContext: GGMenuContext) -> ViewController {
    let context = menuContext.context
    let account = context.account.id.gg
    let signal = combineLatest(queue: .mainQueue(),
        context.sharedContext.presentationData,
        GGSettingsStore.shared.revision,
        GGLocalization.shared.languageCodeSignal
    )
    |> map { presentationData, _, _ -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let controllerState = ItemListControllerState(
            presentationData: ItemListPresentationData(presentationData),
            title: .text(GGStrings.GhostMode.Diagnostics.title),
            leftNavigationButton: nil,
            rightNavigationButton: nil,
            backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back),
            animateChanges: false
        )
        let listState = ItemListNodeState(
            presentationData: ItemListPresentationData(presentationData),
            entries: GGGhostDiagnostics.entries(account: account),
            style: .blocks,
            animateChanges: false
        )
        return (controllerState, (listState, 0))
    }
    let controller = ItemListController(context: context, state: signal)
    controller.showsFlashStorm = true
    return controller
}
