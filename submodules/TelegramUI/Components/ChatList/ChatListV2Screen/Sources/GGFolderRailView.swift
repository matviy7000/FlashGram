import Foundation
import UIKit
import Display
import GGCore
import TelegramCore
import TelegramPresentationData
import ChatListV2Model
import ChatListUI

/// The folders as a column beside the chats, as Telegram for macOS has them. A Mac has the room; on a phone they stay in the
/// header.
final class GGFolderRailView: UIView {
    static let width: CGFloat = 76.0

    enum Icon: Equatable {
        case symbol(String)
        case robot
    }

    struct Item: Equatable {
        let id: ChatListV2FolderId
        let title: String
        let icon: Icon
        let badge: String?
        /// Only muted chats are unread.
        let isBadgeMuted: Bool
        let isLocked: Bool
    }

    private struct Colors {
        let text: UIColor
        let secondary: UIColor
        let selection: UIColor
        let hover: UIColor
        let badge: UIColor
        let badgeText: UIColor
        let mutedBadge: UIColor

        init(theme: PresentationTheme) {
            let isDark = theme.overallDarkAppearance
            let flash = GGFlashStormView.folderSelectionColor(isDark: isDark)
            self.text = theme.chatList.titleColor
            self.secondary = theme.chatList.titleColor.withAlphaComponent(isDark ? 0.72 : 0.62)
            self.selection = flash?.withAlphaComponent(0.46) ?? theme.list.itemAccentColor.withAlphaComponent(isDark ? 0.30 : 0.14)
            self.hover = theme.chatList.titleColor.withAlphaComponent(0.07)
            self.badge = flash ?? theme.chatList.unreadBadgeActiveBackgroundColor
            self.badgeText = flash == nil ? theme.chatList.unreadBadgeActiveTextColor : .white
            self.mutedBadge = theme.chatList.unreadBadgeInactiveBackgroundColor
        }
    }

    private final class ItemView: UIView {
        let source = ContextControllerSourceView()
        let container = ContextExtractedContentContainingView()
        private let selection = UIView()
        private let icon = UIImageView()
        private let label = UILabel()
        private let badge = UILabel()
        private let badgeBackground = UIView()
        private var isHovered = false
        private var isSelected = false
        private var colors: Colors?
        var pressed: (() -> Void)?

        override init(frame: CGRect) {
            super.init(frame: frame)
            self.source.addSubview(self.container)
            self.addSubview(self.source)
            self.selection.layer.cornerRadius = 13.0
            self.selection.layer.cornerCurve = .continuous
            self.selection.isUserInteractionEnabled = false
            self.icon.contentMode = .center
            self.label.textAlignment = .center
            self.label.lineBreakMode = .byTruncatingTail
            self.badge.textAlignment = .center
            self.badgeBackground.isUserInteractionEnabled = false
            for view in [self.selection, self.icon, self.label, self.badgeBackground, self.badge] {
                self.container.contentView.addSubview(view)
            }
            self.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.tapped)))
            self.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(self.hovered(_:))))
            self.isAccessibilityElement = true
            self.accessibilityTraits = .button
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        @objc private func tapped() { self.pressed?() }

        @objc private func hovered(_ gesture: UIHoverGestureRecognizer) {
            self.isHovered = gesture.state == .began || gesture.state == .changed
            self.updateFill()
        }

        private func updateFill() {
            guard let colors = self.colors else { return }
            self.selection.backgroundColor = self.isSelected ? colors.selection : (self.isHovered ? colors.hover : .clear)
        }

        func update(title: String, icon: Icon, badge: String?, isBadgeMuted: Bool, isSelected: Bool, isDimmed: Bool, colors: Colors) {
            self.colors = colors
            self.isSelected = isSelected
            self.updateFill()
            let tint = isSelected ? colors.text : colors.secondary
            self.icon.image = GGFolderRailView.image(icon)
            self.icon.tintColor = tint
            self.label.text = title
            self.label.font = .systemFont(ofSize: 11.0, weight: isSelected ? .semibold : .medium)
            self.label.textColor = tint
            self.badge.text = badge
            self.badge.isHidden = badge == nil
            self.badgeBackground.isHidden = badge == nil
            self.badge.font = .systemFont(ofSize: 11.0, weight: .semibold)
            self.badge.textColor = colors.badgeText
            self.badgeBackground.backgroundColor = isBadgeMuted ? colors.mutedBadge : colors.badge
            self.container.contentView.alpha = isDimmed ? 0.5 : 1.0
            self.accessibilityLabel = title
            self.accessibilityValue = badge
            if isSelected { self.accessibilityTraits.insert(.selected) } else { self.accessibilityTraits.remove(.selected) }
            self.setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let bounds = self.bounds
            self.source.frame = bounds
            self.container.frame = bounds
            self.container.contentView.frame = bounds
            self.container.contentRect = bounds
            self.selection.frame = bounds.insetBy(dx: 6.0, dy: 2.0)
            self.icon.frame = CGRect(x: 0.0, y: 9.0, width: bounds.width, height: 26.0)
            self.label.frame = CGRect(x: 8.0, y: 37.0, width: bounds.width - 16.0, height: 14.0)
            let badgeWidth = max(17.0, self.badge.intrinsicContentSize.width + 9.0)
            self.badgeBackground.frame = CGRect(x: min(bounds.midX + 5.0, bounds.width - 8.0 - badgeWidth), y: 5.0, width: badgeWidth, height: 17.0)
            self.badgeBackground.layer.cornerRadius = 8.5
            self.badge.frame = self.badgeBackground.frame
        }
    }

    private let scroll = UIScrollView()
    private let separator = UIView()
    private var views: [ChatListV2FolderId: ItemView] = [:]
    private let editView = ItemView()
    private var shown: (items: [Item], selected: ChatListV2FolderId, theme: PresentationTheme, background: UIColor, editTitle: String, insets: UIEdgeInsets, size: CGSize)?

    var select: ((ChatListV2FolderId) -> Void)?
    var openMenu: ((ChatListV2FolderId, ContextExtractedContentContainingView, ContextGesture) -> Void)?
    var edit: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.scroll.contentInsetAdjustmentBehavior = .never
        self.scroll.showsVerticalScrollIndicator = false
        self.scroll.alwaysBounceVertical = false
        self.addSubview(self.scroll)
        self.addSubview(self.separator)
        self.scroll.addSubview(self.editView)
        self.editView.pressed = { [weak self] in self?.edit?() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(items: [Item], selected: ChatListV2FolderId, editTitle: String, theme: PresentationTheme, background: UIColor, size: CGSize, insets: UIEdgeInsets) {
        if let shown = self.shown, shown.items == items, shown.selected == selected, shown.theme === theme, shown.background == background,
           shown.editTitle == editTitle, shown.insets == insets, shown.size == size { return }
        let previous = self.shown
        self.shown = (items, selected, theme, background, editTitle, insets, size)
        self.backgroundColor = background
        self.separator.backgroundColor = theme.chatList.itemSeparatorColor
        self.separator.frame = CGRect(x: size.width - UIScreenPixel, y: 0.0, width: UIScreenPixel, height: size.height)
        self.scroll.frame = CGRect(x: 0.0, y: insets.top, width: size.width, height: max(0.0, size.height - insets.top - insets.bottom))
        let colors = Colors(theme: theme)
        let height: CGFloat = 60.0
        var y: CGFloat = 4.0
        for item in items {
            let view: ItemView
            if let current = self.views[item.id] {
                view = current
            } else {
                view = ItemView()
                self.views[item.id] = view
                self.scroll.addSubview(view)
            }
            let id = item.id
            view.pressed = { [weak self] in self?.select?(id) }
            view.source.activated = { [weak self, weak view] gesture, _ in
                guard let self, let view else { return }
                self.openMenu?(id, view.container, gesture)
            }
            view.update(title: item.title, icon: item.icon, badge: item.badge, isBadgeMuted: item.isBadgeMuted, isSelected: item.id == selected, isDimmed: item.isLocked, colors: colors)
            view.frame = CGRect(x: 0.0, y: y, width: size.width, height: height)
            y += height
        }
        let ids = items.map(\.id)
        for (id, view) in self.views where !ids.contains(id) {
            view.removeFromSuperview()
            self.views[id] = nil
        }
        self.editView.update(title: editTitle, icon: .symbol("slider.horizontal.3"), badge: nil, isBadgeMuted: false, isSelected: false, isDimmed: false, colors: colors)
        self.editView.frame = CGRect(x: 0.0, y: y, width: size.width, height: height)
        y += height
        self.scroll.contentSize = CGSize(width: size.width, height: y + 4.0)
        if previous?.selected != selected || previous?.items.map(\.id) != ids, let view = self.views[selected] {
            self.scroll.scrollRectToVisible(view.frame.insetBy(dx: 0.0, dy: -height * 0.5), animated: previous != nil && self.window != nil)
        }
    }

    // MARK: - Icons

    /// The icon chosen for the folder in Telegram, else one for the kind of chats it holds.
    static func icon(for filter: ChatListFilter?) -> Icon {
        guard let filter, case let .filter(_, _, emoticon, data) = filter else { return .symbol("bubble.left.and.bubble.right.fill") }
        if let emoticon, let icon = self.emoticons[emoticon.replacingOccurrences(of: "\u{FE0F}", with: "")] { return icon }
        let people: ChatListFilterPeerCategories = [.contacts, .nonContacts]
        if data.excludeRead, data.categories == .all { return .symbol("text.bubble.fill") }
        if !data.categories.isEmpty, data.categories.isSubset(of: people) { return .symbol("person.fill") }
        switch data.categories {
        case .groups: return .symbol("person.2.fill")
        case .channels: return .symbol("megaphone.fill")
        case .bots: return .robot
        default: return .symbol("folder.fill")
        }
    }

    /// Telegram stores the icon of a folder as an emoji.
    private static let emoticons: [String: Icon] = [
        "\u{1F4AC}": .symbol("bubble.left.and.bubble.right.fill"), "\u{2705}": .symbol("text.bubble.fill"), "\u{1F514}": .symbol("bell.fill"),
        "\u{1F916}": .robot, "\u{1F4E2}": .symbol("megaphone.fill"), "\u{1F465}": .symbol("person.2.fill"), "\u{1F464}": .symbol("person.fill"),
        "\u{1F4C1}": .symbol("folder.fill"), "\u{1F4CB}": .symbol("list.bullet.clipboard.fill"), "\u{1F431}": .symbol("cat.fill"), "\u{1F451}": .symbol("crown.fill"),
        "\u{2B50}": .symbol("star.fill"), "\u{1F339}": .symbol("camera.macro"), "\u{1F3AE}": .symbol("gamecontroller.fill"), "\u{1F3E0}": .symbol("house.fill"),
        "\u{2764}": .symbol("heart.fill"), "\u{1F3AD}": .symbol("theatermasks.fill"), "\u{1F378}": .symbol("wineglass.fill"), "\u{26BD}": .symbol("soccerball"),
        "\u{1F393}": .symbol("graduationcap.fill"), "\u{1F4C8}": .symbol("chart.line.uptrend.xyaxis"), "\u{2708}": .symbol("airplane"), "\u{1F4BC}": .symbol("briefcase.fill"),
        "\u{1F3B5}": .symbol("music.note"), "\u{1F3A8}": .symbol("paintpalette.fill"), "\u{1F4B0}": .symbol("banknote.fill"), "\u{1F44C}": .symbol("hand.thumbsup.fill"),
        "\u{1F44D}": .symbol("hand.thumbsup.fill"), "\u{1F6EB}": .symbol("airplane.departure"), "\u{1F4D6}": .symbol("book.fill"), "\u{1F37A}": .symbol("mug.fill"),
        "\u{1F4A1}": .symbol("lightbulb.fill"), "\u{1F4AA}": .symbol("dumbbell.fill"), "\u{1F6D2}": .symbol("cart.fill")
    ]

    private static func image(_ icon: Icon) -> UIImage? {
        switch icon {
        case .robot: return self.robot
        case let .symbol(name):
            let configuration = UIImage.SymbolConfiguration(pointSize: 20.0, weight: .medium)
            return UIImage(systemName: name, withConfiguration: configuration) ?? UIImage(systemName: "folder.fill", withConfiguration: configuration)
        }
    }

    /// The system has no robot.
    private static let robot: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 26.0, height: 24.0)).image { renderer in
        let context = renderer.cgContext
        UIColor.black.setFill()
        UIBezierPath(roundedRect: CGRect(x: 4.0, y: 6.5, width: 18.0, height: 15.0), cornerRadius: 4.5).fill()
        UIBezierPath(roundedRect: CGRect(x: 0.5, y: 11.0, width: 2.5, height: 6.5), cornerRadius: 1.25).fill()
        UIBezierPath(roundedRect: CGRect(x: 23.0, y: 11.0, width: 2.5, height: 6.5), cornerRadius: 1.25).fill()
        UIBezierPath(rect: CGRect(x: 12.25, y: 3.0, width: 1.5, height: 4.0)).fill()
        UIBezierPath(ovalIn: CGRect(x: 11.0, y: 0.5, width: 4.0, height: 4.0)).fill()
        context.setBlendMode(.clear)
        UIBezierPath(ovalIn: CGRect(x: 8.0, y: 10.5, width: 3.6, height: 3.6)).fill()
        UIBezierPath(ovalIn: CGRect(x: 14.4, y: 10.5, width: 3.6, height: 3.6)).fill()
        UIBezierPath(roundedRect: CGRect(x: 9.0, y: 16.6, width: 8.0, height: 1.8), cornerRadius: 0.9).fill()
    }.withRenderingMode(.alwaysTemplate)
}

/// GHOST: the folders' column (`GGFolderRailView`).
extension ChatListV2Screen {
    /// The width of the folders' column, zero where they are in the header.
    var ggFolderRailWidth: CGFloat {
        guard isRunningOnMac, !self.previewing, !self.isSideList, case .chatList(groupId: .root) = self.location,
              GGMacLayout.foldersAtSide.value, let folders = self.shared.folders, folders.tabEntries.count > 1 else { return 0.0 }
        return GGFolderRailView.width
    }

    /// Lays the column out beside the list and gives what is left of the screen to the list.
    func ggUpdateFolderRail(layout: ContainerViewLayout) -> ContainerViewLayout {
        let width = self.ggFolderRailWidth
        self.node.contentOrigin = CGPoint(x: width, y: 0.0)
        guard width > 0.0 else {
            self.ggFolderRail?.removeFromSuperview()
            self.ggFolderRail = nil
            return layout
        }
        let rail: GGFolderRailView
        if let current = self.ggFolderRail {
            rail = current
        } else {
            rail = GGFolderRailView()
            self.ggFolderRail = rail
            self.displayNode.view.addSubview(rail)
            rail.select = { [weak self] id in
                guard let self, let folders = self.shared.folders else { return }
                if folders.isLocked(id, isPremium: self.context.isPremium) {
                    self.displayFolderLimit()
                } else {
                    self.selectTab(id: id.filterId.map { .filter($0) } ?? .all)
                }
            }
            rail.openMenu = { [weak self] id, source, gesture in
                guard let self, let folders = self.shared.folders else { return }
                self.tabContextGesture(id: id.filterId, sourceView: source, gesture: gesture, keepInPlace: false, isDisabled: folders.isLocked(id, isPremium: self.context.isPremium))
            }
            rail.edit = { [weak self] in self?.openFilterSettings() }
        }
        let presentationData = self.presentationData
        let theme = presentationData.theme
        let folders = self.shared.folders
        let items = (folders?.tabEntries ?? []).map { entry -> GGFolderRailView.Item in
            let id = ChatListV2FolderId(entry.id)
            let isLocked = folders?.isLocked(id, isPremium: self.context.isPremium) ?? false
            switch entry {
            case .all:
                let badge = self.tabBarItem.badgeValue.flatMap { $0.isEmpty ? nil : $0 }
                return GGFolderRailView.Item(id: id, title: presentationData.strings.ChatList_Tabs_AllChats, icon: GGFolderRailView.icon(for: nil), badge: badge, isBadgeMuted: false, isLocked: isLocked)
            case let .filter(value, title, unread):
                return GGFolderRailView.Item(id: id, title: title.text, icon: GGFolderRailView.icon(for: folders?.filters[value]),
                                             badge: unread.value == 0 ? nil : (unread.value > 999 ? "999+" : "\(unread.value)"), isBadgeMuted: !unread.hasUnmuted, isLocked: isLocked)
            }
        }
        let usesStorm = theme.overallDarkAppearance && GGFlashStormView.isDesignEnabled
        // The column looks like the list beside it.
        let background = usesStorm ? ggChatListStormWashColor(theme: theme) : theme.chatList.backgroundColor
        rail.frame = CGRect(x: 0.0, y: 0.0, width: width, height: layout.size.height)
        // The window's three buttons are over the column.
        let top = max(layout.statusBarHeight ?? 0.0, layout.safeInsets.top, 28.0) + 14.0
        rail.update(items: items, selected: self.shared.selectedFolder, editTitle: presentationData.strings.Common_Edit, theme: theme, background: background,
                    size: rail.bounds.size, insets: UIEdgeInsets(top: top, left: 0.0, bottom: layout.insets(options: []).bottom + 8.0, right: 0.0))
        var inner = layout
        inner.size.width -= width
        return inner
    }

    /// Called while the list lays itself out, when the screen cannot be laid out anew.
    func ggScheduleFolderRailUpdate() {
        guard isRunningOnMac, !self.ggIsFolderRailUpdateScheduled else { return }
        self.ggIsFolderRailUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.ggIsFolderRailUpdateScheduled = false
            self.ggFoldersChanged()
        }
    }

    /// The folders, their counts or the selection changed.
    func ggFoldersChanged() {
        guard isRunningOnMac, let layout = self.ggFullLayout else { return }
        if (self.ggFolderRailWidth > 0.0) != (self.ggFolderRail != nil) {
            self.containerLayoutUpdated(layout, transition: ContainedViewLayoutTransition.immediate)
        } else {
            let _ = self.ggUpdateFolderRail(layout: layout)
        }
    }
}
