import Foundation
import UIKit
import QuartzCore
import GGCore

/// «Пульсуюче електричне кільце під голос» (feature 1 of 2026-11-25): while a voice message is
/// being recorded, the microphone wears a ring that breathes with the speaker's level and throws
/// small sparks outward on each loud beat.
///
/// Two things make it read as a reaction to the voice rather than as a loop: the ring's radius and
/// brightness follow the level with a fast attack and a slow release (so it does not strobe on every
/// syllable), and only a real increase above the recent average throws sparks. Silence therefore
/// leaves a dim ring that is merely present, which is exactly what a recording indicator should do.
public final class GGVoicePulseRing: UIView {
    /// Whether Flash theme animations are allowed.
    public static var isEnabled: Bool {
        return GGFlashState.shared.isDesignEnabled && GGFlashState.shared.isAnimationsEnabled
    }

    /// The colour to draw in right now, exposed so a call site does not have to import `GGCore` for
    /// one enum case: `Display` owns that edge, and the look is decided here.
    public static var currentVariant: GGFlashThemeVariant {
        return GGFlashState.shared.variant
    }

    /// The ring's outer diameter for a microphone button of `size`: the button plus room for the halo
    /// and the sparks, so the ring reads as light escaping from behind the button rather than as a
    /// border drawn on it. Floored so a sliver of a layout never produces a negative frame.
    public static func diameter(for size: CGSize) -> CGFloat {
        let side = max(size.width, size.height)
        return max(24.0, side + 24.0)
    }

    private let haloLayer = CAShapeLayer()
    private let coreLayer = CAShapeLayer()
    private let sparkLayer = CAEmitterLayer()

    /// Where the level is now, smoothed: 0…1.
    private var smoothedLevel: CGFloat = 0.0
    /// The slower average the sparks are compared against.
    private var referenceLevel: CGFloat = 0.0
    private var lastSparkAt: CFTimeInterval = 0.0
    private var displayedDiameter: CGFloat = 0.0
    private var variant: GGFlashThemeVariant?

    private let maximumExtraRadius: CGFloat = 9.0
    private let minimumCoreWidth: CGFloat = 2.0
    private let maximumCoreWidth: CGFloat = 4.0

    public override init(frame: CGRect) {
        super.init(frame: frame)
        self.setup()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        self.setup()
    }

    private func setup() {
        self.isUserInteractionEnabled = false
        self.backgroundColor = .clear

        self.haloLayer.fillColor = UIColor.clear.cgColor
        self.haloLayer.lineCap = .round
        self.haloLayer.shadowOffset = .zero
        self.haloLayer.shadowOpacity = 0.9
        self.layer.addSublayer(self.haloLayer)

        self.coreLayer.fillColor = UIColor.clear.cgColor
        self.coreLayer.lineCap = .round
        self.layer.addSublayer(self.coreLayer)

        self.sparkLayer.emitterShape = .circle
        self.sparkLayer.emitterMode = .outline
        self.sparkLayer.renderMode = .additive
        self.sparkLayer.birthRate = 0.0
        self.layer.addSublayer(self.sparkLayer)

        self.isHidden = true
    }

    /// Follows the microphone. `level` is the recorder's linear peak (0…1); the caller feeds it at
    /// the recorder's own cadence, so this method stays cheap.
    public func update(level: Float, in diameter: CGFloat, variant: GGFlashThemeVariant) {
        guard Self.isEnabled, GGFlashState.recordingRing.value, !UIAccessibility.isReduceMotionEnabled, diameter > 4.0 else {
            self.stop()
            return
        }
        self.isHidden = false
        if self.displayedDiameter != diameter {
            self.displayedDiameter = diameter
            self.applyGeometry(diameter: diameter)
        }
        if self.variant != variant {
            self.variant = variant
            self.applyColors()
        }

        let clamped = CGFloat(max(0.0, min(1.0, level)))
        // Fast attack, slow release: the ring jumps with the voice and settles unhurriedly, which is
        // what makes it feel like a level meter instead of a flicker.
        let attack: CGFloat = 0.55
        let release: CGFloat = 0.10
        if clamped > self.smoothedLevel {
            self.smoothedLevel += (clamped - self.smoothedLevel) * attack
        } else {
            self.smoothedLevel += (clamped - self.smoothedLevel) * release
        }
        self.referenceLevel += (clamped - self.referenceLevel) * 0.04

        self.applyLevel()
        self.maybeThrowSparks()
    }

    /// Leaves the recording state: no ring, no sparks, no running animations to come back to.
    public func stop() {
        self.isHidden = true
        self.smoothedLevel = 0.0
        self.referenceLevel = 0.0
        self.sparkLayer.birthRate = 0.0
        self.haloLayer.removeAllAnimations()
        self.coreLayer.removeAllAnimations()
    }

    private func applyGeometry(diameter: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let bounds = CGRect(x: 0.0, y: 0.0, width: diameter, height: diameter)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        self.coreLayer.bounds = bounds
        self.coreLayer.position = center
        self.haloLayer.bounds = bounds
        self.haloLayer.position = center
        self.coreLayer.path = UIBezierPath(ovalIn: bounds.insetBy(dx: 1.0, dy: 1.0)).cgPath
        self.haloLayer.path = UIBezierPath(ovalIn: bounds.insetBy(dx: 3.0, dy: 3.0)).cgPath
        self.sparkLayer.frame = bounds
        self.sparkLayer.emitterPosition = CGPoint(x: diameter * 0.5, y: diameter * 0.5)
        self.sparkLayer.emitterSize = CGSize(width: diameter - 6.0, height: diameter - 6.0)
        CATransaction.commit()
    }

    private func applyColors() {
        let core: UIColor
        let halo: UIColor
        if self.variant == .reverseFlash {
            core = UIColor(red: 1.0, green: 0.32, blue: 0.24, alpha: 1.0)
            halo = UIColor(red: 0.95, green: 0.10, blue: 0.16, alpha: 1.0)
        } else {
            core = UIColor(red: 1.0, green: 0.90, blue: 0.48, alpha: 1.0)
            halo = UIColor(red: 1.0, green: 0.66, blue: 0.12, alpha: 1.0)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.coreLayer.strokeColor = core.cgColor
        self.haloLayer.strokeColor = halo.cgColor
        self.haloLayer.shadowColor = halo.cgColor
        if let cell = self.sparkLayer.emitterCells?.first {
            cell.color = core.cgColor
        }
        CATransaction.commit()
    }

    private func applyLevel() {
        let level = self.smoothedLevel
        let extra = self.maximumExtraRadius * level
        let scale = (self.displayedDiameter + extra * 2.0) / max(1.0, self.displayedDiameter)
        let coreWidth = self.minimumCoreWidth + (self.maximumCoreWidth - self.minimumCoreWidth) * level

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.coreLayer.lineWidth = coreWidth
        self.haloLayer.lineWidth = coreWidth + 3.0 + 2.0 * level
        self.coreLayer.opacity = Float(0.55 + 0.45 * level)
        self.haloLayer.opacity = Float(0.20 + 0.55 * level)
        self.coreLayer.transform = CATransform3DMakeScale(scale, scale, 1.0)
        self.haloLayer.transform = CATransform3DMakeScale(scale, scale, 1.0)
        CATransaction.commit()
    }

    private func maybeThrowSparks() {
        let now = CACurrentMediaTime()
        // A beat, not every frame: the level has to rise clearly above the recent average and at
        // least 180 ms must have passed since the last burst.
        let isBeat = self.smoothedLevel > self.referenceLevel + 0.18 && self.smoothedLevel > 0.25
        guard isBeat, now - self.lastSparkAt > 0.18 else {
            return
        }
        self.lastSparkAt = now

        if self.sparkLayer.emitterCells == nil {
            self.sparkLayer.emitterCells = [self.makeSparkCell()]
        }
        self.sparkLayer.birthRate = 1.0
        // The emitter is switched off again almost at once; the emitted particles finish on their
        // own, so the burst is a puff rather than a stream.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: { [weak self] in
            self?.sparkLayer.birthRate = 0.0
        })
    }

    private func makeSparkCell() -> CAEmitterCell {
        let cell = CAEmitterCell()
        cell.contents = GGVoicePulseRing.sparkImage().cgImage
        cell.birthRate = 60.0
        cell.lifetime = 0.42
        cell.lifetimeRange = 0.14
        cell.velocity = 26.0
        cell.velocityRange = 14.0
        cell.emissionRange = .pi * 2.0
        cell.scale = 0.55
        cell.scaleRange = 0.25
        cell.scaleSpeed = -0.7
        cell.alphaSpeed = -2.2
        cell.color = self.coreLayer.strokeColor
        cell.spin = 0.0
        return cell
    }

    /// A four-point spark drawn once and reused: a cell needs a bitmap, and a star of two crossing
    /// lines is the smallest thing that still reads as electricity rather than as a dot.
    private static func sparkImage() -> UIImage {
        let size = CGSize(width: 12.0, height: 12.0)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image(actions: { context in
            let cg = context.cgContext
            cg.setStrokeColor(UIColor.white.cgColor)
            cg.setLineWidth(1.4)
            cg.setLineCap(.round)
            let mid = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            cg.move(to: CGPoint(x: mid.x, y: 1.0))
            cg.addLine(to: CGPoint(x: mid.x, y: size.height - 1.0))
            cg.move(to: CGPoint(x: 1.0, y: mid.y))
            cg.addLine(to: CGPoint(x: size.width - 1.0, y: mid.y))
            cg.strokePath()
        })
    }
}
