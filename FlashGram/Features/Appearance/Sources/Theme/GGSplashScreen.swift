import Foundation
import UIKit
import Display
import AccountContext
import GGCore
import GGHooks
import GGAppearanceSettings

/// «Анімований екран запуску» (feature 15 of 2026-11-25): a 0.2 s appearance of the Flash /
/// Reverse-Flash emblem over the cold-launch screen, with one micro flash of light behind it.
///
/// It is not a launch screen and not a blocking logo: the app is already built behind it, so the
/// emblem appears on top of the window the moment the first account's controllers exist and is gone
/// 0.2 s later, leaving the chat list where it is. Nothing is delayed by it — the view does not take
/// touches and the window's own layout is untouched.
///
/// Shown once per process (a return from the background is not a launch), only when the Flash design
/// is on, only when its own switch is on, and never while the system asks for reduced motion — a
/// flash of light is exactly what that setting exists to stop.
enum GGSplashScreen {
    private static var didShow = false

    static func register() {
        GGLifecycleHooks.rootControllersDidLoad.register({ context, _ in
            GGSplashScreen.presentIfNeeded(context: context)
        })
    }

    private static func presentIfNeeded(context: AccountContext) {
        guard !GGSplashScreen.didShow else {
            return
        }
        guard context.sharedContext.applicationBindings.isMainApp else {
            return
        }
        GGSplashScreen.didShow = true
        guard GGAppearanceSettings.splash.value, GGAppearanceSettings.flashAnimations.value, !UIAccessibility.isReduceMotionEnabled else {
            return
        }
        let variant = GGAppearanceSnapshot.current.flashVariant
        guard variant != .off else {
            return
        }
        guard let window = context.sharedContext.mainWindow else {
            return
        }
        let view = GGSplashView(variant: variant)
        view.frame = window.hostView.containerView.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.hostView.containerView.addSubview(view)
        view.animate()
    }
}

private final class GGSplashView: UIView {
    private let haloLayer = CAShapeLayer()
    private let emblemLayer = CALayer()
    private let flashLayer = CAShapeLayer()

    init(variant: GGFlashThemeVariant) {
        super.init(frame: .zero)
        self.isUserInteractionEnabled = false
        self.accessibilityElementsHidden = true

        let glow = UIColor(rgb: variant == .reverseFlash ? 0xFF243B : 0xFFB800)
        self.haloLayer.fillColor = UIColor.clear.cgColor
        self.haloLayer.strokeColor = glow.cgColor
        self.haloLayer.lineWidth = 2.0
        self.haloLayer.opacity = 0.0
        self.haloLayer.shadowColor = glow.cgColor
        self.haloLayer.shadowRadius = 18.0
        self.haloLayer.shadowOpacity = 0.9
        self.haloLayer.shadowOffset = .zero

        self.flashLayer.fillColor = UIColor.white.cgColor
        self.flashLayer.opacity = 0.0
        self.flashLayer.shadowColor = glow.cgColor
        self.flashLayer.shadowRadius = 24.0
        self.flashLayer.shadowOpacity = 1.0
        self.flashLayer.shadowOffset = .zero

        self.emblemLayer.contents = UIImage(named: variant.emblemImageName, in: .main, compatibleWith: nil)?.cgImage
        self.emblemLayer.contentsGravity = .resizeAspect
        self.emblemLayer.cornerCurve = .continuous
        self.emblemLayer.masksToBounds = true
        self.layer.addSublayer(self.haloLayer)
        self.layer.addSublayer(self.flashLayer)
        self.layer.addSublayer(self.emblemLayer)
    }

    required init?(coder: NSCoder) {
        preconditionFailure()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let side = min(self.bounds.width * 0.42, 148.0)
        let center = CGPoint(x: self.bounds.midX, y: self.bounds.midY)
        let rect = CGRect(x: center.x - side / 2.0, y: center.y - side / 2.0, width: side, height: side)
        self.emblemLayer.bounds = CGRect(origin: .zero, size: rect.size)
        self.emblemLayer.position = center
        self.emblemLayer.cornerRadius = side * 0.23

        let haloRect = rect.insetBy(dx: -10.0, dy: -10.0)
        self.haloLayer.bounds = CGRect(origin: .zero, size: haloRect.size)
        self.haloLayer.position = center
        self.haloLayer.path = UIBezierPath(roundedRect: self.haloLayer.bounds, cornerRadius: haloRect.width * 0.23).cgPath

        let flashRect = rect.insetBy(dx: -46.0, dy: -46.0)
        self.flashLayer.bounds = CGRect(origin: .zero, size: flashRect.size)
        self.flashLayer.position = center
        self.flashLayer.path = UIBezierPath(ovalIn: self.flashLayer.bounds.insetBy(dx: flashRect.width * 0.18, dy: flashRect.height * 0.18)).cgPath
        CATransaction.commit()
    }

    func animate() {
        self.layoutIfNeeded()

        let scaleIn = CABasicAnimation(keyPath: "transform.scale")
        scaleIn.fromValue = 0.90
        scaleIn.toValue = 1.0
        scaleIn.duration = 0.10
        scaleIn.timingFunction = CAMediaTimingFunction(name: .easeOut)
        self.emblemLayer.add(scaleIn, forKey: "splash.scale")

        let fadeIn = CABasicAnimation(keyPath: "opacity")
        fadeIn.fromValue = 0.0
        fadeIn.toValue = 1.0
        fadeIn.duration = 0.045
        fadeIn.timingFunction = CAMediaTimingFunction(name: .easeOut)
        self.emblemLayer.add(fadeIn, forKey: "splash.fade")
        self.emblemLayer.opacity = 1.0

        // The halo follows a hair behind the emblem.
        let haloIn = CABasicAnimation(keyPath: "opacity")
        haloIn.fromValue = 0.0
        haloIn.toValue = 0.85
        haloIn.beginTime = CACurrentMediaTime() + 0.02
        haloIn.duration = 0.065
        haloIn.fillMode = .backwards
        self.haloLayer.add(haloIn, forKey: "splash.halo")
        self.haloLayer.opacity = 0.85

        // One brief flash behind the emblem.
        let flash = CAKeyframeAnimation(keyPath: "opacity")
        flash.values = [0.0, 0.55, 0.0]
        flash.keyTimes = [0.0, 0.35, 1.0]
        flash.beginTime = CACurrentMediaTime() + 0.055
        flash.duration = 0.105
        flash.fillMode = .backwards
        self.flashLayer.add(flash, forKey: "splash.flash")

        UIView.animate(withDuration: 0.08, delay: 0.12, options: [.curveEaseIn], animations: { [weak self] in
            self?.alpha = 0.0
        }, completion: { [weak self] _ in
            self?.removeFromSuperview()
        })
    }
}
