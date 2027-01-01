import UIKit
import AsyncDisplayKit
import Display
import GGCore
import GGAppearanceSettings
import GGFormula1Core
import TelegramPresentationData
import AccountContext

final class GGMusicSettingsController: ViewController {
    private let context: AccountContext
    private let storm = GGFlashStormView(style: .settings)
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
        self.displayNode.view.addSubview(self.storm)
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
        self.storm.frame = CGRect(origin: .zero, size: layout.size)
        let top = self.navigationLayout(layout: layout).navigationFrame.maxY
        self.scroll.frame = CGRect(x: layout.safeInsets.left, y: top,
                                   width: max(0, layout.size.width - layout.safeInsets.left - layout.safeInsets.right),
                                   height: max(0, layout.size.height - top - layout.intrinsicInsets.bottom))
    }

    private func refresh() {
        let data = self.context.sharedContext.currentPresentationData.with { $0 }
        let dark = data.theme.overallDarkAppearance
        let style = GGMusicAppearance.current
        let flash = GGAppearanceSnapshot.current.flashVariant
        let variant = dark ? (GGMusicAppearance.followsFlash.value ? (flash == .off ? style.flashVariant : flash) : style.flashVariant) : .off
        let surface = GGFlashStormView.fallbackColor(for: variant)?.withAlphaComponent(0.80)
            ?? (dark ? UIColor(white: 0.13, alpha: 1) : data.theme.list.itemBlocksBackgroundColor)
        let text = data.theme.list.itemPrimaryTextColor
        let accent = style.accent(dark: dark)
        self.displayNode.backgroundColor = GGFlashStormView.fallbackColor(for: variant)
            ?? (dark ? .black : data.theme.list.blocksBackgroundColor)
        self.storm.configure(active: variant != .off, animate: GGFlashState.animationsSetting.value, variant: variant)
        for child in self.stack.arrangedSubviews { child.removeFromSuperview() }

        // First, since it is the one thing here that somebody comes to look for.
        let youTubeHeading = UILabel()
        youTubeHeading.font = .preferredFont(forTextStyle: .headline)
        youTubeHeading.textColor = text
        youTubeHeading.text = "YouTube"
        youTubeHeading.accessibilityTraits.insert(.header)
        self.stack.addArrangedSubview(youTubeHeading)
        let isSignedIn = GGMusicYouTubeAccount.isSignedIn.value
        let account = self.choice(isSignedIn ? GGStrings.Music.youtubeSignOut : GGStrings.Music.youtubeSignIn, symbol: "person.crop.circle", selected: isSignedIn,
                                  accent: accent, fill: surface, text: text)
        account.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        account.addAction(UIAction { [weak self] _ in
            if isSignedIn {
                GGMusicYouTubeAccount.signOut { self?.refresh() }
            } else {
                self?.view.window?.rootViewController?.present(GGMusicYouTubePageController.make(.signIn) { _ in self?.refresh() }, animated: true)
            }
        }, for: .touchUpInside)
        self.stack.addArrangedSubview(account)
        let youTubeInfo = UILabel()
        youTubeInfo.numberOfLines = 0
        youTubeInfo.font = .preferredFont(forTextStyle: .footnote)
        youTubeInfo.textColor = data.theme.list.itemSecondaryTextColor
        youTubeInfo.text = GGStrings.Music.youtubeInfo
        self.stack.addArrangedSubview(youTubeInfo)
        self.stack.setCustomSpacing(24, after: youTubeInfo)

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
            let button = GGMusicStyleCard(style: style, accent: style.accent(dark: dark),
                                          background: surface, text: text, selected: picked)
            button.addAction(UIAction { [weak self] _ in
                GGMusicAppearance.selectStyle(style)
                self?.refresh()
            }, for: .touchUpInside)
            self.stack.addArrangedSubview(button)
        }

        // The last section: a Mac is not connected to a car.
        if GGCore.isMac { return }
        let carPlayHeading = UILabel()
        carPlayHeading.font = .preferredFont(forTextStyle: .headline)
        carPlayHeading.textColor = text
        carPlayHeading.text = "CarPlay"
        carPlayHeading.accessibilityTraits.insert(.header)
        if let last = self.stack.arrangedSubviews.last { self.stack.setCustomSpacing(24, after: last) }
        self.stack.addArrangedSubview(carPlayHeading)
        let playsInCar = GGMusicAppearance.playsInCar.value
        let autoplay = self.choice(GGStrings.Music.carPlayAutoplay, symbol: "circle", selected: playsInCar,
                                   accent: accent, fill: surface, text: text)
        autoplay.addAction(UIAction { [weak self] _ in
            GGMusicAppearance.playsInCar.set(!playsInCar)
            self?.refresh()
        }, for: .touchUpInside)
        var buttons = [autoplay]
        // The first iOS whose CarPlay shows Live Activities.
        if #available(iOS 26.0, *) {
            let showsInCar = GGMusicAppearance.showsInCar.value
            let card = self.choice(GGStrings.Music.carPlayCard, symbol: "circle", selected: showsInCar,
                                   accent: accent, fill: surface, text: text)
            card.addAction(UIAction { [weak self] _ in
                GGMusicAppearance.showsInCar.set(!showsInCar)
                self?.refresh()
            }, for: .touchUpInside)
            buttons.append(card)
            if showsInCar {
                let team = F1TeamCar.car(GGMusicAppearance.carTeam.value) ?? F1TeamCar.all[0]
                let car = self.choice(team.team + " " + team.chassis, symbol: "flag.checkered", selected: false,
                                      accent: accent, fill: surface, text: text)
                car.showsMenuAsPrimaryAction = true
                car.menu = UIMenu(title: GGStrings.Music.carPlayCar, children: F1TeamCar.all.map { other in
                    UIAction(title: other.team, subtitle: other.chassis, state: other.id == team.id ? .on : .off) { [weak self] _ in
                        GGMusicAppearance.carTeam.set(other.id)
                        self?.refresh()
                    }
                })
                car.accessibilityLabel = GGStrings.Music.carPlayCar
                car.accessibilityValue = team.team
                buttons.append(car)
            }
        }
        let shortcuts = self.choice(GGStrings.Music.carPlayOpenShortcuts, symbol: "arrow.up.forward.app", selected: false,
                                    accent: accent, fill: surface, text: text)
        shortcuts.addAction(UIAction { _ in
            if let url = URL(string: "shortcuts://") { UIApplication.shared.open(url) }
        }, for: .touchUpInside)
        buttons.append(shortcuts)
        for button in buttons {
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
            self.stack.addArrangedSubview(button)
        }
        let carPlayInfo = UILabel()
        carPlayInfo.numberOfLines = 0
        carPlayInfo.font = .preferredFont(forTextStyle: .footnote)
        carPlayInfo.textColor = data.theme.list.itemSecondaryTextColor
        carPlayInfo.text = GGStrings.Music.carPlayInfo
        if #available(iOS 26.0, *) { carPlayInfo.text = GGStrings.Music.carPlayInfo + "\n\n" + GGStrings.Music.carPlayCardInfo }
        self.stack.addArrangedSubview(carPlayInfo)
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
        let button = GGMusicControlButton(frame: .zero)
        button.configuration = config
        if selected { button.accessibilityTraits.insert(.selected) }
        return button
    }
}

private final class GGMusicStyleCard: UIControl {
    init(style: GGMusicThemeStyle, accent: UIColor, background: UIColor, text: UIColor, selected: Bool) {
        super.init(frame: .zero)
        self.backgroundColor = background
        self.layer.cornerRadius = 18
        self.layer.cornerCurve = .continuous
        self.layer.borderWidth = selected ? 2 : 0.5
        self.layer.borderColor = accent.withAlphaComponent(selected ? 1 : 0.13).cgColor

        let size = CGSize(width: 50, height: 50)
        let colors: [UIColor]
        switch style {
        case .flashGram: colors = [UIColor(rgb: 0xffb400), UIColor(rgb: 0xd61136)]
        case .reverseFlash: colors = [UIColor(rgb: 0xea143a), UIColor(rgb: 0xffb700)]
        default: colors = [accent, accent.mixedWith(.black, alpha: 0.38)]
        }
        let icon = UIImageView(image: UIImage(systemName: style.symbol))
        let gradient = CAGradientLayer()
        gradient.frame = CGRect(origin: .zero, size: size)
        gradient.startPoint = CGPoint(x: 0.05, y: 0)
        gradient.endPoint = CGPoint(x: 0.95, y: 1)
        gradient.colors = colors.map(\.cgColor)
        let tile = UIView(frame: gradient.frame)
        tile.layer.cornerRadius = 12
        tile.layer.cornerCurve = .continuous
        tile.clipsToBounds = true
        tile.layer.addSublayer(gradient)
        tile.addSubview(icon)
        icon.frame = tile.bounds
        icon.tintColor = .white
        icon.contentMode = .center
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 24, weight: .semibold)
        let titleLabel = UILabel()
        titleLabel.text = style.title
        titleLabel.textColor = text
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 2
        let preview = GGMusicStylePreview(accent: accent, waveform: style.flashVariant.palette.map { UIColor(rgb: $0.check) } ?? accent)
        let info = UIStackView(arrangedSubviews: [titleLabel, preview])
        info.alignment = .leading
        info.axis = .vertical
        info.spacing = 6
        let tick = UIImageView(image: UIImage(systemName: selected ? "checkmark.circle.fill" : "circle"))
        tick.contentMode = .center
        tick.tintColor = selected ? accent : text.withAlphaComponent(0.30)
        let row = UIStackView(arrangedSubviews: [tile, info, tick])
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
            tile.widthAnchor.constraint(equalToConstant: size.width),
            tile.heightAnchor.constraint(equalToConstant: size.height),
            tick.widthAnchor.constraint(equalToConstant: 28),
            preview.widthAnchor.constraint(lessThanOrEqualTo: info.widthAnchor),
            preview.widthAnchor.constraint(equalToConstant: 140).withDefaultHighPriority(),
            preview.heightAnchor.constraint(equalToConstant: 19)
        ])
        self.isAccessibilityElement = true
        self.accessibilityLabel = style.title
        self.accessibilityTraits = selected ? [.button, .selected] : .button
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private final class GGMusicStylePreview: UIView {
    let accent: UIColor
    let waveform: UIColor

    init(accent: UIColor, waveform: UIColor) {
        self.accent = accent
        self.waveform = waveform
        super.init(frame: .zero)
        // The strip is a miniature player. On a nearly black card its black
        // background had no visible boundary, so it is plated in its style's
        // accent: every preview reads as one player, tinted like its style.
        self.backgroundColor = UIColor(white: 0.05, alpha: 1).mixedWith(accent, alpha: 0.16)
        self.layer.cornerRadius = 5
        self.layer.cornerCurve = .continuous
        self.layer.borderWidth = 1
        self.layer.borderColor = accent.withAlphaComponent(0.42).cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        self.accent.setFill()
        UIBezierPath(ovalIn: CGRect(x: 6, y: self.bounds.midY - 4, width: 8, height: 8)).fill()
        for (index, height) in [5, 9, 6, 13, 9, 11, 6, 4].enumerated() {
            let level = CGFloat(height)
            let opacity = CGFloat(8 - index) / 8.0
            self.waveform.withAlphaComponent(opacity).setFill()
            UIBezierPath(roundedRect: CGRect(x: 22 + CGFloat(index) * 3.5, y: self.bounds.midY - level * 0.5, width: 2, height: level), cornerRadius: 1).fill()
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
