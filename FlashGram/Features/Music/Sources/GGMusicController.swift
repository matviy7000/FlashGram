import Foundation
import UIKit
import AVKit
import AsyncDisplayKit
import Display
import AccountContext
import LocalizedPeerData
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import TelegramUIPreferences
import UniversalMediaPlayer
import UniformTypeIdentifiers
import GGCore
import GGHooks
import GGAppearanceSettings
import GGFeaturesShared

private enum GGMusicRow: Equatable {
    case action(String, String, Bool)
    /// The same side by side, in a wide window.
    case actions([GGMusicRow])
    case playlist(GGMusicPlaylist)
    /// Playlists side by side, in a row with room for so many.
    case playlistGrid([GGMusicPlaylist], columns: Int)
    case playlistHero(GGMusicPlaylist, Bool)
    case track(GGMusicTrack, Bool?)
    case queuedTrack(GGMusicTrack)
    /// A recording to choose for the song with this identifier.
    case recording(String, GGMusicTrack, Bool)
}

private struct GGMusicSection: Equatable {
    let title: String
    let footer: String
    let rows: [GGMusicRow]
}

private final class GGMusicScreenNode: ASDisplayNode {
    var visibilityChanged: ((Bool) -> Void)?

    override func didEnterHierarchy() {
        super.didEnterHierarchy()
        self.visibilityChanged?(true)
    }

    override func didExitHierarchy() {
        super.didExitHierarchy()
        self.visibilityChanged?(false)
    }
}

/// The strip a row uncovers while it follows the finger to the right: the
/// queue glyph emerges on a dark themed surface and lights up in the active
/// Flash or Reverse Flash palette once the pull crosses the commit threshold.
private final class GGMusicPlayNextReveal: UIView {
    enum Theme {
        case flash
        case reverseFlash

        static var current: Theme {
            switch GGMusicAppearance.current {
            case .reverseFlash:
                return .reverseFlash
            case .flashGram:
                return .flash
            default:
                let variant = GGAppearanceSnapshot.current.flashVariant
                if variant == .reverseFlash { return .reverseFlash }
                if variant == .flash { return .flash }
                return GGFlashState.variantSetting.value == GGFlashThemeVariant.reverseFlash.rawValue ? .reverseFlash : .flash
            }
        }

        var unarmedColors: [CGColor] {
            switch self {
            case .flash:
                return [UIColor(rgb: 0x2b0d0a).cgColor, UIColor(rgb: 0x441311).cgColor]
            case .reverseFlash:
                return [UIColor(rgb: 0x2a1c0d).cgColor, UIColor(rgb: 0x49310f).cgColor]
            }
        }

        var armedColors: [CGColor] {
            switch self {
            case .flash:
                return [UIColor(rgb: 0xb9221b).cgColor, UIColor(rgb: 0xe83b2e).cgColor]
            case .reverseFlash:
                return [UIColor(rgb: 0x9c5c08).cgColor, UIColor(rgb: 0xd89216).cgColor]
            }
        }
    }

    /// Vector queue glyph matching Spotify's add-to-queue mark: a leading `+`
    /// beside a top track box with two queue lines underneath.
    private static let queueIcon: UIImage = {
        let size = CGSize(width: 24, height: 24)
        return UIGraphicsImageRenderer(size: size).image { renderer in
            let cg = renderer.cgContext
            cg.setStrokeColor(UIColor.white.cgColor)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)

            cg.setLineWidth(1.95)
            cg.move(to: CGPoint(x: 2.2, y: 6.6))
            cg.addLine(to: CGPoint(x: 8.8, y: 6.6))
            cg.move(to: CGPoint(x: 5.5, y: 3.3))
            cg.addLine(to: CGPoint(x: 5.5, y: 9.9))
            cg.strokePath()

            let card = UIBezierPath(roundedRect: CGRect(x: 11.6, y: 4.0, width: 10.0, height: 5.2), cornerRadius: 1.5)
            card.lineWidth = 1.85
            card.lineJoinStyle = .round
            card.stroke()

            cg.setLineWidth(1.95)
            cg.move(to: CGPoint(x: 2.8, y: 14.3))
            cg.addLine(to: CGPoint(x: 21.6, y: 14.3))
            cg.move(to: CGPoint(x: 2.8, y: 19.3))
            cg.addLine(to: CGPoint(x: 21.6, y: 19.3))
            cg.strokePath()
        }.withRenderingMode(.alwaysTemplate)
    }()

    private let strip = UIView()
    private let unarmedGradient = CAGradientLayer()
    private let armedSurface = UIView()
    private let armedGradient = CAGradientLayer()
    private let iconSlot = UIView()
    private let icon = UIImageView()
    private var laidOutSize: CGSize = .zero
    private var currentOffset: CGFloat = 0
    private(set) var isArmed = false

    init(theme: Theme) {
        super.init(frame: .zero)
        self.isUserInteractionEnabled = false
        self.isAccessibilityElement = false
        self.clipsToBounds = true

        self.strip.clipsToBounds = true
        self.unarmedGradient.colors = theme.unarmedColors
        self.unarmedGradient.startPoint = CGPoint(x: 0.80, y: 0.0)
        self.unarmedGradient.endPoint = CGPoint(x: 1.0, y: 1.0)
        self.strip.layer.addSublayer(self.unarmedGradient)

        self.armedSurface.alpha = 0
        self.armedGradient.colors = theme.armedColors
        self.armedGradient.startPoint = CGPoint(x: 0.80, y: 0.0)
        self.armedGradient.endPoint = CGPoint(x: 1.0, y: 1.0)
        self.armedSurface.layer.addSublayer(self.armedGradient)
        self.strip.addSubview(self.armedSurface)

        self.iconSlot.bounds = CGRect(x: 0, y: 0, width: 24, height: 24)
        self.icon.frame = self.iconSlot.bounds
        self.icon.image = Self.queueIcon
        self.icon.tintColor = .white
        self.icon.contentMode = .scaleAspectFit
        self.icon.isAccessibilityElement = false
        self.icon.alpha = 0
        self.iconSlot.addSubview(self.icon)
        self.strip.addSubview(self.iconSlot)
        self.addSubview(self.strip)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = self.bounds.size
        guard size != self.laidOutSize, size.width > 0, size.height > 0 else { return }
        self.laidOutSize = size
        self.strip.transform = .identity
        self.strip.frame = CGRect(origin: .zero, size: size)
        self.armedSurface.frame = self.strip.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let span = min(1, 130 / size.width)
        let start = CGPoint(x: 1 - span, y: 0)
        let end = CGPoint(x: 1, y: 1)
        self.unarmedGradient.startPoint = start
        self.unarmedGradient.endPoint = end
        self.unarmedGradient.frame = self.strip.bounds
        self.armedGradient.startPoint = start
        self.armedGradient.endPoint = end
        self.armedGradient.frame = self.strip.bounds
        CATransaction.commit()
        self.setOffset(self.currentOffset)
    }

    private var currentIconAlpha: CGFloat {
        let emergence = max(0, min(1, (self.currentOffset - 10) / 24))
        let revealProgress = min(1, self.currentOffset / 54)
        let targetAlpha: CGFloat = self.isArmed ? 1.0 : (0.48 + 0.34 * revealProgress)
        return emergence * targetAlpha
    }

    func setOffset(_ offset: CGFloat) {
        let clamped = max(0, offset)
        self.currentOffset = clamped
        let width = self.bounds.width
        let height = self.bounds.height
        guard width > 0, height > 0 else { return }
        self.strip.transform = CGAffineTransform(translationX: clamped - width, y: 0)
        self.iconSlot.center = CGPoint(x: width - clamped * 0.5, y: height * 0.5)
        self.icon.alpha = self.currentIconAlpha
        let scale = 0.76 + 0.24 * min(1, clamped / 58)
        self.iconSlot.transform = CGAffineTransform(scaleX: scale, y: scale)
    }

    func setArmed(_ armed: Bool, animated: Bool) {
        guard self.isArmed != armed else { return }
        self.isArmed = armed
        let visibleAlpha = self.currentIconAlpha
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.18, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
                self.armedSurface.alpha = armed ? 1 : 0
                self.icon.alpha = visibleAlpha
            }
            if armed {
                let pulse = CAKeyframeAnimation(keyPath: "transform.scale")
                pulse.values = [1.0, 1.20, 0.96, 1.0]
                pulse.keyTimes = [0, 0.38, 0.76, 1.0]
                pulse.duration = 0.26
                pulse.calculationMode = .cubic
                self.icon.layer.add(pulse, forKey: "armedPulse")
            } else {
                self.icon.layer.removeAnimation(forKey: "armedPulse")
            }
        } else {
            self.armedSurface.alpha = armed ? 1 : 0
            self.icon.alpha = visibleAlpha
            self.icon.layer.removeAnimation(forKey: "armedPulse")
        }
    }

    /// Closes the strip in lockstep with `cell.contentView.transform = .identity`
    /// while keeping the icon bright until the row wipes over it.
    func settleToRest() {
        self.currentOffset = 0
        let width = self.bounds.width
        let height = self.bounds.height
        guard width > 0, height > 0 else { return }
        self.strip.transform = CGAffineTransform(translationX: -width, y: 0)
        self.iconSlot.center = CGPoint(x: width, y: height * 0.5)
        let endScale: CGFloat = self.isArmed ? 0.72 : 0.68
        self.iconSlot.transform = CGAffineTransform(scaleX: endScale, y: endScale)
    }

    func fadeOutIconForSettle(triggered: Bool) {
        UIView.animate(withDuration: 0.14, delay: triggered ? 0.11 : 0.06, options: [.beginFromCurrentState, .curveEaseIn]) {
            self.icon.alpha = 0
        }
    }
}

/// UIKit is hosted in Telegram's navigation/layout machinery. Only actions on
/// explicitly selected tracks can start an audio fetch.
class GGMusicScreen: ViewController, UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate, UIGestureRecognizerDelegate {
    private static let searchHeight: CGFloat = 52
    private static var footerFont: UIFont { return .preferredFont(forTextStyle: .footnote) }
    /// What a list is opened for.
    private static let mainActions: Set = ["import", "buy", "service", "choose", "youtube", "youtubePage"]
    private static let textMargins = NSDirectionalEdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20)
    /// Offset where the swipe arms its queue action, the lower offset where
    /// dragging back disarms it, and the 1:1 travel before rubber-banding begins.
    private static let playNextArmOffset: CGFloat = 60
    private static let playNextDisarmOffset: CGFloat = 50
    private static let playNextFreeTravel: CGFloat = 76
    private static let playNextStretchSpan: CGFloat = 88
    /// On a Mac the music has the whole window while its tab is in front (`ViewController.ggSplitGroup`).
    static let splitGroup = "music"

    let session: GGMusicSession
    fileprivate let table: UITableView
    private lazy var playNextSwipe = UIPanGestureRecognizer(target: self, action: #selector(self.handlePlayNextSwipe(_:)))
    private var swipedTrack: (indexPath: IndexPath, track: GGMusicTrack)?
    private weak var revealedCell: UITableViewCell?
    private var revealView: GGMusicPlayNextReveal?
    private var revealFired = false
    private weak var activeToast: UIView?
    private let storm = GGFlashStormView(style: .settings)
    /// Between the storm and the songs, so that the rows need no boxes to be read.
    private let shade = UIView()
    private let headerGlow = CAGradientLayer()
    private let playerSurface = CAGradientLayer()
    private let playerHeaderShade = CAGradientLayer()
    private var coverColor: UIColor?
    private lazy var artworkFade: CAGradientLayer = {
        let gradient = CAGradientLayer()
        gradient.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.black.withAlphaComponent(0.11).cgColor, UIColor.clear.cgColor]
        return gradient
    }()
    fileprivate private(set) var isVisible = false
    private var needsAppearanceRefresh = false
    private var refreshScheduled = false
    fileprivate let search = UISearchBar()
    private let panel = UIView()
    fileprivate lazy var nowPlayingScroll = UIScrollView()
    private lazy var volumeView = GGMusicVolumeView(frame: .zero)
    private lazy var volumeScrubber = GGMusicVolumeScrubber(volumeView: self.volumeView)
    private lazy var volumeLow = UIImageView(image: UIImage(systemName: "speaker.fill"))
    private lazy var volumeHigh = UIImageView(image: UIImage(systemName: "speaker.wave.3.fill"))
    private lazy var routePicker = AVRoutePickerView(frame: .zero)
    private lazy var playerMenu = GGMusicControlButton(frame: .zero)
    private lazy var queueButton = GGMusicControlButton(frame: .zero)
    private let playerTitle = UILabel()
    private let playerArtist = UILabel()
    private let miniArtwork = UIImageView()
    private let miniArtworkRequest = MetaDisposable()
    private var miniArtworkTrackKey: String?
    private var miniArtworkRequestKey: String?
    private let openPlayerButton = UIButton(type: .system)
    private let rhythm = GGMusicRhythmView(frame: .zero)
    private let seek = GGMusicSeekBar()
    private var loadingSince: Double?
    private var seekItemKey: String?
    private var seekDuration: Double = 0
    private var pendingSeek: (id: UUID, previousSeekId: Int, position: Double, sentAt: Double)?
    private let lyricsButton = UIButton(type: .system)
    private let equalizerButton = UIButton(type: .system)
    private let elapsed = UILabel()
    private let remaining = UILabel()
    private let controls = UIStackView()
    private let playbackTools = UIStackView()
    private lazy var barSurface = GGMusicBarSurface()
    private lazy var barTools = UIStackView()
    private let shuffleButton = GGMusicControlButton(frame: .zero)
    private let repeatButton = GGMusicControlButton(frame: .zero)
    private var barColor: UIColor?
    private var buttons: [UIButton] = []
    private var appliedPlayIcon: (playing: Bool, size: CGFloat, fill: UIColor)?
    private var sections: [GGMusicSection] = []
    private var appliedTheme: PresentationTheme?
    private var appliedStrings: PresentationStrings?
    private var appliedStyle: GGMusicThemeStyle?
    private var appliedLanguageCode: String?
    private var appliedRowsRevision = -1
    private var missingSongs: [String: [GGMusicTrack]] = [:]
    private var appliedBarIcons: (color: UIColor, symbols: [String])?
    fileprivate private(set) var layout: ContainerViewLayout?
    private let subscriptions = DisposableSet()
    fileprivate let variants = MetaDisposable()
    /// Under a white title, where the accent would be too light.
    private var musicAction: UIColor {
        let dark = self.session.context.sharedContext.currentPresentationData.with { $0.theme.overallDarkAppearance }
        return dark ? GGMusicAppearance.current.flashVariant.palette.map { UIColor(rgb: $0.action) } ?? self.musicAccent : self.musicAccent
    }
    fileprivate var musicAccent: UIColor {
        let dark = self.session.context.sharedContext.currentPresentationData.with { $0.theme.overallDarkAppearance }
        return GGMusicAppearance.current.accent(dark: self.isFullPlayer || dark)
    }
    private var currentTrack: GGMusicTrack? {
        return (self.session.playerState?.item as? GGMusicPlaybackItem)?.track
    }
    var query = "" {
        didSet { self.queryWords = Self.searchWords(self.query) }
    }
    private var queryWords: [String] = []
    var allowsPlayer: Bool { return true }
    fileprivate var playerArtwork: UIView? { return nil }
    fileprivate var isFullPlayer: Bool { return false }
    /// A wide window on a Mac: more playlists in a row, a header beside the cover, and a player along the bottom that has
    /// everything at hand, instead of a full one that opens with every tap.
    var usesDesktopLayout: Bool {
        guard isRunningOnMac, let layout = self.layout else { return false }
        return layout.metrics.widthClass == .regular
    }
    /// The player along the bottom has a progress bar and the tools of the full one.
    private var showsWideBar: Bool { return !self.isFullPlayer && self.usesDesktopLayout && self.panel.bounds.width >= 660 }
    /// The row a just-opened player shows before playback reports its own item.
    fileprivate var fallbackTrack: GGMusicTrack? { return nil }
    fileprivate var usesLibraryLayout: Bool { return false }
    fileprivate var playbackPlaylistID: String? { return nil }
    fileprivate var showsSearchField: Bool { return !self.isFullPlayer }
    fileprivate var searchPlaceholder: String { return GGStrings.Music.search }
    var screenTitle: String { return GGStrings.Music.title }

    init(session: GGMusicSession, tableStyle: UITableView.Style = .insetGrouped) {
        self.session = session
        self.table = UITableView(frame: .zero, style: tableStyle)
        let data = session.context.sharedContext.currentPresentationData.with { $0 }
        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationData: data))
        self._hasGlassStyle = true
        if isRunningOnMac { self.ggSplitGroup = Self.splitGroup }
        self.statusBar.statusBarStyle = data.theme.rootController.statusBarStyle.style
        self.subscriptions.add((session.failures.signal() |> deliverOnMainQueue).start(next: { [weak self] failure in self?.songFailed(failure) }))
        self.subscriptions.add((session.changes |> deliverOnMainQueue).start(next: { [weak self] _ in self?.refreshSession() }))
        self.subscriptions.add((combineLatest(session.context.sharedContext.presentationData, GGLocalization.shared.languageCodeSignal)
        |> distinctUntilChanged(isEqual: { lhs, rhs in lhs.0.theme === rhs.0.theme && lhs.0.strings === rhs.0.strings && lhs.1 == rhs.1 })
        |> deliverOnMainQueue).start(next: { [weak self] _, _ in self?.requestAppearanceRefresh() }))
        self.subscriptions.add((GGAppearanceSnapshot.signal
        |> distinctUntilChanged(isEqual: { lhs, rhs in
            lhs.flashVariant == rhs.flashVariant && lhs.flashAnimations == rhs.flashAnimations
                && lhs.stormIntensity == rhs.stormIntensity && lhs.showsStormCity == rhs.showsStormCity && lhs.isLivingStorm == rhs.isLivingStorm
        })
        |> deliverOnMainQueue).start(next: { [weak self] _ in self?.requestAppearanceRefresh() }))
        self.subscriptions.add((combineLatest(GGMusicAppearance.style.signal, GGMusicAppearance.followsFlash.signal, GGMusicAppearance.layoutMode.signal)
        |> deliverOnMainQueue).start(next: { [weak self] _, _, _ in self?.requestAppearanceRefresh() }))
    }

    required init(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadDisplayNode() {
        let node = GGMusicScreenNode()
        node.visibilityChanged = { [weak self] visible in self?.setVisible(visible) }
        self.displayNode = node
        self.displayNodeDidLoad()
        self.table.dataSource = self
        self.table.delegate = self
        self.playNextSwipe.delegate = self
        self.playNextSwipe.maximumNumberOfTouches = 1
        self.table.addGestureRecognizer(self.playNextSwipe)
        self.table.panGestureRecognizer.require(toFail: self.playNextSwipe)
        self.table.rowHeight = UITableView.automaticDimension
        self.table.estimatedRowHeight = 64.0
        self.table.keyboardDismissMode = .onDrag
        self.table.contentInsetAdjustmentBehavior = .never
        self.table.sectionHeaderTopPadding = 0
        if self.showsSearchField {
            self.table.contentInset.top = Self.searchHeight
            self.table.verticalScrollIndicatorInsets.top = Self.searchHeight
            self.table.contentOffset.y = -Self.searchHeight
        }
        self.table.register(GGMusicPlaylistGridCell.self, forCellReuseIdentifier: "grid")
        self.table.register(GGMusicPlaylistHeroCell.self, forCellReuseIdentifier: "hero")
        self.table.register(GGMusicActionsCell.self, forCellReuseIdentifier: "actions")
        self.table.register(GGMusicTrackCell.self, forCellReuseIdentifier: "track-artwork")
        self.search.delegate = self
        self.search.searchBarStyle = .minimal
        self.playerTitle.font = self.isFullPlayer
            ? UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 24, weight: .semibold))
            : .preferredFont(forTextStyle: .footnote)
        self.playerTitle.adjustsFontForContentSizeCategory = true
        self.playerTitle.lineBreakMode = .byTruncatingTail
        self.playerArtist.font = .preferredFont(forTextStyle: self.isFullPlayer ? .subheadline : .caption1)
        self.playerArtist.adjustsFontForContentSizeCategory = true
        self.playerArtist.lineBreakMode = .byTruncatingTail
        self.miniArtwork.contentMode = .scaleAspectFill
        self.miniArtwork.clipsToBounds = true
        self.miniArtwork.image = UIImage(systemName: "music.note")
        self.miniArtwork.isHidden = self.isFullPlayer
        for label in [self.elapsed, self.remaining] {
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            label.isHidden = !self.isFullPlayer
        }
        self.remaining.textAlignment = .right
        self.openPlayerButton.addTarget(self, action: #selector(self.openNowPlaying), for: .touchUpInside)
        self.seek.moved = { [weak self] isFinal in
            guard let self else { return }
            if isFinal { self.seekChanged() }
            self.updateTimes()
        }
        self.seek.released = { [weak self] in self?.updatePlayer() }
        let toolSize = UIImage.SymbolConfiguration(pointSize: 22, weight: .medium)
        self.lyricsButton.setImage(UIImage(systemName: "quote.bubble", withConfiguration: toolSize), for: .normal)
        self.lyricsButton.addTarget(self, action: #selector(self.showCurrentLyrics), for: .touchUpInside)
        self.equalizerButton.setImage(UIImage(systemName: "slider.horizontal.3", withConfiguration: toolSize), for: .normal)
        self.equalizerButton.addTarget(self, action: #selector(self.chooseEqualizer), for: .touchUpInside)
        self.controls.axis = .horizontal
        self.controls.distribution = .fillEqually
        let skipGlyphs = UIImage.SymbolConfiguration(pointSize: self.isFullPlayer ? 24 : 17, weight: .semibold)
        for (index, image) in ["backward.fill", "play.fill", "forward.fill"].enumerated() {
            let button = GGMusicControlButton(frame: .zero)
            button.tag = index
            let configuration = index == 0 || index == 2 ? skipGlyphs : nil
            button.setImage(UIImage(systemName: image, withConfiguration: configuration), for: .normal)
            button.addTarget(self, action: #selector(self.playerAction(_:)), for: .touchUpInside)
            self.buttons.append(button)
        }
        let orderGlyphs = UIImage.SymbolConfiguration(pointSize: self.isFullPlayer ? 19 : 15, weight: .semibold)
        self.shuffleButton.setImage(UIImage(systemName: "shuffle", withConfiguration: orderGlyphs), for: .normal)
        self.shuffleButton.addTarget(self, action: #selector(self.toggleShuffle), for: .touchUpInside)
        self.repeatButton.setImage(UIImage(systemName: "repeat", withConfiguration: orderGlyphs), for: .normal)
        self.repeatButton.setPreferredSymbolConfiguration(orderGlyphs, forImageIn: .normal)
        self.repeatButton.addTarget(self, action: #selector(self.toggleRepeat), for: .touchUpInside)
        for button in [self.shuffleButton] + self.buttons + [self.repeatButton] {
            self.controls.addArrangedSubview(button)
        }
        self.playbackTools.distribution = .fillEqually
        self.playbackTools.alignment = .fill
        self.displayNode.view.addSubview(self.storm)
        self.shade.isUserInteractionEnabled = false
        self.displayNode.view.addSubview(self.shade)
        self.displayNode.view.layer.addSublayer(self.headerGlow)
        self.displayNode.view.addSubview(self.table)
        self.displayNode.view.addSubview(self.search)
        self.search.isHidden = !self.showsSearchField
        if let artwork = self.playerArtwork {
            let scroll = self.nowPlayingScroll
            scroll.contentInsetAdjustmentBehavior = .never
            scroll.delaysContentTouches = false
            scroll.showsVerticalScrollIndicator = false
            self.displayNode.view.layer.insertSublayer(self.playerSurface, above: self.shade.layer)
            self.displayNode.view.addSubview(scroll)
            scroll.addSubview(artwork)
            scroll.addSubview(self.panel)
            self.playerHeaderShade.colors = [UIColor.black.withAlphaComponent(0.62).cgColor,
                                             UIColor.black.withAlphaComponent(0.25).cgColor, UIColor.clear.cgColor]
            self.playerHeaderShade.locations = [0, 0.56, 1]
            self.displayNode.view.layer.addSublayer(self.playerHeaderShade)
            self.table.isHidden = true
            self.queueButton.setImage(UIImage(systemName: "list.bullet", withConfiguration: toolSize), for: .normal)
            self.queueButton.addTarget(self, action: #selector(self.openQueue), for: .touchUpInside)
            for button in [self.lyricsButton, self.equalizerButton, self.routePicker, self.queueButton] as [UIView] {
                self.playbackTools.addArrangedSubview(button)
            }
            self.playerMenu.setImage(UIImage(systemName: "ellipsis", withConfiguration: toolSize), for: .normal)
            self.playerMenu.addTarget(self, action: #selector(self.openPlayerMenu), for: .touchUpInside)
            for icon in [self.volumeLow, self.volumeHigh] {
                icon.contentMode = .scaleAspectFit
                icon.isAccessibilityElement = false
                self.panel.addSubview(icon)
            }
            self.panel.addSubview(self.volumeView)
            // The system slider only follows its own thumb; the scrubber covers
            // it so a touch anywhere on the track moves the level relatively.
            self.volumeScrubber.frame = self.volumeView.frame
            self.panel.addSubview(self.volumeScrubber)
            self.volumeView.disablesInteractiveTransitionGestureRecognizerNow = { true }
            self.volumeView.disablesInteractiveModalDismiss = true
            self.volumeScrubber.disablesInteractiveTransitionGestureRecognizerNow = { true }
            self.volumeScrubber.disablesInteractiveModalDismiss = true
            self.panel.addSubview(self.playerMenu)
        } else {
            self.displayNode.view.addSubview(self.panel)
        }
        self.seek.disablesInteractiveTransitionGestureRecognizerNow = { true }
        self.seek.disablesInteractiveModalDismiss = true
        self.panel.addSubview(self.playerTitle)
        self.panel.addSubview(self.playerArtist)
        self.panel.addSubview(self.miniArtwork)
        self.panel.addSubview(self.elapsed)
        self.panel.addSubview(self.remaining)
        self.panel.addSubview(self.rhythm)
        if !self.isFullPlayer { self.panel.addSubview(self.openPlayerButton) }
        self.panel.addSubview(self.seek)
        self.panel.addSubview(self.playbackTools)
        self.seek.isHidden = !self.isFullPlayer
        self.rhythm.isHidden = !self.isFullPlayer
        self.buttons[0].isHidden = false
        self.panel.addSubview(self.controls)
        if !self.isFullPlayer {
            self.panel.insertSubview(self.barSurface, at: 0)
            self.barTools.distribution = .fillEqually
            self.barTools.isHidden = true
            for (symbol, action, label) in [("quote.bubble", #selector(self.showCurrentLyrics), GGStrings.Music.lyrics),
                                            ("slider.horizontal.3", #selector(self.chooseEqualizer), GGStrings.Voice.Eq.header),
                                            ("list.bullet", #selector(self.openQueue), GGStrings.Music.queue),
                                            ("arrow.up.left.and.arrow.down.right", #selector(self.openNowPlaying), GGStrings.Music.nowPlaying)] {
                let button = GGMusicControlButton(frame: .zero)
                button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)), for: .normal)
                button.accessibilityLabel = label
                button.addTarget(self, action: action, for: .touchUpInside)
                self.barTools.addArrangedSubview(button)
            }
            self.panel.addSubview(self.barTools)
        }
        self.refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        self.setVisible(true)
        self.session.prepareOfflineArtwork()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        self.setVisible(false)
    }

    private func setVisible(_ visible: Bool) {
        guard self.isVisible != visible, self.isNodeLoaded else { return }
        self.isVisible = visible
        let theme = self.session.context.sharedContext.currentPresentationData.with { $0.theme }
        self.updateStorm(dark: theme.overallDarkAppearance, style: GGMusicAppearance.current)
        if visible {
            if self.needsAppearanceRefresh || self.appliedRowsRevision != self.session.rowsRevision {
                self.refresh()
            } else {
                self.refreshSession()
            }
        } else {
            self.rhythm.stop()
        }
    }

    private func requestAppearanceRefresh() {
        self.needsAppearanceRefresh = true
        guard self.isVisible, !self.refreshScheduled else { return }
        self.refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            if self.isVisible, self.needsAppearanceRefresh { self.refresh() }
        }
    }

    @discardableResult
    private func updateStorm(dark: Bool, style: GGMusicThemeStyle) -> GGFlashThemeVariant {
        let appearance = GGAppearanceSnapshot.current
        let variant: GGFlashThemeVariant
        if GGMusicAppearance.followsFlash.value {
            variant = appearance.flashVariant == .off ? style.flashVariant : appearance.flashVariant
        } else {
            variant = style.flashVariant
        }
        self.storm.configure(active: dark && !self.isFullPlayer && variant != .off,
                             animate: self.isVisible && appearance.flashAnimations,
                             variant: variant, lightningFraction: appearance.stormIntensity / 100.0,
                             showsCity: appearance.showsStormCity, isLiving: appearance.isLivingStorm)
        return dark ? variant : .off
    }

    fileprivate func makeSections() -> [GGMusicSection] { return [] }
    fileprivate func select(_ row: GGMusicRow) {}
    fileprivate func playlistControl(_ action: String) {}
    fileprivate func trackOptions(_ track: GGMusicTrack) {}
    fileprivate func recordingOptions(_ songID: String, _ option: GGMusicTrack) {}
    fileprivate func recordingActivity(_ songID: String, _ option: GGMusicTrack) -> GGMusicSession.Activity { return .none }
    fileprivate func playlistMenu(_ playlist: GGMusicPlaylist) -> UIMenu? { return nil }
    fileprivate func songMenu(_ track: GGMusicTrack) -> UIMenu? { return nil }

    fileprivate static func menu(_ title: String, _ options: [GGMusicOption]) -> UIMenu {
        return UIMenu(title: title, children: options.map { option in
            var attributes: UIMenuElement.Attributes = option.destructive ? .destructive : []
            if !option.enabled { attributes.insert(.disabled) }
            return UIAction(title: option.title, image: UIImage(systemName: option.icon), attributes: attributes) { _ in option.action() }
        })
    }
    fileprivate func layoutEmptyState(in frame: CGRect) {}
    fileprivate func updatePlaybackArtwork() {}

    private static func searchWords(_ text: String) -> [String] {
        return text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// Every typed word, in any order: "queen show" finds "The Show Must Go On" by Queen.
    func matches(_ text: String) -> Bool {
        guard !self.queryWords.isEmpty else { return true }
        let text = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return self.queryWords.allSatisfy { text.contains($0) }
    }

    /// Shows or hides the search field of a screen whose `showsSearchField` changes while it is open.
    fileprivate func searchFieldVisibilityChanged() {
        guard self.isNodeLoaded else { return }
        let visible = self.showsSearchField
        let inset = visible ? Self.searchHeight : 0
        self.search.isHidden = !visible
        self.table.contentInset.top = inset
        self.table.verticalScrollIndicatorInsets.top = inset
        if !visible {
            self.search.text = nil
            self.search.resignFirstResponder()
            self.query = ""
        }
        self.refresh()
        self.table.layoutIfNeeded()
        self.table.contentOffset.y = -inset
        if visible { self.search.becomeFirstResponder() }
    }

    /// Read once per refresh: a card must not look up its songs' files again whenever it scrolls into view.
    fileprivate func missingSongs(_ playlist: GGMusicPlaylist) -> [GGMusicTrack] {
        if let known = self.missingSongs[playlist.id] { return known }
        let result = playlist.tracks.filter { !GGMusicLibrary.isOffline($0, context: self.session.context) }
        self.missingSongs[playlist.id] = result
        return result
    }

    private func isDownloaded(_ playlist: GGMusicPlaylist) -> Bool { return !playlist.tracks.isEmpty && self.missingSongs(playlist).isEmpty }

    /// Of a playlist that is on the device but for some songs, how many of them are. Nil when it is there whole, or hardly begun.
    fileprivate func downloadedText(_ playlist: GGMusicPlaylist) -> String? {
        let missing = self.missingSongs(playlist).count, total = playlist.tracks.count
        guard missing > 0, missing * 2 <= total else { return nil }
        return GGStrings.Music.downloadedSongs(done: String(total - missing), total: String(total))
    }

    func refresh() {
        self.title = self.screenTitle
        guard self.isNodeLoaded else { return }
        self.missingSongs.removeAll()
        self.needsAppearanceRefresh = false
        let data = self.session.context.sharedContext.currentPresentationData.with { $0 }
        self.appliedRowsRevision = self.session.rowsRevision
        let dark = data.theme.overallDarkAppearance
        let style = GGMusicAppearance.current
        let variant = self.updateStorm(dark: dark, style: style)
        self.displayNode.backgroundColor = GGFlashStormView.fallbackColor(for: variant)
            ?? (self.usesLibraryLayout || self.isFullPlayer ? (dark ? .black : data.theme.list.plainBackgroundColor) : data.theme.list.blocksBackgroundColor)
        self.storm.alpha = self.hasPlayerHeaderGlow ? 0.49 : 0.80
        self.shade.backgroundColor = dark && self.usesLibraryLayout ? UIColor.black.withAlphaComponent(self.hasPlayerHeaderGlow ? 0.22 : 0.46) : .clear
        let accent = self.musicAccent
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.headerGlow.isHidden = !dark || !self.hasPlayerHeaderGlow
        self.headerGlow.colors = [style.playerBackground(dark: dark).withAlphaComponent(variant == .off ? 0.57 : 0.78).cgColor, UIColor.clear.cgColor]
        CATransaction.commit()
        self.table.backgroundColor = .clear
        self.table.separatorColor = data.theme.list.itemBlocksSeparatorColor
        self.table.tintColor = accent
        self.table.separatorStyle = .none
        self.search.tintColor = dark ? .white : accent
        self.search.placeholder = self.searchPlaceholder
        if self.usesLibraryLayout {
            let field = self.search.searchTextField
            field.backgroundColor = dark ? style.playerBackground(dark: true).withAlphaComponent(0.82) : data.theme.list.itemBlocksBackgroundColor
            field.textColor = data.theme.list.itemPrimaryTextColor
            field.attributedPlaceholder = NSAttributedString(string: self.searchPlaceholder, attributes: [.foregroundColor: data.theme.list.itemSecondaryTextColor])
            field.layer.cornerRadius = 17
            field.clipsToBounds = true
        }
        self.updateBarSurface(dark: dark, style: style)
        self.panel.tintColor = accent
        let foreground = self.isFullPlayer ? UIColor.white : data.theme.list.itemPrimaryTextColor
        let secondary = self.isFullPlayer ? foreground.withAlphaComponent(0.73) : data.theme.list.itemSecondaryTextColor
        self.playerTitle.textColor = foreground
        self.playerArtist.textColor = secondary
        self.elapsed.textColor = secondary
        self.remaining.textColor = secondary
        self.miniArtwork.backgroundColor = data.theme.list.itemBlocksBackgroundColor
        if !self.isFullPlayer {
            self.barTools.tintColor = secondary
            self.seek.update(foreground: foreground, played: accent, rest: foreground.withAlphaComponent(0.16))
            self.seek.accessibilityLabel = GGStrings.Music.seek
        }
        self.miniArtwork.layer.cornerRadius = max(6, style.artworkRadius / 2)
        self.miniArtwork.layer.cornerCurve = .continuous
        if self.isFullPlayer {
            self.nowPlayingScroll.overrideUserInterfaceStyle = .dark
            self.updateNowPlayingSurface(style: style, animated: false)
            self.panel.tintColor = foreground
            self.playbackTools.tintColor = secondary
            self.playerMenu.tintColor = secondary
            self.seek.update(foreground: foreground, played: foreground.mixedWith(accent, alpha: 0.52), rest: foreground.withAlphaComponent(0.22))
            self.volumeView.setVolumeThumbImage(Self.sliderThumb(color: foreground, diameter: 8), for: .normal)
            self.volumeView.tintColor = foreground
            self.volumeLow.tintColor = secondary
            self.volumeHigh.tintColor = secondary
            self.routePicker.tintColor = secondary
            self.routePicker.activeTintColor = accent
            self.seek.accessibilityLabel = GGStrings.Music.seek
            self.lyricsButton.accessibilityLabel = GGStrings.Music.lyrics
            self.equalizerButton.accessibilityLabel = GGStrings.Voice.Eq.header
            self.queueButton.accessibilityLabel = GGStrings.Music.queue
            self.playerMenu.accessibilityLabel = GGStrings.Music.actions
        }
        let sections = self.usesDesktopLayout ? self.makeSections().map(Self.joiningActions) : self.makeSections()
        let appearanceChanged = self.appliedTheme !== data.theme || self.appliedStrings !== data.strings || self.appliedStyle != style
        let languageCode = GGLocalization.shared.languageCode
        if appearanceChanged {
            self.updateNavigationAppearance(data)
        }
        if !appearanceChanged, self.appliedLanguageCode == languageCode, self.sections != sections, self.keepsRows, self.updateRows(to: sections) {
            // Nothing under the finger has moved.
        } else if appearanceChanged || self.appliedLanguageCode != languageCode || self.sections != sections {
            self.sections = sections
            self.appliedTheme = data.theme
            self.appliedStrings = data.strings
            self.appliedStyle = style
            self.appliedLanguageCode = languageCode
            // A reload can land mid-gesture; the state must not keep pointing
            // at a cell that the table is about to recycle for another row.
            self.clearPlayNextSwipe()
            self.table.reloadData()
        }
        self.updateActivity()
        self.updatePlayer()
        if let layout = self.layout { self.layoutContent(layout) }
    }

    private static func joiningActions(_ section: GGMusicSection) -> GGMusicSection {
        var rows: [GGMusicRow] = []
        for row in section.rows {
            guard case .action = row else {
                rows.append(row)
                continue
            }
            if case let .actions(previous)? = rows.last {
                rows[rows.count - 1] = .actions(previous + [row])
            } else {
                rows.append(.actions([row]))
            }
        }
        return GGMusicSection(title: section.title, footer: section.footer, rows: rows)
    }

    /// The bar takes on the cover's color, as the full player does.
    private func updateBarSurface(dark: Bool, style: GGMusicThemeStyle, animated: Bool = false) {
        guard !self.isFullPlayer else { return }
        self.barSurface.update(cover: self.barColor, base: style.playerBackground(dark: dark), accent: style.accent(dark: dark), dark: dark,
                               radius: style.playerCornerRadius, animated: animated)
    }

    private func setBarCover(_ image: UIImage?) {
        let color = image?.cgImage.map { averageColor(from: UIImage(cgImage: $0)) }
        guard self.barColor != color else { return }
        self.barColor = color
        let dark = self.session.context.sharedContext.currentPresentationData.with { $0.theme.overallDarkAppearance }
        self.updateBarSurface(dark: dark, style: GGMusicAppearance.current, animated: true)
    }

    /// A list that is being chosen from while it still grows: a new song is added and a mark is moved without a reload, which
    /// would take the row away from under a finger.
    fileprivate var keepsRows: Bool { return false }

    private func updateRows(to sections: [GGMusicSection]) -> Bool {
        func isSame(_ lhs: GGMusicSection, _ rhs: GGMusicSection) -> Bool {
            guard lhs.title == rhs.title, lhs.rows.count == rhs.rows.count else { return false }
            return zip(lhs.rows, rhs.rows).allSatisfy { lhs, rhs in
                if case let .recording(lhsID, lhsTrack, _) = lhs, case let .recording(rhsID, rhsTrack, _) = rhs { return lhsID == rhsID && lhsTrack.id == rhsTrack.id }
                return lhs == rhs
            }
        }
        let old = self.sections
        guard sections.count >= old.count, self.table.window != nil else { return false }
        let head = zip(old, sections).prefix(while: { isSame($0, $1) }).count
        let tail = zip(old.dropFirst(head).reversed(), sections.dropFirst(head).reversed()).prefix(while: { isSame($0, $1) }).count
        guard head + tail == old.count else { return false }
        self.sections = sections
        let added = IndexSet(integersIn: head ..< sections.count - tail)
        UIView.performWithoutAnimation {
            self.table.performBatchUpdates {
                if !added.isEmpty { self.table.insertSections(added, with: .none) }
            }
        }
        var isResized = false
        for index in sections.indices where !added.contains(index) {
            guard let footer = self.table.footerView(forSection: index),
                  (footer.contentConfiguration as? UIListContentConfiguration)?.text != sections[index].footer else { continue }
            self.tableView(self.table, willDisplayFooterView: footer, forSection: index)
            isResized = true
        }
        if isResized { UIView.performWithoutAnimation { self.table.performBatchUpdates(nil) } }
        for path in self.table.indexPathsForVisibleRows ?? [] {
            guard case let .recording(_, _, isChosen)? = self.row(at: path), let cell = self.table.cellForRow(at: path) else { continue }
            cell.accessoryType = isChosen ? .checkmark : .none
            if isChosen { cell.accessibilityTraits.insert(.selected) } else { cell.accessibilityTraits.remove(.selected) }
        }
        return true
    }

    fileprivate func updateActivity() {
        for path in self.table.indexPathsForVisibleRows ?? [] {
            if let cell = self.table.cellForRow(at: path) as? GGMusicPlaylistGridCell, case let .playlistGrid(playlists, _)? = self.row(at: path) {
                for (card, playlist) in zip(cell.cards, playlists) {
                    card.mark(isPlaying: playlist.id == self.session.playlistId, tint: self.musicAccent)
                }
            }
            guard let cell = self.table.cellForRow(at: path) as? GGMusicTrackCell else { continue }
            switch self.row(at: path) {
            case let .track(track, _)?:
                let activity = self.session.activity(of: track)
                cell.duration.text = self.durationText(track)
                cell.show(activity, accent: self.musicAccent, isPlayButton: false)
                self.markCurrent(cell, activity != .none)
            case let .recording(songID, track, _)?:
                let activity = self.recordingActivity(songID, track)
                cell.show(activity, accent: self.musicAccent, isPlayButton: true)
                self.markCurrent(cell, activity != .none)
            case let .playlist(playlist)?:
                cell.show(playlist.id == self.session.playlistId ? self.session.activity : .none, accent: self.musicAccent, isPlayButton: false)
                self.applySurface(to: cell, isCurrent: playlist.id == self.session.playlistId)
            default: break
            }
        }
    }

    private func updateNavigationAppearance(_ data: PresentationData) {
        self.setStatusBarStyle(self.isFullPlayer || data.theme.overallDarkAppearance ? .White : data.theme.rootController.statusBarStyle.style, animated: false)
        let base = NavigationBarPresentationData(presentationData: data, hideBackground: true, hideBadge: true)
        let style = GGMusicAppearance.current
        guard self.isFullPlayer || base.theme.overallDarkAppearance else {
            self.setNavigationBarPresentationData(base, animated: false)
            return
        }
        let surface = style.playerBackground(dark: true)
        let theme = NavigationBarTheme(overallDarkAppearance: true, buttonColor: .white, disabledButtonColor: UIColor.white.withAlphaComponent(0.45),
                                       primaryTextColor: .white, badgeBackgroundColor: .clear, badgeTextColor: .clear, edgeEffectColor: .clear,
                                       accentButtonColor: style.flashVariant.palette.map { UIColor(rgb: $0.action) } ?? style.accent(dark: true),
                                       accentDisabledButtonColor: base.theme.accentDisabledButtonColor,
                                       accentForegroundColor: .white, glassStyle: base.theme.glassStyle,
                                       glassTintColor: surface.withAlphaComponent(0.66))
        self.setNavigationBarPresentationData(NavigationBarPresentationData(theme: theme, strings: base.strings), animated: false)
    }

    fileprivate func applyBarIcons(left: String? = nil, right: [String]) {
        guard let items = self.navigationItem.rightBarButtonItems, items.count == right.count else { return }
        // White on the dark themes like every other button of the bar; there the accent made them yellow or red.
        let theme = self.session.context.sharedContext.currentPresentationData.with { $0.theme }
        let color = theme.overallDarkAppearance ? UIColor.white : theme.rootController.navigationBar.primaryTextColor
        let symbols = [left ?? ""] + right
        guard self.appliedBarIcons?.color != color || self.appliedBarIcons?.symbols != symbols else { return }
        self.appliedBarIcons = (color, symbols)
        let config = UIImage.SymbolConfiguration(pointSize: 20, weight: .medium)
        func icon(_ name: String) -> UIImage? {
            return UIImage(systemName: name, withConfiguration: config)?.withTintColor(color, renderingMode: .alwaysOriginal)
        }
        if let left {
            self.navigationItem.leftBarButtonItem?.image = icon(left)
        }
        for (item, symbol) in zip(items, right) { item.image = icon(symbol) }
        let data = self.session.context.sharedContext.currentPresentationData.with { $0 }
        self.updateNavigationAppearance(data)
    }

    private func refreshSession() {
        guard self.isNodeLoaded, self.isVisible else { return }
        if self.appliedRowsRevision != self.session.rowsRevision {
            self.refresh()
            return
        }
        let panelChanged = self.panel.isHidden == self.showsPlayer
        self.updateActivity()
        self.updatePlayer()
        if panelChanged, let layout = self.layout { self.layoutContent(layout) }
        self.sessionChanged()
    }

    /// Something has changed that moves no rows.
    fileprivate func sessionChanged() {}

    /// A count under the first rows goes on without a reload, which would take a song away from under a finger.
    fileprivate func updateFirstFooter(_ text: String) {
        guard let first = self.sections.first, first.footer != text else { return }
        func lines(_ text: String) -> Int { return text.isEmpty ? 0 : text.components(separatedBy: "\n").count }
        guard lines(first.footer) == lines(text) else {
            self.refresh()
            return
        }
        self.sections[0] = GGMusicSection(title: first.title, footer: text, rows: first.rows)
        if let footer = self.table.footerView(forSection: 0) { self.tableView(self.table, willDisplayFooterView: footer, forSection: 0) }
    }

    private var showsPlayer: Bool {
        guard self.allowsPlayer else { return false }
        return self.isFullPlayer || self.session.playerState != nil || self.session.queueState?.loading == true || self.session.queueState?.playedToEnd == true
    }

    fileprivate var hasPlayerHeaderGlow: Bool { return false }
    /// The headers name songs rather than groups.
    fileprivate var emphasizesHeaders: Bool { return false }

    /// The row the screen shows: a just-opened player shows the tapped row at
    /// once; once a different item starts, or the user moves through the queue,
    /// the playback state wins.
    fileprivate var displayedTrack: GGMusicTrack? {
        let state = self.session.playerState
        let queue = self.session.queueState
        let stateTrack = (state?.item as? GGMusicPlaybackItem)?.track ?? (queue?.item as? GGMusicPlaybackItem)?.track
        let fallbackTrack = self.fallbackTrack.flatMap { track -> GGMusicTrack? in
            let requested = self.session.requestedTrack
            return requested == nil || requested?.sourceKey == track.sourceKey ? track : nil
        }
        return fallbackTrack ?? stateTrack ?? self.session.requestedTrack
    }

    private func updatePlayer() {
        guard self.allowsPlayer else { return }
        let state = self.session.playerState
        let queue = self.session.queueState
        let track = self.displayedTrack
        // A song starts within a moment. Only a longer wait is worth a word.
        let isLoading = queue?.loading == true
        if !isLoading {
            self.loadingSince = nil
        } else if self.loadingSince == nil {
            self.loadingSince = CACurrentMediaTime()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in self?.updatePlayer() }
        }
        var note = ""
        if let since = self.loadingSince, CACurrentMediaTime() - since > 1.5 { note = GGStrings.Music.loading }
        else if queue?.playedToEnd == true && queue?.item == nil && self.session.failedTrackID == track?.id { note = GGStrings.Music.unavailable }
        self.playerTitle.text = track?.title
        self.playerArtist.text = [note, track?.performer ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        let current = state?.item as? GGMusicPlaybackItem
        if !self.isFullPlayer {
            let miniTrack = current?.track ?? self.displayedTrack
            let trackKey = miniTrack?.sourceKey
            let albumArtToken = current?.albumArt?.fullSizeResource.id.stringRepresentation ?? ""
            let requestKey = trackKey.map { "\($0)|\(current != nil ? 1 : 0)|\(albumArtToken)|\(miniTrack?.artworkURL ?? "")" }
            if self.miniArtworkRequestKey != requestKey {
                let changedTrack = self.miniArtworkTrackKey != trackKey
                self.miniArtworkTrackKey = trackKey
                self.miniArtworkRequestKey = requestKey
                if changedTrack {
                    self.miniArtwork.image = UIImage(systemName: "music.note")
                    self.miniArtwork.contentMode = .center
                    self.setBarCover(nil)
                }
                if let current {
                    self.miniArtworkRequest.set((ggMusicCover(context: self.session.context, item: current, thumbnail: true) |> deliverOnMainQueue).start(next: { [weak self] image in
                        guard let self, self.miniArtworkRequestKey == requestKey, let image else { return }
                        self.miniArtwork.image = image
                        self.miniArtwork.contentMode = .scaleAspectFill
                        self.setBarCover(image)
                        self.session.usePlaybackArtwork(image, for: current)
                    }))
                } else if let miniTrack {
                    self.miniArtworkRequest.set((GGMusicArtwork.image(miniTrack, context: self.session.context, thumbnail: true) |> deliverOnMainQueue).start(next: { [weak self] image in
                        guard let self, self.miniArtworkRequestKey == requestKey, let image else { return }
                        self.miniArtwork.image = image
                        self.miniArtwork.contentMode = .scaleAspectFill
                        self.setBarCover(image)
                    }))
                } else {
                    self.miniArtworkRequest.set(nil)
                }
            }
        }
        self.openPlayerButton.accessibilityLabel = GGStrings.Music.nowPlaying
        self.openPlayerButton.isEnabled = track != nil
        var playing = false
        if let state {
            switch state.status.status {
            case .playing: playing = true
            case let .buffering(_, whilePlaying, _, _): playing = whilePlaying
            case .paused: break
            }
        } else if isLoading {
            // The tap was heard: the button shows what is about to happen.
            playing = !self.session.holdsStart
        }
        let seekItemKey: String?
        if let state, let playlist = state.playlistId as? GGMusicPlaylistIdentity, let item = state.item as? GGMusicPlaybackItem {
            seekItemKey = "\(state.playerIndex)|\(playlist.value)|\(item.track.id)"
        } else {
            seekItemKey = nil
        }
        if self.seekItemKey != seekItemKey {
            self.seekItemKey = seekItemKey
            self.seekDuration = 0
            self.pendingSeek = nil
            self.seek.cancel()
        }
        if let duration = state?.status.duration, duration.isFinite, duration > 0 {
            self.seekDuration = duration
        } else if self.seekDuration <= 0, let track, track.duration > 0 {
            self.seekDuration = Double(track.duration)
        }
        // A second seek while the first is still under way keeps the first one's number.
        if let pending = self.pendingSeek, let status = state?.status,
           status.seekId != pending.previousSeekId || status.generationTimestamp >= pending.sentAt,
           abs(status.timestamp - pending.position) < 2.0 {
            self.pendingSeek = nil
        }
        self.seek.isEnabled = seekItemKey != nil && state != nil && self.seekDuration > 0
        if !self.seek.isScrubbing {
            self.seek.update(value: self.pendingSeek?.position ?? state?.status.timestamp ?? 0, duration: self.seekDuration)
        }
        self.lyricsButton.isEnabled = self.currentTrack?.performer.isEmpty == false
        self.equalizerButton.isEnabled = state != nil
        if self.isFullPlayer {
            self.queueButton.isEnabled = self.session.requestedTrack != nil
            self.playerMenu.isEnabled = state != nil
            self.updateTimes()
        } else {
            self.updateMiniProgress()
            self.updateTimes()
        }
        let labels = [GGStrings.Music.previous, playing ? GGStrings.Music.pause : GGStrings.Music.play, GGStrings.Music.next]
        let accent = self.musicAccent
        let theme = self.session.context.sharedContext.currentPresentationData.with { $0.theme }
        let dark = theme.overallDarkAppearance
        let foreground = self.isFullPlayer ? UIColor.white : theme.list.itemPrimaryTextColor
        self.rhythm.update(session: self.session, active: self.isFullPlayer && self.isVisible && self.showsPlayer, color: accent)
        for (index, button) in self.buttons.enumerated() {
            button.accessibilityLabel = labels[index]
            button.isEnabled = state != nil || isLoading
            button.tintColor = foreground
        }
        if self.buttons.count == 3 {
            self.buttons[0].isEnabled = state?.previousItem != nil || isLoading && queue?.previousItem != nil
            self.buttons[2].isEnabled = state?.nextItem != nil || isLoading && queue?.nextItem != nil
            let play = self.buttons[1]
            let colors = GGMusicAppearance.current.playButtonColors(dark: self.isFullPlayer || dark)
            let size: CGFloat = self.isFullPlayer ? 58 : self.showsWideBar ? 42 : 36
            if self.appliedPlayIcon?.playing != playing || self.appliedPlayIcon?.size != size || self.appliedPlayIcon?.fill != colors.fill {
                self.appliedPlayIcon = (playing, size, colors.fill)
                let circle = UIImage.SymbolConfiguration(pointSize: size, weight: .regular)
                    .applying(UIImage.SymbolConfiguration(paletteColors: [colors.foreground, colors.fill]))
                play.setImage(UIImage(systemName: playing ? "pause.circle.fill" : "play.circle.fill", withConfiguration: circle), for: .normal)
            }
        }
        let isShuffled = queue?.order == .random, looping = queue?.looping ?? .none
        self.shuffleButton.tintColor = isShuffled ? accent : foreground.withAlphaComponent(0.62)
        self.shuffleButton.accessibilityLabel = GGStrings.Music.shuffle
        self.shuffleButton.accessibilityValue = isShuffled ? GGStrings.Music.on : GGStrings.Music.off
        self.repeatButton.tintColor = looping == .none ? foreground.withAlphaComponent(0.62) : accent
        self.repeatButton.setImage(UIImage(systemName: looping == .item ? "repeat.1" : "repeat"), for: .normal)
        self.repeatButton.accessibilityLabel = GGStrings.Music.repeat
        self.repeatButton.accessibilityValue = looping == .item ? GGStrings.Music.repeatOne : looping == .all ? GGStrings.Music.repeatAll : GGStrings.Music.off
        for button in [self.shuffleButton, self.repeatButton] { button.isEnabled = queue?.item != nil }
        self.updatePlaybackArtwork()
    }

    private func updateMiniProgress() {
        self.barSurface.progress = self.showsWideBar || self.seekDuration <= 0 ? nil : CGFloat(self.seek.value / max(1, self.seekDuration))
    }

    @objc fileprivate func toggleShuffle() {
        guard let queue = self.session.queueState else { return }
        self.session.control(.setOrder(queue.order == .random ? .regular : .random))
    }

    @objc fileprivate func toggleRepeat() {
        guard let queue = self.session.queueState else { return }
        self.session.control(.setLooping(queue.looping == .none ? .all : queue.looping == .all ? .item : .none))
    }

    private func seekChanged() {
        guard self.seek.isEnabled, let status = self.session.playerState?.status else { return }
        let position = self.seek.value
        let id = UUID()
        self.pendingSeek = (id, status.seekId, position, CACurrentMediaTime())
        self.session.control(.seek(position))
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0) { [weak self] in
            guard let self, self.pendingSeek?.id == id else { return }
            self.pendingSeek = nil
            self.updatePlayer()
        }
    }

    private func updateTimes() {
        self.elapsed.text = Self.playerTime(self.seek.value)
        self.remaining.text = "−" + Self.playerTime(self.seek.duration - self.seek.value)
        self.seek.accessibilityValue = self.elapsed.text
    }

    private static func playerTime(_ value: Double) -> String {
        let seconds = value.isFinite ? Int(max(0, min(value, 604_800))) : 0
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private static func sliderThumb(color: UIColor, diameter: CGFloat) -> UIImage {
        return UIGraphicsImageRenderer(size: CGSize(width: diameter, height: diameter)).image { _ in
            color.setFill()
            UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: diameter, height: diameter)).fill()
        }
    }

    fileprivate func setNowPlayingCoverColor(_ color: UIColor?, animated: Bool) {
        guard self.coverColor != color else { return }
        self.coverColor = color
        self.updateNowPlayingSurface(style: GGMusicAppearance.current, animated: animated)
    }

    private func updateNowPlayingSurface(style: GGMusicThemeStyle, animated: Bool) {
        let base = style.playerBackground(dark: true)
        let shade = (self.coverColor ?? base).mixedWith(.black, alpha: 0.58)
        let middle = shade.mixedWith(base, alpha: 0.22)
        let bottom = shade.mixedWith(base, alpha: 0.42).mixedWith(.black, alpha: 0.35)
        let colors = [shade.cgColor, middle.cgColor, bottom.cgColor]
        let previous = self.playerSurface.presentation()?.colors ?? self.playerSurface.colors
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.playerSurface.colors = colors
        self.playerSurface.locations = [0, 0.61, 1]
        CATransaction.commit()
        if animated, let previous {
            let animation = CABasicAnimation(keyPath: "colors")
            animation.fromValue = previous
            animation.toValue = colors
            animation.duration = 0.35
            self.playerSurface.add(animation, forKey: "coverColors")
        } else {
            self.playerSurface.removeAnimation(forKey: "coverColors")
        }
    }

    @objc private func openPlayerMenu() {
        guard let state = self.session.playerState else { return }
        let speed = String(format: "%.2f×", state.status.baseRate)
        let timer = self.session.hasSleepTimer ? GGStrings.Music.on : GGStrings.Music.off
        self.presentOptions(title: GGStrings.Music.actions, options: [
            GGMusicOption(title: "\(GGStrings.Music.playbackSpeed) · \(speed)", icon: "speedometer") { [weak self] in self?.chooseRate() },
            GGMusicOption(title: "\(GGStrings.Music.sleepTimer) · \(timer)", icon: "moon") { [weak self] in self?.chooseSleepTimer() }
        ])
    }

    @objc private func openQueue() {
        if !self.closesPage(where: { $0 is GGMusicPlaybackQueueController }) { self.open(GGMusicPlaybackQueueController(session: self.session)) }
    }

    /// The buttons of a Mac's player bar close the page they have opened.
    private func closesPage(where isPage: (UIViewController) -> Bool) -> Bool {
        guard self.usesDesktopLayout, !self.isFullPlayer, let navigation = self.navigationController as? NavigationController,
              let last = navigation.viewControllers.last, isPage(last) else { return false }
        let _ = navigation.popViewController(animated: false)
        return true
    }

    @objc private func chooseSleepTimer() {
        let alert = UIAlertController(title: GGStrings.Music.sleepTimer, message: nil, preferredStyle: .actionSheet)
        for minutes in [15, 30, 45, 60] {
            alert.addAction(UIAlertAction(title: GGStrings.Music.playlistMinutes(minutes: minutes.formatted()), style: .default) { [weak self] _ in
                self?.session.setSleepTimer(minutes: minutes)
            })
        }
        if self.session.hasSleepTimer {
            alert.addAction(UIAlertAction(title: GGStrings.Music.off, style: .default) { [weak self] _ in
                self?.session.setSleepTimer(minutes: nil)
            })
        }
        alert.addAction(UIAlertAction(title: GGStrings.Music.cancel, style: .cancel))
        self.native(alert)
    }

    @objc private func chooseRate() {
        let alert = UIAlertController(title: GGStrings.Music.playbackSpeed, message: nil, preferredStyle: .actionSheet)
        let rates: [(String, Int32)] = [("0.85×", 850), ("1×", 1000), ("1.15×", 1150), ("1.25×", 1250)]
        for (title, rate) in rates {
            alert.addAction(UIAlertAction(title: title, style: .default, handler: { [weak self] _ in
                self?.session.control(.setBaseRate(.custom(rate)))
            }))
        }
        alert.addAction(UIAlertAction(title: GGStrings.Music.cancel, style: .cancel))
        self.native(alert)
    }

    @objc private func showCurrentLyrics() {
        if let track = self.currentTrack { self.openLyrics(track) }
    }

    @objc private func openNowPlaying() {
        guard let track = self.displayedTrack else { return }
        self.presentNowPlaying(self.currentTrack == nil ? track : nil)
    }

    /// The player is a modal sheet over the list, not a full-screen push: the
    /// list stays alive under it and is uncovered again as the sheet is pulled
    /// down.
    func presentNowPlaying(_ track: GGMusicTrack? = nil) {
        guard self.allowsPlayer, self.isVisible,
              let navigation = self.navigationController as? NavigationController,
              !navigation.viewControllers.contains(where: { $0 is GGMusicNowPlayingController }) else { return }
        self.view.endEditing(true)
        navigation.pushViewController(ggMakeMusicNowPlaying(session: self.session, displayTrack: track))
    }

    @objc private func chooseEqualizer() {
        let presets = [
            ("flat", GGStrings.Voice.Eq.presetFlat), ("bass", GGStrings.Voice.Eq.presetBass),
            ("club", GGStrings.Music.eqClub), ("vocal", GGStrings.Voice.Eq.presetVocal), ("night", GGStrings.Music.eqNight)
        ]
        let current = GGVoiceSettings.eqEnabled.value && GGVoiceSettings.eqAudio.value ? GGVoiceSettings.eqPreset.value : "flat"
        self.presentOptions(title: GGStrings.Voice.Eq.header, options: presets.map { value, title in
            GGMusicOption(title: title, icon: value == current ? "checkmark.circle.fill" : "waveform") {
                GGSettingsStore.shared.performBatchChanges {
                    if value != "flat" {
                        GGVoiceSettings.eqEnabled.set(true)
                        GGVoiceSettings.eqAudio.set(true)
                    }
                    GGVoiceSettings.eqPreset.set(value)
                }
            }
        })
    }

    func openLyrics(_ track: GGMusicTrack) {
        self.open(GGMusicLyricsController(session: self.session, track: track))
    }
    @objc private func playerAction(_ button: UIButton) {
        switch button.tag {
        case 0: self.session.control(.previous)
        case 1: self.session.togglePlayPause()
        case 2: self.session.control(.next)
        default: break
        }
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        let wasWide = self.usesDesktopLayout
        super.containerLayoutUpdated(layout, transition: transition)
        self.layout = layout
        self.layoutContent(layout)
        if self.usesDesktopLayout != wasWide, !self.isFullPlayer {
            self.refresh()
            self.table.reloadData()
        }
    }

    private func layoutContent(_ layout: ContainerViewLayout) {
        self.storm.frame = CGRect(origin: .zero, size: layout.size)
        self.shade.frame = self.storm.frame
        let top = self.navigationLayout(layout: layout).navigationFrame.maxY
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.headerGlow.frame = CGRect(x: 0, y: 0, width: layout.size.width, height: min(layout.size.height, top + 300))
        CATransaction.commit()
        let left = max(layout.safeInsets.left, layout.intrinsicInsets.left)
        let right = max(layout.safeInsets.right, layout.intrinsicInsets.right)
        let width = max(0, layout.size.width - left - right)
        let bottom = max(layout.insets(options: [.input]).bottom, layout.intrinsicInsets.bottom)
        if let artwork = self.playerArtwork {
            self.layoutNowPlaying(artwork, size: layout.size, navigationBottom: top, left: left, right: right,
                                  bottom: max(bottom, layout.safeInsets.bottom))
            return
        }
        let isWide = self.usesDesktopLayout && width >= 700
        let showsPanel = self.showsPlayer
        let panelHeight: CGFloat = showsPanel ? (isWide ? 88 : 62) : 0
        let panelMargin: CGFloat = isWide ? 16 : 8
        let panelWidth = max(0, width - panelMargin * 2)
        self.search.frame = CGRect(x: left + 6, y: top, width: max(0, width - 12), height: Self.searchHeight)
        self.panel.isHidden = !showsPanel
        let contentTop = top + (self.showsSearchField ? Self.searchHeight : 0)
        self.panel.frame = CGRect(x: left + panelMargin, y: max(contentTop, layout.size.height - bottom - panelHeight - (showsPanel ? panelMargin : 0)), width: panelWidth, height: panelHeight)
        self.barSurface.frame = self.panel.bounds
        self.table.frame = CGRect(x: left, y: top, width: width, height: max(0, self.panel.frame.minY - top - (showsPanel ? 6 : 0)))
        self.layoutEmptyState(in: CGRect(x: left, y: contentTop, width: width, height: max(0, self.panel.frame.minY - contentTop)))
        for view in [self.seek, self.elapsed, self.remaining, self.barTools, self.shuffleButton, self.repeatButton] as [UIView] { view.isHidden = !isWide }
        self.playerTitle.font = isWide ? .systemFont(ofSize: 16, weight: .semibold) : UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .semibold))
        self.playerArtist.font = isWide ? .systemFont(ofSize: 13) : .preferredFont(forTextStyle: .caption1)
        if isWide {
            let sideWidth = min(320, max(190, panelWidth * 0.26)), toolsWidth: CGFloat = 176
            self.miniArtwork.frame = CGRect(x: 12, y: 12, width: 64, height: 64)
            self.playerTitle.frame = CGRect(x: 90, y: 22, width: sideWidth - 78, height: 22)
            self.playerArtist.frame = CGRect(x: 90, y: 46, width: sideWidth - 78, height: 18)
            self.openPlayerButton.frame = CGRect(x: 0, y: 0, width: sideWidth + 12, height: panelHeight)
            self.barTools.frame = CGRect(x: panelWidth - toolsWidth - 12, y: (panelHeight - 44) / 2, width: toolsWidth, height: 44)
            let centerWidth = min(620, max(180, panelWidth - (sideWidth + 28) * 2)), centerX = (panelWidth - centerWidth) / 2
            self.controls.frame = CGRect(x: (panelWidth - 264) / 2, y: 7, width: 264, height: 48)
            self.elapsed.frame = CGRect(x: centerX, y: 58, width: 42, height: 18)
            self.remaining.frame = CGRect(x: centerX + centerWidth - 46, y: 58, width: 46, height: 18)
            self.seek.frame = CGRect(x: centerX + 48, y: 53, width: max(0, centerWidth - 100), height: 28)
        } else {
            let controlsWidth: CGFloat = 126, titleWidth = max(0, panelWidth - 66 - controlsWidth - 8)
            self.miniArtwork.frame = CGRect(x: 8, y: 8, width: 46, height: 46)
            self.playerTitle.frame = CGRect(x: 64, y: 11, width: titleWidth, height: 21)
            self.playerArtist.frame = CGRect(x: 64, y: 33, width: titleWidth, height: 17)
            // The mini player keeps the previous button too, beside play and next.
            self.openPlayerButton.frame = CGRect(x: 0, y: 0, width: max(0, panelWidth - controlsWidth - 4), height: panelHeight)
            self.controls.frame = CGRect(x: max(0, panelWidth - controlsWidth - 4), y: 7, width: controlsWidth, height: 48)
        }
        self.updateMiniProgress()
    }

    private func layoutNowPlaying(_ artwork: UIView, size: CGSize, navigationBottom: CGFloat, left: CGFloat, right: CGFloat, bottom: CGFloat) {
        let height = max(0, size.height - bottom)
        let isWide = isRunningOnMac && size.width >= 760 && size.width > height * 1.05
        let layout = isWide
            ? GGMusicNowPlayingLayout(wideWidth: size.width, height: height, navigationBottom: navigationBottom,
                                      titleLine: self.playerTitle.font.lineHeight, artistLine: self.playerArtist.font.lineHeight)
            : GGMusicNowPlayingLayout(width: size.width, height: height,
                                      navigationBottom: navigationBottom, safeLeft: left, safeRight: right,
                                      titleLine: self.playerTitle.font.lineHeight, artistLine: self.playerArtist.font.lineHeight)
        // A Mac has its own volume keys, and an app of this kind no slider for them.
        for view in [self.volumeView, self.volumeScrubber, self.volumeLow, self.volumeHigh, self.routePicker] as [UIView] { view.isHidden = isRunningOnMac }
        self.nowPlayingScroll.frame = CGRect(x: 0, y: 0, width: size.width, height: height)
        self.nowPlayingScroll.contentSize = CGSize(width: size.width, height: layout.contentHeight)
        self.nowPlayingScroll.isScrollEnabled = layout.contentHeight > height + 0.5
        artwork.frame = layout.artwork
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.playerSurface.frame = CGRect(origin: .zero, size: size)
        self.playerHeaderShade.frame = CGRect(x: 0, y: 0, width: size.width, height: min(size.height, navigationBottom + 44))
        self.artworkFade.frame = artwork.bounds
        self.artworkFade.locations = [0, NSNumber(value: layout.fadeStart), NSNumber(value: layout.fadeAtTitle), 1]
        artwork.layer.mask = isWide ? nil : self.artworkFade
        artwork.layer.cornerRadius = isWide ? 22 : 0
        // While there is no cover, its place is a card with a note.
        artwork.backgroundColor = isWide ? UIColor.white.withAlphaComponent(0.06) : .clear
        artwork.layer.cornerCurve = .continuous
        CATransaction.commit()
        self.panel.frame = layout.panel
        self.playerTitle.frame = layout.title
        self.playerArtist.frame = layout.artist
        self.playerMenu.frame = layout.menu
        self.rhythm.frame = layout.rhythm
        self.seek.frame = layout.seek
        self.elapsed.frame = layout.elapsed
        self.remaining.frame = layout.remaining
        self.controls.frame = layout.transport
        self.volumeView.frame = layout.volume
        self.volumeScrubber.frame = layout.volume
        self.volumeLow.frame = layout.volumeLow
        self.volumeHigh.frame = layout.volumeHigh
        self.playbackTools.frame = layout.tools
    }

    func numberOfSections(in tableView: UITableView) -> Int { return self.sections.count }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { return self.sections[section].rows.count }
    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { return self.sections[section].title }
    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? { return self.sections[section].footer }
    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        let text = self.sections[section].footer
        guard !text.isEmpty else { return UITableView.automaticDimension }
        // Measured as it is shown below: the table's own measure is for other margins and cuts the last lines off.
        let margins = Self.textMargins
        let size = CGSize(width: max(1, tableView.bounds.width - margins.leading - margins.trailing), height: .greatestFiniteMagnitude)
        let height = (text as NSString).boundingRect(with: size, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: Self.footerFont], context: nil).height
        return ceil(height) + margins.top + margins.bottom + 2
    }
    func tableView(_ tableView: UITableView, willDisplayHeaderView view: UIView, forSection section: Int) {
        guard !self.sections[section].title.isEmpty, let header = view as? UITableViewHeaderFooterView else { return }
        let colors = self.session.context.sharedContext.currentPresentationData.with { $0.theme.list }
        var content = header.defaultContentConfiguration()
        content.directionalLayoutMargins = Self.textMargins
        content.text = self.sections[section].title
        content.textProperties.transform = .none
        content.textProperties.color = self.emphasizesHeaders ? colors.itemPrimaryTextColor : colors.itemSecondaryTextColor
        header.contentConfiguration = content
    }
    func tableView(_ tableView: UITableView, willDisplayFooterView view: UIView, forSection section: Int) {
        guard let footer = view as? UITableViewHeaderFooterView else { return }
        let colors = self.session.context.sharedContext.currentPresentationData.with { $0.theme.list }
        var content = footer.defaultContentConfiguration()
        content.directionalLayoutMargins = Self.textMargins
        content.text = self.sections[section].footer
        content.textProperties.font = Self.footerFont
        content.textProperties.color = colors.itemSecondaryTextColor
        footer.contentConfiguration = content
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        // A row that was mid-swipe when the section reloads must not come back
        // shifted, and must not keep the reveal of the row it replaced.
        cell.contentView.layer.removeAllAnimations()
        cell.contentView.transform = .identity
        if let trackCell = cell as? GGMusicTrackCell {
            trackCell.swipeContainer.layer.removeAllAnimations()
            trackCell.swipeContainer.transform = .identity
        }
        for subview in cell.subviews where subview is GGMusicPlayNextReveal {
            subview.removeFromSuperview()
        }
        guard let row = self.row(at: indexPath) else {
            cell.disablesInteractiveTransitionGestureRecognizerNow = nil
            cell.interactiveTransitionGestureRecognizerTest = nil
            return
        }
        switch row {
        case .track, .queuedTrack:
            // A song goes to the queue; the screen's edge and the gap between two songs lead back.
            cell.disablesInteractiveTransitionGestureRecognizerNow = { [weak self] in self?.leadsBack != true }
            cell.interactiveTransitionGestureRecognizerTest = { [weak cell] point in
                return cell.map { !Self.isBackSwipeArea(point, in: $0.bounds.size) } ?? false
            }
        default:
            cell.disablesInteractiveTransitionGestureRecognizerNow = nil
            cell.interactiveTransitionGestureRecognizerTest = nil
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = self.sections[indexPath.section].rows[indexPath.row]
        if let styled = self.libraryCell(tableView, row: row, at: indexPath) { return styled }
        let cell = tableView.dequeueReusableCell(withIdentifier: "music") ?? UITableViewCell(style: .subtitle, reuseIdentifier: "music")
        let data = self.session.context.sharedContext.currentPresentationData.with { $0 }
        var content = UIListContentConfiguration.subtitleCell()
        content.textProperties.font = .preferredFont(forTextStyle: .body)
        content.secondaryTextProperties.font = .preferredFont(forTextStyle: .footnote)
        content.textProperties.numberOfLines = 2
        content.secondaryTextProperties.numberOfLines = 2
        content.textProperties.color = data.theme.list.itemPrimaryTextColor
        content.secondaryTextProperties.color = data.theme.list.itemSecondaryTextColor
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 24, bottom: 10, trailing: 24)
        cell.backgroundColor = .clear
        let dark = data.theme.overallDarkAppearance
        let style = GGMusicAppearance.current
        let palette = dark ? style.flashVariant.palette : nil
        var background = UIBackgroundConfiguration.clear()
        background.cornerRadius = 12
        background.backgroundInsets = NSDirectionalEdgeInsets(top: 3, leading: 12, bottom: 3, trailing: 12)
        var isMain = false
        if case let .action(id, _, enabled) = row { isMain = enabled && Self.mainActions.contains(id) }
        background.backgroundColor = isMain ? self.musicAction : dark ? (palette.map { UIColor(rgb: $0.raised, alpha: 0.86) } ?? style.playerBackground(dark: true).withAlphaComponent(0.88))
            : self.usesLibraryLayout ? data.theme.list.itemPrimaryTextColor.withAlphaComponent(0.05) : data.theme.list.itemBlocksBackgroundColor
        cell.backgroundConfiguration = background
        let selected = data.theme.list.itemHighlightedBackgroundColor
        cell.configurationUpdateHandler = { [background] cell, state in
            var configuration = background
            if state.isHighlighted || state.isSelected { configuration.backgroundColor = selected }
            cell.backgroundConfiguration = configuration
        }
        cell.accessoryType = .none
        cell.accessibilityHint = nil
        cell.accessibilityCustomActions = nil
        cell.selectionStyle = .default
        cell.accessibilityTraits = [.button]
        switch row {
        case let .action(_, title, enabled):
            content.text = title
            content.textProperties.color = isMain ? .white : enabled ? data.theme.list.itemPrimaryTextColor : data.theme.list.itemDisabledTextColor
            if !enabled { cell.accessibilityTraits.insert(.notEnabled) }
        case let .playlist(playlist):
            content.text = playlist.title
            content.secondaryText = GGStrings.Music.trackCount(count: playlist.tracks.count)
            cell.accessoryType = .disclosureIndicator
        case .actions, .track, .queuedTrack, .playlistGrid, .playlistHero, .recording:
            break
        }
        cell.contentConfiguration = content
        return cell
    }

    private func libraryCell(_ table: UITableView, row: GGMusicRow, at index: IndexPath) -> UITableViewCell? {
        let colors = self.session.context.sharedContext.currentPresentationData.with { $0.theme.list }
        let accent = self.musicAccent
        switch row {
        case let .actions(rows):
            let cell = table.dequeueReusableCell(withIdentifier: "actions", for: index) as! GGMusicActionsCell
            let actions = rows.map { row -> (title: String, isEnabled: Bool, isMain: Bool) in
                guard case let .action(id, title, isEnabled) = row else { return ("", false, false) }
                return (title, isEnabled, Self.mainActions.contains(id))
            }
            let foreground = colors.itemPrimaryTextColor
            cell.display(actions, fill: foreground.withAlphaComponent(0.1), mainFill: self.musicAction, foreground: foreground) { [weak self] index in
                self?.select(rows[index])
            }
            return cell
        case let .playlistGrid(playlists, columns):
            let cell = table.dequeueReusableCell(withIdentifier: "grid", for: index) as! GGMusicPlaylistGridCell
            cell.setColumns(columns)
            for (index, card) in cell.cards.enumerated() {
                let playlist = playlists.indices.contains(index) ? playlists[index] : nil
                card.alpha = playlist == nil ? 0 : 1
                card.isEnabled = playlist != nil
                card.accessibilityElementsHidden = playlist == nil
                card.open = nil
                card.makeMenu = nil
                guard let playlist else { continue }
                card.display(playlist, context: self.session.context, tint: accent, background: colors.itemBlocksBackgroundColor,
                             foreground: colors.itemPrimaryTextColor, secondary: colors.itemSecondaryTextColor,
                             isDownloaded: self.isDownloaded(playlist), downloaded: self.downloadedText(playlist), isPlaying: playlist.id == self.session.playlistId)
                card.open = { [weak self] in
                    self?.select(.playlist(playlist))
                }
                card.makeMenu = { [weak self] in self?.playlistMenu(playlist) }
            }
            return cell
        case let .playlistHero(playlist, canDownload):
            let cell = table.dequeueReusableCell(withIdentifier: "hero", for: index) as! GGMusicPlaylistHeroCell
            let dark = self.session.context.sharedContext.currentPresentationData.with { $0.theme.overallDarkAppearance }
            cell.applyAppearance(GGMusicAppearance.current, dark: dark, isWide: self.usesDesktopLayout && table.bounds.width >= 560)
            cell.cover.display(playlist.tracks, context: self.session.context, tint: accent, background: colors.itemBlocksBackgroundColor)
            cell.name.text = playlist.title
            cell.name.textColor = colors.itemPrimaryTextColor
            let service = playlist.tracks.first?.externalURL.flatMap(GGMusicServiceLink.init)?.service.rawValue
            let duration = playlist.tracks.reduce(0) { $0 + $1.duration }
            var detail = [GGStrings.Music.trackCount(count: playlist.tracks.count)]
            if let service { detail.insert(service, at: 0) }
            if duration >= 60 { detail.append(GGStrings.Music.playlistMinutes(minutes: String(duration / 60))) }
            cell.subtitle.text = detail.joined(separator: " · ") + (self.downloadedText(playlist).map { "\n" + $0 } ?? "")
            cell.subtitle.textColor = colors.itemSecondaryTextColor
            let buttons = [(cell.download, "download", GGStrings.Music.downloadSelected, canDownload),
                           (cell.play, "play", GGStrings.Music.play, !playlist.tracks.isEmpty),
                           (cell.shuffle, "shuffle", GGStrings.Music.shuffle, !playlist.tracks.isEmpty)]
            for (button, action, label, enabled) in buttons {
                button.accessibilityLabel = label
                button.isEnabled = enabled
                button.alpha = enabled ? 1 : 0.45
                button.addAction(UIAction(identifier: .init(action)) { [weak self] _ in self?.playlistControl(action) }, for: .touchUpInside)
            }
            return cell
        case let .playlist(playlist) where self.usesLibraryLayout:
            let cell = table.dequeueReusableCell(withIdentifier: "track-artwork", for: index) as! GGMusicTrackCell
            cell.backgroundColor = .clear
            self.applySurface(to: cell, isCurrent: playlist.id == self.session.playlistId)
            cell.cover.layer.cornerRadius = min(14, GGMusicAppearance.current.artworkRadius * 0.58)
            cell.cover.display(playlist.tracks, context: self.session.context, tint: accent, background: colors.itemBlocksBackgroundColor)
            cell.name.text = playlist.title
            cell.name.textColor = colors.itemPrimaryTextColor
            cell.show(playlist.id == self.session.playlistId ? self.session.activity : .none, accent: accent, isPlayButton: false)
            cell.subtitle.text = GGStrings.Music.trackCount(count: playlist.tracks.count)
            cell.subtitle.textColor = colors.itemSecondaryTextColor
            cell.duration.text = nil
            cell.more.isHidden = true
            cell.accessoryType = self.usesDesktopLayout ? .none : .disclosureIndicator
            cell.selectionStyle = .default
            cell.accessibilityTraits = .button
            return cell
        case let .track(track, selected):
            return self.trackCell(in: table, at: index, track: track, colors: colors, accent: accent, selected: selected, inQueue: false)
        case let .queuedTrack(track):
            return self.trackCell(in: table, at: index, track: track, colors: colors, accent: accent, selected: nil, inQueue: true)
        case let .recording(songID, track, selected):
            let cell = self.trackCell(in: table, at: index, track: track, colors: colors, accent: accent, selected: selected, inQueue: false)
            if let note = GGMusicCatalogue.note(track, locale: Locale(identifier: GGLocalization.shared.languageCode)) {
                cell.subtitle.text = [track.performer, note].filter { !$0.isEmpty }.joined(separator: " · ")
            }
            cell.more.isHidden = false
            cell.show(self.recordingActivity(songID, track), accent: accent, isPlayButton: true)
            self.markCurrent(cell, self.recordingActivity(songID, track) != .none)
            cell.more.accessibilityLabel = GGStrings.Music.listen
            cell.more.addAction(UIAction(identifier: .init("track-options")) { [weak self] _ in self?.recordingOptions(songID, track) }, for: .touchUpInside)
            return cell
        default:
            return nil
        }
    }

    private func applySurface(to cell: GGMusicTrackCell, isCurrent: Bool) {
        let dark = self.session.context.sharedContext.currentPresentationData.with { $0.theme.overallDarkAppearance }
        cell.applySurface(isCurrent ? self.musicAccent.withAlphaComponent(dark ? 0.17 : 0.10) : .clear,
                          pressed: UIColor(white: dark ? 1 : 0, alpha: dark ? 0.12 : 0.06))
    }

    private func trackCell(in table: UITableView, at index: IndexPath, track: GGMusicTrack, colors: PresentationThemeList,
                           accent: UIColor, selected: Bool?, inQueue: Bool) -> GGMusicTrackCell {
        let cell = table.dequeueReusableCell(withIdentifier: "track-artwork", for: index) as! GGMusicTrackCell
        cell.backgroundColor = .clear
        cell.cover.layer.cornerRadius = min(14, GGMusicAppearance.current.artworkRadius * 0.58)
        cell.cover.display([track], context: self.session.context, tint: accent, background: colors.itemBlocksBackgroundColor)
        cell.name.text = track.title
        cell.subtitle.text = track.performer
        cell.subtitle.textColor = colors.itemSecondaryTextColor
        cell.duration.text = self.durationText(track)
        cell.duration.textColor = colors.itemSecondaryTextColor
        cell.more.tintColor = colors.itemSecondaryTextColor
        cell.more.isHidden = selected != nil || inQueue
        cell.more.setImage(UIImage(systemName: "ellipsis"), for: .normal)
        cell.accessoryType = selected == true ? .checkmark : .none
        cell.selectionStyle = inQueue ? .none : .default
        cell.accessibilityTraits = inQueue ? .staticText : .button
        if selected == true { cell.accessibilityTraits.insert(.selected) }
        if !cell.more.isHidden {
            cell.more.accessibilityLabel = GGStrings.Music.actions
            cell.more.addAction(UIAction(identifier: .init("track-options")) { [weak self] _ in self?.trackOptions(track) }, for: .touchUpInside)
        }
        cell.show(inQueue ? .none : self.session.activity(of: track), accent: accent, isPlayButton: false)
        self.markCurrent(cell, !inQueue && self.session.activity(of: track) != .none)
        return cell
    }

    private func durationText(_ track: GGMusicTrack) -> String? {
        let seconds = self.session.duration(of: track)
        return seconds > 0 ? "\(seconds / 60):\(String(format: "%02d", seconds % 60))" : nil
    }

    /// The song that plays has the color of the theme.
    private func markCurrent(_ cell: GGMusicTrackCell, _ isCurrent: Bool) {
        let color = self.session.context.sharedContext.currentPresentationData.with { $0.theme.list.itemPrimaryTextColor }
        cell.name.textColor = isCurrent ? self.musicAccent : color
        self.applySurface(to: cell, isCurrent: isCurrent)
    }

    private func row(at indexPath: IndexPath) -> GGMusicRow? {
        guard self.sections.indices.contains(indexPath.section),
              self.sections[indexPath.section].rows.indices.contains(indexPath.row) else { return nil }
        return self.sections[indexPath.section].rows[indexPath.row]
    }

    private func playNextTrack(at indexPath: IndexPath) -> GGMusicTrack? {
        switch self.row(at: indexPath) {
        case let .track(track, nil):
            guard track.isPlayable else { return nil }
            if self.session.queueState?.playedToEnd == false, self.session.requestedTrack?.id == track.id { return nil }
            return track
        case let .queuedTrack(track):
            return self.session.upcomingTracks.contains(track) ? track : nil
        default:
            return nil
        }
    }

    /// There is a screen under this one.
    private var leadsBack: Bool {
        let screens = self.navigationController?.viewControllers ?? []
        return screens.count > 1 && screens.contains { $0 === self }
    }

    /// Where in the row of a song a swipe to the right leads back: at the edge of the screen and around the gap between two
    /// songs, both as wide as a finger needs.
    private static func isBackSwipeArea(_ point: CGPoint, in size: CGSize) -> Bool {
        return point.x < 30 || point.y < 9 || point.y > size.height - 9
    }

    private func playNextSwipeStart(_ gesture: UIPanGestureRecognizer) -> CGPoint {
        let point = gesture.location(in: self.table)
        let translation = gesture.translation(in: self.table)
        return CGPoint(x: point.x - translation.x, y: point.y - translation.y)
    }

    private func playNextSwipeIndexPath(_ gesture: UIPanGestureRecognizer) -> IndexPath? {
        return self.table.indexPathForRow(at: self.playNextSwipeStart(gesture))
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === self.playNextSwipe else { return true }
        let translation = self.playNextSwipe.translation(in: self.table)
        let velocity = self.playNextSwipe.velocity(in: self.table)
        let horizontal = (translation.x != 0 || translation.y != 0)
            ? translation.x > abs(translation.y) * 1.15
            : velocity.x > abs(velocity.y) * 1.15
        guard horizontal, let indexPath = self.playNextSwipeIndexPath(self.playNextSwipe) else { return false }
        let row = self.table.rectForRow(at: indexPath), start = self.playNextSwipeStart(self.playNextSwipe)
        if self.leadsBack, Self.isBackSwipeArea(CGPoint(x: start.x - row.minX, y: start.y - row.minY), in: row.size) { return false }
        return self.playNextTrack(at: indexPath) != nil
    }

    /// A row follows the finger smoothly to the right and uncovers the queue
    /// icon in the active Flash or Reverse Flash palette; crossing the commit
    /// threshold lights the strip and pops the icon, and releasing springs the
    /// row smoothly back into place without any text overlay.
    private func playNextTranslatedView(for cell: UITableViewCell) -> UIView {
        return (cell as? GGMusicTrackCell)?.swipeContainer ?? cell.contentView
    }

    @objc private func handlePlayNextSwipe(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            self.clearPlayNextSwipe()
            guard let indexPath = self.playNextSwipeIndexPath(gesture), let track = self.playNextTrack(at: indexPath) else { return }
            gesture.setTranslation(.zero, in: self.table)
            self.swipedTrack = (indexPath, track)
            guard let cell = self.table.cellForRow(at: indexPath) else { return }
            let translated = self.playNextTranslatedView(for: cell)
            translated.layer.removeAllAnimations()
            translated.transform = .identity
            for subview in cell.subviews where subview is GGMusicPlayNextReveal {
                subview.removeFromSuperview()
            }
            let reveal = GGMusicPlayNextReveal(theme: .current)
            reveal.frame = cell.bounds
            reveal.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            if UIAccessibility.isReduceMotionEnabled {
                reveal.setOffset(56)
                reveal.alpha = 0
                cell.addSubview(reveal)
            } else {
                cell.insertSubview(reveal, belowSubview: cell.contentView)
            }
            self.revealedCell = cell
            self.revealView = reveal
        case .changed:
            guard self.swipedTrack != nil, let cell = self.revealedCell, let reveal = self.revealView else { return }
            let translation = gesture.translation(in: self.table).x
            let offset = Self.playNextSwipeOffset(translation)
            let translated = self.playNextTranslatedView(for: cell)
            if UIAccessibility.isReduceMotionEnabled {
                translated.transform = .identity
                reveal.alpha = min(0.94, max(0, offset / Self.playNextArmOffset))
            } else {
                translated.transform = CGAffineTransform(translationX: offset, y: 0)
                reveal.setOffset(offset)
            }
            if !self.revealFired, offset >= Self.playNextArmOffset {
                self.revealFired = true
                reveal.setArmed(true, animated: true)
                UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.85)
            } else if self.revealFired, offset <= Self.playNextDisarmOffset {
                self.revealFired = false
                reveal.setArmed(false, animated: true)
                UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.45)
            }
        default:
            let swipe = self.swipedTrack
            let cell = self.revealedCell
            let reveal = self.revealView
            let armed = self.revealFired
            let triggered = gesture.state == .ended && self.isPlayNextSwipeTriggered(gesture, armed: armed)
            if triggered && !armed {
                reveal?.setArmed(true, animated: true)
                UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.85)
            }
            self.swipedTrack = nil
            self.revealedCell = nil
            self.revealView = nil
            self.revealFired = false
            self.settlePlayNextSwipe(cell: cell, reveal: reveal, triggered: triggered)
            guard triggered, let swipe, self.playNextTrack(at: swipe.indexPath) == swipe.track else { return }
            _ = self.session.playNext(swipe.track, from: self.playbackPlaylistID)
            UIAccessibility.post(notification: .announcement, argument: GGStrings.Music.playNext)
        }
    }

    /// C¹-continuous rubber-band curve: 1:1 with the finger up to `freeTravel`,
    /// then hyperbolic resistance with matching unit slope at the join.
    private static func playNextSwipeOffset(_ translation: CGFloat) -> CGFloat {
        let distance = max(0, translation)
        guard distance > self.playNextFreeTravel else { return distance }
        let extra = distance - self.playNextFreeTravel
        return self.playNextFreeTravel + (extra * self.playNextStretchSpan) / (extra + self.playNextStretchSpan)
    }

    private func isPlayNextSwipeTriggered(_ gesture: UIPanGestureRecognizer, armed: Bool) -> Bool {
        if armed { return true }
        let offset = Self.playNextSwipeOffset(gesture.translation(in: self.table).x)
        return offset >= 40 && gesture.velocity(in: self.table).x >= 460
    }

    private func clearPlayNextSwipe() {
        if let cell = self.revealedCell {
            cell.contentView.layer.removeAllAnimations()
            cell.contentView.transform = .identity
            if let trackCell = cell as? GGMusicTrackCell {
                trackCell.swipeContainer.layer.removeAllAnimations()
                trackCell.swipeContainer.transform = .identity
            }
        }
        self.revealView?.removeFromSuperview()
        self.revealedCell = nil
        self.revealView = nil
        self.revealFired = false
        self.swipedTrack = nil
    }

    private func settlePlayNextSwipe(cell: UITableViewCell?, reveal: GGMusicPlayNextReveal?, triggered: Bool) {
        guard let cell else {
            reveal?.removeFromSuperview()
            return
        }
        let translated = self.playNextTranslatedView(for: cell)
        if UIAccessibility.isReduceMotionEnabled {
            translated.transform = .identity
            UIView.animate(withDuration: 0.16, animations: {
                reveal?.alpha = 0
            }, completion: { _ in
                reveal?.removeFromSuperview()
            })
            return
        }
        // Near-critically damped spring: the row and the reveal strip close in
        // lockstep with zero gap and no negative excursion past the left edge.
        reveal?.fadeOutIconForSettle(triggered: triggered)
        let animator = UIViewPropertyAnimator(duration: triggered ? 0.40 : 0.30, dampingRatio: 0.95) {
            translated.transform = .identity
            reveal?.settleToRest()
        }
        animator.isUserInteractionEnabled = true
        animator.addCompletion { _ in
            reveal?.removeFromSuperview()
        }
        animator.startAnimation()
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let row = self.row(at: indexPath) else { return }
        if case let .action(_, _, enabled) = row, !enabled { return }
        self.select(row)
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
                   point: CGPoint) -> UIContextMenuConfiguration? {
        guard let row = self.row(at: indexPath) else { return nil }
        let menu: UIMenu?
        switch row {
        case let .playlist(playlist): menu = self.playlistMenu(playlist)
        case let .track(track, nil): menu = self.songMenu(track)
        default: menu = nil
        }
        guard let menu else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }

    func presentOptions(title: String, options: [GGMusicOption]) {
        self.search.resignFirstResponder()
        let dark = self.session.context.sharedContext.currentPresentationData.with { $0.theme.overallDarkAppearance }
        self.native(GGMusicOptionsController(title: title, options: options, dark: dark))
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) { self.query = String(searchText.prefix(512)); self.refresh() }
    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) { searchBar.resignFirstResponder() }

    /// A window that is just closing, a menu for instance, would take a new one away with it. That one waits.
    func native(_ controller: UIViewController, attempt: Int = 0) {
        func later() {
            guard attempt < 20 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.native(controller, attempt: attempt + 1) }
        }
        guard var presenter = self.view.window?.rootViewController else { later(); return }
        while let presented = presenter.presentedViewController {
            guard !presented.isBeingDismissed else { later(); return }
            presenter = presented
        }
        if let popover = controller.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        presenter.present(controller, animated: true)
        guard controller.presentingViewController == nil else { return }
        // It was refused, unless it only comes a little later: the same window must not be shown twice.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { if controller.presentingViewController == nil { later() } }
    }

    func error(_ message: String) {
        let alert = UIAlertController(title: GGStrings.Music.title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: GGStrings.Music.ok, style: .default))
        self.native(alert)
    }

    func prompt(title: String, text: String = "", url: Bool = false, completion: @escaping (String) -> Void) {
        let libraryAction = self.session.libraryAction()
        if url {
            let dark = self.session.context.sharedContext.currentPresentationData.with { $0.theme.overallDarkAppearance }
            self.search.resignFirstResponder()
            let form = GGMusicOptionsController(title: title, options: [], dark: dark, content: .url(initial: text, submit: { [weak self] value in
                guard let self else { return }
                guard self.session.consume(libraryAction) else { self.error(GGStrings.Music.unavailable); return }
                completion(value)
            }))
            self.native(form)
            return
        }
        let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = text
            field.autocapitalizationType = .sentences
            field.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: GGStrings.Music.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: GGStrings.Music.save, style: .default, handler: { [weak self, weak alert] _ in
            let value = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            Queue.mainQueue().justDispatch { [weak self] in
                guard let self, self.session.consume(libraryAction) else { return }
                completion(value)
            }
        }))
        self.native(alert)
    }

    func confirm(title: String, text: String, destructive: Bool = false, action: @escaping (GGMusicLibraryAction<GGAccountSettingSnapshot<[GGMusicPlaylist]>>) -> Void) {
        let libraryAction = self.session.libraryAction()
        let alert = UIAlertController(title: title, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: GGStrings.Music.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: title, style: destructive ? .destructive : .default, handler: { [weak self] _ in
            guard let self, self.session.consume(libraryAction) else { return }
            action(libraryAction)
        }))
        self.native(alert)
    }

    /// Downloading is the action the button names; it starts at once instead of
    /// asking again in a dialog.
    func confirmDownload(_ tracks: [GGMusicTrack]) {
        let tracks = tracks.filter(self.isOfflineDownloadCandidate)
        guard !tracks.isEmpty else { return }
        let action = self.session.libraryAction()
        guard self.session.consume(action) else { return }
        self.session.startDownloads(tracks, action: action)
    }

    fileprivate func isOfflineDownloadCandidate(_ track: GGMusicTrack) -> Bool {
        return track.hasServiceAudioMetadata || (track.canDownload && !GGMusicLibrary.isOffline(track, context: self.session.context))
    }

    func pickChannel(target: String? = nil) {
        let context = self.session.context
        let libraryAction = self.session.libraryAction()
        let picker = context.sharedContext.makePeerSelectionController(PeerSelectionControllerParams(context: context, filter: [.onlyChannels, .excludeSecretChats, .doNotSearchMessages], hasContactSelector: false, title: GGStrings.Music.addChannel))
        picker.peerSelected = { [weak self, weak picker] peer, _ in
            guard let self else { picker?.dismiss(); return }
            guard case .channel = peer, !GGMusicLibrary.peerIsProtected(peer._asPeer()) else { self.error(GGStrings.Music.protectedChannel); return }
            guard self.session.consume(libraryAction) else { picker?.dismiss(); return }
            picker?.dismiss()
            guard let continuation = self.session.continueAfterNavigation(libraryAction) else { return }
            let controller = GGMusicImportController(session: self.session, channel: peer, target: target, libraryAction: continuation)
            guard self.session.isCurrent(continuation) else { return }
            self.open(controller)
        }
        self.open(picker)
    }

    func playSearchResult(_ track: GGMusicTrack) {
        guard self.session.playRecording(track) else { return }
        if !self.usesDesktopLayout { self.presentNowPlaying(track) }
    }

    /// Opens a screen of the music. On a Mac the music has the window to itself, and its screens go with its tab.
    func open(_ controller: ViewController) {
        if isRunningOnMac { controller.ggSplitGroup = Self.splitGroup }
        (self.navigationController as? NavigationController)?.pushViewController(controller, animated: true)
    }

    private var isTopScreen: Bool {
        guard self.isVisible else { return false }
        let screens = ((self.navigationController as? NavigationController)?.viewControllers ?? []).compactMap { $0 as? GGMusicScreen }.filter(\.isVisible)
        return screens.last.map { $0 === self } ?? true
    }

    /// The song somebody has tapped does not sound: says why, and offers other recordings of it.
    private func songFailed(_ failure: GGMusicSession.Failure) {
        guard self.isTopScreen, UIApplication.shared.applicationState == .active else { return }
        let reason: String
        switch failure.refusal {
        case .network:
            self.toast(self.session.isNetworkAvailable ? GGStrings.Music.searchBusy : GGStrings.Music.noConnection)
            return
        case .ageRestricted: reason = GGStrings.Music.ageRestricted
        case .unavailable: reason = GGStrings.Music.recordingUnavailable
        case nil: reason = GGStrings.Music.similarRecordings
        }
        guard failure.track.canSearchFullAudio else { self.toast(failure.refusal == nil ? GGStrings.Music.recordingNotFound : reason); return }
        self.showRecordings(of: failure.track, notice: reason)
    }

    /// Other recordings of a song, of which one takes its place.
    func showRecordings(of track: GGMusicTrack, notice: String? = nil) {
        if let top = (self.navigationController as? NavigationController)?.viewControllers.last as? GGMusicRecordingsController, top.shows(track) { return }
        self.open(GGMusicRecordingsController(session: self.session, subject: .song(track, playlistID: self.playbackPlaylistID ?? self.session.playlistId, notice: notice)))
    }

    /// A non-blocking message at the bottom of the screen.
    func toast(_ message: String) {
        if let top = (self.navigationController as? NavigationController)?.viewControllers.reversed().compactMap({ $0 as? GGMusicScreen }).first(where: { $0.isVisible }),
           top !== self {
            top.toast(message)
            return
        }
        guard self.isVisible, !message.isEmpty else { return }
        let view = self.displayNode.view
        self.activeToast?.removeFromSuperview()
        let label = UILabel()
        label.text = message
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = .white
        label.textAlignment = .center
        label.numberOfLines = 3
        label.backgroundColor = UIColor.black.withAlphaComponent(0.78)
        label.layer.cornerRadius = 16
        label.layer.cornerCurve = .continuous
        label.clipsToBounds = true
        label.isUserInteractionEnabled = false
        label.isAccessibilityElement = false
        let width = max(0, min(view.bounds.width - 32, label.intrinsicContentSize.width + 32))
        let height = max(36, min(96, label.sizeThatFits(CGSize(width: width - 24, height: .greatestFiniteMagnitude)).height + 16))
        label.frame = CGRect(x: (view.bounds.width - width) / 2, y: view.bounds.height - height - 96, width: width, height: height)
        label.autoresizingMask = [.flexibleTopMargin, .flexibleWidth]
        view.addSubview(label)
        self.activeToast = label
        UIAccessibility.post(notification: .announcement, argument: message)
        UIView.animate(withDuration: 0.18, delay: 2.2, options: [.allowUserInteraction], animations: {
            label.alpha = 0
        }, completion: { _ in label.removeFromSuperview() })
    }

    private var activeRootController: UIViewController? {
        guard let navigation = self.navigationController as? NavigationController else { return nil }
        // The chats behind the music wait for their own tab.
        let controllers = navigation.viewControllers.filter { controller in
            guard isRunningOnMac, let controller = controller as? ViewController else { return true }
            return controller.navigationPresentation == .master || controller.ggSplitGroup == Self.splitGroup
        }
        if let modalIndex = controllers.firstIndex(where: {
            $0 is GGMusicNowPlayingController
                || ($0 as? ViewController)?._presentedInModal == true
                || ($0 as? ViewController)?.navigationPresentation == .modal
        }) {
            return modalIndex > 0 ? controllers[modalIndex - 1] : nil
        }
        return controllers.last
    }

    fileprivate var visibleNavigation: NavigationController? {
        guard let navigation = self.navigationController as? NavigationController else { return nil }
        let active = self.activeRootController
        // The Now Playing sheet is pushed modally above the list: the list leaves the view hierarchy and stops reporting
        // visible, but it still owns the navigation.
        guard active === self || (active as? TabBarController)?.currentController === self else { return nil }
        return navigation
    }

    func importServicePlaylist(_ link: GGMusicServiceLink, target: String?, title: String? = nil) {
        let source: GGMusicImportController.Source
        if link.isSpotifyPlaylist || link.isSpotifyItem {
            source = .spotify(link)
        } else if let id = link.youtubePlaylistID {
            source = .youtube(id, title)
        } else {
            return
        }
        // Opening the public list is the action the user chose; no consent
        // sheet stands between the link and its tracks.
        guard self.visibleNavigation != nil else { return }
        let libraryAction = self.session.libraryAction()
        guard self.session.consume(libraryAction),
              let continuation = self.session.continueAfterNavigation(libraryAction) else {
            self.error(GGStrings.Music.unavailable)
            return
        }
        self.open(GGMusicImportController(session: self.session, source: source, target: target, libraryAction: continuation))
    }

    func findSongs(in playlistId: String? = nil) {
        self.view.endEditing(true)
        self.open(GGMusicSongSearchController(session: self.session, target: playlistId))
    }

    var downloadFooter: String {
        if let progress = self.session.offlineSearchProgress {
            return GGStrings.Music.offlineSourceSearch(done: String(progress.done), total: String(progress.total))
        }
        let state = self.session.downloadState
        var lines: [String] = []
        if let playlistID = self.playbackPlaylistID, let checking = self.session.checking(in: playlistID) {
            lines.append(GGStrings.Music.checkingRecordings(done: String(checking.done), total: String(checking.total)))
        }
        if state.total > 0 {
            lines.append(GGStrings.Music.downloadProgress(done: String(state.finished), total: String(state.total), failed: String(state.failed)))
        }
        return lines.joined(separator: "\n")
    }

    deinit { self.subscriptions.dispose(); self.miniArtworkRequest.dispose(); self.variants.dispose() }
}

/// The keys of a Mac, and of a keyboard beside a phone.
extension GGMusicScreen: KeyShortcutResponder {
    var keyShortcuts: [KeyShortcut] {
        guard self.isVisible, let window = self.view.window, window.rootViewController?.presentedViewController == nil else { return [] }
        var result: [KeyShortcut] = []
        if self.session.requestedTrack != nil {
            if !window.ggIsEditing {
                result.append(KeyShortcut(title: GGStrings.Music.play, input: " ", action: { [weak self] in self?.session.togglePlayPause() }))
            }
            result.append(KeyShortcut(title: GGStrings.Music.next, input: UIKeyCommand.inputRightArrow, modifiers: .command, action: { [weak self] in
                self?.session.control(.next)
            }))
            result.append(KeyShortcut(title: GGStrings.Music.previous, input: UIKeyCommand.inputLeftArrow, modifiers: .command, action: { [weak self] in
                self?.session.control(.previous)
            }))
        }
        if let navigation = self.navigationController as? NavigationController, navigation.viewControllers.last === self, self.leadsBack {
            result.append(KeyShortcut(input: UIKeyCommand.inputEscape, action: { [weak self, weak navigation] in
                guard let self else { return }
                navigation?.filterController(self, animated: self.isFullPlayer)
            }))
        }
        return result
    }
}

private extension UIView {
    var ggIsEditing: Bool {
        return (self.isFirstResponder && self is UITextInput) || self.subviews.contains { $0.ggIsEditing }
    }
}

func ggPresentMusicNowPlaying(session: GGMusicSession, navigationController: NavigationController?, present: (ViewController) -> Void) -> Bool {
    let track = (session.playerState?.item as? GGMusicPlaybackItem)?.track ?? session.requestedTrack
    guard track != nil || session.playerState != nil else { return false }
    if let navigationController {
        if navigationController.viewControllers.contains(where: { $0 is GGMusicNowPlayingController }) {
            return true
        }
        navigationController.pushViewController(ggMakeMusicNowPlaying(session: session, displayTrack: track))
        return true
    }
    present(ggMakeMusicNowPlaying(session: session, displayTrack: track))
    return true
}

/// A sheet over the list on a phone, the whole window on a Mac.
private func ggMakeMusicNowPlaying(session: GGMusicSession, displayTrack: GGMusicTrack?) -> GGMusicNowPlayingController {
    let player = GGMusicNowPlayingController(session: session, displayTrack: displayTrack)
    player.navigationPresentation = isRunningOnMac ? .flatModal : .modal
    return player
}

private final class GGMusicNowPlayingController: GGMusicScreen {
    private static let coverColorCache: NSCache<AnyObject, UIColor> = {
        let cache = NSCache<AnyObject, UIColor>()
        cache.countLimit = 128
        return cache
    }()
    private let placeholder = UIImage(systemName: "music.note")
    private let artwork = UIImageView()
    private let artworkRequest = MetaDisposable()
    private let displayTrack: GGMusicTrack?
    private var artworkTrackKey: String?
    private var artworkRequestKey: String?
    override var screenTitle: String { return GGStrings.Music.nowPlaying }
    fileprivate override var playerArtwork: UIView? { return self.artwork }
    fileprivate override var isFullPlayer: Bool { return true }
    fileprivate override var fallbackTrack: GGMusicTrack? { return self.displayTrack }

    init(session: GGMusicSession, displayTrack: GGMusicTrack? = nil) {
        self.displayTrack = displayTrack
        super.init(session: session)
    }

    required init(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadDisplayNode() {
        // Before the screen is filled: a cover that the list has shown already comes at once.
        self.artwork.isUserInteractionEnabled = true
        self.artwork.image = self.placeholder
        self.artwork.contentMode = .center
        self.artwork.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 64, weight: .medium)
        self.artwork.clipsToBounds = true
        self.artwork.isAccessibilityElement = true
        self.artwork.accessibilityLabel = GGStrings.Music.nowPlaying
        let skip = UITapGestureRecognizer(target: self, action: #selector(self.seekOnArtwork(_:)))
        skip.numberOfTapsRequired = 2
        let toggle = UITapGestureRecognizer(target: self, action: #selector(self.toggleOnArtwork(_:)))
        toggle.require(toFail: skip)
        self.artwork.addGestureRecognizer(skip)
        self.artwork.addGestureRecognizer(toggle)
        super.loadDisplayNode()
    }

    override func refresh() {
        super.refresh()
        guard self.isNodeLoaded else { return }
        self.artwork.tintColor = self.musicAccent
    }

    fileprivate override func updatePlaybackArtwork() {
        let track = self.displayedTrack
        let item = self.session.playerState?.item as? GGMusicPlaybackItem
        let trackKey = track?.sourceKey
        let matchingItem = (item != nil && item?.track.sourceKey == trackKey) ? item : nil
        let albumArtToken = matchingItem?.albumArt?.fullSizeResource.id.stringRepresentation ?? ""
        let requestKey = trackKey.map { "\($0)|\(matchingItem != nil ? 1 : 0)|\(albumArtToken)|\(track?.artworkURL ?? "")" }
        guard self.artworkRequestKey != requestKey else { return }
        let changedTrack = self.artworkTrackKey != trackKey
        self.artworkTrackKey = trackKey
        self.artworkRequestKey = requestKey
        if changedTrack {
            self.displayArtwork(nil)
        }
        guard let track else {
            self.artworkRequest.set(nil)
            return
        }
        // The tapped row can carry its own service artwork before playback has
        // published an item; once the item exists its full-size album art is preferred.
        let request: Signal<UIImage?, NoError>
        if let matchingItem {
            request = ggMusicCover(context: self.session.context, item: matchingItem, thumbnail: false)
        } else {
            request = GGMusicArtwork.image(track, context: self.session.context, thumbnail: false)
        }
        self.artworkRequest.set((request |> deliverOnMainQueue).start(next: { [weak self] image in
            guard let self, self.artworkRequestKey == requestKey else { return }
            if image != nil || self.artwork.image === self.placeholder {
                self.displayArtwork(image)
            }
            if let image, let matchingItem {
                self.session.usePlaybackArtwork(image, for: matchingItem)
            }
        }))
    }

    private func displayArtwork(_ image: UIImage?) {
        let artwork = self.artwork
        let nextImage = image ?? self.placeholder
        guard artwork.image !== nextImage else { return }
        let animate = artwork.window != nil && !UIAccessibility.isReduceMotionEnabled
        let color: UIColor? = image.flatMap { image in
            guard let pixels = image.cgImage, pixels.height > 4 else { return nil }
            if let cached = Self.coverColorCache.object(forKey: pixels) {
                return cached
            }
            let strip = pixels.height / 4
            guard let lowerEdge = pixels.cropping(to: CGRect(x: 0, y: pixels.height - strip, width: pixels.width, height: strip)) else { return nil }
            let computed = averageColor(from: UIImage(cgImage: lowerEdge))
            Self.coverColorCache.setObject(computed, forKey: pixels)
            return computed
        }
        self.setNowPlayingCoverColor(color, animated: animate)
        let update = {
            artwork.image = nextImage
            artwork.contentMode = image == nil ? .center : .scaleAspectFill
        }
        if animate {
            UIView.transition(with: artwork, duration: 0.35,
                              options: [.transitionCrossDissolve, .beginFromCurrentState, .allowUserInteraction],
                              animations: update, completion: nil)
        } else {
            update()
        }
    }

    @objc private func toggleOnArtwork(_ gesture: UITapGestureRecognizer) {
        let width = self.artwork.bounds.width
        let x = gesture.location(in: self.artwork).x
        guard width > 0, (width / 3 ... width * 2 / 3).contains(x) else { return }
        self.session.control(.playback(.togglePlayPause))
    }

    @objc private func seekOnArtwork(_ gesture: UITapGestureRecognizer) {
        guard let status = self.session.playerState?.status, status.duration > 0 else { return }
        let x = gesture.location(in: self.artwork).x
        let width = self.artwork.bounds.width
        guard width > 0, !(width / 3 ... width * 2 / 3).contains(x) else { return }
        let delta: Double = x < width / 3 ? -10 : 10
        self.session.control(.seek(max(0, min(status.duration, status.timestamp + delta))))
    }

    deinit { self.artworkRequest.dispose() }
}

private final class GGMusicPlaybackQueueController: GGMusicScreen {
    private let queueUpdates = MetaDisposable()
    override var screenTitle: String { return GGStrings.Music.queue }
    override var allowsPlayer: Bool { return self.usesDesktopLayout }
    fileprivate override var showsSearchField: Bool { return false }
    fileprivate override var usesLibraryLayout: Bool { return true }

    override init(session: GGMusicSession, tableStyle: UITableView.Style = .plain) {
        super.init(session: session, tableStyle: tableStyle)
        self.queueUpdates.set((session.changes
        |> map { [weak session] _ in session?.queueState }
        |> distinctUntilChanged(isEqual: { $0 === $1 })
        |> deliverOnMainQueue).start(next: { [weak self] _ in
            // Let the swipe finish before reloading the moved row.
            DispatchQueue.main.async { [weak self] in self?.refresh() }
        }))
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    fileprivate override func makeSections() -> [GGMusicSection] {
        guard let queue = self.session.queueState else {
            return [GGMusicSection(title: "", footer: GGStrings.Music.queueEmpty, rows: [])]
        }
        let shuffle = queue.order == .random ? GGStrings.Music.on : GGStrings.Music.off
        let repeatMode = queue.looping == .item ? GGStrings.Music.repeatOne : queue.looping == .all ? GGStrings.Music.repeatAll : GGStrings.Music.off
        let actions: [GGMusicRow] = [
            .action("shuffle", "\(GGStrings.Music.shuffle) · \(shuffle)", queue.item != nil),
            .action("repeat", "\(GGStrings.Music.repeat) · \(repeatMode)", queue.item != nil)
        ]
        var sections = [GGMusicSection(title: "", footer: "", rows: actions)]
        if let track = self.session.requestedTrack {
            sections.append(GGMusicSection(title: GGStrings.Music.nowPlaying, footer: "", rows: [.queuedTrack(track)]))
        }
        let upcoming = self.session.upcomingTracks
        sections.append(GGMusicSection(title: GGStrings.Music.upNext, footer: upcoming.isEmpty ? GGStrings.Music.queueEmpty : "",
                                       rows: upcoming.map(GGMusicRow.queuedTrack)))
        return sections
    }

    fileprivate override func select(_ row: GGMusicRow) {
        guard case let .action(action, _, true) = row else { return }
        switch action {
        case "shuffle": self.toggleShuffle()
        case "repeat": self.toggleRepeat()
        default: break
        }
    }

    deinit { self.queueUpdates.dispose() }
}

final class GGMusicController: GGMusicScreen, GGRootTabIdentifying {
    private let emptyCreateButton = UIButton(type: .system)
    private let emptyCreateGradient = CAGradientLayer()
    private static let tabIcon: UIImage = {
        let size = CGSize(width: 27, height: 27)
        return UIGraphicsImageRenderer(size: size).image { context in
            let notes = CGMutablePath()
            notes.addLines(between: [CGPoint(x: 8, y: 7), CGPoint(x: 25, y: 2), CGPoint(x: 25, y: 18.5),
                                     CGPoint(x: 22, y: 18.5), CGPoint(x: 22, y: 8), CGPoint(x: 11, y: 11.2),
                                     CGPoint(x: 11, y: 22.5), CGPoint(x: 8, y: 22.5)])
            notes.closeSubpath()
            context.cgContext.setFillColor(UIColor.white.cgColor)
            context.cgContext.fillEllipse(in: CGRect(x: 1, y: 19, width: 10, height: 7))
            context.cgContext.fillEllipse(in: CGRect(x: 15, y: 15, width: 10, height: 7))
            context.cgContext.addPath(notes)
            context.cgContext.fillPath()
        }.withRenderingMode(.alwaysTemplate)
    }()

    var ggRootTabId: String { return "music" }
    fileprivate override var usesLibraryLayout: Bool { return true }
    fileprivate override var showsSearchField: Bool { return false }

    init(context: AccountContext) {
        super.init(session: GGMusicSession(context: context), tableStyle: .plain)
        self.tabBarItem.title = GGStrings.Music.title
        self.tabBarItem.image = Self.tabIcon
        self.tabBarItem.selectedImage = Self.tabIcon
        GGMusicCarPlayBridge.attach(self.session)
    }

    required init(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func refresh() {
        super.refresh()
        self.tabBarItem.title = GGStrings.Music.title
        self.navigationItem.leftBarButtonItem?.accessibilityLabel = GGStrings.Music.create
        self.applyBarIcons(left: "plus", right: ["gearshape", "magnifyingglass"])
        self.navigationItem.rightBarButtonItems?.first?.accessibilityLabel = GGStrings.Music.appearance
        self.navigationItem.rightBarButtonItems?.last?.accessibilityLabel = GGStrings.Music.findSongs
        var emptyAction = UIButton.Configuration.plain()
        var title = AttributedString(GGStrings.Music.create)
        title.font = UIFont.preferredFont(forTextStyle: .headline)
        emptyAction.attributedTitle = title
        emptyAction.image = UIImage(systemName: "plus")
        emptyAction.imagePlacement = .trailing
        emptyAction.imagePadding = 9
        emptyAction.cornerStyle = .capsule
        emptyAction.baseForegroundColor = .white
        self.emptyCreateButton.configuration = emptyAction
        self.emptyCreateButton.accessibilityHint = GGStrings.Music.emptyLibrary
        self.emptyCreateButton.isHidden = !self.session.playlists.isEmpty
        let style = GGMusicAppearance.current
        let gradientColors: [CGColor]
        let shadowColor: CGColor
        switch style {
        case .reverseFlash:
            gradientColors = [UIColor(rgb: 0x965909).cgColor, UIColor(rgb: 0xe39a1c).cgColor]
            shadowColor = UIColor(rgb: 0xf0af35).cgColor
        case .flashGram:
            gradientColors = [UIColor(rgb: 0xbb191d).cgColor, UIColor(rgb: 0xf36215).cgColor]
            shadowColor = UIColor(rgb: 0xf97618).cgColor
        default:
            let darkAccent = style.accent(dark: true)
            let lightAccent = style.accent(dark: false)
            gradientColors = [lightAccent.cgColor, darkAccent.cgColor]
            shadowColor = darkAccent.cgColor
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.emptyCreateGradient.colors = gradientColors
        self.emptyCreateButton.layer.shadowColor = shadowColor
        CATransaction.commit()
    }

    override func loadDisplayNode() {
        super.loadDisplayNode()
        self.emptyCreateGradient.colors = [UIColor(rgb: 0xbb191d).cgColor, UIColor(rgb: 0xf36215).cgColor]
        self.emptyCreateGradient.startPoint = CGPoint(x: 0.0, y: 1.0)
        self.emptyCreateGradient.endPoint = CGPoint(x: 1.0, y: 0.0)
        self.emptyCreateButton.layer.insertSublayer(self.emptyCreateGradient, at: 0)
        self.emptyCreateButton.layer.shadowColor = UIColor(rgb: 0xf97618).cgColor
        self.emptyCreateButton.layer.shadowOpacity = 0.50
        self.emptyCreateButton.layer.shadowRadius = 12
        self.emptyCreateButton.layer.shadowOffset = .zero
        self.emptyCreateButton.addTarget(self, action: #selector(self.createPressed), for: .touchUpInside)
        self.displayNode.view.addSubview(self.emptyCreateButton)
        self.navigationItem.leftBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "plus"), style: .plain, target: self, action: #selector(self.createPressed))
        self.navigationItem.rightBarButtonItems = [
            UIBarButtonItem(image: UIImage(systemName: "gearshape"), style: .plain, target: self, action: #selector(self.settingsPressed)),
            UIBarButtonItem(image: UIImage(systemName: "magnifyingglass"), style: .plain, target: self, action: #selector(self.searchPressed))
        ]
        self.refresh()
    }

    fileprivate override func makeSections() -> [GGMusicSection] {
        let playlists = self.session.playlists.filter { self.matches($0.title) || $0.tracks.contains(where: { self.matches($0.title + " " + $0.performer) }) }
        let rows: [GGMusicRow]
        if GGMusicAppearance.layoutMode.value == .grid {
            let columns = self.columns
            rows = stride(from: 0, to: playlists.count, by: columns).map { index in
                .playlistGrid(Array(playlists[index ..< min(index + columns, playlists.count)]), columns: columns)
            }
        } else {
            rows = playlists.map { .playlist($0) }
        }
        var sections = [GGMusicSection(title: "", footer: "", rows: rows)]
        let footer = self.downloadFooter
        if !footer.isEmpty {
            let actions: [GGMusicRow] = self.session.isDownloading ? [.action("cancelDownloads", GGStrings.Music.cancelDownloads, true)] : []
            sections.append(GGMusicSection(title: "", footer: footer, rows: actions))
        }
        return sections
    }

    /// As many playlists in a row as fit beside each other.
    private var columns: Int {
        guard let layout = self.layout else { return 2 }
        return max(2, min(8, Int((layout.size.width - layout.safeInsets.left - layout.safeInsets.right - 16) / 216)))
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        let columns = self.columns
        super.containerLayoutUpdated(layout, transition: transition)
        if self.columns != columns { self.refresh() }
    }

    fileprivate override func layoutEmptyState(in frame: CGRect) {
        let width = min(192, max(0, frame.width - 32))
        let height = min(92 / 1.5, frame.height)
        self.emptyCreateButton.frame = CGRect(x: frame.midX - width / 2, y: frame.midY - height / 2, width: width, height: height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.emptyCreateGradient.frame = self.emptyCreateButton.bounds
        self.emptyCreateGradient.cornerRadius = height / 2
        self.emptyCreateButton.layer.shadowPath = UIBezierPath(roundedRect: self.emptyCreateButton.bounds, cornerRadius: height / 2).cgPath
        CATransaction.commit()
    }

    fileprivate override func playlistMenu(_ playlist: GGMusicPlaylist) -> UIMenu? {
        let open = UIAction(title: GGStrings.Music.playlists, image: UIImage(systemName: "music.note.list")) { [weak self] _ in
            self?.select(.playlist(playlist))
        }
        let rename = UIAction(title: GGStrings.Music.rename, image: UIImage(systemName: "pencil")) { [weak self] _ in
            self?.prompt(title: GGStrings.Music.rename, text: playlist.title) { [weak self] title in
                guard let self, !title.isEmpty else { return }
                var values = self.session.playlists
                guard let index = values.firstIndex(where: { $0.id == playlist.id }) else { return }
                values[index].title = String(title.prefix(256))
                if !self.session.save(values) { self.error(GGStrings.Music.libraryLimit) }
            }
        }
        let delete = UIAction(title: GGStrings.Music.deletePlaylist, image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
            self?.confirm(title: GGStrings.Music.deletePlaylist, text: GGStrings.Music.deletePlaylistInfo, destructive: true) { [weak self] _ in
                guard let self else { return }
                if !self.session.save(self.session.playlists.filter { $0.id != playlist.id }) { self.error(GGStrings.Music.libraryLimit) }
            }
        }
        return UIMenu(title: playlist.title, children: [open, rename, delete])
    }

    fileprivate override func select(_ row: GGMusicRow) {
        switch row {
        case let .playlist(playlist):
            self.open(GGMusicPlaylistController(session: self.session, id: playlist.id))
        case let .action(id, _, _):
            if id == "songs" { self.findSongs() }
            else if id == "channel" { self.pickChannel() }
            else if id == "cancelDownloads" { self.session.cancelDownloads() }
            else if id == "new" {
                self.prompt(title: GGStrings.Music.newPlaylist) { [weak self] title in
                    guard let self, !title.isEmpty else { return }
                    let playlist = GGMusicPlaylist(id: UUID().uuidString, title: String(title.prefix(256)), channelId: nil, tracks: [])
                    if !self.session.save(self.session.playlists + [playlist]) { self.error(GGStrings.Music.libraryLimit) }
                    else if self.usesDesktopLayout { self.select(.playlist(playlist)) }
                }
            } else if id == "link" {
                self.prompt(title: GGStrings.Music.addLink, url: true) { [weak self] url in
                    guard let self else { return }
                    guard let link = GGMusicServiceLink(url) else { self.error(GGStrings.Music.invalidLink); return }
                    if link.isSpotifyPlaylist || link.isSpotifyItem || link.youtubePlaylistID != nil {
                        self.importServicePlaylist(link, target: nil)
                        return
                    }
                    let playlist = GGMusicPlaylist(id: UUID().uuidString, title: link.service.rawValue, channelId: nil, tracks: [GGMusicTrack(url: link.original.absoluteString)])
                    if !self.session.save(self.session.playlists + [playlist]) { self.error(GGStrings.Music.libraryLimit) }
                }
            }
        default: break
        }
    }

    @objc private func createPressed() {
        let actions = [("songs", GGStrings.Music.findSongs, "magnifyingglass"), ("link", GGStrings.Music.addLink, "link.badge.plus"),
                       ("channel", GGStrings.Music.addChannel, "paperplane"), ("new", GGStrings.Music.newPlaylist, "music.note.list")]
        self.presentOptions(title: GGStrings.Music.create, options: actions.map { id, title, icon in
            GGMusicOption(title: title, icon: icon) { [weak self] in self?.select(.action(id, title, true)) }
        })
    }

    @objc private func searchPressed() { self.findSongs() }

    @objc private func settingsPressed() {
        self.open(GGMusicSettingsController(context: self.session.context))
    }
}

final class GGMusicPlaylistController: GGMusicScreen {
    private let id: String
    private lazy var files: GGMusicFileImport = GGMusicFileImport(session: self.session, playlistID: self.id, screen: self) { [weak self] (_: GGMusicTrack) in
        self?.toast(GGStrings.Music.fileAttached)
    }
    private var selecting = false
    private var searching = false
    private var selected = Set<String>()
    private var playlist: GGMusicPlaylist? { return self.session.playlists.first(where: { $0.id == self.id }) }
    override var screenTitle: String { return self.playlist?.title ?? GGStrings.Music.playlists }
    fileprivate override var usesLibraryLayout: Bool { return true }
    fileprivate override var playbackPlaylistID: String? { return self.id }
    fileprivate override var showsSearchField: Bool { return self.searching }
    fileprivate override var searchPlaceholder: String { return GGStrings.Music.songSearchPlaceholder }
    fileprivate override var hasPlayerHeaderGlow: Bool { return true }

    private func isDownloadCandidate(_ track: GGMusicTrack) -> Bool {
        return (!self.selecting || self.selected.contains(track.id)) && self.isOfflineDownloadCandidate(track)
    }

    private func canDownload(_ playlist: GGMusicPlaylist) -> Bool {
        return !self.session.isDownloading && playlist.tracks.contains(where: self.isDownloadCandidate)
    }

    init(session: GGMusicSession, id: String) { self.id = id; super.init(session: session, tableStyle: .plain) }
    required init(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadDisplayNode() {
        super.loadDisplayNode()
        self.navigationItem.rightBarButtonItems = [
            UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle.fill"), style: .plain, target: self, action: #selector(self.optionsPressed)),
            UIBarButtonItem(image: UIImage(systemName: "arrow.down.circle.fill"), style: .plain, target: self, action: #selector(self.downloadPressed)),
            UIBarButtonItem(image: UIImage(systemName: "magnifyingglass.circle.fill"), style: .plain, target: self, action: #selector(self.searchPressed))
        ]
        self.refresh()
    }

    override func refresh() {
        super.refresh()
        guard let buttons = self.navigationItem.rightBarButtonItems, buttons.count == 3 else { return }
        let enabled = self.playlist.map(self.canDownload) ?? false
        if buttons[1].isEnabled != enabled { buttons[1].isEnabled = enabled }
        self.applyBarIcons(right: ["ellipsis.circle.fill", "arrow.down.circle.fill",
                                   self.searching ? "xmark.circle.fill" : "magnifyingglass.circle.fill"])
        buttons[0].accessibilityLabel = GGStrings.Music.actions
        buttons[1].accessibilityLabel = GGStrings.Music.downloadSelected
        buttons[2].accessibilityLabel = self.searching ? GGStrings.Music.done : GGStrings.Music.searchPlaylist
    }

    @objc private func searchPressed() {
        self.searching.toggle()
        self.searchFieldVisibilityChanged()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        self.session.checkRecordings(in: self.id)
    }

    fileprivate override func sessionChanged() { self.updateFirstFooter(self.downloadFooter) }

    func shows(playlistID: String) -> Bool { return self.id == playlistID }

    fileprivate override func makeSections() -> [GGMusicSection] {
        guard let playlist = self.playlist else { return [GGMusicSection(title: "", footer: GGStrings.Music.unavailable, rows: [])] }
        self.selected.formIntersection(Set(playlist.tracks.map(\.id)))
        let tracks = playlist.tracks.filter { self.matches($0.title + " " + $0.performer) }
        var actions: [GGMusicRow] = []
        if self.selecting {
            let hasOfflineSelection = playlist.tracks.contains {
                self.selected.contains($0.id) && ($0.canDownload || $0.localAudio?.downloadedFromInternet == true)
                    && GGMusicLibrary.isOffline($0, context: self.session.context)
            }
            actions += [.action("select", GGStrings.Music.done, true), .action("all", GGStrings.Music.selectAll, !tracks.isEmpty), .action("none", GGStrings.Music.clearSelection, !self.selected.isEmpty), .action("download", GGStrings.Music.downloadSelected, self.canDownload(playlist)), .action("offline", GGStrings.Music.removeOffline, hasOfflineSelection), .action("remove", GGStrings.Music.removeSelected, !self.selected.isEmpty)]
        } else if !self.searching {
            actions.append(.playlistHero(playlist, self.canDownload(playlist)))
        }
        if self.session.isDownloading { actions.append(.action("cancelDownloads", GGStrings.Music.cancelDownloads, true)) }
        let missing = self.songsNotFound(in: playlist)
        if !missing.isEmpty { actions.append(.action("missing", GGStrings.Music.songsNotFound(count: missing.count), true)) }
        let questions = self.selecting || self.searching ? 0 : self.session.questions(in: self.id).count
        if questions > 0 { actions.append(.action("choose", GGStrings.Music.songsToChoose(count: questions), true)) }
        return [GGMusicSection(title: "", footer: self.downloadFooter, rows: actions), GGMusicSection(title: "", footer: tracks.isEmpty ? GGStrings.Music.emptyPlaylist : "", rows: tracks.map { .track($0, self.selecting ? self.selected.contains($0.id) : nil) })]
    }

    /// The songs that a download has left out, when they are few enough to be looked at one by one.
    private func songsNotFound(in playlist: GGMusicPlaylist) -> [GGMusicTrack] {
        guard !self.selecting, !self.searching, !self.session.isDownloading, self.downloadedText(playlist) != nil else { return [] }
        let missing = self.missingSongs(playlist).filter { self.session.isDownloadRefused($0) }
        return missing.count <= 20 ? missing : []
    }

    private func showMissing() {
        guard let playlist = self.playlist else { return }
        let songs = self.songsNotFound(in: playlist)
        func show(_ track: GGMusicTrack) { self.showRecordings(of: track, notice: GGStrings.Music.similarRecordings) }
        if songs.count == 1 {
            show(songs[0])
        } else if !songs.isEmpty {
            self.presentOptions(title: GGStrings.Music.songsNotFound(count: songs.count), options: songs.map { song in
                GGMusicOption(title: song.title, icon: "music.note", details: song.performer.isEmpty ? nil : song.performer) { show(song) }
            })
        }
    }

    @objc private func downloadPressed() { self.playlistControl("download") }

    @objc private func optionsPressed() {
        guard let playlist = self.playlist else { return }
        let actions = [("select", self.selecting ? GGStrings.Music.done : GGStrings.Music.selectTracks, "checkmark.circle", true),
                       ("download", GGStrings.Music.downloadSelected, "arrow.down.circle", self.canDownload(playlist)),
                       ("songs", GGStrings.Music.findSongs, "magnifyingglass", true),
                       ("check", GGStrings.Music.checkRecordings, "checkmark.seal", playlist.tracks.contains(where: \.hasRecordingToCheck)),
                       ("link", GGStrings.Music.addLink, "link.badge.plus", true),
                       ("channel", GGStrings.Music.addChannel, "paperplane", true),
                       ("file", GGStrings.Music.addAudioFile, "folder", !self.files.isBusy),
                       ("matchFiles", GGStrings.Music.matchAudioFiles, "music.note.list", !self.files.isBusy && playlist.tracks.contains(where: \.canFindFullAudio)),
                       ("rename", GGStrings.Music.rename, "pencil", true),
                       ("delete", GGStrings.Music.deletePlaylist, "trash", true)]
        self.presentOptions(title: playlist.title, options: actions.map { id, title, icon, enabled in
            GGMusicOption(title: title, icon: icon, enabled: enabled, destructive: id == "delete") { [weak self] in
                self?.select(.action(id, title, enabled))
            }
        })
    }

    fileprivate override func playlistControl(_ action: String) {
        guard let playlist = self.playlist else { return }
        if action == "download" {
            guard !self.session.isDownloading else { return }
            self.confirmDownload(playlist.tracks.filter(self.isDownloadCandidate))
        } else {
            let tracks = playlist.tracks.filter(\.isPlayable)
            guard let track = action == "shuffle" ? tracks.randomElement() : tracks.first else { return }
            self.session.play(track, in: self.id, shuffled: action == "shuffle")
        }
    }

    fileprivate override func trackOptions(_ track: GGMusicTrack) {
        self.presentOptions(title: track.title, options: self.options(for: track))
    }

    fileprivate override func songMenu(_ track: GGMusicTrack) -> UIMenu? {
        return Self.menu(track.title, self.options(for: track))
    }

    private func options(for track: GGMusicTrack) -> [GGMusicOption] {
        var options = [
            GGMusicOption(title: GGStrings.Music.play, icon: "play.fill", enabled: track.isPlayable) { [weak self] in
                self?.select(.track(track, nil))
            },
            GGMusicOption(title: GGStrings.Music.playNext, icon: "text.line.first.and.arrowtriangle.forward", enabled: track.isPlayable) { [weak self] in
                guard let self else { return }
                _ = self.session.playNext(track, from: self.id)
            }
        ]
        // What plays may be another recording than the wanted one: downloaded by FlashGram, or found on YouTube.
        let isCatalogueSong = track.externalURL != nil || track.localAudio?.downloadedFromInternet == true
        if isCatalogueSong, track.serviceURL != nil, track.canSearchFullAudio, track.serviceURL.flatMap(GGMusicServiceLink.init)?.isSpotifyEpisode != true {
            options.append(GGMusicOption(title: GGStrings.Music.otherRecording, icon: "arrow.triangle.2.circlepath") { [weak self] in
                self?.showRecordings(of: track)
            })
        }
        options.append(GGMusicOption(title: GGStrings.Music.lyrics, icon: "quote.bubble", enabled: !track.performer.isEmpty) { [weak self] in
            self?.openLyrics(track)
        })
        options.append(GGMusicOption(title: GGStrings.Music.downloadSelected, icon: "arrow.down.circle",
                                     enabled: !self.session.isDownloading && self.isOfflineDownloadCandidate(track)) { [weak self] in
            self?.confirmDownload([track])
        })
        if track.serviceURL != nil {
            options.append(GGMusicOption(title: GGStrings.Music.attachAudioFile, icon: "folder", enabled: !self.files.isBusy) { [weak self] in
                self?.files.choose(.replace(track), title: GGStrings.Music.attachAudioFile)
            })
            options.append(GGMusicOption(title: GGStrings.Music.downloadAudioLink, icon: "link", enabled: !self.session.isDownloading) { [weak self] in
                self?.attachAudioLink(to: track)
            })
        }
        options.append(GGMusicOption(title: GGStrings.Music.removeSelected, icon: "trash", destructive: true) { [weak self] in
            self?.confirm(title: GGStrings.Music.removeSelected, text: GGStrings.Music.removeSelectedInfo, destructive: true) { [weak self] _ in
                self?.mutate { $0.tracks.removeAll(where: { $0.id == track.id }) }
            }
        })
        return options
    }

    fileprivate override func select(_ row: GGMusicRow) {
        guard let playlist = self.playlist else { return }
        let tracks = playlist.tracks.filter { self.selected.contains($0.id) }
        switch row {
        case let .track(track, _):
            if self.selecting {
                if !self.selected.insert(track.id).inserted { self.selected.remove(track.id) }
                self.refresh()
            } else {
                guard track.isPlayable else { self.toast(GGStrings.Music.unavailable); return }
                self.session.play(track, in: self.id)
                if !self.usesDesktopLayout { self.presentNowPlaying(track) }
            }
        case let .action(id, _, _):
            switch id {
            case "select": self.selecting.toggle(); self.selected = []; self.refresh()
            case "all": self.selected.formUnion(playlist.tracks.filter { self.matches($0.title + " " + $0.performer) }.map(\.id)); self.refresh()
            case "none": self.selected = []; self.refresh()
            case "download": self.playlistControl(id)
            case "missing": self.showMissing()
            case "offline": self.confirm(title: GGStrings.Music.removeOffline, text: GGStrings.Music.removeOfflineInfo, destructive: true) { [weak self] _ in self?.session.removeOffline(tracks) }
            case "remove":
                self.confirm(title: GGStrings.Music.removeSelected, text: GGStrings.Music.removeSelectedInfo, destructive: true) { [weak self] _ in
                    self?.mutate { $0.tracks.removeAll(where: { track in tracks.contains(track) }) }
                }
            case "cancelDownloads": self.session.cancelDownloads()
            case "songs": self.findSongs(in: self.id)
            case "check": self.session.checkRecordings(in: self.id, again: true)
            case "choose": self.open(GGMusicRecordingsController(session: self.session, subject: .questions(playlistID: self.id)))
            case "channel": self.pickChannel(target: self.id)
            case "file": self.files.choose(.append, title: GGStrings.Music.addAudioFile)
            case "matchFiles": self.files.chooseFile(.matchPlaylist)
            case "link":
                self.prompt(title: GGStrings.Music.addLink, url: true) { [weak self] url in
                    guard let self else { return }
                    guard let link = GGMusicServiceLink(url) else { self.error(GGStrings.Music.invalidLink); return }
                    if link.isSpotifyPlaylist || link.isSpotifyItem || link.youtubePlaylistID != nil {
                        self.importServicePlaylist(link, target: self.id)
                    } else {
                        self.mutate { $0.tracks.append(GGMusicTrack(url: link.original.absoluteString)) }
                    }
                }
            case "rename": self.prompt(title: GGStrings.Music.rename, text: playlist.title) { [weak self] title in
                guard !title.isEmpty else { return }
                self?.mutate { $0.title = String(title.prefix(256)) }
            }
            case "delete":
                self.confirm(title: GGStrings.Music.deletePlaylist, text: GGStrings.Music.deletePlaylistInfo, destructive: true) { [weak self] _ in
                    guard let self else { return }
                    if self.session.save(self.session.playlists.filter { $0.id != self.id }) { self.navigationController?.popViewController(animated: true) }
                }
            default: break
            }
        default: break
        }
    }

    private func attachAudioLink(to track: GGMusicTrack) {
        let action = self.session.libraryAction()
        self.prompt(title: GGStrings.Music.downloadAudioLink, url: true) { [weak self] value in
            guard let self, self.session.consume(action) else { return }
            guard let source = GGMusicInternetAudio.directSource(value) else {
                self.error(GGStrings.Music.invalidAudioLink)
                return
            }
            self.session.startDownloads([track], action: action, mode: .direct(source)) { [weak self] available in
                guard let self, available == nil, self.visibleNavigation != nil else { return }
                self.toast(GGStrings.Music.networkAudioUnavailable)
            }
        }
    }

    private func mutate(_ edit: (inout GGMusicPlaylist) -> Void) {
        var values = self.session.playlists
        guard let index = values.firstIndex(where: { $0.id == self.id }) else { return }
        edit(&values[index])
        if !self.session.save(values) { self.error(GGStrings.Music.libraryLimit) }
    }
}

private final class GGMusicSongSearchController: GGMusicScreen {
    private enum State {
        case idle, loading, results(songs: [GGMusicTrack], playlists: [GGMusicTrack]), failed
    }

    private let target: String?
    private let request = MetaDisposable()
    private var generation = UUID()
    private var state: State = .idle
    private var didStart = false
    override var screenTitle: String { return GGStrings.Music.findSongs }
    fileprivate override var usesLibraryLayout: Bool { return true }
    fileprivate override var searchPlaceholder: String { return GGStrings.Music.songSearchPlaceholder }

    init(session: GGMusicSession, target: String?) {
        self.target = target
        super.init(session: session, tableStyle: .plain)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !self.didStart else { return }
        self.didStart = true
        self.search.becomeFirstResponder()
    }

    override func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        guard searchBar.searchTextField.markedTextRange == nil else { return }
        let query = String(searchText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        if query != self.query { self.startSearch(query, delay: 0.35) }
    }

    override func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        super.searchBarSearchButtonClicked(searchBar)
        self.startSearch(searchBar.text ?? "", delay: 0)
    }

    private func startSearch(_ text: String, delay seconds: Double) {
        let query = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
        let generation = UUID()
        self.generation = generation
        self.request.set(nil)
        self.query = query
        self.state = query.isEmpty ? .idle : .loading
        self.refresh()
        guard !query.isEmpty else { return }
        let result = Signal<String, NoError>.single(query)
        |> delay(seconds, queue: .mainQueue())
        |> mapToSignal { query in
            combineLatest(GGMusicSongSearch.search(query), GGMusicSongSearch.searchPlaylists(query))
        }
        |> deliverOnMainQueue
        self.request.set(result.start(next: { [weak self] tracks, playlists in
            guard let self, self.generation == generation else { return }
            if tracks == nil && playlists == nil {
                self.state = .failed
            } else {
                self.state = .results(songs: tracks ?? [], playlists: playlists ?? [])
            }
            self.refresh()
        }))
    }

    fileprivate override func makeSections() -> [GGMusicSection] {
        switch self.state {
        case .idle: return []
        case .loading: return [GGMusicSection(title: "", footer: GGStrings.Music.loading, rows: [])]
        case let .results(songs, playlists):
            let status = songs.isEmpty ? GGStrings.Music.noSongsFound : ""
            var sections = [GGMusicSection(title: "", footer: status,
                                           rows: songs.map { .track($0, nil) })]
            let saved = self.session.playlists.filter { self.matches($0.title) }.map { GGMusicRow.playlist($0) }
            let online = playlists.map { GGMusicRow.track($0, nil) }
            if !saved.isEmpty || !online.isEmpty {
                sections.append(GGMusicSection(title: GGStrings.Music.playlists, footer: "", rows: saved + online))
            }
            return sections
        case .failed:
            return [GGMusicSection(title: "", footer: GGStrings.Music.songSearchFailed,
                                   rows: [.action("retry", GGStrings.Music.retrySongSearch, true)])]
        }
    }

    fileprivate override func select(_ row: GGMusicRow) {
        switch row {
        case let .playlist(playlist):
            self.open(GGMusicPlaylistController(session: self.session, id: playlist.id))
        case let .track(track, _):
            self.view.endEditing(true)
            if track.externalURL.flatMap(GGMusicServiceLink.init)?.youtubePlaylistID != nil {
                self.openSongOptions(track)
            } else {
                self.playSearchResult(track)
            }
        case .action("retry", _, _):
            self.startSearch(self.query, delay: 0)
        default: break
        }
    }

    fileprivate override func songMenu(_ track: GGMusicTrack) -> UIMenu? {
        var options = [GGMusicOption(title: GGStrings.Music.addToPlaylist, icon: "plus") { [weak self] in self?.openSongOptions(track) }]
        if track.isPlayable {
            options.insert(GGMusicOption(title: GGStrings.Music.playNext, icon: "text.line.first.and.arrowtriangle.forward") { [weak self] in
                _ = self?.session.playNext(track, from: nil)
            }, at: 0)
        }
        return Self.menu(track.title, options)
    }

    fileprivate override func trackOptions(_ track: GGMusicTrack) {
        self.openSongOptions(track)
    }

    private func openSongOptions(_ track: GGMusicTrack) {
        self.view.endEditing(true)
        self.open(GGMusicSongResultController(session: self.session, track: track, target: self.target))
    }

    deinit { self.request.dispose() }
}

private final class GGMusicSongResultController: GGMusicScreen {
    private let track: GGMusicTrack
    private let target: String?
    override var screenTitle: String { return self.track.title }

    init(session: GGMusicSession, track: GGMusicTrack, target: String?) {
        self.track = track
        self.target = target
        super.init(session: session)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    fileprivate override func makeSections() -> [GGMusicSection] {
        if self.track.externalURL.flatMap(GGMusicServiceLink.init)?.youtubePlaylistID != nil {
            var actions: [GGMusicRow] = [.action("import", GGStrings.Music.addLink, true)]
            if self.target != nil { actions.append(.action("importNew", GGStrings.Music.newPlaylist, true)) }
            return [GGMusicSection(title: "", footer: self.track.performer, rows: actions)]
        }
        let lists = self.session.playlists
        let ordered = lists.filter { $0.id == self.target } + lists.filter { $0.id != self.target }
        let matching = ordered.filter { self.matches($0.title) }
        let playlistRows: [GGMusicRow] = matching.map { .action($0.id, $0.title, !self.containsTrack($0)) }
        var actions: [GGMusicRow] = [.action("play", GGStrings.Music.play, true)]
        if !self.track.performer.isEmpty {
            actions.append(.action("lyrics", GGStrings.Music.lyrics, true))
        }
        return [
            GGMusicSection(title: "", footer: self.track.performer, rows: actions),
            GGMusicSection(title: GGStrings.Music.addToPlaylist, footer: "",
                           rows: [.action("new", GGStrings.Music.newPlaylist, true)] + playlistRows)
        ]
    }

    fileprivate override func select(_ row: GGMusicRow) {
        guard case let .action(id, _, _) = row, let url = self.track.externalURL else { return }
        let track = GGMusicTrack(url: url, title: self.track.title, performer: self.track.performer, duration: self.track.duration,
                                 artworkURL: self.track.artworkURL, isrc: self.track.isrc)
        switch id {
        case "play": self.playSearchResult(self.track)
        case "lyrics": self.openLyrics(self.track)
        case "import", "importNew":
            guard let link = GGMusicServiceLink(url), link.youtubePlaylistID != nil else { return }
            self.importServicePlaylist(link, target: id == "import" ? self.target : nil, title: self.track.title)
        case "new":
            self.prompt(title: GGStrings.Music.newPlaylist) { [weak self] title in
                guard let self, !title.isEmpty else { return }
                let playlist = GGMusicPlaylist(id: UUID().uuidString, title: String(title.prefix(256)), channelId: nil, tracks: [track])
                self.save(self.session.playlists + [playlist], name: playlist.title)
            }
        default:
            var playlists = self.session.playlists
            let authorization = self.session.libraryAction()
            guard self.session.consume(authorization), let index = playlists.firstIndex(where: { $0.id == id }),
                  !self.containsTrack(playlists[index]) else { return }
            playlists[index].tracks.append(track)
            self.save(playlists, name: playlists[index].title)
        }
    }

    private func containsTrack(_ playlist: GGMusicPlaylist) -> Bool {
        guard let url = self.track.externalURL, let link = GGMusicServiceLink(url) else { return false }
        return playlist.tracks.contains { track in
            track.externalURL.flatMap(GGMusicServiceLink.init)?.embed == link.embed
        }
    }

    private func save(_ playlists: [GGMusicPlaylist], name: String) {
        guard self.session.save(playlists) else { self.error(GGStrings.Music.libraryLimit); return }
        let alert = UIAlertController(title: GGStrings.Music.songAddedToPlaylist(name: name), message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: GGStrings.Music.ok, style: .default, handler: { [weak self] _ in
            self?.navigationController?.popViewController(animated: true)
        }))
        self.native(alert)
    }
}

final class GGMusicImportController: GGMusicScreen {
    enum Source {
        case channel(EnginePeer)
        case spotify(GGMusicServiceLink)
        case youtube(String, String?)
    }

    private let source: Source
    private var spotifyPage: GGSpotifyPlaylistPage?
    private var spotifySnapshot: GGSpotifyPlaylistPage.Page?
    private let target: String?
    private var libraryAction: GGMusicLibraryAction<GGAccountSettingSnapshot<[GGMusicPlaylist]>>
    private let scan = GGMusicChannelScan()
    private let youtubeScan = MetaDisposable()
    private var tracks: [GGMusicTrack] = [] {
        didSet {
            if self.wantsAll { self.selected = Set(self.tracks.map(\.id)) }
        }
    }
    private var selected = Set<String>()
    /// A playlist from a link is wanted whole until something in it is chosen.
    private var wantsAll = false
    private var total: Int = 0
    private var scanning = true
    private var complete = false
    private var scanStarted = false
    private var serviceTitle: String?
    override var allowsPlayer: Bool { return self.usesDesktopLayout }
    fileprivate override var usesLibraryLayout: Bool { return true }
    override var screenTitle: String {
        switch self.source {
        case let .channel(channel): return channel.compactDisplayTitle
        case let .spotify(link): return self.serviceTitle ?? link.service.rawValue
        case let .youtube(_, title): return self.serviceTitle ?? title ?? GGMusicServiceLink.Service.youtube.rawValue
        }
    }

    init(session: GGMusicSession, channel: EnginePeer, target: String?, libraryAction: GGMusicLibraryAction<GGAccountSettingSnapshot<[GGMusicPlaylist]>>) {
        self.source = .channel(channel)
        self.target = target
        self.libraryAction = libraryAction
        super.init(session: session, tableStyle: .plain)
    }
    init(session: GGMusicSession, source: Source, target: String?, libraryAction: GGMusicLibraryAction<GGAccountSettingSnapshot<[GGMusicPlaylist]>>) {
        self.source = source
        self.wantsAll = true
        self.target = target
        self.libraryAction = libraryAction
        super.init(session: session, tableStyle: .plain)
    }

    required init(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !self.scanStarted else { return }
        self.beginScan()
    }

    private func beginScan() {
        self.scanStarted = true
        self.scanning = true
        self.complete = false
        if self.spotifySnapshot == nil {
            self.tracks = []
            self.selected = []
            self.total = 0
        }
        self.refresh()
        switch self.source {
        case let .channel(channel):
            self.scan.start(context: self.session.context, peerId: channel.id) { [weak self] tracks, total, complete, scanning in
                guard let self else { return }
                self.tracks = tracks
                self.total = Int(total)
                self.complete = complete
                self.scanning = scanning
                self.refresh()
            }
        case let .spotify(link):
            self.beginSpotifyScan(link)
        case let .youtube(id, _):
            self.youtubeScan.set((GGMusicSongSearch.loadPlaylist(id: id) |> deliverOnMainQueue).start(next: { [weak self] result in
                guard let self else { return }
                self.scanning = false
                if let result {
                    self.serviceTitle = result.title
                    self.tracks = result.tracks
                    self.total = result.total
                    self.complete = result.complete
                } else {
                    self.error(GGStrings.Music.serviceImportFailed)
                }
                self.refresh()
            }))
        }
    }

    private func beginSpotifyScan(_ link: GGMusicServiceLink) {
        let page = GGSpotifyPlaylistPage(link: link, maximumTracks: GGMusicLibrary.maximumTracks)
        self.spotifyPage = page
        page.load(in: self.displayNode.view, previous: self.spotifySnapshot, progress: { [weak self, weak page] snapshot in
            guard let self, let page, self.spotifyPage === page else { return }
            self.applySpotifySnapshot(snapshot)
            self.refresh()
        }, completion: { [weak self, weak page] result in
            guard let self, let page, self.spotifyPage === page else { return }
            self.spotifyPage = nil
            self.scanning = false
            switch result {
            case let .success(snapshot):
                self.applySpotifySnapshot(snapshot)
            case let .failure(error):
                if case .tooLarge? = error as? GGSpotifyPlaylistPage.Failure {
                    self.error(GGStrings.Music.serviceImportLimit)
                } else {
                    self.error(GGStrings.Music.serviceImportFailed)
                }
            }
            self.refresh()
        })
    }

    private func applySpotifySnapshot(_ snapshot: GGSpotifyPlaylistPage.Page) {
        self.complete = snapshot.isComplete
        guard self.spotifySnapshot != snapshot else { return }
        self.spotifySnapshot = snapshot
        self.serviceTitle = snapshot.title.flatMap { $0.isEmpty ? nil : $0 } ?? self.serviceTitle
        self.total = snapshot.displayTotal
        var existingIDs = Dictionary(grouping: self.tracks.reversed(), by: \.sourceKey).mapValues { $0.map(\.id) }
        self.tracks = snapshot.rows.map { row in
            let id = existingIDs[row.url]?.popLast() ?? UUID().uuidString
            return GGMusicTrack(url: row.url, title: row.title.isEmpty ? nil : row.title,
                                performer: row.artist, duration: Self.spotifyDuration(row.duration), artworkURL: row.image, id: id, isrc: row.isrc)
        }
        self.selected.formIntersection(Set(self.tracks.map(\.id)))
    }

    private static func spotifyDuration(_ text: String) -> Int {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (2 ... 3).contains(parts.count) else { return 0 }
        var duration = 0
        for (index, part) in parts.enumerated() {
            guard part.utf8.count <= 3, let value = Int(part), value >= 0, index == 0 || value < 60 else { return 0 }
            duration = duration * 60 + value
        }
        return duration <= 604_800 ? duration : 0
    }

    override func viewWillDisappear(_ animated: Bool) {
        if self.scanning {
            self.cancelScan()
            self.scanStarted = false
        }
        super.viewWillDisappear(animated)
    }

    private func cancelScan() {
        self.scan.cancel()
        self.youtubeScan.set(nil)
        self.spotifyPage?.cancel()
        self.spotifyPage = nil
        self.scanning = false
    }

    deinit { self.youtubeScan.dispose() }

    fileprivate override func makeSections() -> [GGMusicSection] {
        let tracks = self.tracks.filter { self.matches($0.title + " " + $0.performer) }
        var info = GGStrings.Music.scanProgress(found: String(self.tracks.count), total: String(self.total))
        if self.scanning { info += "\n" + GGStrings.Music.loading }
        else if !self.complete { info += "\n" + GGStrings.Music.scanIncomplete }
        var actions: [GGMusicRow] = [
            .action("all", GGStrings.Music.selectAll, !tracks.isEmpty),
            .action("none", GGStrings.Music.clearSelection, !self.selected.isEmpty),
            .action("import", GGStrings.Music.importSelected(count: self.selected.count), !self.selected.isEmpty)
        ]
        if !self.scanning && !self.complete { actions.append(.action("retry", GGStrings.Music.retryScan, true)) }
        return [GGMusicSection(title: "", footer: info, rows: actions), GGMusicSection(title: GGStrings.Music.selectTracks, footer: "", rows: tracks.map { .track($0, self.selected.contains($0.id)) })]
    }

    fileprivate override func select(_ row: GGMusicRow) {
        switch row {
        case let .track(track, _):
            self.wantsAll = false
            if !self.selected.insert(track.id).inserted { self.selected.remove(track.id) }
            self.refresh()
        case let .action(id, _, _):
            if id == "all" || id == "none" { self.wantsAll = false }
            if id == "all" { self.selected.formUnion(self.tracks.filter { self.matches($0.title + " " + $0.performer) }.map(\.id)); self.refresh() }
            else if id == "none" { self.selected = []; self.refresh() }
            else if id == "import" { self.importSelected() }
            else if id == "retry" { self.beginScan() }
        default: break
        }
    }

    /// The songs are in the library at once. Their recordings are looked up while the playlist is already open.
    private func importSelected() {
        let tracks = self.tracks.filter { self.selected.contains($0.id) }
        if !tracks.isEmpty { self.importTracks(tracks) }
    }

    @discardableResult
    private func importTracks(_ tracks: [GGMusicTrack]) -> Bool {
        var values = self.session.playlists
        if let target = self.target {
            guard let index = values.firstIndex(where: { $0.id == target }) else { self.error(GGStrings.Music.unavailable); return false }
            var keys = Set(values[index].tracks.map(\.sourceKey))
            values[index].tracks += tracks.filter { keys.insert($0.sourceKey).inserted }
        } else {
            let channelId: Int64?
            if case let .channel(channel) = self.source {
                channelId = channel.id.toInt64()
            } else {
                channelId = nil
            }
            values.append(GGMusicPlaylist(id: UUID().uuidString, title: String(self.screenTitle.prefix(256)), channelId: channelId, tracks: tracks))
        }
        // A selection over the metadata limit must remain editable/retryable.
        guard GGMusicLibrary.validate(values) else { self.error(GGStrings.Music.libraryLimit); return false }
        guard self.session.consume(self.libraryAction) else { self.error(GGStrings.Music.unavailable); return false }
        guard self.session.save(values) else {
            let current = GGMusicLibrary.playlists.snapshot(for: self.session.context.account.id.gg)
            if let retry = self.libraryAction.retryAfterRejectedMutation(if: current) { self.libraryAction = retry }
            self.error(GGStrings.Music.libraryLimit)
            return false
        }
        // Saving is metadata-only. Open the playlist, where Select → Download still asks first.
        self.cancelScan()
        let id = self.target ?? values.last!.id
        if let navigation = self.navigationController as? NavigationController {
            navigation.replaceController(self, with: GGMusicPlaylistController(session: self.session, id: id), animated: true)
        }
        return true
    }
}

/// The recordings a song can have. A touch plays one and makes it the song's from then on.
final class GGMusicRecordingsController: GGMusicScreen {
    enum Subject {
        /// The songs of a playlist that have several, the likeliest of which plays meanwhile.
        case questions(playlistID: String)
        /// One song whose recording is not the wanted one, or gives no sound.
        case song(GGMusicTrack, playlistID: String?, notice: String?)
    }

    private struct Question {
        let track: GGMusicTrack
        var options: [GGMusicTrack]
        var choice: String?
    }

    private let subject: Subject
    private var questions: [Question] = []
    private var isLoading: Bool
    private var didStart = false
    private let request = MetaDisposable()
    private var offer: GGMusicShop.Offer?
    private let shopRequest = MetaDisposable()
    private var files: GGMusicFileImport?
    private var isFetching = false
    private var pageFailure: GGMusicPageSound.Failure?
    /// Songs that got another recording here. It is loaded when the screen is left: until then the listener is still trying them.
    private var chosenSongs = Set<String>()

    override var screenTitle: String {
        if case .song = self.subject { return GGStrings.Music.otherRecording }
        return GGStrings.Music.chooseRecordings
    }
    fileprivate override var usesLibraryLayout: Bool { return true }
    fileprivate override var showsSearchField: Bool { return false }
    fileprivate override var emphasizesHeaders: Bool { return true }
    fileprivate override var keepsRows: Bool { return true }

    init(session: GGMusicSession, subject: Subject) {
        self.subject = subject
        if case .song = subject { self.isLoading = true } else { self.isLoading = false }
        super.init(session: session, tableStyle: .grouped)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func shows(_ track: GGMusicTrack) -> Bool {
        if case let .song(song, _, _) = self.subject { return song.id == track.id }
        return false
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !self.didStart, case let .song(track, _, _) = self.subject else { return }
        self.didStart = true
        // With an account the page was asked already, when the song was to play.
        if self.restrictedUpload != nil, GGMusicYouTubeAccount.isSignedIn.value { self.pageFailure = GGMusicYouTubeAccount.failure(of: track) }
        self.request.set((GGMusicFinder.others(track) |> deliverOnMainQueue).start(next: { [weak self] options in
            guard let self else { return }
            self.isLoading = false
            self.questions = [Question(track: track, options: options, choice: nil)]
            self.refresh()
            guard options.isEmpty else { return }
            self.shopRequest.set((GGMusicShop.offer(track) |> deliverOnMainQueue).start(next: { [weak self] offer in
                guard let self, let offer else { return }
                self.offer = offer
                self.refresh()
            }))
        }))
    }

    /// A question stays in its place after it is answered: another recording may be better still.
    private func updateQuestions() {
        guard case let .questions(playlistID) = self.subject else { return }
        for question in self.session.questions(in: playlistID) {
            if let index = self.questions.firstIndex(where: { $0.track.id == question.track.id }) {
                self.questions[index].options = question.options
            } else {
                self.questions.append(Question(track: question.track, options: question.options, choice: question.options.first?.id))
            }
        }
    }

    /// The recording that is the song's now.
    private func choice(_ question: Question) -> String? {
        if let choice = question.choice { return choice }
        guard let videoID = self.session.recordingID(of: question.track) else { return nil }
        return question.options.first { GGMusicSongSearch.videoID(of: $0) == videoID }?.id
    }

    /// The playlist with the song, which can get a file of its own there.
    private var filePlaylistID: String? {
        guard case let .song(track, playlistID?, _) = self.subject,
              self.session.playlists.first(where: { $0.id == playlistID })?.tracks.contains(where: { $0.id == track.id }) == true else { return nil }
        return playlistID
    }

    private func attachFile() {
        guard case let .song(track, _, _) = self.subject, let playlistID = self.filePlaylistID else { return }
        let files = self.files ?? GGMusicFileImport(session: self.session, playlistID: playlistID, screen: self) { [weak self] track in self?.playOwn(track) }
        self.files = files
        files.choose(.replace(track), title: GGStrings.Music.attachAudioFile)
    }

    /// The song has its sound now: it plays, and there is nothing to choose any more.
    private func playOwn(_ track: GGMusicTrack) {
        guard let playlistID = self.filePlaylistID else { return }
        self.session.play(track, in: playlistID)
        self.dismiss()
    }

    // MARK: - YouTube's page

    /// The upload that YouTube keeps from everybody who is not signed in.
    private var restrictedUpload: String? {
        guard case let .song(track, _, _) = self.subject, self.filePlaylistID != nil else { return nil }
        return GGMusicYouTubeAccount.restrictedUpload(of: track)
    }

    private func signIn() {
        self.native(GGMusicYouTubePageController.make(.signIn) { [weak self] isSignedIn in
            self?.refresh()
            if isSignedIn { self?.fetchFromPage() }
        })
    }

    private func openPage() {
        guard let videoID = self.restrictedUpload else { return }
        self.native(GGMusicYouTubePageController.make(.song(videoID: videoID)) { [weak self] isDone in
            if isDone { self?.fetchFromPage() }
        })
    }

    private func fetchFromPage() {
        guard !self.isFetching, let videoID = self.restrictedUpload, let playlistID = self.filePlaylistID, case let .song(song, _, _) = self.subject,
              let track = self.session.playlists.first(where: { $0.id == playlistID })?.tracks.first(where: { $0.id == song.id }) else { return }
        guard !self.session.isDownloading else { self.toast(GGStrings.Music.loading); return }
        self.isFetching = true
        self.pageFailure = nil
        self.refresh()
        self.session.startDownloads([track], action: self.session.libraryAction(), mode: .page(videoID)) { [weak self] loaded in
            guard let self else { return }
            self.isFetching = false
            if let loaded {
                self.playOwn(loaded)
            } else {
                self.pageFailure = GGMusicYouTubeAccount.failure(of: song) ?? .network
                self.refresh()
            }
        }
    }

    fileprivate override func makeSections() -> [GGMusicSection] {
        self.updateQuestions()
        let isFruitless = !self.isLoading && self.questions.allSatisfy { $0.options.isEmpty }
        var info: [String] = []
        let isRestricted = self.restrictedUpload != nil
        if isRestricted {
            // Who has signed in already needs no advice to do it.
            if !GGMusicYouTubeAccount.isSignedIn.value { info.append(GGStrings.Music.ageRestricted) }
        } else if case let .song(_, _, notice?) = self.subject, !(self.isLoading && notice == GGStrings.Music.similarRecordings) {
            info.append(isFruitless && notice == GGStrings.Music.similarRecordings ? GGStrings.Music.recordingNotFound : notice)
        }
        if self.isLoading {
            if !self.isFetching { info.append(GGStrings.Music.loading) }
        } else if isFruitless {
            if !isRestricted, info != [GGStrings.Music.recordingNotFound] { info.append(GGStrings.Music.noOtherRecording) }
            if self.offer != nil { info.append(GGStrings.Music.buyInfo) }
            if self.filePlaylistID == nil { info.append(GGStrings.Music.ownFileHint(action: GGStrings.Music.attachAudioFile)) }
        } else {
            info.append(GGStrings.Music.chooseRecordingsInfo)
        }
        // What YouTube does not give still plays from a file, or in the app of the service the song comes from.
        var rows: [GGMusicRow] = []
        if isRestricted {
            if self.isFetching {
                info.append(GGStrings.Music.youtubeLoading)
            } else {
                switch self.pageFailure {
                case .needsPerson?: info.append(GGStrings.Music.youtubeConfirm)
                case .unavailable?, .network?: info.append(GGStrings.Music.youtubeFailed)
                case .signedOut?, nil: break
                }
                if !GGMusicYouTubeAccount.isSignedIn.value {
                    rows.append(.action("youtube", GGStrings.Music.youtubeSignIn, true))
                } else if self.pageFailure == .needsPerson {
                    rows.append(.action("youtubePage", GGStrings.Music.youtubeOpenPage, true))
                } else {
                    rows.append(.action("youtube", GGStrings.Music.youtubeDownload, true))
                }
            }
            rows.append(.action("file", GGStrings.Music.attachAudioFile, true))
        }
        if isFruitless {
            if let offer = self.offer { rows.append(.action(isRestricted ? "shop" : "buy", GGStrings.Music.buyInStore(price: offer.price), true)) }
            if let link = self.serviceLink { rows.append(.action(self.offer == nil && !isRestricted ? "service" : "open", GGStrings.Music.openInService(service: link.service.rawValue), true)) }
            if !isRestricted, self.filePlaylistID != nil { rows.append(.action("file", GGStrings.Music.attachAudioFile, true)) }
        } else if !isRestricted, !self.isLoading, self.filePlaylistID != nil, case .song(_, _, .some) = self.subject {
            // The song itself was not found. What follows is only like it.
            rows.append(.action("file", GGStrings.Music.attachAudioFile, true))
        }
        var sections = [GGMusicSection(title: "", footer: info.joined(separator: "\n\n"), rows: rows)]
        for question in self.questions where !question.options.isEmpty {
            let track = question.track, choice = self.choice(question)
            var details = [track.title, track.performer].filter { !$0.isEmpty }
            if track.duration > 0 { details.append("\(track.duration / 60):\(String(format: "%02d", track.duration % 60))") }
            sections.append(GGMusicSection(title: details.joined(separator: " · "), footer: "",
                                           rows: question.options.map { .recording(track.id, $0, $0.id == choice) }))
        }
        return sections
    }

    /// Only the recording that is chosen can be the one that sounds.
    fileprivate override func recordingActivity(_ songID: String, _ option: GGMusicTrack) -> GGMusicSession.Activity {
        guard let question = self.questions.first(where: { $0.track.id == songID }), self.choice(question) == option.id else { return .none }
        return self.session.activity(of: question.track)
    }

    private var serviceLink: GGMusicServiceLink? {
        guard case let .song(track, _, _) = self.subject, let link = track.serviceURL.flatMap(GGMusicServiceLink.init),
              GGMusicSongSearch.videoID(ofURL: link.original.absoluteString) == nil else { return nil }
        return link
    }

    fileprivate override func select(_ row: GGMusicRow) {
        if case let .action(id, _, _) = row, ["service", "open"].contains(id), let link = self.serviceLink {
            UIApplication.shared.open(link.original)
            return
        }
        if case let .action(id, _, _) = row, ["buy", "shop"].contains(id), let offer = self.offer {
            UIApplication.shared.open(offer.url)
            return
        }
        if case let .action(id, _, _) = row {
            switch id {
            case "file": self.attachFile()
            case "youtube": GGMusicYouTubeAccount.isSignedIn.value ? self.fetchFromPage() : self.signIn()
            case "youtubePage": self.openPage()
            default: break
            }
            return
        }
        guard case let .recording(songID, option, _) = row, let index = self.questions.firstIndex(where: { $0.track.id == songID }) else { return }
        self.play(option, of: index)
    }

    fileprivate override func recordingOptions(_ songID: String, _ option: GGMusicTrack) {
        guard let index = self.questions.firstIndex(where: { $0.track.id == songID }) else { return }
        self.play(option, of: index)
    }

    private func play(_ option: GGMusicTrack, of index: Int) {
        let question = self.questions[index]
        if self.choice(question) == option.id, self.recordingActivity(question.track.id, option) != .none {
            self.session.togglePlayPause()
            return
        }
        self.questions[index].choice = option.id
        self.chosenSongs.insert(question.track.id)
        let playlistID: String?
        switch self.subject {
        case let .questions(id): playlistID = id
        case let .song(_, id, _): playlistID = id
        }
        if !self.session.choose(option, for: question.track) {
            if let playlistID, let row = self.session.playlists.first(where: { $0.id == playlistID })?.tracks.first(where: { $0.id == question.track.id }) {
                self.session.play(row, in: playlistID)
            } else {
                self.session.playRecording(option)
            }
        }
        self.refresh()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard !self.chosenSongs.isEmpty, (self.navigationController as? NavigationController)?.viewControllers.contains(where: { $0 === self }) != true else { return }
        let songs = self.chosenSongs
        self.chosenSongs = []
        switch self.subject {
        case let .questions(playlistID), let .song(_, playlistID?, _): self.session.downloadChosen(songs, in: playlistID)
        case .song: break
        }
    }

    deinit {
        self.request.dispose()
        self.shopRequest.dispose()
    }
}
