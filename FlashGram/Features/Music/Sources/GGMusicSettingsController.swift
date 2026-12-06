import UIKit
import AsyncDisplayKit
import Display
import GGCore
import TelegramPresentationData
import AccountContext

final class GGMusicSettingsController: ViewController {
    private let context: AccountContext
    private let scroll = UIScrollView()
    private let stack = UIStackView()

    init(context: AccountContext) {
        self.context = context
        let data = context.sharedContext.currentPresentationData.with { $0 }
        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationData: data))
        self.title = GGStrings.Music.appearance
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.displayNodeDidLoad()
        self.stack.axis = .vertical
        self.stack.spacing = 12
        self.scroll.contentInsetAdjustmentBehavior = .never
        self.displayNode.view.addSubview(self.scroll)
        self.scroll.addSubview(self.stack)
        self.stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            self.stack.topAnchor.constraint(equalTo: self.scroll.contentLayoutGuide.topAnchor, constant: 12),
            self.stack.bottomAnchor.constraint(equalTo: self.scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            self.stack.leadingAnchor.constraint(equalTo: self.scroll.contentLayoutGuide.leadingAnchor, constant: 18),
            self.stack.trailingAnchor.constraint(equalTo: self.scroll.contentLayoutGuide.trailingAnchor, constant: -18),
            self.stack.widthAnchor.constraint(equalTo: self.scroll.frameLayoutGuide.widthAnchor, constant: -36)
        ])
        self.refresh()
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        let top = self.navigationLayout(layout: layout).navigationFrame.maxY
        self.scroll.frame = CGRect(x: layout.safeInsets.left, y: top,
                                   width: max(0, layout.size.width - layout.safeInsets.left - layout.safeInsets.right),
                                   height: max(0, layout.size.height - top - layout.intrinsicInsets.bottom))
    }

    private func refresh() {
        let data = self.context.sharedContext.currentPresentationData.with { $0 }
        let dark = data.theme.overallDarkAppearance
        let surface = dark ? UIColor(white: 0.13, alpha: 1) : data.theme.list.itemBlocksBackgroundColor
        let text = data.theme.list.itemPrimaryTextColor
        let accent = GGMusicAppearance.current.accent(dark: dark)
        self.displayNode.backgroundColor = dark ? .black : data.theme.list.blocksBackgroundColor
        for child in self.stack.arrangedSubviews { child.removeFromSuperview() }

        let layout = UIStackView()
        layout.distribution = .fillEqually
        layout.spacing = 12
        let choices: [(GGMusicPlaylistLayout, String, String)] = [
            (.grid, GGStrings.Music.layoutGrid, "square.grid.2x2"), (.list, GGStrings.Music.layoutList, "list.bullet")
        ]
        for (mode, title, icon) in choices {
            let item = self.choice(title, symbol: icon, selected: GGMusicAppearance.layoutMode.value == mode,
                                   accent: accent, fill: surface, text: text)
            item.addAction(UIAction { [weak self] _ in
                GGMusicAppearance.layoutMode.set(mode)
                self?.refresh()
            }, for: .touchUpInside)
            layout.addArrangedSubview(item)
            item.heightAnchor.constraint(greaterThanOrEqualToConstant: 62).isActive = true
        }
        self.stack.addArrangedSubview(layout)
        let heading = UILabel()
        heading.attributedText = NSAttributedString(string: GGStrings.Music.styleHeading.uppercased(),
                                                     attributes: [.font: UIFont.preferredFont(forTextStyle: .footnote), .foregroundColor: data.theme.list.itemSecondaryTextColor])
        heading.numberOfLines = 0
        heading.accessibilityTraits.insert(.header)
        self.stack.setCustomSpacing(22, after: layout)
        self.stack.addArrangedSubview(heading)

        let follows = GGMusicAppearance.followsFlash.value
        let follow = self.choice(GGStrings.Music.followFlashTheme, symbol: "bolt.circle", selected: follows,
                                 accent: accent, fill: surface, text: text)
        follow.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        follow.addAction(UIAction { [weak self] _ in
            GGMusicAppearance.followsFlash.set(true)
            self?.refresh()
        }, for: .touchUpInside)
        self.stack.addArrangedSubview(follow)

        for style in GGMusicThemeStyle.allCases {
            let picked = !follows && GGMusicAppearance.style.value == style
            let button = GGMusicStyleCard(title: style.title, symbol: style.symbol, accent: style.accent(dark: dark),
                                         background: surface, text: text, selected: picked)
            button.addAction(UIAction { [weak self] _ in
                GGSettingsStore.shared.performBatchChanges {
                    GGMusicAppearance.style.set(style)
                    GGMusicAppearance.followsFlash.set(false)
                }
                self?.refresh()
            }, for: .touchUpInside)
            self.stack.addArrangedSubview(button)
        }
    }

    private func choice(_ title: String, symbol: String, selected: Bool, accent: UIColor, fill: UIColor, text: UIColor) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .large
        config.title = title
        config.image = UIImage(systemName: selected ? "checkmark.circle.fill" : symbol)?.withTintColor(accent, renderingMode: .alwaysOriginal)
        config.imagePadding = 7
        config.baseBackgroundColor = fill
        config.baseForegroundColor = text
        config.background.strokeWidth = selected ? 2 : 0
        config.background.strokeColor = accent
        let button = UIButton(configuration: config)
        if selected { button.accessibilityTraits.insert(.selected) }
        return button
    }
}

private final class GGMusicStyleCard: UIControl {
    init(title: String, symbol: String, accent: UIColor, background: UIColor, text: UIColor, selected: Bool) {
        super.init(frame: .zero)
        self.backgroundColor = background
        self.layer.cornerRadius = 18
        self.layer.cornerCurve = .continuous
        self.layer.borderWidth = selected ? 2 : 0.5
        self.layer.borderColor = accent.withAlphaComponent(selected ? 1 : 0.13).cgColor

        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.backgroundColor = accent
        icon.tintColor = .white
        icon.layer.cornerRadius = 12
        icon.clipsToBounds = true
        icon.contentMode = .center
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 24, weight: .semibold)
        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.textColor = text
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 2
        let preview = GGMusicStylePreview(accent: accent)
        let info = UIStackView(arrangedSubviews: [titleLabel, preview])
        info.alignment = .leading
        info.axis = .vertical
        info.spacing = 6
        let tick = UIImageView(image: UIImage(systemName: selected ? "checkmark.circle.fill" : "circle"))
        tick.contentMode = .center
        tick.tintColor = selected ? accent : text.withAlphaComponent(0.30)
        let row = UIStackView(arrangedSubviews: [icon, info, tick])
        row.isUserInteractionEnabled = false
        row.alignment = .center
        row.spacing = 12
        self.addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: self.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: self.trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: self.topAnchor, constant: 13),
            row.bottomAnchor.constraint(equalTo: self.bottomAnchor, constant: -13),
            icon.widthAnchor.constraint(equalToConstant: 50),
            icon.heightAnchor.constraint(equalToConstant: 50),
            tick.widthAnchor.constraint(equalToConstant: 28),
            preview.widthAnchor.constraint(lessThanOrEqualTo: info.widthAnchor),
            preview.widthAnchor.constraint(equalToConstant: 140).withDefaultHighPriority(),
            preview.heightAnchor.constraint(equalToConstant: 19)
        ])
        self.isAccessibilityElement = true
        self.accessibilityLabel = title
        self.accessibilityTraits = selected ? [.button, .selected] : .button
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class GGMusicStylePreview: UIView {
    let accent: UIColor

    init(accent: UIColor) {
        self.accent = accent
        super.init(frame: .zero)
        self.backgroundColor = UIColor(white: 0.06, alpha: 1)
        self.layer.cornerRadius = 5
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        self.accent.setFill()
        UIBezierPath(ovalIn: CGRect(x: 6, y: self.bounds.midY - 4, width: 8, height: 8)).fill()
        for (index, height) in [5, 8, 11, 6, 8, 4].enumerated() {
            let level = CGFloat(height)
            UIBezierPath(roundedRect: CGRect(x: 22 + CGFloat(index) * 4, y: self.bounds.midY - level * 0.5, width: 2, height: level), cornerRadius: 1).fill()
        }
        self.accent.withAlphaComponent(0.30).setFill()
        UIBezierPath(roundedRect: CGRect(x: 53, y: self.bounds.midY - 4, width: max(0, self.bounds.width - 61), height: 8), cornerRadius: 2).fill()
    }
}

private extension NSLayoutConstraint {
    func withDefaultHighPriority() -> NSLayoutConstraint {
        self.priority = .defaultHigh
        return self
    }
}
