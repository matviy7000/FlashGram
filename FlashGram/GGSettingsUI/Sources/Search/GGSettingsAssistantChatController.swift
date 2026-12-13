import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import GGCore
import TelegramPresentationData

final class GGSettingsAssistantChatController: ViewController, UITableViewDataSource, UITextViewDelegate {
    private let menu: GGMenuContext
    private let chatHandle: GGMenuScreenHandle
    private let history = GGSettingsAssistantHistory.shared
    private let table = UITableView(frame: .zero, style: .plain)
    private let composer = UITextView()
    private let sendButton = UIButton(type: .system)
    private let storm = GGFlashStormView(style: .chat)
    private var top: NSLayoutConstraint?
    private var composerHeight: NSLayoutConstraint?
    private var expiryTimer: Foundation.Timer?
    private let model = GGLocalAssistantModel.shared
    private var modelObservation: Disposable?
    private var presentationObservation: Disposable?
    private var inference: Disposable?
    private var inferenceID: UUID?
    private var modelPath: URL?
    private var lastModelState: GGLocalAssistantModel.State = .checking
    private lazy var modelButton = UIBarButtonItem(title: nil, style: .plain, target: self, action: #selector(self.modelButtonPressed))

    private var messages: [GGSettingsAssistantMessage] = []
    private var actions: [UUID: [Action]] = [:]
    private var pending: (messageId: UUID, operation: GGSettingsAssistantCommand.Operation, entries: [GGMenuSearchEntry])?

    private struct Action {
        let title: String
        let run: () -> Void
    }

    private var account: Int64 { self.menu.accountID.rawValue }
    private var dark: Bool { self.menu.context.sharedContext.currentPresentationData.with { $0.theme.overallDarkAppearance } }
    private var accent: UIColor {
        if self.dark, let palette = GGFlashStormView.currentVariant.palette {
            return UIColor(rgb: palette.action)
        }
        return self.menu.context.sharedContext.currentPresentationData.with { $0.theme.list.itemAccentColor }
    }

    init(menu: GGMenuContext) {
        self.menu = menu
        self.chatHandle = GGMenuScreenHandle(context: menu.context)
        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationData: menu.presentationData))
        self.chatHandle.controller = self
        self.title = GGStrings.Menu.Assistant.title
        self.statusBar.statusBarStyle = menu.presentationData.theme.rootController.statusBarStyle.style
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        self.expiryTimer?.invalidate()
        self.modelObservation?.dispose()
        self.presentationObservation?.dispose()
        self.inference?.dispose()
    }

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.displayNodeDidLoad()
        let view = self.displayNode.view
        view.overrideUserInterfaceStyle = self.dark ? .dark : .light
        view.backgroundColor = self.dark ? UIColor(red: 0.068, green: 0.047, blue: 0.055, alpha: 1) : .systemGroupedBackground

        self.storm.alpha = 0.22
        self.storm.translatesAutoresizingMaskIntoConstraints = false
        self.storm.configure(active: self.dark && GGFlashStormView.isDesignEnabled, animate: false)
        view.addSubview(self.storm)

        self.table.backgroundColor = .clear
        self.table.separatorStyle = .none
        self.table.dataSource = self
        self.table.estimatedRowHeight = 82
        self.table.rowHeight = UITableView.automaticDimension
        self.table.keyboardDismissMode = .interactive
        self.table.contentInsetAdjustmentBehavior = .never
        self.table.contentInset = UIEdgeInsets(top: 12, left: 0, bottom: 12, right: 0)
        self.table.register(ChatCell.self, forCellReuseIdentifier: "bubble")
        self.table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(self.table)

        let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        material.translatesAutoresizingMaskIntoConstraints = false
        material.layer.cornerRadius = 28
        material.clipsToBounds = true
        view.addSubview(material)

        self.composer.translatesAutoresizingMaskIntoConstraints = false
        self.composer.backgroundColor = self.dark ? UIColor.white.withAlphaComponent(0.07) : UIColor.black.withAlphaComponent(0.045)
        self.composer.textColor = .label
        self.composer.font = UIFont.preferredFont(forTextStyle: .body)
        self.composer.adjustsFontForContentSizeCategory = true
        self.composer.layer.cornerRadius = 21
        self.composer.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        self.composer.delegate = self
        self.composer.accessibilityLabel = GGStrings.Menu.Assistant.placeholder

        let placeholder = UILabel()
        placeholder.text = GGStrings.Menu.Assistant.placeholder
        placeholder.font = UIFont.preferredFont(forTextStyle: .body)
        placeholder.adjustsFontForContentSizeCategory = true
        placeholder.textColor = .secondaryLabel
        placeholder.isAccessibilityElement = false
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        self.composer.addSubview(placeholder)
        self.composerPlaceholder = placeholder

        self.sendButton.translatesAutoresizingMaskIntoConstraints = false
        self.sendButton.backgroundColor = self.accent
        self.sendButton.layer.cornerRadius = 19
        self.sendButton.tintColor = .white
        self.sendButton.setImage(UIImage(systemName: "arrow.up", withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .bold)), for: .normal)
        self.sendButton.accessibilityLabel = GGStrings.Menu.Assistant.run
        self.sendButton.addTarget(self, action: #selector(self.send), for: .touchUpInside)
        material.contentView.addSubview(self.composer)
        material.contentView.addSubview(self.sendButton)

        let top = self.table.topAnchor.constraint(equalTo: view.topAnchor)
        self.top = top
        let height = self.composer.heightAnchor.constraint(equalToConstant: 42)
        self.composerHeight = height
        NSLayoutConstraint.activate([
            self.storm.topAnchor.constraint(equalTo: view.topAnchor),
            self.storm.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            self.storm.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            self.storm.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            top,
            self.table.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            self.table.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            self.table.bottomAnchor.constraint(equalTo: material.topAnchor, constant: -6),
            material.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
            material.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            material.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -6),
            self.composer.leadingAnchor.constraint(equalTo: material.contentView.leadingAnchor, constant: 7),
            self.composer.topAnchor.constraint(equalTo: material.contentView.topAnchor, constant: 6),
            self.composer.bottomAnchor.constraint(equalTo: material.contentView.bottomAnchor, constant: -6),
            self.composer.trailingAnchor.constraint(equalTo: self.sendButton.leadingAnchor, constant: -7),
            height,
            self.sendButton.widthAnchor.constraint(equalToConstant: 38),
            self.sendButton.heightAnchor.constraint(equalToConstant: 38),
            self.sendButton.trailingAnchor.constraint(equalTo: material.contentView.trailingAnchor, constant: -7),
            self.sendButton.bottomAnchor.constraint(equalTo: self.composer.bottomAnchor, constant: -2),
            placeholder.leadingAnchor.constraint(equalTo: self.composer.frameLayoutGuide.leadingAnchor, constant: 15),
            placeholder.topAnchor.constraint(equalTo: self.composer.frameLayoutGuide.topAnchor, constant: 10),
            placeholder.trailingAnchor.constraint(lessThanOrEqualTo: self.composer.frameLayoutGuide.trailingAnchor, constant: -12)
        ])

        NotificationCenter.default.addObserver(self, selector: #selector(self.refreshHistory), name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.keyboardMoved), name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
        self.messages = self.history.messages(for: self.account)
        if let last = self.messages.last, let clarification = last.clarification {
            let visible = ggMenuSearchIndex(menuContext: self.freshMenu)
            let entries = clarification.entryIds.compactMap { id in visible.first(where: { $0.id == id }) }
            if !entries.isEmpty {
                self.actions[last.id] = self.makeClarificationActions(for: last, entries: entries, operation: clarification.operation)
            }
        }

        NotificationCenter.default.addObserver(self, selector: #selector(self.stopInference), name: UIApplication.didEnterBackgroundNotification, object: nil)
        self.updateModel(.checking)
        self.modelObservation = (self.model.state |> deliverOnMainQueue).start(next: { [weak self] state in
            self?.updateModel(state)
        })
        self.presentationObservation = (self.menu.context.sharedContext.presentationData
        |> distinctUntilChanged(isEqual: { $0.theme === $1.theme })
        |> deliverOnMainQueue).start(next: { [weak self] data in self?.updateAppearance(data) })
        self.updateComposer()
        self.scheduleExpiry()
    }

    private weak var composerPlaceholder: UILabel?

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        self.top?.constant = self.navigationLayout(layout: layout).navigationFrame.maxY
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        self.scrollToLatest(animated: false)
    }

    override func viewWillDisappear(_ animated: Bool) {
        self.stopInference()
        super.viewWillDisappear(animated)
    }

    @objc private func keyboardMoved() {
        if self.composer.isFirstResponder {
            self.scrollToLatest(animated: false)
        }
    }

    private func updateAppearance(_ data: PresentationData) {
        let dark = data.theme.overallDarkAppearance
        self.view.overrideUserInterfaceStyle = dark ? .dark : .light
        self.view.backgroundColor = GGFlashStormView.fallbackColor(for: dark ? GGFlashStormView.currentVariant : .off)
            ?? (dark ? UIColor(red: 0.068, green: 0.047, blue: 0.055, alpha: 1) : .systemGroupedBackground)
        self.storm.configure(active: dark && GGFlashStormView.isDesignEnabled, animate: false)
        self.composer.backgroundColor = dark ? UIColor.white.withAlphaComponent(0.07) : UIColor.black.withAlphaComponent(0.045)
        self.sendButton.backgroundColor = self.accent
        self.setNavigationBarPresentationData(NavigationBarPresentationData(presentationData: data), animated: false)
        self.statusBar.statusBarStyle = data.theme.rootController.statusBarStyle.style
        self.table.reloadData()
    }

    private func updateModel(_ state: GGLocalAssistantModel.State) {
        self.lastModelState = state
        if case let .ready(path) = state {
            self.modelPath = path
        } else {
            self.modelPath = nil
        }
        let title = self.inferenceID != nil ? GGStrings.Menu.Assistant.modelStop : GGStrings.Menu.Assistant.modelTitle
        if self.modelButton.title != title {
            self.modelButton.title = title
        }
        if self.navigationItem.rightBarButtonItem !== self.modelButton {
            self.navigationItem.rightBarButtonItem = self.modelButton
        }
        self.updateComposer()
    }

    @objc private func modelButtonPressed() {
        if self.inferenceID != nil {
            self.stopInference()
        } else {
            self.composer.resignFirstResponder()
            let menu = self.freshMenu
            menu.push(GGSettingsAssistantModelController(presentationData: menu.presentationData))
        }
    }

    @objc private func stopInference() {
        guard self.inferenceID != nil else { return }
        self.inferenceID = nil
        self.inference?.dispose()
        self.inference = nil
        self.updateModel(self.lastModelState)
    }

    private func updateComposer() {
        let empty = self.composer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        self.composerPlaceholder?.isHidden = !self.composer.text.isEmpty
        let canSend = !empty && self.inferenceID == nil
        self.composerPlaceholder?.text = GGStrings.Menu.Assistant.placeholder
        self.sendButton.isEnabled = canSend
        self.sendButton.alpha = canSend ? 1 : 0.42
        if self.composer.bounds.width > 0 {
            let fitted = self.composer.sizeThatFits(CGSize(width: self.composer.bounds.width, height: .greatestFiniteMagnitude)).height
            self.composerHeight?.constant = min(112, max(42, ceil(fitted)))
        }
    }

    func textViewDidChange(_ textView: UITextView) {
        self.updateComposer()
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard let range = Range(range, in: textView.text) else { return false }
        return textView.text.replacingCharacters(in: range, with: text).count <= 200
    }

    @objc private func send() {
        let input = self.composer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, self.inferenceID == nil else { return }
        self.refreshHistory()
        let lastSetting = self.messages.last?.settingId
        let clarification = self.pending
        self.pending = nil
        self.composer.text = ""
        self.updateComposer()
        self.append(GGSettingsAssistantMessage(input, isUser: true))
        let menu = self.freshMenu
        if let clarification, ["ні", "нет", "no", "скасуй", "cancel"].contains(input.lowercased()) {
            self.actions.removeValue(forKey: clarification.messageId)
            self.append(GGSettingsAssistantMessage(GGStrings.Menu.Assistant.cancelled))
            return
        }
        if let clarification,
           let entry = self.resolveChoice(input, from: clarification.entries) {
            self.actions.removeValue(forKey: clarification.messageId)
            self.respond(to: entry, operation: clarification.operation)
            return
        }
        if let clarification {
            self.actions.removeValue(forKey: clarification.messageId)
        }
        if let commands = GGSettingsAssistantCommand.editSequence(input) {
            self.performSequence(commands, menu: menu)
            return
        }
        if GGSettingsAssistantCommand.asksForOverview(input) {
            let categories = ggMenuSearchIndex(menuContext: menu).filter { $0.id.hasPrefix("category.") }
            if categories.isEmpty {
                self.append(GGSettingsAssistantMessage(GGStrings.Menu.Assistant.noResults))
            } else {
                self.clarify(categories, operation: .find)
            }
            return
        }
        if let lastSetting, let operation = GGSettingsAssistantCommand.followUp(input),
           let entry = ggMenuSearchIndex(menuContext: menu).first(where: { $0.id == lastSetting }) {
            if ggSettingsAssistantAllows(operation, entry: entry, menu: menu) {
                self.respond(to: entry, operation: operation)
            } else {
                self.append(GGSettingsAssistantMessage(GGStrings.Menu.Assistant.invalidValue))
            }
            return
        }
        let readOnly = GGSettingsAssistantCommand.isReadOnlyRequest(input)
        let explicit = GGSettingsAssistantCommand.parse(input)
        let resolved = explicit.map { ggSettingsAssistantResolve($0, menu: menu) }
        if case let .matched(entry, operation)? = resolved, operation != .find || readOnly {
            self.respond(to: entry, operation: operation)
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
        let requestedOperation: GGSettingsAssistantCommand.Operation?
        if let explicit, explicit.operation != .find, !readOnly {
            requestedOperation = explicit.operation
        } else {
            requestedOperation = nil
        }
        let matches = ggSettingsAssistantLocalCandidates(input, menu: menu)
        guard !matches.isEmpty else {
            if case let .clarify(options)? = resolved, let requestedOperation {
                self.clarify(options, operation: requestedOperation)
            } else {
                self.append(GGSettingsAssistantMessage(GGStrings.Menu.Assistant.noResults))
            }
            return
        }
        guard let modelPath = self.modelPath else {
            if case let .clarify(options)? = resolved, let requestedOperation {
                self.clarify(options, operation: requestedOperation)
            } else {
                self.clarify(Array(matches.prefix(4)).map(\.entry), operation: .find, prompt: GGStrings.Menu.Assistant.modelPlaceholder)
            }
            return
        }
        let request = UUID()
        self.inferenceID = request
        self.updateModel(self.lastModelState)
        self.inference = GGLocalAssistantInference.predict(input: input, candidates: matches.map(\.description), readOnly: readOnly, modelPath: modelPath) { [weak self] prediction in
            guard let self, self.inferenceID == request else { return }
            self.stopInference()
            let menu = self.freshMenu
            if let prediction, prediction.index > 0, matches.indices.contains(prediction.index - 1),
               let inferredOperation = prediction.operation {
                let entry = matches[prediction.index - 1].entry
                let operation = readOnly ? .find : requestedOperation ?? inferredOperation
                guard ggSettingsAssistantAllows(operation, entry: entry, menu: menu) else {
                    self.clarify(Array(matches.prefix(4)).map(\.entry), operation: .find)
                    return
                }
                if operation == .find {
                    self.respond(to: entry, operation: .find)
                } else {
                    self.clarify([entry], operation: operation)
                }
            } else if case let .clarify(options)? = resolved, let requestedOperation {
                self.clarify(options, operation: requestedOperation)
            } else {
                self.clarify(Array(matches.prefix(4)).map(\.entry), operation: .find, prompt: GGStrings.Menu.Assistant.modelClarify)
            }
        }
    }

    private var freshMenu: GGMenuContext {
        return GGMenuContext(
            context: self.menu.context,
            presentationData: self.menu.context.sharedContext.currentPresentationData.with { $0 },
            accountPeer: self.menu.accountPeer,
            drafts: [:],
            handle: self.chatHandle
        )
    }

    private func resolveChoice(_ input: String, from entries: [GGMenuSearchEntry]) -> GGMenuSearchEntry? {
        if let index = Int(input), index > 0, entries.indices.contains(index - 1) {
            return entries[index - 1]
        }
        if entries.count == 1, ["так", "да", "yes"].contains(input.lowercased()) {
            return entries.first
        }
        let matches = entries.filter { GGSettingsAssistantCommand.selectsClarification(input, labelled: $0.title) }
        return matches.count == 1 ? matches.first : nil
    }

    private typealias ResolvedEdit = (entry: GGMenuSearchEntry, operation: GGSettingsAssistantCommand.Operation)

    private func performSequence(_ commands: [GGSettingsAssistantCommand], menu: GGMenuContext) {
        var edits: [ResolvedEdit] = []
        for command in commands {
            guard case let .matched(entry, operation) = ggSettingsAssistantResolve(command, menu: menu) else {
                self.append(GGSettingsAssistantMessage(GGStrings.Menu.Assistant.clarifyCommand(setting: command.subject)))
                return
            }
            edits.append((entry, operation))
        }
        self.performEdits(edits[...])
    }

    private func performEdits(_ edits: ArraySlice<ResolvedEdit>) {
        guard let edit = edits.first, self.view.window != nil else { return }
        ggSettingsAssistantPerform(edit.operation, entry: edit.entry, menu: self.freshMenu) { [weak self] text, id in
            guard let self else { return }
            self.append(GGSettingsAssistantMessage(text, settingId: id))
            if id != nil {
                self.performEdits(edits.dropFirst())
            }
        }
    }

    private func clarify(_ entries: [GGMenuSearchEntry], operation: GGSettingsAssistantCommand.Operation, prompt overridePrompt: String? = nil) {
        let prompt: String
        switch operation {
        case .find:
            prompt = GGStrings.Menu.Assistant.choose
        case let .toggle(enabled):
            prompt = enabled ? GGStrings.Menu.Assistant.confirmOn : GGStrings.Menu.Assistant.confirmOff
        case let .step(direction):
            prompt = direction > 0 ? GGStrings.Menu.Assistant.confirmUp : GGStrings.Menu.Assistant.confirmDown
        case let .set(value):
            prompt = GGStrings.Menu.Assistant.confirmValue(value: value)
        }
        let message = GGSettingsAssistantMessage(overridePrompt ?? prompt, clarification: .init(operation: operation, entryIds: entries.map(\.id)))
        self.append(message, actions: self.makeClarificationActions(for: message, entries: entries, operation: operation))
    }

    private func makeClarificationActions(for message: GGSettingsAssistantMessage, entries: [GGMenuSearchEntry], operation: GGSettingsAssistantCommand.Operation) -> [Action] {
        self.pending = (message.id, operation, entries)
        return entries.enumerated().map { index, entry in
            let path = (entry.path + [entry.title]).joined(separator: " › ")
            return Action(title: "\(index + 1). \(path)") { [weak self] in
                guard let self, self.pending?.messageId == message.id else { return }
                self.pending = nil
                self.actions.removeValue(forKey: message.id)
                self.append(GGSettingsAssistantMessage(entry.title, isUser: true))
                self.respond(to: entry, operation: operation)
            }
        }
    }

    private func respond(to entry: GGMenuSearchEntry, operation: GGSettingsAssistantCommand.Operation) {
        if operation == .find {
            let location = ggSettingsAssistantLocation(entry, menu: self.freshMenu)
            self.append(GGSettingsAssistantMessage(location, settingId: entry.id, showOpenAction: true), actions: [self.openSettingAction(entry.id)])
            return
        }
        ggSettingsAssistantPerform(operation, entry: entry, menu: self.freshMenu) { [weak self] text, id in
            self?.append(GGSettingsAssistantMessage(text, settingId: id))
        }
    }

    private func exampleAction() -> Action {
        let example = GGStrings.Menu.Assistant.example
        return Action(title: example) { [weak self] in
            self?.composer.text = example
            self?.updateComposer()
            self?.composer.becomeFirstResponder()
        }
    }

    private func openSettingAction(_ id: String) -> Action {
        return Action(title: GGStrings.Menu.Assistant.openSetting) { [weak self] in
            guard let self else { return }
            self.view.endEditing(true)
            guard let entry = ggMenuSearchIndex(menuContext: self.freshMenu).first(where: { $0.id == id }) else {
                self.append(GGSettingsAssistantMessage(GGStrings.Menu.Assistant.noResults))
                return
            }
            self.chatHandle.open(screen: entry.target, focusRowId: entry.focusRowId)
        }
    }

    private func append(_ message: GGSettingsAssistantMessage, actions: [Action] = []) {
        self.messages = self.history.append(message, for: self.account)
        self.actions[message.id] = actions
        self.table.reloadData()
        self.scrollToLatest(animated: true)
        self.scheduleExpiry()
        if !message.isUser {
            UIAccessibility.post(notification: .announcement, argument: message.text)
        }
    }

    @objc private func refreshHistory() {
        let messages = self.history.messages(for: self.account)
        guard messages != self.messages else { return }
        self.messages = messages
        let valid = Set(messages.map(\.id))
        self.actions = self.actions.filter { valid.contains($0.key) }
        if let pending = self.pending, !valid.contains(pending.messageId) {
            self.pending = nil
        }
        self.table.reloadData()
        self.scheduleExpiry()
    }

    private func scheduleExpiry() {
        self.expiryTimer?.invalidate()
        self.expiryTimer = nil
        guard let oldest = self.messages.map(\.date).min() else { return }
        let delay = max(0.1, oldest.addingTimeInterval(GGSettingsAssistantHistory.retention).timeIntervalSinceNow)
        self.expiryTimer = Foundation.Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.refreshHistory()
        }
    }

    private func scrollToLatest(animated: Bool) {
        guard self.table.numberOfRows(inSection: 0) > 0 else { return }
        self.table.layoutIfNeeded()
        self.table.scrollToRow(at: IndexPath(row: self.table.numberOfRows(inSection: 0) - 1, section: 0), at: .bottom, animated: animated)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return max(1, self.messages.count)
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(withIdentifier: "bubble", for: indexPath) as? ChatCell else {
            return UITableViewCell()
        }
        if self.messages.isEmpty {
            cell.update(
                text: GGStrings.Menu.Assistant.prompt + "\n\n" + GGStrings.Menu.Assistant.historyRetention,
                stamp: nil, user: false, accent: self.accent,
                actions: [self.exampleAction()]
            )
        } else {
            let message = self.messages[indexPath.row]
            let buttonActions: [Action]
            if message.showOpenAction == true, let settingId = message.settingId {
                buttonActions = [self.openSettingAction(settingId)]
            } else {
                buttonActions = self.actions[message.id] ?? []
            }
            cell.update(text: message.text, stamp: message.date.formatted(date: .omitted, time: .shortened), user: message.isUser, accent: self.accent, actions: buttonActions)
        }
        return cell
    }

    private final class ChatCell: UITableViewCell {
        private let bubble = UIView()
        private let body = UILabel()
        private let stamp = UILabel()
        private let stack = UIStackView()
        private let icon = UIImageView(image: UIImage(systemName: "bolt.fill"))
        private var left: NSLayoutConstraint?
        private var right: NSLayoutConstraint?

        override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
            super.init(style: style, reuseIdentifier: reuseIdentifier)
            self.selectionStyle = .none
            self.backgroundColor = .clear
            self.contentView.backgroundColor = .clear
            self.bubble.translatesAutoresizingMaskIntoConstraints = false
            self.bubble.layer.cornerRadius = 21
            self.stack.translatesAutoresizingMaskIntoConstraints = false
            self.stack.axis = .vertical
            self.stack.spacing = 6
            self.body.numberOfLines = 0
            self.body.font = UIFont.preferredFont(forTextStyle: .body)
            self.body.adjustsFontForContentSizeCategory = true
            self.stamp.font = UIFont.preferredFont(forTextStyle: .caption2)
            self.stamp.textAlignment = .right
            self.stamp.adjustsFontForContentSizeCategory = true
            self.stamp.isAccessibilityElement = false
            self.icon.translatesAutoresizingMaskIntoConstraints = false
            self.icon.contentMode = .scaleAspectFit
            self.icon.isAccessibilityElement = false
            self.contentView.addSubview(self.bubble)
            self.contentView.addSubview(self.icon)
            self.bubble.addSubview(self.stack)
            let left = self.bubble.leadingAnchor.constraint(equalTo: self.contentView.leadingAnchor, constant: 44)
            let right = self.bubble.trailingAnchor.constraint(equalTo: self.contentView.trailingAnchor, constant: -16)
            self.left = left
            self.right = right
            NSLayoutConstraint.activate([
                self.bubble.topAnchor.constraint(equalTo: self.contentView.topAnchor, constant: 4),
                self.bubble.bottomAnchor.constraint(equalTo: self.contentView.bottomAnchor, constant: -4),
                self.bubble.widthAnchor.constraint(lessThanOrEqualTo: self.contentView.widthAnchor, multiplier: 0.82),
                self.stack.topAnchor.constraint(equalTo: self.bubble.topAnchor, constant: 10),
                self.stack.bottomAnchor.constraint(equalTo: self.bubble.bottomAnchor, constant: -9),
                self.stack.leadingAnchor.constraint(equalTo: self.bubble.leadingAnchor, constant: 13),
                self.stack.trailingAnchor.constraint(equalTo: self.bubble.trailingAnchor, constant: -13),
                self.icon.leadingAnchor.constraint(equalTo: self.contentView.leadingAnchor, constant: 15),
                self.icon.bottomAnchor.constraint(equalTo: self.bubble.bottomAnchor, constant: -7),
                self.icon.widthAnchor.constraint(equalToConstant: 18),
                self.icon.heightAnchor.constraint(equalToConstant: 18),
                left
            ])
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func update(text: String, stamp: String?, user: Bool, accent: UIColor, actions: [Action]) {
            for view in self.stack.arrangedSubviews {
                self.stack.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
            self.left?.isActive = !user
            self.right?.isActive = user
            self.bubble.backgroundColor = user ? accent : .secondarySystemGroupedBackground
            self.bubble.layer.maskedCorners = user
                ? [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner]
                : [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMaxXMaxYCorner]
            self.icon.isHidden = user
            self.icon.tintColor = accent
            self.body.text = text
            self.body.textColor = user ? .white : .label
            self.stack.addArrangedSubview(self.body)
            for action in actions {
                let button = UIButton(type: .system)
                button.contentHorizontalAlignment = .leading
                button.tintColor = .label
                button.backgroundColor = UIColor.label.withAlphaComponent(0.07)
                button.layer.cornerRadius = 11
                button.configuration = .plain()
                button.configuration?.title = action.title
                button.configuration?.titleLineBreakMode = .byWordWrapping
                button.configuration?.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10)
                button.addAction(UIAction { _ in action.run() }, for: .touchUpInside)
                self.stack.addArrangedSubview(button)
            }
            if let stamp {
                self.stamp.text = stamp
                self.stamp.textColor = user ? UIColor.white.withAlphaComponent(0.85) : .secondaryLabel
                self.stack.addArrangedSubview(self.stamp)
            }
        }
    }
}
