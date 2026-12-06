import GGCore
import QuartzCore
import UIKit

public final class GGNeonRingLayer: CALayer {
    public static var isEnabled: Bool {
        GGFlashState.shared.isAnimationsEnabled && GGFlashState.roundVideoRing.value
    }

    public static var currentVariant: GGFlashThemeVariant { GGFlashState.shared.variant }

    private let halo = CAShapeLayer()
    private let core = CAShapeLayer()
    private var diameter: CGFloat = 0
    private var variant: GGFlashThemeVariant?

    public override init() {
        super.init()
        self.setUpLayers()
    }

    public override init(layer: Any) {
        super.init(layer: layer)
        self.setUpLayers()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        self.setUpLayers()
    }

    private func setUpLayers() {
        self.isHidden = true
        for layer in [self.halo, self.core] {
            layer.fillColor = nil
            self.addSublayer(layer)
        }
        self.halo.lineWidth = 5.0
        self.core.lineWidth = 2.0
    }

    public func update(diameter: CGFloat, variant: GGFlashThemeVariant, animate: Bool) {
        guard diameter > 5.0, variant != .off else {
            self.hideRing()
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.isHidden = false
        if self.diameter != diameter {
            self.diameter = diameter
            let bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            let path = CGPath(ellipseIn: bounds.insetBy(dx: 2.5, dy: 2.5), transform: nil)
            for layer in [self.halo, self.core] {
                layer.frame = bounds
                layer.path = path
            }
        }
        if self.variant != variant {
            self.variant = variant
            let color = UIColor(rgb: variant == .reverseFlash ? 0xf94a65 : 0xffbf55)
            self.halo.strokeColor = color.withAlphaComponent(0.31).cgColor
            self.core.strokeColor = color.cgColor
        }
        CATransaction.commit()
        let key = "breathing"
        if !animate || UIAccessibility.isReduceMotionEnabled {
            self.removeAnimation(forKey: key)
        } else if self.animation(forKey: key) == nil {
            let breathing = CABasicAnimation(keyPath: "opacity")
            breathing.fromValue = 0.62
            breathing.toValue = 1.0
            breathing.duration = 1.15
            breathing.autoreverses = true
            breathing.repeatCount = .infinity
            self.add(breathing, forKey: key)
        }
    }

    public func hideRing() {
        self.isHidden = true
        self.removeAnimation(forKey: "breathing")
    }
}
