import GGCore
import UIKit

// The look of «FlashGram AI». UIKit and GGCore only: what a message says and does is decided by the controller.

struct GGAssistantStyle {
    let isDark: Bool
    /// Marks, borders, controls.
    let accent: UIColor
    let bubble: [UIColor]
    let border: [UIColor]
    let card: UIColor
    let inset: UIColor
    let glow: UIColor
    /// The bolt on the assistant's own mark.
    let bolt: UIColor
    let emblem: UIImage?
    /// The colors of an incoming message of the chats: what stands under a message looks like a part of it.
    let message: UIColor
    let messageText: UIColor
    let messageSecondary: UIColor

    var text: UIColor { return self.isDark ? .white : UIColor(white: 0.07, alpha: 1) }
    var secondary: UIColor { return self.isDark ? UIColor.white.withAlphaComponent(0.62) : UIColor.black.withAlphaComponent(0.52) }

    /// Over the accent, and over a message of the person: a theme's accent can be as light as white.
    var onAccent: UIColor { return Self.legible(over: self.accent) }
    var onBubble: UIColor { return Self.legible(over: self.bubble[0]) }

    init(variant: GGFlashThemeVariant, isDark: Bool, accent: UIColor, message: UIColor, messageText: UIColor, messageSecondary: UIColor, emblem: UIImage?) {
        func rgb(_ value: UInt32, _ alpha: CGFloat = 1) -> UIColor {
            return UIColor(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: alpha)
        }
        self.isDark = isDark
        self.emblem = emblem
        self.message = message
        self.messageText = messageText
        self.messageSecondary = messageSecondary
        switch isDark ? variant : .off {
        case .flash:
            self.accent = rgb(0xffbd54)
            self.bubble = [rgb(0xe0301f), rgb(0x97120c)]
            self.border = [rgb(0xff5a45, 0.95), rgb(0xffbd54, 0.55), rgb(0xff483a, 0.18)]
            self.card = rgb(0x240806, 0.88)
            self.glow = rgb(0xff3a28)
            self.bolt = self.accent
        case .reverseFlash:
            self.accent = rgb(0xffcb54)
            self.bubble = [rgb(0xc27a12), rgb(0x7d4303)]
            self.border = [rgb(0xffcb54, 0.95), rgb(0xff536c, 0.5), rgb(0xffcb54, 0.16)]
            self.card = rgb(0x1a1206, 0.88)
            self.glow = rgb(0xffb02e)
            self.bolt = self.accent
        case .off:
            self.accent = accent
            self.bubble = [accent, Self.shade(accent, by: 0.78)]
            self.border = [accent.withAlphaComponent(isDark ? 0.7 : 0.45), accent.withAlphaComponent(0.12), accent.withAlphaComponent(0.3)]
            self.card = isDark ? rgb(0x1c1c20, 0.92) : rgb(0xffffff, 0.94)
            self.glow = accent
            self.bolt = Self.legible(over: accent)
        }
        self.inset = isDark ? UIColor.white.withAlphaComponent(0.085) : UIColor.black.withAlphaComponent(0.05)
    }

    private static func legible(over color: UIColor) -> UIColor {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return .white }
        return 0.299 * red + 0.587 * green + 0.114 * blue > 0.68 ? UIColor(white: 0.07, alpha: 1) : .white
    }

    private static func shade(_ color: UIColor, by factor: CGFloat) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.getHue(&h, saturation: &s, brightness: &b, alpha: &a) else { return color }
        return UIColor(hue: h, saturation: min(1, s * 1.05), brightness: b * factor, alpha: a)
    }
}

struct GGAssistantButton {
    enum Kind { case plain, filled, choice(Int, String) }
    let title: String
    let symbol: String?
    let kind: Kind
    let run: () -> Void

    init(_ title: String, symbol: String? = nil, kind: Kind = .plain, run: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.kind = kind
        self.run = run
    }
}

struct GGAssistantCard {
    enum Control {
        case toggle(Bool, (Bool) -> Void)
        case stepper(String, canDecrease: Bool, canIncrease: Bool, (Int) -> Void)
        case options(String, [(title: String, isSelected: Bool, run: () -> Void)])
    }
    let icon: UIImage?
    let symbol: String
    let title: String
    let detail: String?
    let control: Control?
    /// What the request changed: from, to.
    let change: (before: String, after: String)?
}

struct GGAssistantBubble {
    let isUser: Bool
    /// The message itself, drawn by the chats' own renderer.
    let message: UIView?
    let messageHeight: CGFloat
    let card: GGAssistantCard?
    let buttons: [GGAssistantButton]
    let endsGroup: Bool
    /// Read by VoiceOver.
    let spoken: String
}

// MARK: - Pieces

/// A rounded plate with a thin gradient edge; the corner by the avatar is sharper.
final class GGAssistantPlate: UIView {
    enum Tail { case none, left, right }
    private let fill = CAGradientLayer()
    private let fillMask = CAShapeLayer()
    private let edge = CAGradientLayer()
    private let edgeMask = CAShapeLayer()
    private var radius: CGFloat = 20
    private var tail: Tail = .none

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.fill.mask = self.fillMask
        self.fill.startPoint = CGPoint(x: 0.1, y: 0)
        self.fill.endPoint = CGPoint(x: 0.9, y: 1)
        self.edge.startPoint = CGPoint(x: 0, y: 0)
        self.edge.endPoint = CGPoint(x: 1, y: 1)
        self.edgeMask.fillColor = nil
        self.edgeMask.strokeColor = UIColor.black.cgColor
        self.edge.mask = self.edgeMask
        self.layer.addSublayer(self.fill)
        self.layer.addSublayer(self.edge)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(fill: [UIColor], edge: [UIColor], radius: CGFloat, tail: Tail = .none, glow: UIColor? = nil, edgeWidth: CGFloat = 1) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.fill.colors = (fill.count == 1 ? [fill[0], fill[0]] : fill).map(\.cgColor)
        self.edge.colors = edge.map(\.cgColor)
        self.edge.isHidden = edge.isEmpty
        self.edgeMask.lineWidth = edgeWidth
        self.layer.shadowColor = glow?.cgColor
        self.layer.shadowOpacity = glow == nil ? 0 : 0.34
        self.layer.shadowRadius = 9
        self.layer.shadowOffset = CGSize(width: 0, height: 2)
        CATransaction.commit()
        self.radius = radius
        self.tail = tail
        self.setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !self.bounds.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let outline = self.path(in: self.bounds)
        for layer in [self.fill, self.edge] { layer.frame = self.bounds }
        self.fillMask.path = outline
        self.edgeMask.path = self.path(in: self.bounds.insetBy(dx: self.edgeMask.lineWidth / 2, dy: self.edgeMask.lineWidth / 2))
        self.layer.shadowPath = self.layer.shadowOpacity > 0 ? outline : nil
        CATransaction.commit()
    }

    private func path(in rect: CGRect) -> CGPath {
        let round = min(self.radius, rect.height / 2, rect.width / 2), sharp = min(6, round)
        let left = self.tail == .left ? sharp : round, right = self.tail == .right ? sharp : round
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX + round, y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: round)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY), radius: right)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: left)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY), radius: round)
        path.closeSubpath()
        return path
    }
}

private func ggAssistantLabel(_ style: UIFont.TextStyle, weight: UIFont.Weight = .regular, lines: Int = 0) -> UILabel {
    let label = UILabel()
    let size = UIFontDescriptor.preferredFontDescriptor(withTextStyle: style, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)).pointSize
    label.font = UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: size, weight: weight))
    label.adjustsFontForContentSizeCategory = true
    label.numberOfLines = lines
    return label
}

/// The bolt of the emblem, with its two zigzags. The system's own has one. The Reverse-Flash wears it mirrored.
private func ggAssistantBolt(_ size: CGFloat) -> UIImage {
    let points: [(CGFloat, CGFloat)] = [(218, 15), (91, 117), (129, 108), (72, 170), (116, 157), (41, 245), (184, 143), (139, 143), (189, 90), (149, 91)]
    let isMirrored = GGFlashState.shared.variant == .reverseFlash
    let height = size * 1.32, scale = height / 230, width = 177 * scale
    return UIGraphicsImageRenderer(size: CGSize(width: ceil(width), height: ceil(height))).image { _ in
        let path = UIBezierPath()
        for (index, point) in points.enumerated() {
            let x = (point.0 - 41) * scale, place = CGPoint(x: isMirrored ? width - x : x, y: (point.1 - 15) * scale)
            if index == 0 { path.move(to: place) } else { path.addLine(to: place) }
        }
        path.close()
        path.lineJoinStyle = .miter
        UIColor.black.setFill()
        path.fill()
    }.withRenderingMode(.alwaysTemplate)
}

private func ggAssistantImage(_ symbol: String, _ size: CGFloat, _ weight: UIImage.SymbolWeight = .semibold) -> UIImage? {
    if symbol == "bolt.fill" { return ggAssistantBolt(size) }
    return UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight))
}

/// The bolt beside the last message of a group.
final class GGAssistantAvatar: UIView {
    private let plate = GGAssistantPlate()
    private let bolt = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.isAccessibilityElement = false
        self.bolt.contentMode = .center
        self.addSubview(self.plate)
        self.addSubview(self.bolt)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(style: GGAssistantStyle) {
        self.bolt.image = ggAssistantImage("bolt.fill", 14)
        self.bolt.tintColor = style.bolt
        self.plate.update(fill: style.bubble, edge: style.border, radius: 15, glow: style.glow)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.plate.frame = self.bounds
        self.bolt.frame = self.bounds
    }
}

private final class GGAssistantActionButton: UIButton {
    private let run: () -> Void

    init(_ button: GGAssistantButton, style: GGAssistantStyle) {
        self.run = button.run
        super.init(frame: .zero)
        var configuration = UIButton.Configuration.plain()
        var isFilled = false
        var title = AttributedString(button.title)
        title.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .semibold))
        configuration.titleLineBreakMode = .byWordWrapping
        switch button.kind {
        case .plain, .filled:
            if case .filled = button.kind { isFilled = true }
            configuration.image = button.symbol.flatMap { ggAssistantImage($0, 13) }
            configuration.imagePadding = 6
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 13, bottom: 8, trailing: 14)
            configuration.cornerStyle = .capsule
        case let .choice(number, detail):
            configuration.image = UIImage(systemName: "\(number).circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 21, weight: .semibold)
                .applying(UIImage.SymbolConfiguration(paletteColors: [style.onAccent, style.accent])))
            configuration.imagePadding = 11
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 11, bottom: 10, trailing: 12)
            configuration.background.cornerRadius = 14
            if !detail.isEmpty {
                var subtitle = AttributedString(detail)
                subtitle.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12))
                subtitle.foregroundColor = style.messageSecondary
                configuration.attributedSubtitle = subtitle
                configuration.titlePadding = 1
            }
            self.contentHorizontalAlignment = .leading
        }
        configuration.attributedTitle = title
        configuration.baseForegroundColor = isFilled ? style.onBubble : style.messageText
        configuration.background.backgroundColor = isFilled ? style.bubble[0] : style.message
        self.configuration = configuration
        self.titleLabel?.adjustsFontForContentSizeCategory = true
        self.addTarget(self, action: #selector(self.pressed), for: .touchUpInside)
        self.configurationUpdateHandler = { button in
            button.alpha = button.isHighlighted ? 0.6 : 1
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func pressed() { self.run() }
}

/// A setting (or a place, a song, a race): its mark, name, where it lives, and a live control.
private final class GGAssistantCardView: UIView {
    private let tile = GGAssistantPlate()
    private let icon = UIImageView()
    private let title = ggAssistantLabel(.callout, weight: .semibold)
    private let detail = ggAssistantLabel(.footnote)
    private let trailing = UIStackView()
    private let head = UIStackView()
    private let changeRow = UIStackView()
    private let before = ggAssistantLabel(.footnote, weight: .medium, lines: 1)
    private let after = ggAssistantLabel(.footnote, weight: .bold, lines: 1)
    private let arrow = UIImageView(image: ggAssistantImage("arrow.right", 10, .bold))
    private let toggle = UISwitch()
    private var changed: ((Bool) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.icon.contentMode = .scaleAspectFit
        self.icon.translatesAutoresizingMaskIntoConstraints = false
        self.tile.addSubview(self.icon)
        self.tile.setContentHuggingPriority(.required, for: .horizontal)
        let texts = UIStackView(arrangedSubviews: [self.title, self.detail])
        texts.axis = .vertical
        texts.spacing = 2
        self.trailing.setContentHuggingPriority(.required, for: .horizontal)
        self.trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
        self.head.addArrangedSubview(self.tile)
        self.head.addArrangedSubview(texts)
        self.head.addArrangedSubview(self.trailing)
        self.head.alignment = .center
        self.head.spacing = 11
        self.arrow.setContentHuggingPriority(.required, for: .horizontal)
        for view in [self.before, self.arrow, self.after, UIView()] { self.changeRow.addArrangedSubview(view) }
        self.changeRow.spacing = 7
        self.changeRow.alignment = .center
        self.changeRow.isLayoutMarginsRelativeArrangement = true
        self.changeRow.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 7, leading: 11, bottom: 7, trailing: 11)
        self.changeRow.layer.cornerRadius = 11
        let all = UIStackView(arrangedSubviews: [self.head, self.changeRow])
        all.axis = .vertical
        all.spacing = 10
        all.translatesAutoresizingMaskIntoConstraints = false
        self.addSubview(all)
        self.toggle.addTarget(self, action: #selector(self.toggled), for: .valueChanged)
        NSLayoutConstraint.activate([
            all.topAnchor.constraint(equalTo: self.topAnchor),
            all.bottomAnchor.constraint(equalTo: self.bottomAnchor),
            all.leadingAnchor.constraint(equalTo: self.leadingAnchor),
            all.trailingAnchor.constraint(equalTo: self.trailingAnchor),
            self.tile.widthAnchor.constraint(equalToConstant: 40),
            self.tile.heightAnchor.constraint(equalToConstant: 40),
            self.icon.centerXAnchor.constraint(equalTo: self.tile.centerXAnchor),
            self.icon.centerYAnchor.constraint(equalTo: self.tile.centerYAnchor),
            self.icon.widthAnchor.constraint(equalToConstant: 23),
            self.icon.heightAnchor.constraint(equalToConstant: 23)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func toggled() { self.changed?(self.toggle.isOn) }

    func update(_ card: GGAssistantCard, style: GGAssistantStyle, animated: Bool) {
        self.tile.update(fill: [style.accent.withAlphaComponent(style.isDark ? 0.24 : 0.16), style.accent.withAlphaComponent(0.08)], edge: [style.accent.withAlphaComponent(0.5), style.accent.withAlphaComponent(0.1)], radius: 12)
        self.icon.image = card.icon ?? ggAssistantImage(card.symbol, 18)
        self.icon.tintColor = style.accent
        self.title.text = card.title
        self.title.textColor = style.messageText
        self.detail.text = card.detail
        self.detail.textColor = style.messageSecondary
        self.detail.isHidden = card.detail?.isEmpty != false
        self.changeRow.isHidden = card.change == nil
        self.changeRow.backgroundColor = style.inset
        if let change = card.change {
            self.before.attributedText = NSAttributedString(string: change.before, attributes: [.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: style.messageSecondary])
            self.after.text = change.after
            self.after.textColor = style.accent
            self.arrow.tintColor = style.messageSecondary
        }

        if case let .toggle(value, run)? = card.control {
            self.changed = run
            self.toggle.onTintColor = style.isDark ? style.bubble[0] : style.accent
            if self.toggle.superview == nil { self.replaceControl(with: [self.toggle]) }
            self.toggle.accessibilityLabel = card.title
            self.toggle.setOn(value, animated: animated)
            return
        }
        self.changed = nil
        switch card.control {
        case let .stepper(value, canDecrease, canIncrease, run)?:
            let label = ggAssistantLabel(.subheadline, weight: .bold, lines: 1)
            label.text = value
            label.textColor = style.messageText
            label.textAlignment = .center
            label.widthAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
            self.replaceControl(with: [self.stepButton("minus", isEnabled: canDecrease, style: style) { run(-1) }, label, self.stepButton("plus", isEnabled: canIncrease, style: style) { run(1) }])
        case let .options(value, options)?:
            var configuration = UIButton.Configuration.plain()
            var title = AttributedString(value)
            title.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 14, weight: .semibold))
            configuration.attributedTitle = title
            configuration.titleLineBreakMode = .byTruncatingTail
            configuration.image = ggAssistantImage("chevron.up.chevron.down", 9, .bold)
            configuration.imagePlacement = .trailing
            configuration.imagePadding = 5
            configuration.baseForegroundColor = style.messageText
            configuration.background.backgroundColor = style.inset
            configuration.cornerStyle = .capsule
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 11, bottom: 7, trailing: 10)
            let button = UIButton(configuration: configuration)
            button.menu = UIMenu(children: options.map { option in
                UIAction(title: option.title, state: option.isSelected ? .on : .off) { _ in option.run() }
            })
            button.showsMenuAsPrimaryAction = true
            button.accessibilityLabel = card.title
            button.accessibilityValue = value
            button.widthAnchor.constraint(lessThanOrEqualToConstant: 132).isActive = true
            self.replaceControl(with: [button])
        case .toggle?, nil:
            self.replaceControl(with: [])
        }
    }

    private func replaceControl(with views: [UIView]) {
        for view in self.trailing.arrangedSubviews { view.removeFromSuperview() }
        for view in views { self.trailing.addArrangedSubview(view) }
        self.trailing.alignment = .center
        self.trailing.spacing = 5
        self.trailing.isHidden = views.isEmpty
    }

    private func stepButton(_ symbol: String, isEnabled: Bool, style: GGAssistantStyle, run: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = ggAssistantImage(symbol, 13, .bold)
        configuration.baseForegroundColor = style.messageText
        configuration.background.backgroundColor = style.inset
        configuration.cornerStyle = .capsule
        configuration.contentInsets = .zero
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in run() })
        button.isEnabled = isEnabled
        button.alpha = isEnabled ? 1 : 0.4
        button.accessibilityLabel = symbol == "minus" ? "−" : "+"
        button.widthAnchor.constraint(equalToConstant: 32).isActive = true
        button.heightAnchor.constraint(equalToConstant: 32).isActive = true
        return button
    }
}

/// Lays small buttons out in rows, as many in a row as fit.
private final class GGAssistantFlow: UIView {
    private var buttons: [UIView] = []
    private var height: NSLayoutConstraint?
    var expectedWidth: CGFloat = 0

    func set(_ buttons: [UIView]) {
        for button in self.buttons { button.removeFromSuperview() }
        self.buttons = buttons
        for button in buttons { self.addSubview(button) }
        self.invalidateIntrinsicContentSize()
        self.setNeedsLayout()
    }

    private func arrange(in width: CGFloat, place: ((UIView, CGRect) -> Void)?) -> CGFloat {
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for button in self.buttons {
            var size = button.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width { x = 0; y += row + 7; row = 0 }
            place?(button, CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + 7
            row = max(row, size.height)
        }
        return y + row
    }

    override var intrinsicContentSize: CGSize {
        return CGSize(width: UIView.noIntrinsicMetric, height: self.arrange(in: max(80, self.bounds.width > 0 ? self.bounds.width : self.expectedWidth), place: nil))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let mirrored = self.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let height = self.arrange(in: self.bounds.width) { button, frame in
            var frame = frame
            if mirrored { frame.origin.x = self.bounds.width - frame.maxX }
            button.frame = frame
        }
        if abs(height - self.bounds.height) > 0.5 { self.invalidateIntrinsicContentSize() }
    }
}

// MARK: - Cells

/// A message as the chats draw it, and under it what an answer offers: the setting itself with its control, choices, buttons.
final class GGAssistantMessageCell: UITableViewCell {
    static let identifier = "message"
    private let host = UIView()
    private let avatar = GGAssistantAvatar()
    private let stack = UIStackView()
    private let plate = GGAssistantPlate()
    private let card = GGAssistantCardView()
    private let choices = UIStackView()
    private let flow = GGAssistantFlow()
    private var hostHeight: NSLayoutConstraint!
    private var gap: NSLayoutConstraint!

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        self.selectionStyle = .none
        self.backgroundColor = .clear
        self.contentView.backgroundColor = .clear
        self.stack.axis = .vertical
        self.stack.spacing = 6
        self.choices.axis = .vertical
        self.choices.spacing = 6
        self.card.translatesAutoresizingMaskIntoConstraints = false
        self.plate.addSubview(self.card)
        let content = self.contentView
        for view in [self.host, self.avatar, self.stack] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        self.host.isAccessibilityElement = true
        self.hostHeight = self.host.heightAnchor.constraint(equalToConstant: 0)
        self.gap = self.stack.topAnchor.constraint(equalTo: self.host.bottomAnchor)
        let bottom = self.stack.bottomAnchor.constraint(equalTo: content.bottomAnchor), wide = self.stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20)
        bottom.priority = UILayoutPriority(999)
        wide.priority = UILayoutPriority(998)
        NSLayoutConstraint.activate([
            self.host.topAnchor.constraint(equalTo: content.topAnchor), self.host.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            self.host.trailingAnchor.constraint(equalTo: content.trailingAnchor), self.hostHeight,
            self.gap, bottom, wide,
            self.stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Self.messageInset + 9),
            self.stack.widthAnchor.constraint(lessThanOrEqualToConstant: 440),
            self.card.topAnchor.constraint(equalTo: self.plate.topAnchor, constant: 11), self.card.bottomAnchor.constraint(equalTo: self.plate.bottomAnchor, constant: -11),
            self.card.leadingAnchor.constraint(equalTo: self.plate.leadingAnchor, constant: 13), self.card.trailingAnchor.constraint(equalTo: self.plate.trailingAnchor, constant: -13),
            self.avatar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 8),
            self.avatar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -3),
            self.avatar.widthAnchor.constraint(equalToConstant: 30),
            self.avatar.heightAnchor.constraint(equalToConstant: 30)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The place beside a message of the assistant for its mark.
    static let messageInset: CGFloat = 36

    func update(_ bubble: GGAssistantBubble, style: GGAssistantStyle, width: CGFloat) {
        for view in self.host.subviews where view !== bubble.message { view.removeFromSuperview() }
        if let message = bubble.message, message.superview !== self.host { self.host.addSubview(message) }
        self.hostHeight.constant = bubble.messageHeight
        self.host.accessibilityLabel = bubble.spoken

        self.avatar.isHidden = bubble.isUser || !bubble.endsGroup
        self.avatar.update(style: style)
        self.plate.update(fill: [style.message], edge: [], radius: 17)
        if let card = bubble.card { self.card.update(card, style: style, animated: false) }

        var choices: [UIView] = [], actions: [UIView] = []
        for button in bubble.buttons {
            let view = GGAssistantActionButton(button, style: style)
            if case .choice = button.kind { choices.append(view) } else { actions.append(view) }
        }
        for view in self.choices.arrangedSubviews { view.removeFromSuperview() }
        for view in choices { self.choices.addArrangedSubview(view) }
        self.flow.expectedWidth = min(440, width - 65)
        self.flow.set(actions)
        // Out of the stack, not hidden: a hidden piece still holds its place.
        for view in self.stack.arrangedSubviews { view.removeFromSuperview() }
        if bubble.card != nil { self.stack.addArrangedSubview(self.plate) }
        if !choices.isEmpty { self.stack.addArrangedSubview(self.choices) }
        if !actions.isEmpty { self.stack.addArrangedSubview(self.flow) }
        self.gap.constant = self.stack.arrangedSubviews.isEmpty ? 0 : 4
    }

    /// The names wrap by the width that is left beside a control, known only once the pieces are laid out.
    override func systemLayoutSizeFitting(_ targetSize: CGSize, withHorizontalFittingPriority horizontal: UILayoutPriority, verticalFittingPriority vertical: UILayoutPriority) -> CGSize {
        self.contentView.bounds.size.width = targetSize.width
        self.contentView.setNeedsLayout()
        self.contentView.layoutIfNeeded()
        return super.systemLayoutSizeFitting(targetSize, withHorizontalFittingPriority: horizontal, verticalFittingPriority: vertical)
    }

    /// The setting was changed somewhere else, or by this card's own control.
    func updateCard(_ card: GGAssistantCard, style: GGAssistantStyle) {
        guard self.plate.superview != nil else { return }
        self.card.update(card, style: style, animated: true)
    }

    /// Position and opacity only: the text keeps its size.
    func appear() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        self.contentView.alpha = 0
        self.contentView.transform = CGAffineTransform(translationX: 0, y: 18)
        UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0.4, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.contentView.alpha = 1
            self.contentView.transform = .identity
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        self.contentView.layer.removeAllAnimations()
        self.contentView.alpha = 1
        self.contentView.transform = .identity
    }
}

/// Three sparks while the assistant is thinking.
final class GGAssistantThinkingCell: UITableViewCell {
    static let identifier = "thinking"
    private let plate = GGAssistantPlate()
    private let avatar = GGAssistantAvatar()
    private let dots = (0 ..< 3).map { _ in UIImageView() }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        self.selectionStyle = .none
        self.backgroundColor = .clear
        let row = UIStackView(arrangedSubviews: self.dots)
        row.spacing = 7
        for view in [self.plate, self.avatar, row] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            self.contentView.addSubview(view)
        }
        let bottom = self.plate.bottomAnchor.constraint(equalTo: self.contentView.bottomAnchor)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            self.plate.topAnchor.constraint(equalTo: self.contentView.topAnchor, constant: 12), bottom,
            self.plate.leadingAnchor.constraint(equalTo: self.contentView.leadingAnchor, constant: GGAssistantMessageCell.messageInset + 9),
            row.leadingAnchor.constraint(equalTo: self.plate.leadingAnchor, constant: 17),
            row.trailingAnchor.constraint(equalTo: self.plate.trailingAnchor, constant: -17),
            row.topAnchor.constraint(equalTo: self.plate.topAnchor, constant: 14),
            row.bottomAnchor.constraint(equalTo: self.plate.bottomAnchor, constant: -14),
            self.avatar.leadingAnchor.constraint(equalTo: self.contentView.leadingAnchor, constant: 8),
            self.avatar.bottomAnchor.constraint(equalTo: self.plate.bottomAnchor),
            self.avatar.widthAnchor.constraint(equalToConstant: 30),
            self.avatar.heightAnchor.constraint(equalToConstant: 30)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(style: GGAssistantStyle, spoken: String) {
        self.plate.update(fill: [style.message], edge: [], radius: 17, tail: .left)
        self.avatar.update(style: style)
        self.isAccessibilityElement = true
        self.accessibilityLabel = spoken
        for (index, dot) in self.dots.enumerated() {
            dot.image = ggAssistantImage("bolt.fill", 11)
            dot.tintColor = style.accent
            dot.layer.removeAllAnimations()
            let pulse = CAKeyframeAnimation(keyPath: "opacity")
            pulse.values = [0.22, 1, 0.22, 0.22]
            pulse.keyTimes = [0, 0.22, 0.5, 1]
            pulse.duration = 1.15
            pulse.beginTime = CACurrentMediaTime() + Double(index) * 0.17
            pulse.repeatCount = .infinity
            pulse.isRemovedOnCompletion = false
            dot.layer.opacity = 0.22
            dot.layer.add(pulse, forKey: "pulse")
        }
    }
}

/// What an empty chat shows: who this is, what it is for and four things to try.
final class GGAssistantWelcomeCell: UITableViewCell {
    typealias Ability = (symbol: String, title: String, detail: String)
    static let identifier = "welcome"
    private let halo = CAGradientLayer()
    private let emblem = UIImageView()
    private let title = ggAssistantLabel(.title1, weight: .heavy)
    private let body = ggAssistantLabel(.body)
    private let plate = GGAssistantPlate()
    private let abilities = UIStackView()
    private let start = ggAssistantLabel(.headline)
    private let note = ggAssistantLabel(.caption1)
    private let grid = UIStackView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        self.selectionStyle = .none
        self.backgroundColor = .clear
        self.halo.type = .radial
        self.halo.startPoint = CGPoint(x: 0.5, y: 0.5)
        self.halo.endPoint = CGPoint(x: 1, y: 1)
        self.contentView.layer.addSublayer(self.halo)
        self.emblem.contentMode = .scaleAspectFit
        for label in [self.title, self.body, self.note] { label.textAlignment = .center }
        self.start.accessibilityTraits = .header
        self.grid.axis = .vertical
        self.grid.spacing = 10
        self.abilities.axis = .vertical
        self.abilities.spacing = 16
        let card = UIView()
        for view in [self.plate, self.abilities] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(view)
        }
        let stack = UIStackView(arrangedSubviews: [self.emblem, self.title, self.body, card, self.start, self.grid, self.note])
        stack.axis = .vertical
        stack.spacing = 8
        stack.setCustomSpacing(14, after: self.emblem)
        stack.setCustomSpacing(20, after: self.body)
        stack.setCustomSpacing(24, after: card)
        stack.setCustomSpacing(12, after: self.start)
        stack.setCustomSpacing(18, after: self.grid)
        stack.translatesAutoresizingMaskIntoConstraints = false
        self.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: self.contentView.topAnchor, constant: 34),
            stack.bottomAnchor.constraint(equalTo: self.contentView.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: self.contentView.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: self.contentView.trailingAnchor, constant: -20),
            self.emblem.heightAnchor.constraint(equalToConstant: 104),
            self.plate.topAnchor.constraint(equalTo: card.topAnchor), self.plate.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            self.plate.leadingAnchor.constraint(equalTo: card.leadingAnchor), self.plate.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            self.abilities.topAnchor.constraint(equalTo: card.topAnchor, constant: 16), self.abilities.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
            self.abilities.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14), self.abilities.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(title: String, body: String, abilities: [Ability], start: String, note: String, suggestions: [GGAssistantButton], style: GGAssistantStyle) {
        self.title.text = title
        self.title.textColor = style.text
        self.body.text = body
        self.body.textColor = style.secondary
        self.plate.update(fill: [style.card], edge: style.border, radius: 22)
        for view in self.abilities.arrangedSubviews { view.removeFromSuperview() }
        for ability in abilities { self.abilities.addArrangedSubview(Self.row(ability, style: style)) }
        self.start.text = start
        self.start.textColor = style.text
        self.note.text = note
        self.note.textColor = style.secondary
        self.emblem.image = style.emblem ?? ggAssistantImage("bolt.fill", 76, .bold)
        self.emblem.tintColor = style.accent
        self.halo.colors = [style.glow.withAlphaComponent(style.isDark ? 0.5 : 0.26).cgColor, style.glow.withAlphaComponent(0.1).cgColor, style.glow.withAlphaComponent(0).cgColor]
        for view in self.grid.arrangedSubviews { view.removeFromSuperview() }
        for start in stride(from: 0, to: suggestions.count, by: 2) {
            let row = UIStackView(arrangedSubviews: suggestions[start ..< min(start + 2, suggestions.count)].map { GGAssistantSuggestion($0, style: style) })
            row.distribution = .fillEqually
            row.spacing = 10
            self.grid.addArrangedSubview(row)
        }
        self.halo.removeAllAnimations()
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let breathe = CABasicAnimation(keyPath: "opacity")
        breathe.fromValue = 0.62
        breathe.toValue = 1
        breathe.duration = 2.1
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        breathe.isRemovedOnCompletion = false
        self.halo.add(breathe, forKey: "breathe")
    }

    private static func row(_ ability: Ability, style: GGAssistantStyle) -> UIView {
        let icon = UIImageView(image: ggAssistantImage(ability.symbol, 17))
        icon.tintColor = style.accent
        icon.contentMode = .center
        icon.backgroundColor = style.accent.withAlphaComponent(0.16)
        icon.layer.cornerRadius = 11
        icon.layer.cornerCurve = .continuous
        let title = ggAssistantLabel(.subheadline, weight: .semibold)
        title.text = ability.title
        title.textColor = style.text
        let detail = ggAssistantLabel(.footnote)
        detail.text = ability.detail
        detail.textColor = style.secondary
        let words = UIStackView(arrangedSubviews: [title, detail])
        words.axis = .vertical
        words.spacing = 2
        let row = UIStackView(arrangedSubviews: [icon, words])
        row.alignment = .center
        row.spacing = 12
        NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 38), icon.heightAnchor.constraint(equalToConstant: 38)])
        row.isAccessibilityElement = true
        row.accessibilityLabel = ability.title + ". " + ability.detail
        return row
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.halo.frame = CGRect(x: self.contentView.bounds.midX - 150, y: 34 + 52 - 150, width: 300, height: 300)
        CATransaction.commit()
    }
}

private final class GGAssistantSuggestion: UIControl {
    private let run: () -> Void

    init(_ button: GGAssistantButton, style: GGAssistantStyle) {
        self.run = button.run
        super.init(frame: .zero)
        let plate = GGAssistantPlate()
        plate.isUserInteractionEnabled = false
        plate.update(fill: [style.card], edge: style.border, radius: 18)
        let icon = UIImageView(image: ggAssistantImage(button.symbol ?? "bolt.fill", 18))
        icon.tintColor = style.accent
        icon.contentMode = .left
        let label = ggAssistantLabel(.subheadline, weight: .semibold, lines: 3)
        label.text = button.title
        label.textColor = style.text
        let stack = UIStackView(arrangedSubviews: [icon, label])
        stack.axis = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.isUserInteractionEnabled = false
        for view in [plate, stack] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            self.addSubview(view)
        }
        NSLayoutConstraint.activate([
            plate.topAnchor.constraint(equalTo: self.topAnchor), plate.bottomAnchor.constraint(equalTo: self.bottomAnchor),
            plate.leadingAnchor.constraint(equalTo: self.leadingAnchor), plate.trailingAnchor.constraint(equalTo: self.trailingAnchor),
            stack.topAnchor.constraint(equalTo: self.topAnchor, constant: 14), stack.bottomAnchor.constraint(lessThanOrEqualTo: self.bottomAnchor, constant: -14),
            stack.leadingAnchor.constraint(equalTo: self.leadingAnchor, constant: 14), stack.trailingAnchor.constraint(lessThanOrEqualTo: self.trailingAnchor, constant: -12),
            self.heightAnchor.constraint(greaterThanOrEqualToConstant: 86)
        ])
        self.isAccessibilityElement = true
        self.accessibilityLabel = button.title
        self.accessibilityTraits = .button
        self.addTarget(self, action: #selector(self.pressed), for: .touchUpInside)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isHighlighted: Bool { didSet { self.alpha = self.isHighlighted ? 0.6 : 1 } }

    @objc private func pressed() { self.run() }
}

// MARK: - Bottom

/// Things to say next, above the text field.
final class GGAssistantChips: UIScrollView {
    private let row = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.showsHorizontalScrollIndicator = false
        self.contentInset = UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        self.row.spacing = 8
        self.row.translatesAutoresizingMaskIntoConstraints = false
        self.addSubview(self.row)
        NSLayoutConstraint.activate([
            self.row.topAnchor.constraint(equalTo: self.contentLayoutGuide.topAnchor), self.row.bottomAnchor.constraint(equalTo: self.contentLayoutGuide.bottomAnchor),
            self.row.leadingAnchor.constraint(equalTo: self.contentLayoutGuide.leadingAnchor), self.row.trailingAnchor.constraint(equalTo: self.contentLayoutGuide.trailingAnchor),
            self.row.heightAnchor.constraint(equalTo: self.frameLayoutGuide.heightAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ buttons: [GGAssistantButton], style: GGAssistantStyle) {
        for view in self.row.arrangedSubviews { view.removeFromSuperview() }
        for button in buttons {
            var configuration = UIButton.Configuration.plain()
            var title = AttributedString(button.title)
            title.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 14, weight: .semibold), maximumPointSize: 19)
            configuration.attributedTitle = title
            configuration.titleLineBreakMode = .byTruncatingTail
            configuration.image = button.symbol.flatMap { ggAssistantImage($0, 12) }?.withTintColor(style.accent, renderingMode: .alwaysOriginal)
            configuration.imagePadding = 6
            configuration.baseForegroundColor = style.text
            configuration.cornerStyle = .capsule
            configuration.background.backgroundColor = style.card
            configuration.background.strokeColor = style.accent.withAlphaComponent(0.42)
            configuration.background.strokeWidth = 1
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 13)
            let chip = UIButton(configuration: configuration, primaryAction: UIAction { _ in button.run() })
            chip.setContentHuggingPriority(.required, for: .horizontal)
            chip.setContentCompressionResistancePriority(.required, for: .horizontal)
            self.row.addArrangedSubview(chip)
        }
        self.setContentOffset(CGPoint(x: self.effectiveUserInterfaceLayoutDirection == .rightToLeft ? max(-14, self.contentSize.width - self.bounds.width + 14) : -14, y: 0), animated: false)
    }
}

/// Enter on a keyboard with keys sends, Shift and Enter begins a new line, as in the chats.
final class GGAssistantInput: UITextView {
    var enter: (() -> Void)?

    override var keyCommands: [UIKeyCommand]? {
        let commands = ["\r", "\n"].map { UIKeyCommand(input: $0, modifierFlags: [], action: #selector(self.enterPressed)) }
        for command in commands { command.wantsPriorityOverSystemBehavior = true }
        return (super.keyCommands ?? []) + commands
    }

    @objc private func enterPressed() {
        // While a word is being composed, Enter belongs to the input method.
        if self.markedTextRange != nil { self.unmarkText() } else { self.enter?() }
    }
}

final class GGAssistantComposer: UIView, UITextViewDelegate {
    static let maximumLength = 400
    let input = GGAssistantInput()
    var send: (() -> Void)?
    var stop: (() -> Void)?
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    private let plate = GGAssistantPlate()
    private let placeholder = ggAssistantLabel(.body, lines: 1)
    private let button = UIButton(type: .custom)
    private let buttonPlate = GGAssistantPlate()
    private var height: NSLayoutConstraint!
    private(set) var isThinking = false
    private var labels = (send: "", stop: "")

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.blur.layer.cornerRadius = 27
        self.blur.layer.cornerCurve = .continuous
        self.blur.clipsToBounds = true
        self.plate.isUserInteractionEnabled = false
        self.buttonPlate.isUserInteractionEnabled = false
        self.input.backgroundColor = .clear
        self.input.font = UIFont.preferredFont(forTextStyle: .body)
        self.input.adjustsFontForContentSizeCategory = true
        self.input.textContainerInset = UIEdgeInsets(top: 10, left: 6, bottom: 10, right: 6)
        self.input.delegate = self
        self.input.enter = { [weak self] in
            guard let self, !self.isThinking else { return }
            self.send?()
        }
        self.placeholder.isAccessibilityElement = false
        self.button.tintColor = .white
        self.button.addTarget(self, action: #selector(self.pressed), for: .touchUpInside)
        for view in [self.blur, self.plate, self.input, self.placeholder, self.buttonPlate, self.button] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            self.addSubview(view)
        }
        self.height = self.input.heightAnchor.constraint(equalToConstant: 42)
        NSLayoutConstraint.activate([
            self.blur.topAnchor.constraint(equalTo: self.topAnchor), self.blur.bottomAnchor.constraint(equalTo: self.bottomAnchor),
            self.blur.leadingAnchor.constraint(equalTo: self.leadingAnchor), self.blur.trailingAnchor.constraint(equalTo: self.trailingAnchor),
            self.plate.topAnchor.constraint(equalTo: self.topAnchor), self.plate.bottomAnchor.constraint(equalTo: self.bottomAnchor),
            self.plate.leadingAnchor.constraint(equalTo: self.leadingAnchor), self.plate.trailingAnchor.constraint(equalTo: self.trailingAnchor),
            self.input.topAnchor.constraint(equalTo: self.topAnchor, constant: 6), self.input.bottomAnchor.constraint(equalTo: self.bottomAnchor, constant: -6),
            self.input.leadingAnchor.constraint(equalTo: self.leadingAnchor, constant: 12), self.input.trailingAnchor.constraint(equalTo: self.button.leadingAnchor, constant: -6),
            self.height,
            self.placeholder.leadingAnchor.constraint(equalTo: self.input.leadingAnchor, constant: 11), self.placeholder.trailingAnchor.constraint(lessThanOrEqualTo: self.input.trailingAnchor),
            self.placeholder.topAnchor.constraint(equalTo: self.input.topAnchor, constant: 10),
            self.button.widthAnchor.constraint(equalToConstant: 42), self.button.heightAnchor.constraint(equalToConstant: 42),
            self.button.trailingAnchor.constraint(equalTo: self.trailingAnchor, constant: -6), self.button.bottomAnchor.constraint(equalTo: self.bottomAnchor, constant: -6),
            self.buttonPlate.widthAnchor.constraint(equalToConstant: 40), self.buttonPlate.heightAnchor.constraint(equalToConstant: 40),
            self.buttonPlate.centerXAnchor.constraint(equalTo: self.button.centerXAnchor), self.buttonPlate.centerYAnchor.constraint(equalTo: self.button.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(style: GGAssistantStyle, placeholder: String, send: String, stop: String) {
        self.labels = (send, stop)
        self.placeholder.text = placeholder
        self.placeholder.textColor = style.secondary
        self.input.textColor = style.text
        self.input.tintColor = style.accent
        self.button.tintColor = style.onBubble
        self.input.keyboardAppearance = style.isDark ? .dark : .light
        self.input.accessibilityLabel = placeholder
        self.plate.update(fill: [style.card.withAlphaComponent(0.42)], edge: style.border, radius: 27)
        self.buttonPlate.update(fill: style.bubble, edge: [UIColor.white.withAlphaComponent(0.35), UIColor.white.withAlphaComponent(0.04)], radius: 20, glow: style.isDark ? style.glow : nil)
        self.refresh()
    }

    func setThinking(_ value: Bool) {
        self.isThinking = value
        self.refresh()
    }

    /// Text put there by a program changes the field the same way typing does.
    func setText(_ text: String) {
        self.input.text = text
        self.refresh()
    }

    private func refresh() {
        self.placeholder.isHidden = !self.input.text.isEmpty
        let isReady = self.isThinking || !self.input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        self.button.isEnabled = isReady
        self.button.setImage(ggAssistantImage(self.isThinking ? "stop.fill" : "arrow.up", self.isThinking ? 15 : 18, .bold), for: .normal)
        self.button.accessibilityLabel = self.isThinking ? self.labels.stop : self.labels.send
        self.button.alpha = isReady ? 1 : 0.6
        self.buttonPlate.alpha = isReady ? 1 : 0.4
        if self.input.bounds.width > 0 {
            let fitted = self.input.sizeThatFits(CGSize(width: self.input.bounds.width, height: .greatestFiniteMagnitude)).height
            self.height.constant = min(118, max(42, ceil(fitted)))
        }
    }

    @objc private func pressed() {
        if self.isThinking { self.stop?() } else { self.send?() }
    }

    func textViewDidChange(_ textView: UITextView) { self.refresh() }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard let range = Range(range, in: textView.text) else { return false }
        return textView.text.replacingCharacters(in: range, with: text).count <= Self.maximumLength
    }
}
