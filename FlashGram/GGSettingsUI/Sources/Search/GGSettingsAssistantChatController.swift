import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext
import LocalizedPeerData
import WallpaperBackgroundNode
import GGCore
import GGHooks

/// «FlashGram AI»: what a phrase means is decided by `GGSettingsAssistantPlan` and the menu's own settings; this
/// controller does it, answers with cards, and keeps the transcript.
final class GGSettingsAssistantChatController: ViewController, UITableViewDataSource {
    private typealias Message = GGSettingsAssistantMessage
    private typealias Talk = GGSettingsAssistantTalk
    private typealias Command = GGSettingsAssistantCommand

    /// A question of the assistant that a number, a name or "так" answers.
    private struct Pending {
        let messageId: UUID
        let question: String
        let options: [(title: String, detail: String)]
        let choose: (Int) -> Void
    }

    private let menu: GGMenuContext
    private let chatHandle: GGMenuScreenHandle
    private let history = GGSettingsAssistantHistory.shared
    private let table = UITableView(frame: .zero, style: .plain)
    private let chips = GGAssistantChips()
    private let composer = GGAssistantComposer()
    /// What a chat has behind its messages: its wallpaper, and the storm over it.
    private lazy var wallpaper: WallpaperBackgroundNode = createWallpaperBackgroundNode(context: self.menu.context, forChatDisplay: true)
    private let storm = GGFlashStormView(style: .chat)
    private struct Drawn {
        let key: String
        let container: ASDisplayNode
        let height: CGFloat
    }
    private var drawn: [UUID: Drawn] = [:]
    private var drawnWidth: CGFloat = 0
    private var top: NSLayoutConstraint?
    private var chipsHeight: NSLayoutConstraint?
    private var expiryTimer: Foundation.Timer?
    private let model = GGLocalAssistantModel.shared
    private var modelPath: URL?
    private var inference: Disposable?
    private let observations = DisposableSet()
    private let chatSearch = MetaDisposable()

    private var messages: [Message] = []
    private var buttons: [UUID: [GGAssistantButton]] = [:]
    private var pending: Pending?
    /// The answer being waited for; a late one, after "stop", is not shown.
    private var request: UUID?
    /// The language the person writes in now. The answers are in it, whatever language the app is in.
    private lazy var language: String = self.history.messages(for: self.account).last?.language ?? GGLocalization.shared.languageCode

    private var account: Int64 { self.menu.accountID.rawValue }
    private var presentationData: PresentationData { self.menu.context.sharedContext.currentPresentationData.with { $0 } }
    private var style: GGAssistantStyle {
        let theme = self.presentationData.theme
        let variant = theme.overallDarkAppearance && GGFlashStormView.isDesignEnabled ? GGFlashStormView.currentVariant : .off
        let message = theme.chat.message.incoming
        return GGAssistantStyle(variant: variant, isDark: theme.overallDarkAppearance, accent: theme.list.itemAccentColor,
                                message: message.bubble.withWallpaper.fill.first ?? theme.list.itemBlocksBackgroundColor, messageText: message.primaryTextColor, messageSecondary: message.secondaryTextColor, emblem: ggSettingsHeaderMark(variant: GGFlashStormView.currentVariant, side: 104))
    }

    init(menu: GGMenuContext) {
        self.menu = menu
        self.chatHandle = GGMenuScreenHandle(context: menu.context)
        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationData: menu.presentationData))
        self.chatHandle.controller = self
        self.title = GGStrings.Menu.Assistant.title
        self.statusBar.statusBarStyle = menu.presentationData.theme.rootController.statusBarStyle.style
        self.navigationItem.rightBarButtonItem = UIBarButtonItem(title: GGStrings.Menu.Assistant.modelTitle, style: .plain, target: self, action: #selector(self.modelPressed))
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        self.expiryTimer?.invalidate()
        self.observations.dispose()
        self.chatSearch.dispose()
        self.inference?.dispose()
    }

    // MARK: - Screen

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.displayNodeDidLoad()
        let view = self.displayNode.view
        self.displayNode.addSubnode(self.wallpaper)
        self.table.backgroundColor = .clear
        self.table.separatorStyle = .none
        self.table.dataSource = self
        self.table.estimatedRowHeight = 96
        self.table.rowHeight = UITableView.automaticDimension
        self.table.keyboardDismissMode = .interactive
        self.table.contentInsetAdjustmentBehavior = .never
        self.table.contentInset = UIEdgeInsets(top: 8, left: 0, bottom: 10, right: 0)
        self.table.register(GGAssistantMessageCell.self, forCellReuseIdentifier: GGAssistantMessageCell.identifier)
        self.table.register(GGAssistantThinkingCell.self, forCellReuseIdentifier: GGAssistantThinkingCell.identifier)
        self.table.register(GGAssistantWelcomeCell.self, forCellReuseIdentifier: GGAssistantWelcomeCell.identifier)
        self.composer.send = { [weak self] in
            guard let self else { return }
            let input = self.composer.input.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !input.isEmpty else { return }
            self.composer.setText("")
            self.submit(input)
        }
        self.composer.stop = { [weak self] in self?.stopWaiting() }
        for piece in [self.storm, self.table, self.chips, self.composer] as [UIView] {
            piece.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(piece)
        }
        let top = self.table.topAnchor.constraint(equalTo: view.topAnchor)
        let chipsHeight = self.chips.heightAnchor.constraint(equalToConstant: 0)
        self.top = top
        self.chipsHeight = chipsHeight
        NSLayoutConstraint.activate([
            self.storm.topAnchor.constraint(equalTo: view.topAnchor),
            self.storm.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            self.storm.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            self.storm.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            top,
            self.table.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            self.table.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            self.table.bottomAnchor.constraint(equalTo: self.chips.topAnchor),
            self.chips.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            self.chips.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            self.chips.bottomAnchor.constraint(equalTo: self.composer.topAnchor, constant: -8),
            chipsHeight,
            self.composer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            self.composer.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            self.composer.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -6)
        ])

        self.messages = self.history.messages(for: self.account)
        self.restoreClarification()

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(self.refreshHistory), name: UIApplication.willEnterForegroundNotification, object: nil)
        center.addObserver(self, selector: #selector(self.keyboardMoved), name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
        center.addObserver(self, selector: #selector(self.stopInference), name: UIApplication.didEnterBackgroundNotification, object: nil)
        self.observations.add((self.model.state |> deliverOnMainQueue).start(next: { [weak self] state in
            if case let .ready(path) = state { self?.modelPath = path } else { self?.modelPath = nil }
        }))
        self.observations.add((self.menu.context.sharedContext.presentationData
        |> distinctUntilChanged(isEqual: { $0.theme === $1.theme })
        |> deliverOnMainQueue).start(next: { [weak self] data in self?.updateAppearance(data) }))
        // A setting can change on its own screen, or by another card.
        self.observations.add((GGSettingsStore.shared.revision |> deliverOnMainQueue).start(next: { [weak self] _ in self?.refreshCards() }))
        self.scheduleExpiry()
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        transition.updateFrame(node: self.wallpaper, frame: CGRect(origin: .zero, size: layout.size))
        self.wallpaper.updateLayout(size: layout.size, displayMode: layout.size.width > layout.size.height ? .aspectFit : .aspectFill, transition: transition)
        self.top?.constant = self.navigationLayout(layout: layout).navigationFrame.maxY
        // The messages are drawn for the width of the list, which is known only now, and changes with the window of a Mac.
        self.displayNode.view.layoutIfNeeded()
        if self.drawnWidth != self.table.bounds.width {
            let isFirst = self.drawnWidth == 0
            self.drawnWidth = self.table.bounds.width
            self.reload()
            if isFirst { self.scrollToLatest(animated: false) }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        self.refreshCards()
        self.scrollToLatest(animated: false)
    }

    override func viewWillDisappear(_ animated: Bool) {
        self.stopInference()
        super.viewWillDisappear(animated)
    }

    private func updateAppearance(_ data: PresentationData) {
        let dark = data.theme.overallDarkAppearance, style = self.style
        self.wallpaper.update(wallpaper: data.chatWallpaper, animated: false)
        self.wallpaper.updateBubbleTheme(bubbleTheme: data.theme, bubbleCorners: data.chatBubbleCorners)
        self.view.overrideUserInterfaceStyle = dark ? .dark : .light
        self.view.backgroundColor = GGFlashStormView.fallbackColor(for: dark ? GGFlashStormView.currentVariant : .off)
            ?? (dark ? UIColor(red: 0.068, green: 0.047, blue: 0.055, alpha: 1) : .systemGroupedBackground)
        self.storm.configure(active: dark && GGFlashStormView.isDesignEnabled, animate: GGFlashStormView.isAnimationsEnabled)
        self.composer.update(style: style, placeholder: GGStrings.Menu.Assistant.placeholder, send: GGStrings.Menu.Assistant.run, stop: GGStrings.Menu.Assistant.modelStop)
        self.setNavigationBarPresentationData(NavigationBarPresentationData(presentationData: data), animated: false)
        self.statusBar.statusBarStyle = data.theme.rootController.statusBarStyle.style
        self.reload()
    }

    @objc private func keyboardMoved() {
        if self.composer.input.isFirstResponder { self.scrollToLatest(animated: false) }
    }

    @objc private func modelPressed() {
        self.view.endEditing(true)
        let menu = self.freshMenu
        menu.push(GGSettingsAssistantModelController(presentationData: menu.presentationData))
    }

    private var freshMenu: GGMenuContext {
        return GGMenuContext(context: self.menu.context, presentationData: self.presentationData, accountPeer: self.menu.accountPeer, drafts: [:], handle: self.chatHandle)
    }

    // MARK: - Waiting for an answer

    private func wait() -> UUID {
        self.stopWaiting()
        let request = UUID()
        self.request = request
        self.composer.setThinking(true)
        self.reload()
        self.scrollToLatest(animated: true)
        return request
    }

    /// False when nobody waits for this answer any more.
    private func received(_ request: UUID) -> Bool {
        guard self.request == request else { return false }
        self.stopWaiting()
        return true
    }

    private func stopWaiting() {
        self.inference?.dispose()
        self.inference = nil
        self.chatSearch.set(nil)
        guard self.request != nil else { return }
        self.request = nil
        self.composer.setThinking(false)
        self.reload()
    }

    /// The model works only while its chat is on the screen.
    @objc private func stopInference() {
        if self.inference != nil { self.stopWaiting() }
    }

    // MARK: - The language of the answers

    /// Texts of FlashGram asked for inside are in the language of the conversation.
    private func speak<Result>(_ body: () -> Result) -> Result {
        return GGLocalization.shared.withLookupLanguage(self.language, body)
    }

    /// The setting with its name and its screen in `language`.
    private func named(_ entry: GGMenuSearchEntry, in language: String? = nil) -> GGMenuSearchEntry {
        return ggMenuSearchIndex(menuContext: self.freshMenu, labelsIn: language ?? self.language).first(where: { $0.id == entry.id }) ?? entry
    }

    // MARK: - Understanding

    private func submit(_ typed: String) {
        guard self.request == nil else { return }
        self.refreshHistory()
        self.language = GGSettingsAssistantLanguage.detect(Command.mended(typed), previous: self.language, preferred: [GGLocalization.shared.languageCode] + Locale.preferredLanguages.map { String($0.prefix(2)) })
        let lastSetting = self.messages.last?.settingId, pending = self.pending
        self.pending = nil
        if let pending { self.buttons.removeValue(forKey: pending.messageId) }
        self.append(Message(typed, isUser: true))
        if let pending {
            let answer = typed.lowercased().trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters))
            if ["ні", "нет", "no", "скасуй", "отмена", "cancel", "لا"].contains(answer) {
                self.say(GGStrings.Menu.Assistant.cancelled)
                return
            }
            let agrees = ["так", "да", "yes", "ага", "угу", "ок", "ok", "نعم"].contains(answer)
            if agrees, pending.options.count > 1 {
                let message = Message(pending.question)
                self.offer(pending.options, in: message, choose: pending.choose)
                self.append(message)
                return
            }
            if let index = agrees ? 0 : self.choice(typed, answer: answer, titles: pending.options.map(\.title)) {
                pending.choose(index)
                return
            }
        }
        let input = Command.mended(typed)
        if let request = self.tabs(input, lastSetting: lastSetting) {
            self.arrange(request)
            return
        }
        switch GGSettingsAssistantPlan.make(input) {
        case let .talk(talk):
            self.perform(talk)
        case let .steps(steps, isGuess):
            if isGuess, let command = Command.parse(input), case let .matched(entry, operation) = ggSettingsAssistantResolve(command, menu: self.freshMenu), operation != .find {
                self.respond(to: entry, operation: operation)
            } else {
                // Another screen opens last, when the rest is done.
                let leaves = steps.filter(self.opensScreen)
                self.run((steps.filter { !self.opensScreen($0) } + leaves.suffix(1))[...], unclear: [])
            }
        case .setting:
            self.interpret(input, lastSetting: lastSetting)
        }
    }

    // MARK: The tab bar

    private typealias Tabs = GGSettingsAssistantTabs

    private func tabEntry(_ tab: Tabs.Tab) -> GGMenuSearchEntry? { return self.entry("interface.tabBar.tab." + tab.rawValue) }

    private func isShown(_ tab: Tabs.Tab) -> Bool? {
        guard let row = GGMenuStorage.shared.rowsById["interface.tabBar.tab." + tab.rawValue], case let .flag(isShown)? = ggSettingsAssistantValue(row, menu: self.freshMenu) else { return nil }
        return isShown
    }

    private func tabs(_ input: String, lastSetting: String?) -> Tabs.Request? {
        var previous: Bool?
        if lastSetting?.hasPrefix("interface.tabBar.tab.") == true, case let .flag(isShown)? = self.messages.last(where: { $0.change != nil })?.change?.after { previous = isShown }
        // Alone, "і музику теж" or "поверни контакти" is about the tabs only here; the rest is read by the plan.
        guard Tabs.isWhole(input) else { return nil }
        return Tabs.parse(input, previous: previous, isHidden: { self.isShown($0) == false })
    }

    private func arrange(_ request: Tabs.Request, then: @escaping () -> Void = {}) {
        let wanted = request.hidden.map { ($0, false) } + request.shown.map { ($0, true) }
        var steps = wanted.filter { self.isShown($0.0) != nil && self.isShown($0.0) != $0.1 }
        // Nothing to do: one card says how it is now.
        if steps.isEmpty, request.fixed.isEmpty { steps = Array(wanted.prefix(1)) }
        self.change(steps.compactMap { step in self.tabEntry(step.0).map { ($0, step.1) } }[...]) { [weak self] in
            if !request.fixed.isEmpty { self?.say(GGStrings.Menu.Assistant.tabFixed) }
            then()
        }
    }

    private func change(_ switches: ArraySlice<(entry: GGMenuSearchEntry, isOn: Bool)>, then: @escaping () -> Void) {
        guard let first = switches.first else {
            then()
            return
        }
        self.change(first.entry, .value(.flag(first.isOn))) { [weak self] in self?.change(switches.dropFirst(), then: then) }
    }

    private func choice(_ typed: String, answer: String, titles: [String]) -> Int? {
        if let number = Int(answer) { return titles.indices.contains(number - 1) ? number - 1 : nil }
        let matches = titles.indices.filter { Command.selectsClarification(typed, labelled: titles[$0]) }
        return matches.count == 1 ? matches.first : nil
    }

    private func opensScreen(_ step: GGSettingsAssistantPlan.Step) -> Bool {
        switch step {
        case .talk(.open), .talk(.chat): return true
        default: return false
        }
    }

    /// What is clear is done; the rest is asked about at the end.
    private func run(_ steps: ArraySlice<GGSettingsAssistantPlan.Step>, unclear: [Command]) {
        guard let step = steps.first else {
            for command in unclear.dropLast() { self.say(GGStrings.Menu.Assistant.clarifyCommand(setting: command.subject)) }
            guard let command = unclear.last else { return }
            if case let .clarify(options) = ggSettingsAssistantResolve(command, menu: self.freshMenu) {
                self.clarify(options, operation: command.operation)
            } else {
                self.say(GGStrings.Menu.Assistant.clarifyCommand(setting: command.subject))
            }
            return
        }
        let rest = steps.dropFirst()
        switch step {
        case let .talk(talk):
            if self.opensScreen(step), !unclear.isEmpty { self.run([], unclear: unclear) }
            self.perform(talk) { [weak self] in
                guard let self, !self.opensScreen(step) else { return }
                self.run(rest, unclear: unclear)
            }
        case let .tabs(request):
            self.arrange(request) { [weak self] in self?.run(rest, unclear: unclear) }
        case let .edit(command):
            guard let (entry, operation) = self.target(of: command) else {
                self.run(rest, unclear: unclear + [command])
                return
            }
            self.change(entry, .operation(operation)) { [weak self] in self?.run(rest, unclear: unclear) }
        }
    }

    /// Changes a setting of FlashGram, or opens the screen of Telegram that has what was asked for.
    private func carryOut(_ match: GGSettingsAssistantFound.Match, isQuestion: Bool, asksToShow: Bool = false) {
        switch match.target {
        case let .setting(entry):
            let isShownAlready = asksToShow && self.isDone(match.operation, entry: entry)
            self.respond(to: entry, operation: isShownAlready ? .find : match.operation)
        case let .telegram(place):
            self.append(Message(GGStrings.Menu.Assistant.telegramPlace(name: place.title(in: self.language)), link: place.link))
            // What can't be undone waits for a press.
            let waits = ["delete-account", "edit/log-out", "devices/terminate-sessions", "data/storage/clear-cache", "notifications/reset"].contains(place.id)
            if !isQuestion, !waits { self.freshMenu.openTelegramLink(place.link) }
        }
    }

    private func clarify(_ matches: [GGSettingsAssistantFound.Match], isQuestion: Bool) {
        let entries = matches.compactMap { match -> GGMenuSearchEntry? in
            if case let .setting(entry) = match.target { return entry }
            return nil
        }
        let operation = matches[0].operation
        if entries.count == matches.count, matches.allSatisfy({ $0.operation == operation }) {
            self.clarify(entries, operation: operation)
            return
        }
        let message = Message(self.speak { GGStrings.Menu.Assistant.choose })
        self.offer(matches.map { match -> (title: String, detail: String) in
            switch match.target {
            case let .setting(entry):
                let named = self.named(entry)
                return (named.title, named.path.joined(separator: " › "))
            case let .telegram(place): return (place.title(in: self.language), "Telegram")
            }
        }, in: message) { [weak self] index in self?.carryOut(matches[index], isQuestion: isQuestion) }
        self.append(message)
    }

    private func isDone(_ operation: Command.Operation, entry: GGMenuSearchEntry) -> Bool {
        guard case let .toggle(isOn) = operation, let row = entry.focusRowId.flatMap({ GGMenuStorage.shared.rowsById[$0] }) else { return false }
        return ggSettingsAssistantValue(row, menu: self.freshMenu) == .flag(isOn)
    }

    private func target(of command: Command) -> (GGMenuSearchEntry, Command.Operation)? {
        let menu = self.freshMenu
        if case .toggle = command.operation, let reading = ggSettingsAssistantRead(command.subject, operation: command.operation, menu: menu), reading.isSure,
           let match = reading.matches.first, case let .setting(entry) = match.target, match.operation != .find {
            return (entry, match.operation)
        }
        guard case let .matched(entry, operation) = ggSettingsAssistantResolve(command, menu: menu), operation != .find else { return nil }
        return (entry, operation)
    }

    /// One setting: its name and what to do with it, then what a person may mean by it, then the model.
    private func interpret(_ input: String, lastSetting: String?) {
        let menu = self.freshMenu
        if let subject = Command.stateSubject(input), case let .matched(entry, _) = ggSettingsAssistantResolve(Command(subject: subject, operation: .find), menu: menu) {
            self.respond(to: entry, operation: .find, isQuestion: true)
            return
        }
        if Command.isQuestion(input), let entry = Tabs.asked(input).flatMap(self.tabEntry) {
            self.respond(to: entry, operation: .find, isQuestion: input.contains("?"))
            return
        }
        if Command.isRefusal(input), !Command.isWish(input) {
            self.say(GGStrings.Menu.Assistant.cancelled)
            return
        }
        if let lastSetting, let operation = Command.followUp(input), let entry = self.entry(lastSetting) {
            if ggSettingsAssistantAllows(operation, entry: entry, menu: menu) {
                self.respond(to: entry, operation: operation)
            } else {
                self.say(GGStrings.Menu.Assistant.invalidValue)
            }
            return
        }
        let readOnly = Command.isReadOnlyRequest(input)
        let explicit = Command.parse(input)
        let resolved = explicit.map { ggSettingsAssistantResolve($0, menu: menu) }
        // A value is read by the exact grammar only; what to turn on or off is first looked for by its meaning, since
        // "поверни історії зверху" is about a setting that hides them.
        var isSwitch = true
        if case .toggle? = explicit?.operation {} else if explicit?.operation != .find { isSwitch = false }
        let asksToShow = Command.asksToShow(input), isQuestion = Command.isQuestion(input)
        if case let .matched(entry, operation)? = resolved, operation != .find && !isSwitch {
            self.respond(to: entry, operation: operation)
            return
        }
        let reading = ggSettingsAssistantRead(input, operation: isQuestion ? .find : nil, menu: menu)
        if let reading, reading.isSure, let match = reading.matches.first {
            self.carryOut(match, isQuestion: isQuestion, asksToShow: asksToShow)
            return
        }
        if case let .matched(entry, operation)? = resolved, operation == .find, readOnly, !asksToShow {
            self.respond(to: entry, operation: .find)
            return
        }
        if case let .matched(entry, operation)? = resolved, operation != .find {
            self.respond(to: entry, operation: operation)
            return
        }
        if !readOnly, let explicit, explicit.operation == .find, let (entry, operation) = ggSettingsAssistantNamedOption(explicit, menu: menu) {
            self.respond(to: entry, operation: operation)
            return
        }
        if let reading {
            // Several things may be meant: they are offered with the change that was asked for.
            let operation = reading.matches[0].operation
            self.clarify(reading.matches.filter { $0.operation == operation || $0.operation == .find }, isQuestion: isQuestion)
            return
        }
        if !readOnly, explicit?.operation == .find, let inferred = GGSettingsAssistantIntentModel.inferEdit(input) {
            switch ggSettingsAssistantResolve(inferred, menu: menu) {
            case let .matched(entry, operation):
                self.clarify([entry], operation: operation)
                return
            case let .clarify(options):
                self.clarify(options, operation: inferred.operation)
                return
            case .unavailable: break
            }
        }
        if case let .matched(entry, operation)? = resolved {
            self.respond(to: entry, operation: operation)
            return
        }
        let requested = explicit.flatMap { $0.operation != .find && !readOnly ? $0.operation : nil }
        /// Without the model, or when it can't tell either.
        let ask: ([GGMenuSearchEntry], String?) -> Void = { [weak self] entries, prompt in
            guard let self else { return }
            if case let .clarify(options)? = resolved, requested != nil || options.count > 1 {
                self.clarify(options, operation: requested ?? .find)
            } else if entries.isEmpty {
                self.say(GGStrings.Menu.Assistant.noResults, buttons: self.suggestionButtons)
            } else if entries.count == 1 {
                self.respond(to: entries[0], operation: .find)
            } else {
                self.clarify(entries, operation: .find, prompt: prompt)
            }
        }
        let matches = ggSettingsAssistantLocalCandidates(input, menu: menu)
        let nearest = matches.prefix(4).map(\.entry)
        guard !matches.isEmpty, let modelPath = self.modelPath else {
            ask(nearest, self.speak { GGStrings.Menu.Assistant.modelPlaceholder })
            return
        }
        let request = self.wait()
        self.inference = GGLocalAssistantInference.choose(input: input, candidates: matches.map(\.description), modelPath: modelPath) { [weak self] choice in
            guard let self, self.received(request) else { return }
            let prompt = self.speak { GGStrings.Menu.Assistant.modelClarify }
            guard let choice else { return ask(nearest, prompt) }
            // The model is often wrong: what it chose is only put first, and the person decides.
            let chosen = matches[choice].entry, others = nearest.filter { $0.id != chosen.id }.prefix(3)
            let wish = readOnly ? nil : requested ?? GGSettingsAssistantWish.read(input).operation
            if let wish, ggSettingsAssistantAllows(wish, entry: chosen, menu: self.freshMenu) {
                self.clarify([chosen] + others.filter { ggSettingsAssistantAllows(wish, entry: $0, menu: self.freshMenu) }, operation: wish, prompt: prompt)
            } else {
                ask([chosen] + others, prompt)
            }
        }
    }

    private func entry(_ id: String) -> GGMenuSearchEntry? {
        return ggMenuSearchIndex(menuContext: self.freshMenu).first(where: { $0.id == id })
    }

    // MARK: - Settings

    private func respond(to entry: GGMenuSearchEntry, operation: Command.Operation, isQuestion: Bool = false) {
        guard operation == .find else {
            self.change(entry, .operation(operation))
            return
        }
        let menu = self.freshMenu, location = self.speak { ggSettingsAssistantLocation(self.named(entry), menu: menu) }
        var note: String?
        if isQuestion, let row = entry.focusRowId.flatMap({ GGMenuStorage.shared.rowsById[$0] }), case let .flag(isOn)? = ggSettingsAssistantValue(row, menu: menu) {
            note = self.speak { isOn ? GGStrings.Menu.Assistant.stateOn : GGStrings.Menu.Assistant.stateOff }
        }
        self.append(Message(note.map { $0 + "\n" + location } ?? location, settingId: entry.id, showOpenAction: true, note: note))
    }

    private func change(_ entry: GGMenuSearchEntry, _ edit: GGSettingsAssistantEdit, takingBack undone: UUID? = nil, then: @escaping () -> Void = {}) {
        ggSettingsAssistantPerform(edit, entry: entry, menu: self.freshMenu, language: self.language) { [weak self] outcome in
            guard let self else { return }
            if let undone, outcome.isDone {
                let note = self.speak { GGStrings.Menu.Assistant.undone }
                self.append(Message(note + "\n" + outcome.text.components(separatedBy: "\n").dropFirst().joined(separator: "\n"), settingId: entry.id, undone: [undone], note: note))
            } else {
                self.append(Message(outcome.text, settingId: entry.id, change: outcome.change, note: outcome.note))
            }
            then()
        }
    }

    private func takeBack(_ changed: ArraySlice<Message>) {
        guard let message = changed.first else { return }
        let next: () -> Void = { [weak self] in self?.takeBack(changed.dropFirst()) }
        guard let change = message.change, let entry = ggMenuSearchIndex(menuContext: self.freshMenu).first(where: { $0.focusRowId == change.rowId }) else {
            next()
            return
        }
        self.change(entry, .value(change.before), takingBack: message.id, then: next)
    }

    private func clarify(_ entries: [GGMenuSearchEntry], operation: Command.Operation, prompt overridePrompt: String? = nil) {
        let prompt = self.speak { () -> String in
            switch operation {
            case .find: return GGStrings.Menu.Assistant.choose
            case let .toggle(enabled): return enabled ? GGStrings.Menu.Assistant.confirmOn : GGStrings.Menu.Assistant.confirmOff
            case let .step(direction): return direction > 0 ? GGStrings.Menu.Assistant.confirmUp : GGStrings.Menu.Assistant.confirmDown
            case let .shift(amount): return amount > 0 ? GGStrings.Menu.Assistant.confirmUp : GGStrings.Menu.Assistant.confirmDown
            case let .set(value): return GGStrings.Menu.Assistant.confirmValue(value: value)
            case .reset: return GGStrings.Menu.Assistant.confirmReset
            }
        }
        let message = Message(overridePrompt ?? prompt, clarification: .init(operation: operation, entryIds: entries.map(\.id)))
        self.offer(entries, operation: operation, in: message)
        self.append(message)
    }

    private func offer(_ entries: [GGMenuSearchEntry], operation: Command.Operation, in message: Message) {
        self.offer(entries.map { self.named($0) }.map { ($0.title, $0.path.joined(separator: " › ")) }, in: message) { [weak self] index in
            self?.respond(to: entries[index], operation: operation)
        }
    }

    private func offer(_ options: [(title: String, detail: String)], in message: Message, choose: @escaping (Int) -> Void) {
        self.pending = Pending(messageId: message.id, question: message.text, options: options, choose: choose)
        self.buttons[message.id] = options.enumerated().map { index, option in
            GGAssistantButton(option.title, kind: .choice(index + 1, option.detail)) { [weak self] in
                guard let self, self.pending?.messageId == message.id else { return }
                self.pending = nil
                self.buttons.removeValue(forKey: message.id)
                self.append(Message(option.title, isUser: true))
                choose(index)
            }
        }
    }

    private func restoreClarification() {
        guard let last = self.messages.last, let clarification = last.clarification else { return }
        let entries = clarification.entryIds.compactMap(self.entry)
        if !entries.isEmpty { self.offer(entries, operation: clarification.operation, in: last) }
    }

    // MARK: - Everything besides settings

    private func perform(_ talk: Talk, then: @escaping () -> Void = {}) {
        switch talk {
        case .greeting:
            self.say(GGStrings.Menu.Assistant.greeting, buttons: self.suggestionButtons)
        case .thanks:
            self.say(GGStrings.Menu.Assistant.thanks)
        case .help:
            self.say(GGStrings.Menu.Assistant.help, buttons: self.suggestionButtons + [GGAssistantButton(self.title(of: .settings), symbol: "arrow.up.right") { [weak self] in self?.show(.settings) }])
        case .undo:
            let changed = Message.latestChanges(in: self.messages)
            if changed.isEmpty { self.say(GGStrings.Menu.Assistant.nothingToUndo) } else { self.takeBack(changed[...]) }
        case let .open(place):
            self.append(Message(GGStrings.Menu.Assistant.opening(name: self.title(of: place)), place: place))
            self.show(place)
        case let .music(command):
            self.play(command, then: then)
            return
        case let .ask(question):
            self.answer(question, then: then)
            return
        case let .chat(name, draft):
            self.findChat(name, draft: draft, then: then)
            return
        }
        then()
    }

    private func play(_ command: Talk.Music, then: @escaping () -> Void) {
        let music: GGAssistantHooks.Music
        switch command {
        case .play: music = .play
        case .shuffle: music = .shuffle
        case .pause: music = .pause
        case .next: music = .next
        case .previous: music = .previous
        case let .named(name): music = .named(name)
        }
        let request = self.wait()
        let finish: (GGAssistantHooks.MusicResult) -> Void = { [weak self] result in
            guard let self, self.received(request) else { return }
            switch result {
            case let .playing(title, detail):
                self.append(Message(GGStrings.Menu.Assistant.playing(name: [title, detail].compactMap { $0 }.joined(separator: " · ")), place: .music))
            case .paused:
                self.append(Message(GGStrings.Menu.Assistant.musicPaused, place: .music))
            case .silent: self.say(GGStrings.Menu.Assistant.musicSilent, buttons: [self.button(self.suggestions.music)])
            case .emptyLibrary: self.say(GGStrings.Menu.Assistant.musicEmpty, buttons: [self.openButton(.music)])
            case .notFound: self.say(GGStrings.Menu.Assistant.musicNotFound, buttons: [self.openButton(.music)])
            case .failed: self.say(GGStrings.Menu.Assistant.musicFailed, buttons: [self.openButton(.music)])
            }
            then()
        }
        if !self.speak({ GGAssistantHooks.perform(music, context: self.menu.context, completion: finish) }) { finish(.failed) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { finish(.failed) }
    }

    private func answer(_ question: Talk.Question, then: @escaping () -> Void) {
        let place: Talk.Place = question == .nextRace ? .season : .standings
        let request = self.wait()
        let finish: (GGAssistantHooks.Answer?) -> Void = { [weak self] answer in
            guard let self, self.received(request) else { return }
            if let answer {
                self.append(Message(answer.title + "\n" + answer.detail, place: place))
            } else {
                self.say(GGStrings.Menu.Assistant.raceUnavailable, buttons: [self.openButton(.formula1)])
            }
            then()
        }
        if !self.speak({ GGAssistantHooks.answer(question == .nextRace ? .nextRace : .championship, context: self.menu.context, completion: finish) }) { finish(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { finish(nil) }
    }

    private func findChat(_ name: String, draft: String?, then: @escaping () -> Void) {
        let context = self.menu.context, strings = self.presentationData.strings, order = self.presentationData.nameDisplayOrder
        if ["собі", "себе", "myself", "saved messages", "збережені", "збережене", "избранное", strings.DialogList_SavedMessages.lowercased()].contains(name.lowercased()) {
            let request = self.wait()
            self.chatSearch.set((context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: context.account.peerId)) |> deliverOnMainQueue).start(next: { [weak self] peer in
                guard let self, self.received(request), let peer else { return }
                self.open(peer, title: strings.DialogList_SavedMessages, draft: draft)
                then()
            }))
            return
        }
        let request = self.wait()
        let found = combineLatest(GGSettingsAssistantNames.queries(name).map { context.engine.contacts.searchLocalPeers(query: $0) |> take(1) })
        self.chatSearch.set((found |> deliverOnMainQueue).start(next: { [weak self] results in
            guard let self, self.received(request) else { return }
            var seen = Set<EnginePeer.Id>()
            var chats: [(peer: EnginePeer, title: String, score: Double)] = []
            for case let peer? in results.flatMap({ $0 }).map(\.peer) where !peer.isDeleted && seen.insert(peer.id).inserted {
                let title = peer.id == context.account.peerId ? strings.DialogList_SavedMessages : peer.displayTitle(strings: strings, displayOrder: order)
                let score = GGSettingsAssistantNames.similarity(name, to: title)
                if score > 0.6 { chats.append((peer, title, score)) }
            }
            chats.sort { $0.score > $1.score }
            guard let best = chats.first else {
                self.say(GGStrings.Menu.Assistant.chatNotFound(name: name))
                then()
                return
            }
            if chats.count == 1 || best.score - chats[1].score > 0.12 {
                self.open(best.peer, title: best.title, draft: draft)
            } else {
                let options = Array(chats.prefix(5)), message = Message(self.speak { GGStrings.Menu.Assistant.chatChoose })
                self.offer(options.map { ($0.title, $0.peer.addressName.map { "@" + $0 } ?? "") }, in: message) { [weak self] index in
                    self?.open(options[index].peer, title: options[index].title, draft: draft)
                }
                self.append(message)
            }
            then()
        }))
    }

    /// Never sends anything: the text waits in the chat's field.
    private func open(_ peer: EnginePeer, title: String, draft: String?) {
        let note = draft == nil ? nil : self.speak { GGStrings.Menu.Assistant.chatDraft }
        let message = Message([self.speak { GGStrings.Menu.Assistant.opening(name: title) }, note].compactMap { $0 }.joined(separator: "\n"))
        self.buttons[message.id] = [GGAssistantButton(self.speak { GGStrings.Menu.Assistant.open }, symbol: "arrow.up.right") { [weak self] in self?.show(peer, draft: nil) }]
        self.append(message)
        self.show(peer, draft: draft)
    }

    private func show(_ peer: EnginePeer, draft: String?) {
        guard let navigationController = self.chatHandle.navigationController else { return }
        self.view.endEditing(true)
        let context = self.menu.context
        let input = draft.map { text -> ChatTextInputState in
            let length = (text as NSString).length
            return ChatTextInputState(inputText: NSAttributedString(string: text), selectionRange: length ..< length)
        }
        context.sharedContext.navigateToChatController(NavigateToChatControllerParams(
            navigationController: navigationController, context: context, chatLocation: .peer(peer),
            updateTextInputState: input, activateInput: input == nil ? nil : .text, keepStack: .always
        ))
    }

    private func show(_ place: Talk.Place) {
        self.view.endEditing(true)
        guard let navigationController = self.chatHandle.navigationController else { return }
        switch place {
        case .settings:
            self.chatHandle.open(screen: .root, focusRowId: nil)
        case .music:
            guard let tabs = navigationController.viewControllers.first as? TabBarController,
                  let index = tabs.controllers.firstIndex(where: { ($0 as? GGRootTabIdentifying)?.ggRootTabId == "music" }) else {
                self.say(GGStrings.Menu.Assistant.tabHidden(name: self.title(of: place)))
                return
            }
            tabs.selectedIndex = index
            navigationController.popToRoot(animated: true)
        default:
            guard let link = place.link, let url = URL(string: link) else { return }
            if url.scheme == "tg" {
                self.freshMenu.openTelegramLink(link)
            } else {
                let _ = GGLifecycleHooks.handleURL(url, context: self.menu.context, navigationController: navigationController)
            }
        }
    }

    private func title(of place: Talk.Place) -> String {
        switch place {
        case .formula1: return GGStrings.Formula1.title
        case .race: return GGStrings.Formula1.live
        case .season: return GGStrings.Formula1.season
        case .standings: return GGStrings.Formula1.standings
        case .drivers: return GGStrings.Formula1.drivers
        case .teams: return GGStrings.Formula1.teams
        case .circuits: return GGStrings.Formula1.circuits
        case .raceNews: return GGStrings.Formula1.news
        case .quiz: return GGStrings.Formula1.quiz
        case .startLights: return GGStrings.Formula1.reaction
        case .music: return GGStrings.Music.title
        case .contacts: return GGStrings.Menu.Assistant.placeContacts
        case .savedMessages: return GGStrings.Menu.Assistant.placeSaved
        case .calls: return GGStrings.Menu.Assistant.placeCalls
        case .profile: return GGStrings.Menu.Assistant.placeProfile
        case .notifications: return GGStrings.Menu.Assistant.placeNotifications
        case .privacy: return GGStrings.Menu.Assistant.placePrivacy
        case .storage: return GGStrings.Menu.Assistant.placeStorage
        case .appearance: return GGStrings.Menu.Assistant.placeAppearance
        case .folders: return GGStrings.Menu.Assistant.placeFolders
        case .language: return GGStrings.Menu.Assistant.placeLanguage
        case .powerSaving: return GGStrings.Menu.Assistant.placePowerSaving
        case .telegramSettings: return GGStrings.Menu.Assistant.placeTelegramSettings
        case .phoneSettings: return "iOS › " + GGStrings.Menu.title
        case .settings: return GGStrings.Menu.title
        }
    }

    private func symbol(of place: Talk.Place) -> String {
        switch place {
        case .formula1, .race, .season: return "flag.checkered"
        case .standings: return "trophy.fill"
        case .drivers, .teams, .contacts: return "person.2.fill"
        case .circuits: return "map.fill"
        case .raceNews: return "newspaper.fill"
        case .quiz: return "questionmark.circle.fill"
        case .startLights: return "circle.grid.3x3.fill"
        case .music: return "music.note"
        case .savedMessages: return "bookmark.fill"
        case .calls: return "phone.fill"
        case .profile: return "person.crop.circle.fill"
        case .notifications: return "bell.fill"
        case .privacy: return "lock.fill"
        case .storage: return "internaldrive.fill"
        case .appearance: return "paintbrush.fill"
        case .folders: return "folder.fill"
        case .language: return "globe"
        case .powerSaving: return "battery.50"
        case .telegramSettings, .phoneSettings: return "gearshape.fill"
        case .settings: return "bolt.fill"
        }
    }

    // MARK: - What to try

    private typealias Suggestion = (phrase: String, symbol: String)
    private var suggestions: (music: Suggestion, next: Suggestion, pause: Suggestion, race: Suggestion, leader: Suggestion, lights: Suggestion, storm: Suggestion, ghost: Suggestion, undo: Suggestion, help: Suggestion) {
        return ((GGStrings.Menu.Assistant.suggestMusic, "music.note"), (GGStrings.Menu.Assistant.suggestNext, "forward.fill"), (GGStrings.Menu.Assistant.suggestPause, "pause.fill"), (GGStrings.Menu.Assistant.suggestRace, "flag.checkered"), (GGStrings.Menu.Assistant.suggestLeader, "trophy.fill"),
                (GGStrings.Menu.Assistant.suggestLights, "circle.grid.3x3.fill"), (GGStrings.Menu.Assistant.suggestStorm, "bolt.fill"), (GGStrings.Menu.Assistant.suggestGhost, "eye.slash.fill"), (GGStrings.Menu.Assistant.suggestUndo, "arrow.uturn.backward"), (GGStrings.Menu.Assistant.suggestHelp, "questionmark.circle.fill"))
    }

    private func button(_ suggestion: Suggestion) -> GGAssistantButton {
        return GGAssistantButton(suggestion.phrase, symbol: suggestion.symbol) { [weak self] in self?.submit(suggestion.phrase) }
    }

    private func openButton(_ place: Talk.Place) -> GGAssistantButton {
        return GGAssistantButton(GGStrings.Menu.Assistant.open, symbol: "arrow.up.right") { [weak self] in self?.show(place) }
    }

    /// Four things this phone can do now.
    private var suggestionButtons: [GGAssistantButton] {
        let menu = self.freshMenu, all = self.suggestions
        func isThere(_ rowId: String) -> Bool {
            return ggMenuSearchIndex(menuContext: menu).contains(where: { $0.focusRowId == rowId }) && GGMenuStorage.shared.rowsById[rowId]?.isEnabled?(menu) != false
        }
        var result: [Suggestion] = []
        if isThere("appearance.theme.stormIntensity") { result.append(all.storm) }
        result += [all.music, all.race]
        if isThere("ghostMode.group") { result.append(all.ghost) }
        return (result + [all.lights, all.leader, all.next, all.help]).prefix(4).map(self.button)
    }

    private func updateChips() {
        self.speak { self.updateChipsInLanguage() }
    }

    private func updateChipsInLanguage() {
        var chosen: [Suggestion] = []
        if let last = self.messages.last, self.pending == nil, self.request == nil {
            let all = self.suggestions
            if last.change != nil { chosen.append(all.undo) }
            switch last.place {
            case .music?: chosen += [all.next, all.pause]
            case .season?: chosen += [all.leader, all.lights]
            case .standings?: chosen += [all.race, all.lights]
            default: break
            }
            for suggestion in [all.music, all.race, all.help] where !chosen.contains(where: { $0.phrase == suggestion.phrase }) { chosen.append(suggestion) }
        }
        self.chips.update(chosen.prefix(5).map(self.button), style: self.style)
        self.chips.isHidden = chosen.isEmpty
        self.chipsHeight?.constant = chosen.isEmpty ? 0 : 36
    }

    // MARK: - Transcript

    private func say(_ text: @autoclosure () -> String, buttons: @autoclosure () -> [GGAssistantButton] = []) {
        let message = Message(self.speak(text))
        self.buttons[message.id] = self.speak(buttons)
        self.append(message)
    }

    private func append(_ said: @autoclosure () -> Message) {
        var message = self.speak(said)
        message.language = self.language
        self.messages = self.history.append(message, for: self.account)
        self.reload()
        self.table.layoutIfNeeded()
        self.scrollToLatest(animated: true)
        (self.table.cellForRow(at: IndexPath(row: self.messages.count - 1, section: 0)) as? GGAssistantMessageCell)?.appear()
        self.scheduleExpiry()
        if !message.isUser { UIAccessibility.post(notification: .announcement, argument: message.text) }
    }

    @objc private func refreshHistory() {
        let messages = self.history.messages(for: self.account)
        guard messages != self.messages else { return }
        self.messages = messages
        let valid = Set(messages.map(\.id))
        self.buttons = self.buttons.filter { valid.contains($0.key) }
        self.drawn = self.drawn.filter { valid.contains($0.key) }
        if let pending = self.pending, !valid.contains(pending.messageId) { self.pending = nil }
        self.reload()
        self.scheduleExpiry()
    }

    private func scheduleExpiry() {
        self.expiryTimer?.invalidate()
        self.expiryTimer = nil
        guard let oldest = self.messages.map(\.date).min() else { return }
        let delay = max(0.1, oldest.addingTimeInterval(GGSettingsAssistantHistory.retention).timeIntervalSinceNow)
        self.expiryTimer = Foundation.Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in self?.refreshHistory() }
    }

    private func reload() {
        self.table.reloadData()
        self.updateChips()
    }

    private func refreshCards() {
        guard self.isNodeLoaded else { return }
        let style = self.style
        for case let cell as GGAssistantMessageCell in self.table.visibleCells {
            guard let row = self.table.indexPath(for: cell)?.row, self.messages.indices.contains(row), let card = self.bubble(at: row).card else { continue }
            cell.updateCard(card, style: style)
        }
    }

    private func scrollToLatest(animated: Bool) {
        let count = self.table.numberOfRows(inSection: 0)
        guard count > 0, !self.messages.isEmpty else { return }
        self.table.layoutIfNeeded()
        self.table.scrollToRow(at: IndexPath(row: count - 1, section: 0), at: .bottom, animated: animated)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return max(1, self.messages.count + (self.request == nil ? 0 : 1))
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let style = self.style
        if self.messages.isEmpty, let cell = tableView.dequeueReusableCell(withIdentifier: GGAssistantWelcomeCell.identifier, for: indexPath) as? GGAssistantWelcomeCell {
            cell.update(title: GGStrings.Menu.Assistant.title, body: GGStrings.Menu.Assistant.prompt, abilities: [
                ("slider.horizontal.3", GGStrings.Menu.Assistant.aboutSettings, GGStrings.Menu.Assistant.aboutSettingsInfo),
                ("music.note", GGStrings.Menu.Assistant.aboutMusic, GGStrings.Menu.Assistant.aboutMusicInfo),
                ("bubble.left.and.bubble.right.fill", GGStrings.Menu.Assistant.aboutChats, GGStrings.Menu.Assistant.aboutChatsInfo),
                ("flag.checkered", GGStrings.Menu.Assistant.aboutRace, GGStrings.Menu.Assistant.aboutRaceInfo)
            ], start: GGStrings.Menu.Assistant.aboutStart, note: GGStrings.Menu.Assistant.historyRetention, suggestions: self.suggestionButtons, style: style)
            return cell
        }
        if !self.messages.indices.contains(indexPath.row), let cell = tableView.dequeueReusableCell(withIdentifier: GGAssistantThinkingCell.identifier, for: indexPath) as? GGAssistantThinkingCell {
            cell.update(style: style, spoken: GGStrings.Menu.Assistant.thinking)
            return cell
        }
        guard let cell = tableView.dequeueReusableCell(withIdentifier: GGAssistantMessageCell.identifier, for: indexPath) as? GGAssistantMessageCell else { return UITableViewCell() }
        cell.update(self.bubble(at: indexPath.row), style: style, width: tableView.bounds.width)
        return cell
    }

    private func bubble(at index: Int) -> GGAssistantBubble {
        return GGLocalization.shared.withLookupLanguage(self.messages[index].language ?? GGLocalization.shared.languageCode) { self.makeBubble(at: index) }
    }

    private func makeBubble(at index: Int) -> GGAssistantBubble {
        let message = self.messages[index]
        func isTogether(_ other: Int) -> Bool {
            guard self.messages.indices.contains(other) else { return false }
            let other = self.messages[other]
            return other.isUser == message.isUser && abs(other.date.timeIntervalSince(message.date)) < 120
        }
        var card: GGAssistantCard?
        var buttons = self.buttons[message.id] ?? []
        if let id = message.settingId, let entry = self.entry(id) {
            let isUndone = self.messages.contains(where: { $0.undone?.contains(message.id) == true })
            card = self.card(self.named(entry, in: message.language ?? GGLocalization.shared.languageCode), change: isUndone ? nil : message.change)
            if message.change != nil, !isUndone {
                buttons.append(GGAssistantButton(GGStrings.Menu.Assistant.undo, symbol: "arrow.uturn.backward") { [weak self] in self?.takeBack([message]) })
            }
            buttons.append(GGAssistantButton(GGStrings.Menu.Assistant.open, symbol: "arrow.up.right") { [weak self] in
                guard let self else { return }
                self.view.endEditing(true)
                self.chatHandle.open(screen: entry.target, focusRowId: entry.focusRowId)
            })
        } else if let place = message.place {
            buttons.append(self.openButton(place))
        } else if let link = message.link {
            buttons.append(GGAssistantButton(GGStrings.Menu.Assistant.open, symbol: "arrow.up.right") { [weak self] in
                self?.view.endEditing(true)
                self?.freshMenu.openTelegramLink(link)
            })
        }
        let drawn = self.draw(message)
        return GGAssistantBubble(isUser: message.isUser, message: drawn?.container.view, messageHeight: drawn?.height ?? 0, card: card, buttons: buttons, endsGroup: !isTogether(index + 1), spoken: message.text)
    }

    /// The message as the chats draw it: their renderer, with the colors, the font, the corners and the time of this theme.
    private func draw(_ message: Message) -> Drawn? {
        let width = self.table.bounds.width, data = self.presentationData
        guard width > 60 else { return nil }
        let key = "\(Int(width))|\(ObjectIdentifier(data.theme).hashValue)|\(data.chatFontSize)|\(GGSettingsStore.shared.currentRevision)"
        if let drawn = self.drawn[message.id], drawn.key == key { return drawn }
        let bytes = message.id.uuid
        let number = Int32(bytes.0) << 16 | Int32(bytes.1) << 8 | Int32(bytes.2)
        let preview = GGPreviewMessage(id: 1000 + number, isOutgoing: message.isUser, text: message.text, ageSeconds: Int32(max(0, min(1_000_000, Date().timeIntervalSince(message.date)))))
        guard let item = ggPreviewMessageItems(context: self.menu.context, presentationData: data, messages: [preview], backgroundNode: self.wallpaper).first else { return nil }
        var node: ListViewItemNode?
        let params = ListViewItemLayoutParams(width: width, leftInset: message.isUser ? 0 : GGAssistantMessageCell.messageInset, rightInset: 0, availableHeight: 10_000)
        item.nodeConfiguredForParams(async: { $0() }, params: params, synchronousLoads: true, neighbors: ListViewItemNeighbors(previous: nil, next: nil), completion: { made, apply in
            node = made
            apply().1(ListViewItemApply())
        })
        guard let node else { return nil }
        node.isUserInteractionEnabled = false
        let size = CGSize(width: width, height: node.frame.height)
        let container = ASDisplayNode()
        // The rows of a chat are drawn upside down, since its list grows from the bottom.
        container.subnodeTransform = CATransform3DMakeRotation(CGFloat.pi, 0, 0, 1)
        container.isUserInteractionEnabled = false
        container.frame = CGRect(origin: .zero, size: size)
        container.addSubnode(node)
        node.updateFrame(CGRect(origin: .zero, size: size), within: size)
        let drawn = Drawn(key: key, container: container, height: size.height)
        self.drawn[message.id] = drawn
        return drawn
    }

    /// A setting as it is now, with its own control.
    private func card(_ entry: GGMenuSearchEntry, change: Message.Change?) -> GGAssistantCard {
        let menu = self.freshMenu
        let row = entry.focusRowId.flatMap { GGMenuStorage.shared.rowsById[$0] }
        let edit: (Message.Value) -> Void = { [weak self] value in
            guard let self else { return }
            ggSettingsAssistantPerform(.value(value), entry: entry, menu: self.freshMenu, language: self.language) { [weak self] _ in self?.refreshCards() }
            // The menu may ask for its code first: until then the control shows what is stored.
            self.refreshCards()
        }
        func menuControl(_ binding: GGMenuBinding<String>, _ options: [(value: String, title: () -> String)]) -> GGAssistantCard.Control {
            let selected = binding.value(in: menu)
            return .options(options.first(where: { $0.value == selected })?.title() ?? "", options.map { option in (option.title(), option.value == selected, { edit(.choice(option.value)) }) })
        }
        var control: GGAssistantCard.Control?
        if let row, row.isEnabled?(menu) != false {
            switch row.kind {
            case let .toggle(binding), let .expandableGroup(binding, _):
                control = .toggle(binding.value(in: menu)) { edit(.flag($0)) }
            case let .slider(binding, range, step, format):
                let value = binding.value(in: menu), nudge = ggSettingsAssistantNudge(range: range, step: step)
                control = .stepper(format(value), canDecrease: value > range.lowerBound, canIncrease: value < range.upperBound) { direction in
                    edit(.number(min(range.upperBound, max(range.lowerBound, value + nudge * Double(direction)))))
                }
            case let .choice(binding, options), let .discreteChoice(binding, options):
                control = menuControl(binding, options.map { ($0.value, $0.title) })
            case let .cards(binding, options):
                control = menuControl(binding, options.map { ($0.value, $0.title) })
            default: break
            }
        }
        var changed: (before: String, after: String)?
        if let row, let change, let before = ggSettingsAssistantTitle(change.before, row: row), let after = ggSettingsAssistantTitle(change.after, row: row) {
            changed = (before, after)
        }
        return GGAssistantCard(icon: nil, symbol: self.symbol(of: entry), title: entry.title, detail: entry.path.joined(separator: " › "), control: control, change: changed)
    }

    private func symbol(of entry: GGMenuSearchEntry) -> String {
        let known: [(prefix: String, symbol: String)] = [
            ("appearance.theme.storm", "bolt.fill"), ("appearance.theme.livingStorm", "cloud.bolt.fill"), ("appearance.theme", "paintpalette.fill"), ("appearance.snow", "snowflake"),
            ("appearance.chatBackground", "photo.fill"), ("appearance", "paintbrush.fill"), ("music", "music.note"), ("ghostMode", "eye.slash.fill"), ("antiDelete", "trash.slash.fill"),
            ("voice", "waveform"), ("cameraMasks", "camera.fill"), ("interface.typingAnimation", "keyboard.fill"), ("interface.folders", "folder.fill"), ("interface.tabBar", "dock.rectangle"), ("interface", "rectangle.3.group.fill"), ("category", "square.grid.2x2.fill")
        ]
        return known.first(where: { entry.id.hasPrefix($0.prefix) })?.symbol ?? "slider.horizontal.3"
    }
}
