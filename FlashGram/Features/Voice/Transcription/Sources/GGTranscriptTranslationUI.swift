import Foundation
import UIKit
import Display
import SwiftSignalKit
import Postbox
import TelegramCore
import TelegramPresentationData
import AccountContext
import ItemListUI
import PresentationDataUtils
import TranslateUI
import GGCore

/// An explicit text-only request. Neither translated text nor entities are written to the message.
public enum GGTranscriptTranslationUI {
    public static func present(context: AccountContext, text: String, sourceLanguage: String?, navigation: NavigationController) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 256 * 1024 else { return }
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        var language = presentationData.strings.baseLanguageCode
        if language.hasSuffix("-raw") { language = String(language.dropLast(4)) }
        language = normalizeTranslationLanguage(language)
        if !supportedTranslationLanguages.contains(language) { language = "en" }
        let owner = GGTranscriptTranslationOwner(context: context, text: text, sourceLanguage: sourceLanguage, language: language)
        let controller = owner.makeController()
        controller.navigationPresentation = .modal
        owner.navigation = navigation
        navigation.pushViewController(controller)
    }
}

private struct GGTranscriptTranslationState: Equatable {
    var language: String
    var busy = false
    var result: String?
    var failed = false
}

private final class GGTranscriptTranslationOwner {
    let context: AccountContext
    let text: String
    let sourceLanguage: String?
    let promise: ValuePromise<GGTranscriptTranslationState>
    private var state: GGTranscriptTranslationState
    private let request = MetaDisposable()
    private var token: UUID?
    private var active = true
    weak var controller: ItemListController?
    weak var navigation: NavigationController?

    init(context: AccountContext, text: String, sourceLanguage: String?, language: String) {
        self.context = context
        self.text = text
        self.sourceLanguage = sourceLanguage
        self.state = GGTranscriptTranslationState(language: language)
        self.promise = ValuePromise(self.state, ignoreRepeated: true)
    }

    deinit { self.request.dispose() }

    private func publish() { self.promise.set(self.state) }

    func stop() {
        self.active = false
        self.token = nil // invalidate callbacks BEFORE disposal
        self.request.set(nil)
        self.state.busy = false
        self.publish()
    }

    func translate() {
        guard self.active, !self.state.busy else { return }
        let token = UUID()
        self.token = token
        self.state.busy = true
        self.state.failed = false
        self.state.result = nil
        self.publish()
        let language = self.state.language
        let disposable = MetaDisposable()
        self.request.set(disposable)
        disposable.set((self.context.engine.messages.translate(texts: [(self.text, [])], toLang: language, tone: .neutral)
        |> timeout(120.0, queue: Queue.mainQueue(), alternate: .fail(.generic))
        |> take(1)
        |> deliverOnMainQueue).start(next: { [weak self] values in
            guard let self, self.active, self.token == token else { return }
            self.token = nil
            self.state.busy = false
            if values.count == 1, let value = values.first?.0,
                !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.utf8.count <= 1024 * 1024 {
                self.state.result = value
            } else {
                self.state.failed = true
            }
            self.request.set(nil)
            self.publish()
        }, error: { [weak self] _ in
            self?.fail(token: token)
        }, completed: { [weak self] in
            // A provider completing without a response must not leave a perpetual spinner.
            self?.fail(token: token)
        }))
    }

    private func fail(token: UUID) {
        guard self.active, self.token == token else { return }
        self.token = nil
        self.state.busy = false
        self.state.failed = true
        self.request.set(nil)
        self.publish()
    }

    func chooseLanguage() {
        guard self.active, !self.state.busy, let navigation = self.navigation else { return }
        var seen = Set<String>()
        let codes = (popularTranslationLanguages + supportedTranslationLanguages).filter { seen.insert($0).inserted }
        let signal = self.context.sharedContext.presentationData
        |> map { presentationData -> (ItemListControllerState, (ItemListNodeState, GGTranscriptTranslationOwner)) in
            let data = ItemListPresentationData(presentationData)
            let entries = codes.enumerated().map { index, code in
                GGTranscriptTranslationEntry(id: Int32(index), section: 0, kind: .choice(code, Self.languageName(code)))
            }
            let state = ItemListControllerState(presentationData: data, title: .text(GGStrings.Voice.TranscriptTranslation.language), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back), animateChanges: false)
            return (state, (ItemListNodeState(presentationData: data, entries: entries, style: .blocks, animateChanges: false), self))
        }
        let controller = ItemListController(context: self.context, state: signal)
        controller.showsFlashStorm = true
        navigation.pushViewController(controller)
    }

    func select(_ code: String) {
        guard supportedTranslationLanguages.contains(code) else { return }
        self.token = nil
        self.request.set(nil)
        self.state = GGTranscriptTranslationState(language: code)
        self.publish()
        let _ = self.navigation?.popViewController(animated: true)
    }

    func makeController() -> ItemListController {
        let signal = combineLatest(queue: .mainQueue(), self.context.sharedContext.presentationData, self.promise.get())
        |> map { [self] presentationData, value -> (ItemListControllerState, (ItemListNodeState, GGTranscriptTranslationOwner)) in
            let data = ItemListPresentationData(presentationData)
            let target = Self.languageName(value.language)
            let source = self.sourceLanguage.map(Self.languageName) ?? "—"
            var entries: [GGTranscriptTranslationEntry] = [
                .init(id: 0, section: 0, kind: .header(GGStrings.Voice.TranscriptTranslation.original(language: source))),
                .init(id: 1, section: 0, kind: .text(self.text)),
                .init(id: 2, section: 1, kind: .language(target, value.busy)),
                .init(id: 3, section: 1, kind: .translate(value.busy ? GGStrings.Voice.TranscriptTranslation.loading : GGStrings.Voice.TranscriptTranslation.translate(language: target), value.busy)),
                .init(id: 4, section: 1, kind: .notice(GGStrings.Voice.TranscriptTranslation.notice))
            ]
            if let result = value.result {
                entries.append(.init(id: 5, section: 2, kind: .header(GGStrings.Voice.TranscriptTranslation.result(language: target))))
                entries.append(.init(id: 6, section: 2, kind: .text(result)))
            } else if value.failed {
                entries.append(.init(id: 7, section: 2, kind: .notice(GGStrings.Voice.TranscriptTranslation.failed)))
            }
            let close = ItemListNavigationButton(content: .text(presentationData.strings.Common_Close), style: .regular, enabled: true, action: { [weak self] in
                self?.stop()
                self?.controller?.dismiss()
            })
            let state = ItemListControllerState(presentationData: data, title: .text(GGStrings.Voice.TranscriptTranslation.title), leftNavigationButton: close, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back), animateChanges: false)
            return (state, (ItemListNodeState(presentationData: data, entries: entries, style: .blocks, animateChanges: false), self))
        }
        let controller = ItemListController(context: self.context, state: signal)
        controller.showsFlashStorm = true
        self.controller = controller
        controller.willDisappear = { [weak self] _ in self?.stop() }
        controller.didAppear = { [weak self] _ in self?.active = true }
        return controller
    }

    static func languageName(_ code: String) -> String {
        let locale = Locale(identifier: GGLocalization.shared.languageCode)
        let name = locale.localizedString(forLanguageCode: code) ?? code
        return name.prefix(1).uppercased() + name.dropFirst()
    }
}

private struct GGTranscriptTranslationEntry: ItemListNodeEntry {
    enum Kind: Equatable {
        case header(String)
        case text(String)
        case notice(String)
        case language(String, Bool)
        case translate(String, Bool)
        case choice(String, String)
    }
    let id: Int32
    let section: ItemListSectionId
    let kind: Kind
    var stableId: Int32 { return self.id }
    static func <(lhs: Self, rhs: Self) -> Bool { return lhs.id < rhs.id }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let owner = arguments as! GGTranscriptTranslationOwner
        switch self.kind {
        case let .header(text):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: text, sectionId: self.section)
        case let .text(text):
            return ItemListMultilineTextItem(presentationData: presentationData, text: text, enabledEntityTypes: [], sectionId: self.section, style: .blocks)
        case let .notice(text):
            return ItemListTextItem(presentationData: presentationData, text: .plain(text), sectionId: self.section)
        case let .language(text, disabled):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: GGStrings.Voice.TranscriptTranslation.language, enabled: !disabled, label: text, sectionId: self.section, style: .blocks, action: { [weak owner] in
                if !disabled { owner?.chooseLanguage() }
            })
        case let .translate(text, disabled):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: text, kind: disabled ? .disabled : .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: { [weak owner] in
                owner?.translate()
            })
        case let .choice(code, text):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: text, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: { [weak owner] in owner?.select(code) })
        }
    }
}
