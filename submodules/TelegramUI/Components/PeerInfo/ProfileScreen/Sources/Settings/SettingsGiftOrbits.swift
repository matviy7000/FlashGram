import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import AccountContext
import TelegramPresentationData
import ProfileModel
import ProfileMotion

// GHOST: the whole file. The Settings tab most people have is today's `PeerInfoScreen`, whose rows FlashGram's own
// settings live in; Settings v2 has the gifts' drops but not those rows. This puts the drops around the avatar there.

/// The gifts on orbits around the avatar of today's Settings tab: profile v2's drops (`ProfileGiftOrbitsView`) with a
/// motion clock, a subscription and a gesture of their own, fed by the old header's layout (`PeerInfoHeaderNode`).
public final class SettingsGiftOrbits {
    /// What the old header knows about its avatar this pass, in the header's coordinates (the screen's).
    public struct Layout: Equatable {
        /// The avatar with the page neither scrolled nor pulled.
        public var restAvatarFrame: CGRect
        /// The round avatar now, or where it would be under the expanded photo.
        public var avatarFrame: CGRect
        /// Where a held drop may go.
        public var bounds: CGRect
        /// The bottom of the area where a horizontal drag spins the rings.
        public var spinBottom: CGFloat
        public var contentOffset: CGFloat
        public var isAvatarExpanded: Bool
        /// Edit mode or search.
        public var isHidden: Bool

        public init(restAvatarFrame: CGRect, avatarFrame: CGRect, bounds: CGRect, spinBottom: CGFloat, contentOffset: CGFloat, isAvatarExpanded: Bool, isHidden: Bool) {
            self.restAvatarFrame = restAvatarFrame
            self.avatarFrame = avatarFrame
            self.bounds = bounds
            self.spinBottom = spinBottom
            self.contentOffset = contentOffset
            self.isAvatarExpanded = isAvatarExpanded
            self.isHidden = isHidden
        }
    }

    /// The gesture recognizer holds its target weakly; the orbits keep this one.
    private final class GestureTarget: NSObject {
        weak var view: UIView?
        weak var orbits: ProfileGiftOrbitsView?

        init(view: UIView, orbits: ProfileGiftOrbitsView) {
            self.view = view
            self.orbits = orbits
        }

        @objc func gesture(_ recognizer: ProfileGiftOrbitsGestureRecognizer) {
            guard let view = self.view, let orbits = self.orbits else {
                return
            }
            switch recognizer.state {
            case .began:
                orbits.beginTouch(at: view.convert(recognizer.startPoint, to: orbits.frontContainer))
                orbits.moveTouch(translation: recognizer.translation)
            case .changed:
                orbits.moveTouch(translation: recognizer.translation)
            case .ended:
                orbits.endTouch(translation: recognizer.translation, velocity: recognizer.velocity)
            case .cancelled, .failed:
                orbits.cancelTouch()
            default:
                break
            }
        }
    }

    /// The drops behind the avatar and those in front of it. The header places both over its whole area; they take no
    /// touches themselves.
    public var backView: UIView {
        return self.orbits.backContainer
    }
    public var frontView: UIView {
        return self.orbits.frontContainer
    }

    /// A tapped drop's gift id (`isGift(_:id:)`).
    public var openGift: ((String) -> Void)?

    private let context: AccountContext
    private let motion: ProfileMotion
    private let motionDriver: ProfileMotionDriver
    private let orbits: ProfileGiftOrbitsView
    private var intro = ProfileOrbitIntro()
    private var gestureTarget: GestureTarget?

    private var giftsContext: ProfileGiftsContext?
    private var giftsDisposable: Disposable?
    private var gifts: [ProfileGiftOrbitsView.Gift] = []
    private var layout: Layout?
    private var dateTimeFormat: PresentationDateTimeFormat?

    public init(context: AccountContext) {
        self.context = context
        self.motion = ProfileMotion(reduceMotion: {
            return UIAccessibility.isReduceMotionEnabled
        })
        self.motionDriver = ProfileMotionDriver(motion: self.motion)
        self.orbits = ProfileGiftOrbitsView(context: context, motion: self.motion)
        // The tab does not open with a push, so there is no open to spring in with: the drops join when they are known.
        self.intro.land()
        self.orbits.isPageVisible = false
        self.orbits.frontContainer.windowUpdated = { [weak self] in
            guard let self else {
                return
            }
            self.orbits.isPageVisible = self.orbits.frontContainer.window != nil
        }
        self.orbits.onTap = { [weak self] id in
            self?.openGift?(id)
        }
        self.motion.onFrame = { [weak self] in
            self?.apply()
        }
    }

    deinit {
        self.giftsDisposable?.dispose()
    }

    /// Whether `gift` is the one a drop with `id` shows. Of an ordinary gift's copies, one the profile shows.
    public static func isGift(_ gift: ProfileGiftsContext.State.StarGift, id: String) -> Bool {
        guard profileOrbitGiftId(gift.gift) == id else {
            return false
        }
        if case .generic = gift.gift, !gift.pinnedToTop && !gift.savedToProfile {
            return false
        }
        return true
    }

    /// Only a collectible has a t.me/nft page.
    public static func hasLink(id: String) -> Bool {
        return !id.hasPrefix(profileOrbitOrdinaryGiftPrefix)
    }

    /// Grabbing a drop and spinning the rings, on a view that contains the header and the scroll view under it.
    public func installGesture(on view: UIView, scrollView: UIScrollView) {
        if self.gestureTarget != nil {
            return
        }
        let target = GestureTarget(view: view, orbits: self.orbits)
        self.gestureTarget = target
        let recognizer = ProfileGiftOrbitsGestureRecognizer(target: target, action: #selector(GestureTarget.gesture(_:)))
        recognizer.canGrab = { [weak self, weak view] point in
            guard let self, let view else {
                return false
            }
            return self.orbits.canGrab(at: view.convert(point, to: self.orbits.frontContainer))
        }
        recognizer.isInSpinArea = { [weak self, weak view] point in
            guard let self, let view else {
                return false
            }
            return self.orbits.isInSpinArea(view.convert(point, to: self.orbits.frontContainer))
        }
        view.addGestureRecognizer(recognizer)
        scrollView.panGestureRecognizer.require(toFail: recognizer)
        // The swipe between tabs leaves the drops and the rings alone; it starts from the rows as before.
        view.interactiveTransitionGestureRecognizerTest = { [weak self, weak view] point in
            guard let self, let view else {
                return false
            }
            let local = view.convert(point, to: self.orbits.frontContainer)
            return self.orbits.isInSpinArea(local) || self.orbits.canGrab(at: local)
        }
    }

    /// The header's pass: every layout and every scroll.
    public func update(giftsContext: ProfileGiftsContext, peerId: EnginePeer.Id, layout: Layout, dateTimeFormat: PresentationDateTimeFormat) {
        let expand: CGFloat = layout.isAvatarExpanded ? 1.0 : 0.0
        let animatesExpansion = self.layout != nil && self.orbits.frontContainer.window != nil
        self.layout = layout
        self.dateTimeFormat = dateTimeFormat
        if self.motion.target(.expand) != expand {
            if animatesExpansion {
                self.motion.animate(.expand, to: expand, .smooth(0.35))
            } else {
                self.motion.set(.expand, expand)
            }
        }
        if self.giftsContext !== giftsContext {
            self.giftsContext = giftsContext
            self.giftsDisposable?.dispose()
            self.giftsDisposable = (profileOrbitGiftsSignal(context: self.context, giftsContext: giftsContext, peerId: peerId)
            |> deliverOnMainQueue).start(next: { [weak self, weak giftsContext] gifts in
                guard let self, let giftsContext, self.giftsContext === giftsContext else {
                    return
                }
                // A refreshed Settings tab brings a new gifts context, empty until it has loaded: the drops stay.
                if gifts.isEmpty, !self.gifts.isEmpty, let state = giftsContext.currentState, case .loading = state.dataState {
                    return
                }
                if self.gifts != gifts {
                    self.gifts = gifts
                    self.apply()
                }
            })
        }
        self.apply()
    }

    private func apply() {
        guard let layout = self.layout, let dateTimeFormat = self.dateTimeFormat else {
            return
        }
        let expand = self.motion.value(.expand)
        let scroll = max(0.0, layout.contentOffset)
        let stretch = layout.isAvatarExpanded ? 0.0 : max(0.0, -layout.contentOffset)
        let avatarCenter = CGPoint(x: layout.avatarFrame.midX, y: layout.avatarFrame.midY)
        self.orbits.spinArea = CGRect(x: layout.bounds.minX, y: 0.0, width: layout.bounds.width, height: layout.spinBottom)
        self.orbits.update(gifts: self.gifts, intro: self.intro, inputs: ProfileGiftOrbitsView.Inputs(
            // The old header's avatar follows a pull all the way, the drops 0.6 of it (`profileGiftDropPlacement`): the
            // centre goes down by the rest.
            center: CGPoint(x: layout.restAvatarFrame.midX, y: layout.restAvatarFrame.midY + stretch * 0.4),
            avatarRadius: layout.restAvatarFrame.width * 0.5,
            suckCenter: avatarCenter,
            bounds: layout.bounds,
            stretch: stretch,
            expand: expand,
            isHidden: layout.isHidden,
            suction: ProfileCurve.ramp(scroll, ProfileCollapseMetrics.suctionStart, ProfileCollapseMetrics.suctionEnd),
            scroll: scroll,
            avatarCircle: expand < 0.02 ? layout.avatarFrame : nil,
            glassSpots: []
        ), dateTimeFormat: dateTimeFormat)
    }
}
