import Foundation
import UIKit
import QuartzCore
import GGCore

/// «Іскри»: a short burst of golden sparks over the place a message had before it is deleted. The
/// Flash design's answer to Telegram's dust — the same moment, a different material. Drawn by one
/// CAEmitterLayer per burst (GPU, no per-frame work), removed by itself when the particles die.
///
/// Asked for by the chat history list only when the design is on and animations are allowed
/// (`GGSparkleBurstView.isEnabled`); the call site keeps upstream's dust as it is otherwise.
public final class GGSparkleBurstView: UIView {
    /// The design paints sparkles at all: the Flash design is on and its animations are not off.
    public static var isEnabled: Bool {
        return GGFlashState.shared.isAnimationsEnabled && GGFlashState.reactionSparks.value
    }

    private var emitterLayers: [CAEmitterLayer] = []
    private let burstLifetime: CFTimeInterval = 0.9

    public override init(frame: CGRect) {
        super.init(frame: frame)
        self.isUserInteractionEnabled = false
        self.backgroundColor = nil
        self.isOpaque = false
    }

    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Sparks from the middle of `frame` (in this view's coordinates), spread across its width so a
    /// tall bubble does not sparkle from one point.
    public func addBurst(in frame: CGRect) {
        guard frame.width > 0.0, frame.height > 0.0 else {
            return
        }
        let emitter = self.makeEmitter()
        emitter.emitterPosition = CGPoint(x: frame.midX, y: frame.midY)
        emitter.emitterSize = CGSize(width: max(24.0, frame.width * 0.86), height: max(12.0, min(frame.height, 220.0) * 0.6))
        self.layer.addSublayer(emitter)
        self.emitterLayers.append(emitter)

        // The emitter stops after one burst; the layer goes away after the last particle.
        DispatchQueue.main.asyncAfter(deadline: .now() + self.burstLifetime) { [weak self, weak emitter] in
            guard let self else {
                return
            }
            if let emitter {
                emitter.birthRate = 0.0
                emitter.removeFromSuperlayer()
                self.emitterLayers.removeAll(where: { $0 === emitter })
            }
            if self.emitterLayers.isEmpty {
                self.removeFromSuperview()
            }
        }
        // One burst, not a stream: the emitter's own birth rate only lasts a frame or two.
        emitter.beginTime = CACurrentMediaTime()
        emitter.birthRate = 1.0
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak emitter] in
            emitter?.birthRate = 0.0
        }
    }

    /// A burst over `view`, in the window's coordinates, removed by itself. The one call a screen
    /// needs: `GGSparkleBurstView.burst(around: emojiView)`. Nothing happens while the design is off
    /// or Reduce Motion asks for calm.
    public static func burst(around view: UIView, inset: CGFloat = 0.0) {
        guard GGSparkleBurstView.isEnabled, !UIAccessibility.isReduceMotionEnabled else {
            return
        }
        guard let host = view.window ?? view.superview else {
            return
        }
        let frame = view.convert(view.bounds, to: host).insetBy(dx: -inset, dy: -inset)
        guard frame.width > 1.0, frame.height > 1.0 else {
            return
        }
        let burst = GGSparkleBurstView(frame: host.bounds)
        host.addSubview(burst)
        burst.addBurst(in: frame)
    }

    private func makeEmitter() -> CAEmitterLayer {
        let emitter = CAEmitterLayer()
        emitter.emitterShape = .rectangle
        emitter.emitterMode = .surface
        emitter.renderMode = .additive
        emitter.frame = self.bounds

        let isReverse = GGFlashState.shared.isReverseFlash
        let hot = isReverse ? UIColor(red: 1.0, green: 0.42, blue: 0.30, alpha: 1.0) : UIColor(red: 1.0, green: 0.88, blue: 0.42, alpha: 1.0)
        let cool = isReverse ? UIColor(red: 1.0, green: 0.72, blue: 0.20, alpha: 1.0) : UIColor(red: 1.0, green: 0.72, blue: 0.22, alpha: 1.0)

        var cells: [CAEmitterCell] = []
        for (index, color) in [hot, cool].enumerated() {
            let cell = CAEmitterCell()
            cell.contents = GGSparkleBurstView.sparkleImage(color: color).cgImage
            cell.birthRate = 260.0
            cell.lifetime = index == 0 ? 0.62 : 0.84
            cell.lifetimeRange = 0.22
            cell.velocity = 62.0
            cell.velocityRange = 52.0
            cell.emissionRange = .pi * 2.0
            cell.yAcceleration = 46.0
            cell.alphaSpeed = -1.5
            cell.scale = 0.62
            cell.scaleRange = 0.34
            cell.scaleSpeed = -0.42
            cell.spin = 1.6
            cell.spinRange = 3.4
            cell.color = color.cgColor
            cell.redRange = 0.12
            cell.greenRange = 0.12
            cell.blueRange = 0.12
            cells.append(cell)
        }
        emitter.emitterCells = cells
        return emitter
    }

    /// A four-pointed spark, drawn once per colour and cached: two colours per design, one image each.
    private static var imageCache: [String: UIImage] = [:]

    private static func sparkleImage(color: UIColor) -> UIImage {
        let key = color.description
        if let cached = GGSparkleBurstView.imageCache[key] {
            return cached
        }
        let size = CGSize(width: 18.0, height: 18.0)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            let cgContext = context.cgContext
            cgContext.setFillColor(color.cgColor)
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let longRadius: CGFloat = 8.4
            let shortRadius: CGFloat = 1.7
            let path = CGMutablePath()
            // Four points, each a thin lens between two curves: the classic sparkle silhouette.
            for index in 0 ..< 4 {
                let angle = CGFloat(index) * .pi * 0.5
                let tip = CGPoint(x: center.x + cos(angle) * longRadius, y: center.y + sin(angle) * longRadius)
                let left = CGPoint(x: center.x + cos(angle - .pi * 0.5) * shortRadius, y: center.y + sin(angle - .pi * 0.5) * shortRadius)
                let right = CGPoint(x: center.x + cos(angle + .pi * 0.5) * shortRadius, y: center.y + sin(angle + .pi * 0.5) * shortRadius)
                path.move(to: center)
                path.addQuadCurve(to: tip, control: left)
                path.addQuadCurve(to: center, control: right)
            }
            cgContext.addPath(path)
            cgContext.fillPath()
            // A soft core: the same spark scaled up at low alpha.
            cgContext.setFillColor(color.withAlphaComponent(0.34).cgColor)
            cgContext.fillEllipse(in: CGRect(x: center.x - 3.4, y: center.y - 3.4, width: 6.8, height: 6.8))
        }
        GGSparkleBurstView.imageCache[key] = image
        return image
    }
}
