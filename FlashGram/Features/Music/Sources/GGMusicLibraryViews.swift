import UIKit
import AVFoundation
import MediaPlayer
import AccountContext
import GGCore
import SwiftSignalKit
import Display

/// The player's progress bar. A drag moves the place by the finger's travel, without a jump at its start; a tap goes to
/// where it is.
///
/// It is not a `UISlider`: other gestures of the sheet could take a drag away from its tracking, and the song then stayed
/// where it was until the bar was tapped. This recognizer begins with the touch itself, so nothing else gets that finger.
final class GGMusicSeekBar: UIView {
    /// The finger has moved the place; `true` once it is lifted, to go there.
    var moved: ((Bool) -> Void)?
    /// The place is the player's again.
    var released: (() -> Void)?
    private(set) var isScrubbing = false
    private(set) var value: Double = 0
    private(set) var duration: Double = 1
    private var start: (x: CGFloat, value: Double) = (0, 0)
    private var didDrag = false
    private let track = UIView()
    private let fill = UIView()
    private let thumb = UIView()

    var isEnabled = false {
        didSet { self.accessibilityTraits = self.isEnabled ? .adjustable : [.adjustable, .notEnabled] }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.isAccessibilityElement = true
        self.accessibilityTraits = [.adjustable, .notEnabled]
        self.thumb.alpha = 0
        for view in [self.track, self.fill, self.thumb] {
            view.isUserInteractionEnabled = false
            self.addSubview(view)
        }
        let touch = UILongPressGestureRecognizer(target: self, action: #selector(self.handle(_:)))
        touch.minimumPressDuration = 0
        self.addGestureRecognizer(touch)
        self.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(self.pointed(_:))))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(foreground: UIColor, played: UIColor, rest: UIColor) {
        self.track.backgroundColor = rest
        self.fill.backgroundColor = played
        self.thumb.backgroundColor = foreground
    }

    func update(value: Double, duration: Double) {
        self.duration = max(1, duration)
        self.value = min(self.duration, max(0, value))
        self.setNeedsLayout()
    }

    /// Another song: this drag was for the last one.
    func cancel() {
        guard self.isScrubbing else { return }
        self.setScrubbing(false)
    }

    /// The bar is thin and the finger is not.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        return self.bounds.insetBy(dx: -8, dy: -8).contains(point)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let height: CGFloat = self.isScrubbing ? 9 : 5, size: CGFloat = 14
        let x = self.bounds.width * CGFloat(self.value / self.duration)
        self.track.frame = CGRect(x: 0, y: self.bounds.midY - height / 2, width: self.bounds.width, height: height)
        self.fill.frame = CGRect(x: 0, y: self.track.frame.minY, width: x, height: height)
        self.thumb.frame = CGRect(x: x - size / 2, y: self.bounds.midY - size / 2, width: size, height: size)
        for view in [self.track, self.fill, self.thumb] { view.layer.cornerRadius = min(view.bounds.width, view.bounds.height) / 2 }
    }

    /// Under the pointer of a Mac the place shows its handle before it is taken.
    @objc private func pointed(_ gesture: UIHoverGestureRecognizer) {
        let isPointed = self.isEnabled && (gesture.state == .began || gesture.state == .changed)
        guard !self.isScrubbing, self.thumb.alpha != (isPointed ? 1 : 0) else { return }
        UIView.animate(withDuration: 0.15) { self.thumb.alpha = isPointed ? 1 : 0 }
    }

    @objc private func handle(_ gesture: UIGestureRecognizer) {
        self.touch(gesture.state, x: gesture.location(in: self).x)
    }

    func touch(_ state: UIGestureRecognizer.State, x: CGFloat) {
        switch state {
        case .began:
            guard self.isEnabled, self.bounds.width > 0 else { return }
            self.start = (x, self.value)
            self.didDrag = false
            self.setScrubbing(true)
        case .changed, .ended:
            guard self.isScrubbing else { return }
            let distance = x - self.start.x
            self.didDrag = self.didDrag || abs(distance) >= 3
            if self.didDrag {
                self.update(value: self.start.value + Double(distance / self.bounds.width) * self.duration, duration: self.duration)
            } else if state == .ended {
                self.update(value: Double(x / self.bounds.width) * self.duration, duration: self.duration)
            }
            if state == .ended {
                self.setScrubbing(false)
                if self.value == self.start.value { self.released?() } else { self.moved?(true) }
            } else if self.didDrag {
                self.moved?(false)
            }
        default:
            guard self.isScrubbing else { return }
            self.setScrubbing(false)
            self.released?()
        }
    }

    private func setScrubbing(_ value: Bool) {
        self.isScrubbing = value
        self.setNeedsLayout()
        UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
            self.thumb.alpha = value ? 1 : 0
            self.layoutIfNeeded()
        })
    }

    override func accessibilityIncrement() { self.step(10) }
    override func accessibilityDecrement() { self.step(-10) }

    private func step(_ seconds: Double) {
        guard self.isEnabled, !self.isScrubbing else { return }
        self.update(value: self.value + seconds, duration: self.duration)
        self.moved?(true)
    }
}

/// Scrubs the system volume the way the progress bar is scrubbed: a touch on
/// the track leaves the level where it is and the level follows the finger's
/// horizontal travel. `MPVolumeView` draws the track; the level is applied
/// through the slider it hosts, which is the only way an app can move the
/// system volume.
final class GGMusicVolumeScrubber: UIView, UIGestureRecognizerDelegate {
    private let volumeView: MPVolumeView
    private let pan = UIPanGestureRecognizer()
    private var startVolume: Float = 0
    private var startTouchX: CGFloat = 0
    private var scrubbing = false

    init(volumeView: MPVolumeView) {
        self.volumeView = volumeView
        super.init(frame: .zero)
        self.backgroundColor = .clear
        self.isOpaque = false
        self.isAccessibilityElement = false
        self.pan.addTarget(self, action: #selector(self.handle(_:)))
        // A drag that starts on the row but goes up or down belongs to the
        // player's scroll view, not to the volume.
        self.pan.delegate = self
        self.addGestureRecognizer(self.pan)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // MPVolumeView builds its slider lazily. Until it exists the overlay
        // must not take the touch away from the system control, and it has to
        // start answering as soon as the slider appears instead of staying
        // disabled for the rest of the session.
        guard self.slider(in: self.volumeView) != nil else { return nil }
        return super.hitTest(point, with: event)
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === self.pan else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        guard self.slider(in: self.volumeView) != nil else { return false }
        let velocity = self.pan.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y)
    }

    @objc private func handle(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            guard let slider = self.slider(in: self.volumeView) else { return }
            self.startVolume = slider.value
            self.startTouchX = gesture.location(in: self).x
            self.scrubbing = true
        case .changed:
            guard self.scrubbing, let slider = self.slider(in: self.volumeView) else { return }
            let distance = gesture.location(in: self).x - self.startTouchX
            let span = slider.maximumValue - slider.minimumValue
            let level = self.startVolume + Float(distance / self.travel(of: slider)) * span
            self.apply(min(slider.maximumValue, max(slider.minimumValue, level)), to: slider)
        case .ended, .cancelled, .failed:
            self.scrubbing = false
        default:
            break
        }
    }

    private func apply(_ level: Float, to slider: UISlider) {
        slider.value = level
        slider.sendActions(for: .touchUpInside)
    }

    /// The hosted slider's thumb travels the track minus its own width, so a
    /// pull of that many points spans the whole range. Mapping the pull to the
    /// full width instead would outrun the finger at the ends of the track.
    private func travel(of slider: UISlider) -> CGFloat {
        let track = slider.trackRect(forBounds: slider.bounds)
        let thumb = slider.thumbRect(forBounds: slider.bounds, trackRect: track, value: slider.value).width
        return max(1, track.width - thumb)
    }

    private func slider(in view: UIView) -> UISlider? {
        for subview in view.subviews {
            if let slider = subview as? UISlider { return slider }
            if let found = self.slider(in: subview) { return found }
        }
        return nil
    }
}

final class GGMusicVolumeView: MPVolumeView {
    override func volumeSliderRect(forBounds bounds: CGRect) -> CGRect {
        let rect = super.volumeSliderRect(forBounds: bounds)
        return CGRect(x: bounds.minX, y: bounds.midY - rect.height / 2.0, width: bounds.width, height: rect.height)
    }

    override func routeButtonRect(forBounds bounds: CGRect) -> CGRect {
        // The separate AVRoutePickerView owns routing on the player screen.
        return .zero
    }
}

/// What lies under the player along the bottom: glass that takes on the color of the cover, with the edge and the glow of the
/// theme's tab bar.
final class GGMusicBarSurface: UIView {
    private let glass = UIVisualEffectView()
    private let coverTint = CAGradientLayer()
    private let progressLine = UIView()
    /// How much of the song has been heard, as a line along the lower edge; nil hides it.
    var progress: CGFloat? { didSet { self.layoutProgress() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.isUserInteractionEnabled = false
        self.glass.clipsToBounds = true
        self.glass.layer.cornerCurve = .continuous
        self.coverTint.startPoint = CGPoint(x: 0, y: 0.5)
        self.coverTint.endPoint = CGPoint(x: 1, y: 0.5)
        self.addSubview(self.glass)
        self.glass.contentView.layer.addSublayer(self.coverTint)
        self.glass.contentView.addSubview(self.progressLine)
        self.layer.shadowOffset = .zero
        self.layer.shadowRadius = 13
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(cover: UIColor?, base: UIColor, accent: UIColor, dark: Bool, radius: CGFloat, animated: Bool) {
        let isSolid = UIAccessibility.isReduceTransparencyEnabled
        self.glass.effect = isSolid ? nil : UIBlurEffect(style: dark ? .systemThinMaterialDark : .systemThinMaterialLight)
        self.glass.backgroundColor = isSolid ? base : .clear
        self.glass.layer.cornerRadius = radius
        self.glass.layer.borderWidth = 1
        self.glass.layer.borderColor = accent.withAlphaComponent(dark ? 0.42 : 0.22).cgColor
        self.layer.shadowColor = accent.cgColor
        self.layer.shadowOpacity = dark ? 0.32 : 0.14
        self.progressLine.backgroundColor = accent
        let shade = (cover ?? base).mixedWith(dark ? .black : .white, alpha: dark ? 0.36 : 0.55)
        let colors = [shade.withAlphaComponent(0.86).cgColor, shade.mixedWith(base, alpha: 0.7).withAlphaComponent(0.72).cgColor, base.withAlphaComponent(0.66).cgColor]
        let previous = self.coverTint.presentation()?.colors ?? self.coverTint.colors
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.coverTint.colors = colors
        self.coverTint.locations = [0, 0.4, 1]
        CATransaction.commit()
        if animated, let previous {
            let change = CABasicAnimation(keyPath: "colors")
            change.fromValue = previous
            change.toValue = colors
            change.duration = 0.35
            self.coverTint.add(change, forKey: "cover")
        }
        self.setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.glass.frame = self.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.coverTint.frame = self.bounds
        self.layer.shadowPath = UIBezierPath(roundedRect: self.bounds, cornerRadius: self.glass.layer.cornerRadius).cgPath
        CATransaction.commit()
        self.layoutProgress()
    }

    private func layoutProgress() {
        self.progressLine.isHidden = self.progress == nil
        self.progressLine.frame = CGRect(x: 0, y: self.bounds.height - 2.5, width: self.bounds.width * min(1, max(0, self.progress ?? 0)), height: 2.5)
    }
}

final class GGMusicControlButton: UIButton {
    override var isHighlighted: Bool {
        didSet {
            guard oldValue != self.isHighlighted else { return }
            if UIAccessibility.isReduceMotionEnabled {
                self.transform = .identity
                return
            }
            UIView.animate(withDuration: self.isHighlighted ? 0.12 : 0.22, delay: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseOut]) {
                self.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.95, y: 0.95) : .identity
            }
        }
    }
}

final class GGMusicCoverGrid: UIView {
    private let tiles: [UIImageView] = (0 ..< 4).map { _ in
        let image = UIImageView()
        image.clipsToBounds = true
        return image
    }
    private let requests = MetaDisposable()
    private var representedTracks: [GGMusicTrack]?
    private var usedTiles = 1

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.clipsToBounds = true
        self.layer.cornerRadius = 12
        self.layer.cornerCurve = .continuous
        self.accessibilityElementsHidden = true
        for tile in self.tiles { self.addSubview(tile) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func display(_ tracks: [GGMusicTrack], context: AccountContext, tint: UIColor, background: UIColor) {
        let tracks = Array(tracks.prefix(4))
        for (index, tile) in self.tiles.enumerated() {
            tile.tintColor = tint.withAlphaComponent(0.82)
            tile.backgroundColor = background.mixedWith(tint, alpha: CGFloat(index + 1) * 0.045)
        }
        guard self.representedTracks != tracks else { return }
        self.representedTracks = tracks
        self.usedTiles = max(1, tracks.count)
        let requests = DisposableSet()
        self.requests.set(requests)
        for (index, tile) in self.tiles.enumerated() {
            tile.isHidden = index >= self.usedTiles
            tile.image = UIImage(systemName: "music.note")
            tile.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: self.usedTiles == 1 ? 28 : 19, weight: .medium)
            tile.contentMode = .center
        }
        for (index, track) in tracks.enumerated() {
            requests.add((GGMusicArtwork.image(track, context: context) |> deliverOnMainQueue).start(next: { [weak self] image in
                guard let self, self.representedTracks == tracks, let image else { return }
                self.tiles[index].image = image
                self.tiles[index].contentMode = .scaleAspectFill
            }))
        }
        self.setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = floor(self.bounds.width / 2)
        let height = floor(self.bounds.height / 2)
        switch self.usedTiles {
        case 1:
            self.tiles[0].frame = self.bounds
        case 2:
            self.tiles[0].frame = CGRect(x: 0, y: 0, width: width, height: self.bounds.height)
            self.tiles[1].frame = CGRect(x: width, y: 0, width: self.bounds.width - width, height: self.bounds.height)
        case 3:
            self.tiles[0].frame = CGRect(x: 0, y: 0, width: width, height: self.bounds.height)
            self.tiles[1].frame = CGRect(x: width, y: 0, width: self.bounds.width - width, height: height)
            self.tiles[2].frame = CGRect(x: width, y: height, width: self.bounds.width - width, height: self.bounds.height - height)
        default:
            for (index, tile) in self.tiles.enumerated() {
                tile.frame = CGRect(x: index.isMultiple(of: 2) ? 0 : width, y: index < 2 ? 0 : height,
                                    width: index.isMultiple(of: 2) ? width : self.bounds.width - width,
                                    height: index < 2 ? height : self.bounds.height - height)
            }
        }
    }

    deinit { self.requests.dispose() }
}

final class GGMusicPlaylistCard: UIControl {
    private let cover = GGMusicCoverGrid(frame: .zero)
    private let name = UILabel()
    private let subtitle = UILabel()
    private let offlineBadge = UIImageView(image: UIImage(systemName: "arrow.down.circle.fill"))
    var open: (() -> Void)?
    var makeMenu: (() -> UIMenu?)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        let labels = UIStackView(arrangedSubviews: [self.name, self.subtitle])
        labels.axis = .vertical
        labels.spacing = 2
        let card = UIStackView(arrangedSubviews: [self.cover, labels])
        card.axis = .vertical
        card.spacing = 8
        card.isUserInteractionEnabled = false
        self.name.font = .preferredFont(forTextStyle: .headline)
        self.name.adjustsFontForContentSizeCategory = true
        self.name.numberOfLines = 2
        self.subtitle.font = .preferredFont(forTextStyle: .subheadline)
        self.subtitle.adjustsFontForContentSizeCategory = true
        self.subtitle.numberOfLines = 2
        self.offlineBadge.contentMode = .center
        self.offlineBadge.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 15, weight: .bold)
        self.offlineBadge.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        self.offlineBadge.layer.cornerRadius = 13
        self.cover.addSubview(self.offlineBadge)
        self.addSubview(card)
        card.translatesAutoresizingMaskIntoConstraints = false
        self.offlineBadge.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: self.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: self.trailingAnchor),
            card.topAnchor.constraint(equalTo: self.topAnchor),
            card.bottomAnchor.constraint(lessThanOrEqualTo: self.bottomAnchor),
            self.cover.heightAnchor.constraint(equalTo: self.cover.widthAnchor),
            self.offlineBadge.topAnchor.constraint(equalTo: self.cover.topAnchor, constant: 7),
            self.offlineBadge.trailingAnchor.constraint(equalTo: self.cover.trailingAnchor, constant: -7),
            self.offlineBadge.widthAnchor.constraint(equalToConstant: 26),
            self.offlineBadge.heightAnchor.constraint(equalToConstant: 26)
        ])
        self.isAccessibilityElement = true
        self.accessibilityTraits = .button
        self.addTarget(self, action: #selector(self.openPressed), for: .touchUpInside)
        self.isContextMenuInteractionEnabled = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func openPressed() {
        self.open?()
    }

    override func accessibilityActivate() -> Bool {
        guard self.isEnabled, let open = self.open else { return false }
        open()
        return true
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard self.isEnabled, let menu = self.makeMenu?() else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }

    /// `isDownloaded`: every song of the playlist is on the device.
    func display(_ playlist: GGMusicPlaylist, context: AccountContext, tint: UIColor, background: UIColor, foreground: UIColor, secondary: UIColor,
                 isDownloaded: Bool, downloaded: String? = nil, isPlaying: Bool) {
        self.cover.layer.cornerRadius = GGMusicAppearance.current.artworkRadius
        self.cover.display(playlist.tracks, context: context, tint: tint, background: background)
        self.name.text = playlist.title
        self.name.textColor = foreground
        self.subtitle.text = downloaded ?? GGStrings.Music.trackCount(count: playlist.tracks.count)
        self.subtitle.textColor = secondary
        self.mark(isPlaying: isPlaying, tint: tint)
        self.offlineBadge.isHidden = !isDownloaded
        self.offlineBadge.tintColor = tint
        self.accessibilityLabel = self.name.text
        self.accessibilityValue = self.subtitle.text
    }
}

extension GGMusicPlaylistCard {
    /// The playlist the music comes from.
    func mark(isPlaying: Bool, tint: UIColor) {
        self.cover.layer.borderWidth = isPlaying ? 2.5 : 0
        self.cover.layer.borderColor = tint.cgColor
    }
}

final class GGMusicPlaylistGridCell: UITableViewCell {
    private(set) var cards: [GGMusicPlaylistCard] = []
    private let stack = UIStackView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        self.selectionStyle = .none
        self.separatorInset.left = 10_000
        self.backgroundColor = .clear
        let stack = self.stack
        stack.alignment = .fill
        stack.distribution = .fillEqually
        stack.spacing = 16
        self.contentView.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: self.contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: self.contentView.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: self.contentView.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: self.contentView.bottomAnchor, constant: -12)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setColumns(_ count: Int) {
        while self.cards.count < count {
            let card = GGMusicPlaylistCard(frame: .zero)
            self.cards.append(card)
            self.stack.addArrangedSubview(card)
        }
        while self.cards.count > count { self.cards.removeLast().removeFromSuperview() }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        for card in self.cards {
            card.open = nil
            card.makeMenu = nil
        }
    }
}

/// What can be done with a list, side by side: in a wide window a row for each would be a needless slab.
final class GGMusicActionsCell: UITableViewCell {
    private var buttons: [GGMusicControlButton] = []

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        self.selectionStyle = .none
        self.separatorInset.left = 10_000
        self.backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The main one, if there is one, has the color of the theme.
    func display(_ actions: [(title: String, isEnabled: Bool, isMain: Bool)], fill: UIColor, mainFill: UIColor, foreground: UIColor,
                 select: @escaping (Int) -> Void) {
        for button in self.buttons { button.removeFromSuperview() }
        self.buttons = actions.enumerated().map { index, action in
            let isMain = action.isMain && action.isEnabled
            var configuration = UIButton.Configuration.filled()
            configuration.cornerStyle = .capsule
            configuration.attributedTitle = AttributedString(action.title, attributes: AttributeContainer([.font: UIFont.preferredFont(forTextStyle: .subheadline).withSemibold]))
            configuration.titleLineBreakMode = .byTruncatingTail
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 18, bottom: 9, trailing: 18)
            configuration.background.backgroundColor = isMain ? mainFill : fill
            configuration.baseForegroundColor = isMain ? .white : foreground
            let button = GGMusicControlButton(frame: .zero)
            button.configuration = configuration
            button.isEnabled = action.isEnabled
            button.alpha = action.isEnabled ? 1 : 0.5
            button.isPointerInteractionEnabled = true
            button.addAction(UIAction { _ in select(index) }, for: .touchUpInside)
            self.contentView.addSubview(button)
            return button
        }
        self.setNeedsLayout()
    }

    /// What does not fit goes on in the next line.
    private func arrange(in width: CGFloat) -> (frames: [CGRect], height: CGFloat) {
        let inset: CGFloat = 16, spacing: CGFloat = 8
        var origin = CGPoint(x: inset, y: 8), lineHeight: CGFloat = 0
        let frames = self.buttons.map { button -> CGRect in
            let natural = button.intrinsicContentSize
            let size = CGSize(width: max(0, min(ceil(natural.width), width - inset * 2)), height: max(36, ceil(natural.height)))
            if origin.x > inset, origin.x + size.width > width - inset {
                origin = CGPoint(x: inset, y: origin.y + lineHeight + spacing)
                lineHeight = 0
            }
            let frame = CGRect(origin: origin, size: size)
            origin.x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            return frame
        }
        return (frames, origin.y + lineHeight + 8)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = self.contentView.bounds.width
        let isReversed = self.effectiveUserInterfaceLayoutDirection == .rightToLeft
        for (button, frame) in zip(self.buttons, self.arrange(in: width).frames) {
            button.bounds.size = frame.size
            button.center = CGPoint(x: isReversed ? width - frame.midX : frame.midX, y: frame.midY)
        }
    }

    override func systemLayoutSizeFitting(_ targetSize: CGSize, withHorizontalFittingPriority horizontalFittingPriority: UILayoutPriority,
                                          verticalFittingPriority: UILayoutPriority) -> CGSize {
        return CGSize(width: targetSize.width, height: self.arrange(in: targetSize.width).height)
    }
}

private extension UIFont {
    var withSemibold: UIFont { return .systemFont(ofSize: self.pointSize, weight: .semibold) }
}

final class GGMusicPlaylistHeroCell: UITableViewCell {
    let cover = GGMusicCoverGrid(frame: .zero)
    let name = UILabel()
    let subtitle = UILabel()
    let download = GGMusicControlButton(frame: .zero)
    let play = GGMusicControlButton(frame: .zero)
    let shuffle = GGMusicControlButton(frame: .zero)
    private let controls = UIStackView()
    private let controlSpacer = UIView()
    private let column = UIStackView()
    /// The name and the buttons: under the cover, or beside it in a wide window.
    private let info = UIStackView()
    private var coverWidth: NSLayoutConstraint?
    private var controlsFullWidth: NSLayoutConstraint?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        self.selectionStyle = .none
        self.separatorInset.left = 10_000
        self.backgroundColor = .clear
        self.name.font = UIFontMetrics(forTextStyle: .title1).scaledFont(for: .boldSystemFont(ofSize: 26))
        self.name.adjustsFontForContentSizeCategory = true
        self.name.numberOfLines = 2
        self.name.textAlignment = .center
        self.subtitle.font = .preferredFont(forTextStyle: .subheadline)
        self.subtitle.adjustsFontForContentSizeCategory = true
        self.subtitle.numberOfLines = 2
        self.subtitle.textAlignment = .center

        let controls = self.controls
        for view in [self.download, self.controlSpacer, self.shuffle, self.play] { controls.addArrangedSubview(view) }
        self.controlSpacer.isHidden = true
        controls.alignment = .center
        controls.spacing = 24
        let column = self.column, info = self.info
        for view in [self.name, self.subtitle, controls] { info.addArrangedSubview(view) }
        for view in [self.cover, info] { column.addArrangedSubview(view) }
        info.alignment = .center
        info.axis = .vertical
        info.spacing = 8
        info.setCustomSpacing(16, after: self.subtitle)
        column.alignment = .center
        column.axis = .vertical
        column.spacing = 16
        self.contentView.addSubview(column)
        column.translatesAutoresizingMaskIntoConstraints = false
        let coverWidth = self.cover.widthAnchor.constraint(equalToConstant: 216)
        coverWidth.priority = .defaultHigh
        self.coverWidth = coverWidth
        self.controlsFullWidth = controls.widthAnchor.constraint(equalTo: column.widthAnchor)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: self.contentView.leadingAnchor, constant: 20),
            column.trailingAnchor.constraint(equalTo: self.contentView.trailingAnchor, constant: -20),
            column.topAnchor.constraint(equalTo: self.contentView.topAnchor, constant: 10),
            column.bottomAnchor.constraint(equalTo: self.contentView.bottomAnchor, constant: -16),
            self.cover.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor),
            self.cover.heightAnchor.constraint(equalTo: self.cover.widthAnchor),
            self.controlSpacer.heightAnchor.constraint(equalToConstant: 1),
            info.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor),
            self.name.widthAnchor.constraint(lessThanOrEqualTo: info.widthAnchor),
            self.subtitle.widthAnchor.constraint(lessThanOrEqualTo: info.widthAnchor),
            coverWidth
        ])
        for (button, image, size) in [(self.download, "arrow.down", CGFloat(46)), (self.play, "play.fill", 60), (self.shuffle, "shuffle", 46)] {
            button.setImage(UIImage(systemName: image, withConfiguration: UIImage.SymbolConfiguration(pointSize: size * 0.41, weight: .semibold)), for: .normal)
            button.layer.cornerRadius = size * 0.5
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: size), button.heightAnchor.constraint(equalToConstant: size)])
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func applyAppearance(_ style: GGMusicThemeStyle, dark: Bool, isWide: Bool) {
        let layout = style.playerLayout
        let leadingTitles = layout.leadingTitles || isWide
        self.coverWidth?.constant = isWide ? 208 : layout.playlistCover
        self.cover.layer.cornerRadius = style.artworkRadius
        self.column.axis = isWide ? .horizontal : .vertical
        self.column.spacing = isWide ? 28 : 16
        self.column.alignment = !isWide && leadingTitles ? .leading : .center
        self.info.alignment = leadingTitles ? .leading : .center
        self.name.font = UIFontMetrics(forTextStyle: .title1).scaledFont(for: .boldSystemFont(ofSize: isWide ? 38 : 26))
        self.name.textAlignment = leadingTitles ? .natural : .center
        self.subtitle.textAlignment = self.name.textAlignment
        self.controls.spacing = layout.controlSpacing

        let trailingPlay = !isWide && (style == .spotify || style == .soundCloud)
        self.controlSpacer.isHidden = !trailingPlay
        self.controlsFullWidth?.isActive = trailingPlay
        let playIndex = trailingPlay ? 3 : 2
        if self.controls.arrangedSubviews.firstIndex(of: self.play) != playIndex {
            self.controls.removeArrangedSubview(self.play)
            self.controls.insertArrangedSubview(self.play, at: playIndex)
        }

        let playColors = style.playButtonColors(dark: dark)
        self.play.backgroundColor = playColors.fill
        self.play.tintColor = playColors.foreground
        self.play.layer.borderWidth = playColors.stroke == nil ? 0 : 1.5
        self.play.layer.borderColor = playColors.stroke?.cgColor
        for button in [self.download, self.shuffle] {
            button.backgroundColor = style.playerBackground(dark: dark)
            button.tintColor = dark ? .white : style.accent(dark: false)
        }
    }
}

/// Over a cover: a spinner while the song is on its way, bars that move while it sounds and stand still on pause.
private final class GGMusicActivityView: UIView {
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let bars = (0 ..< 4).map { _ in CALayer() }
    private var shown: GGMusicSession.Activity = .none

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.isUserInteractionEnabled = false
        self.isHidden = true
        self.backgroundColor = UIColor.black.withAlphaComponent(0.52)
        self.spinner.color = .white
        self.addSubview(self.spinner)
        for bar in self.bars {
            bar.anchorPoint = CGPoint(x: 0.5, y: 1.0)
            bar.cornerRadius = 1.5
            self.layer.addSublayer(bar)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        self.spinner.center = CGPoint(x: self.bounds.midX, y: self.bounds.midY)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in self.bars.enumerated() {
            bar.bounds = CGRect(x: 0, y: 0, width: 3, height: 18)
            bar.position = CGPoint(x: self.bounds.midX + (CGFloat(index) - 1.5) * 5.5, y: self.bounds.midY + 9)
        }
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Animations do not survive a trip out of the window.
        if self.window != nil { self.animate() }
    }

    func show(_ activity: GGMusicSession.Activity, accent: UIColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bar in self.bars { bar.backgroundColor = accent.cgColor }
        CATransaction.commit()
        guard self.shown != activity else { return }
        self.shown = activity
        self.isHidden = activity == .none
        if activity == .loading { self.spinner.startAnimating() } else { self.spinner.stopAnimating() }
        self.animate()
    }

    private func animate() {
        let isPlaying = self.shown == .playing && !UIAccessibility.isReduceMotionEnabled
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in self.bars.enumerated() {
            bar.isHidden = self.shown != .playing && self.shown != .paused
            bar.removeAnimation(forKey: "sound")
            bar.transform = CATransform3DMakeScale(1, [0.45, 0.8, 0.6, 0.35][index], 1)
            guard isPlaying else { continue }
            let sound = CAKeyframeAnimation(keyPath: "transform.scale.y")
            sound.values = [[0.3, 0.9, 0.5, 1.0, 0.3], [0.8, 0.35, 1.0, 0.5, 0.8], [0.5, 1.0, 0.4, 0.75, 0.5], [0.35, 0.7, 0.95, 0.4, 0.35]][index]
            sound.duration = [0.9, 1.1, 0.8, 1.0][index]
            sound.repeatCount = .infinity
            bar.add(sound, forKey: "sound")
        }
        CATransaction.commit()
    }
}

final class GGMusicTrackCell: UITableViewCell {
    let cover = GGMusicCoverGrid(frame: .zero)
    let name = UILabel()
    let subtitle = UILabel()
    let duration = UILabel()
    let more = UIButton(type: .system)
    private let activityView = GGMusicActivityView()
    private let moreSpinner = UIActivityIndicatorView(style: .medium)
    /// Everything drawn for the row (card surface, artwork, labels, controls)
    /// lives here so the whole row can slide right over the play-next reveal.
    let swipeContainer = UIView()
    private let row = UIStackView()
    private var surface = UIColor.clear
    private var pressedSurface = UIColor.clear
    private var isPointed = false

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        self.clipsToBounds = true
        self.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(self.pointed(_:))))
        self.backgroundColor = .clear
        self.contentView.backgroundColor = .clear
        self.backgroundConfiguration = .clear()
        self.swipeContainer.backgroundColor = .clear
        self.swipeContainer.clipsToBounds = true
        self.swipeContainer.layer.cornerCurve = .continuous
        self.cover.layer.cornerRadius = 8
        self.name.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 16, weight: .medium))
        self.name.adjustsFontForContentSizeCategory = true
        self.name.numberOfLines = 1
        self.subtitle.font = .preferredFont(forTextStyle: .footnote)
        self.subtitle.adjustsFontForContentSizeCategory = true
        self.subtitle.numberOfLines = 1
        self.duration.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        self.duration.setContentCompressionResistancePriority(.required, for: .horizontal)
        self.duration.setContentHuggingPriority(.required, for: .horizontal)
        self.more.setImage(UIImage(systemName: "ellipsis"), for: .normal)
        let labels = UIStackView(arrangedSubviews: [self.name, self.subtitle])
        labels.axis = .vertical
        labels.spacing = 2
        for label in [self.name, self.subtitle] { label.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal) }
        self.row.axis = .horizontal
        self.row.alignment = .center
        self.row.spacing = 12
        for view in [self.cover, labels, self.duration, self.more] {
            self.row.addArrangedSubview(view)
        }
        self.swipeContainer.addSubview(self.row)
        self.contentView.addSubview(self.swipeContainer)
        self.row.translatesAutoresizingMaskIntoConstraints = false
        self.swipeContainer.translatesAutoresizingMaskIntoConstraints = false
        let moreWidth = self.more.widthAnchor.constraint(equalToConstant: 38)
        moreWidth.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            self.swipeContainer.leadingAnchor.constraint(equalTo: self.contentView.leadingAnchor, constant: 8),
            self.swipeContainer.trailingAnchor.constraint(equalTo: self.contentView.trailingAnchor, constant: -8),
            self.swipeContainer.topAnchor.constraint(equalTo: self.contentView.topAnchor, constant: 1),
            self.swipeContainer.bottomAnchor.constraint(equalTo: self.contentView.bottomAnchor, constant: -1),
            self.row.leadingAnchor.constraint(equalTo: self.swipeContainer.leadingAnchor, constant: 8),
            self.row.trailingAnchor.constraint(equalTo: self.swipeContainer.trailingAnchor, constant: -4),
            self.row.topAnchor.constraint(equalTo: self.swipeContainer.topAnchor, constant: 6),
            self.row.bottomAnchor.constraint(equalTo: self.swipeContainer.bottomAnchor, constant: -6),
            self.cover.widthAnchor.constraint(equalToConstant: 50),
            self.cover.heightAnchor.constraint(equalToConstant: 50),
            moreWidth,
            self.more.heightAnchor.constraint(equalToConstant: 44)
        ])
        self.separatorInset.left = 76
        self.activityView.translatesAutoresizingMaskIntoConstraints = false
        self.cover.addSubview(self.activityView)
        self.cover.clipsToBounds = true
        self.moreSpinner.hidesWhenStopped = true
        self.moreSpinner.translatesAutoresizingMaskIntoConstraints = false
        self.more.addSubview(self.moreSpinner)
        NSLayoutConstraint.activate([
            self.activityView.topAnchor.constraint(equalTo: self.cover.topAnchor), self.activityView.bottomAnchor.constraint(equalTo: self.cover.bottomAnchor),
            self.activityView.leadingAnchor.constraint(equalTo: self.cover.leadingAnchor), self.activityView.trailingAnchor.constraint(equalTo: self.cover.trailingAnchor),
            self.moreSpinner.centerXAnchor.constraint(equalTo: self.more.centerXAnchor), self.moreSpinner.centerYAnchor.constraint(equalTo: self.more.centerYAnchor)
        ])
    }

    /// Whether the song of this row is being loaded, sounds or waits. `isPlayButton`: the button on the right starts and stops it.
    func show(_ activity: GGMusicSession.Activity, accent: UIColor, isPlayButton: Bool) {
        self.cover.bringSubviewToFront(self.activityView)
        self.activityView.show(activity, accent: accent)
        guard isPlayButton else {
            self.moreSpinner.stopAnimating()
            return
        }
        self.more.tintColor = accent
        self.moreSpinner.color = accent
        if activity == .loading { self.moreSpinner.startAnimating() } else { self.moreSpinner.stopAnimating() }
        let symbol = activity == .playing ? "pause.circle.fill" : "play.circle.fill"
        self.more.setImage(activity == .loading ? nil : UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 26, weight: .regular)), for: .normal)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        self.isPointed = false
        self.activityView.show(.none, accent: .white)
        self.moreSpinner.stopAnimating()
    }

    /// The row has no box of its own: only the song that plays, the one under a finger and the one under the pointer stand out.
    func applySurface(_ surface: UIColor, pressed: UIColor) {
        self.surface = surface
        self.pressedSurface = pressed
        self.swipeContainer.layer.cornerRadius = 12
        self.updateSurface(animated: false)
    }

    private func updateSurface(animated: Bool) {
        let color = self.isHighlighted && self.selectionStyle != .none ? self.pressedSurface
            : self.isPointed ? self.pressedSurface.withAlphaComponent(self.pressedSurface.cgColor.alpha * 0.6) : self.surface
        guard self.swipeContainer.backgroundColor != color else { return }
        UIView.animate(withDuration: animated ? 0.15 : 0, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.swipeContainer.backgroundColor = color
        }
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        self.updateSurface(animated: !highlighted)
    }

    @objc private func pointed(_ gesture: UIHoverGestureRecognizer) {
        let isPointed = gesture.state == .began || gesture.state == .changed
        guard self.isPointed != isPointed else { return }
        self.isPointed = isPointed
        self.updateSurface(animated: true)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
