import GGCore
import QuartzCore
import UIKit

public enum GGFlashStormStyle: Equatable {
    case chat
    case chatList
    case profile
    case call
    case settings
}

public final class GGFlashStormView: UIView {
    public static var isDesignEnabled: Bool { GGFlashState.shared.isDesignEnabled }
    public static var isReverseFlash: Bool { GGFlashState.shared.isReverseFlash }
    public static var currentVariant: GGFlashThemeVariant { GGFlashState.shared.variant }
    public static var isAnimationsEnabled: Bool { GGFlashState.shared.isAnimationsEnabled }

    public static func fallbackColor(for variant: GGFlashThemeVariant) -> UIColor? {
        return variant.palette.map { UIColor(rgb: $0.surface) }
    }

    private struct Bolt {
        let bloom = CAShapeLayer()
        let halo = CAShapeLayer()
        let core = CAShapeLayer()

        var layers: [CAShapeLayer] { [self.bloom, self.halo, self.core] }

        func install(in parent: CALayer, widths: [CGFloat]) {
            for (layer, width) in zip(self.layers, widths) {
                layer.fillColor = nil
                layer.lineJoin = .round
                layer.lineCap = .round
                layer.lineWidth = width
                parent.addSublayer(layer)
            }
        }

        func setColors(bloom: UIColor, halo: UIColor, core: UIColor) {
            self.bloom.strokeColor = bloom.cgColor
            self.halo.strokeColor = halo.cgColor
            self.core.strokeColor = core.cgColor
            self.halo.shadowColor = halo.cgColor
            self.halo.shadowOffset = .zero
            self.halo.shadowOpacity = 0.72
            self.halo.shadowRadius = 3.2
        }

        func setPath(_ path: CGPath, in bounds: CGRect) {
            for layer in self.layers {
                layer.frame = bounds
                layer.path = path
            }
            self.halo.shadowPath = path.copy(strokingWithWidth: self.halo.lineWidth, lineCap: .round, lineJoin: .round, miterLimit: 0.0)
        }
    }

    private struct SceneRandom {
        var seed: UInt64

        mutating func next() -> CGFloat {
            self.seed = self.seed &* 2_862_933_555_777_941_757 &+ 3_037_000_493
            return CGFloat((self.seed >> 40) & 0x00ff_ffff) / 16_777_215
        }
    }

    private let style: GGFlashStormStyle
    private let backdrop = CAGradientLayer()
    private let clouds = [CAGradientLayer(), CAGradientLayer(), CAGradientLayer()]
    private let farBuildings = CAShapeLayer()
    private let nearBuildings = CAShapeLayer()
    private let windows = [CAShapeLayer(), CAShapeLayer()]
    private let embers = CAShapeLayer()
    private let distantLayer = CALayer()
    private let veinsLayer = CALayer()
    private let strikeLayer = CALayer()
    private let veins = Bolt()
    private let distantVeins = Bolt()
    private let flash = Bolt()
    private var variant: GGFlashThemeVariant?
    private var active = false
    private var lightningFraction: Double = 0
    private var animated = false
    private var cityVisible = false
    private var timer: Timer?
    private var lastStrikeLayer = 2

    public init(style: GGFlashStormStyle) {
        self.style = style
        super.init(frame: .zero)
        self.isUserInteractionEnabled = false
        self.clipsToBounds = true
        self.layer.addSublayer(self.backdrop)
        self.backdrop.locations = [0, 0.62, 1]
        for (index, cloud) in self.clouds.enumerated() {
            cloud.type = .radial
            cloud.locations = [0, 0.35, 1]
            switch index {
            case 0:
                cloud.startPoint = CGPoint(x: 0.07, y: 0.34)
                cloud.endPoint = CGPoint(x: 0.63, y: 0.62)
            case 1:
                cloud.startPoint = CGPoint(x: 0.85, y: 0.54)
                cloud.endPoint = CGPoint(x: 0.30, y: 0.86)
            default:
                cloud.startPoint = CGPoint(x: 0.49, y: 0.80)
                cloud.endPoint = CGPoint(x: 0.94, y: 0.42)
            }
            self.layer.addSublayer(cloud)
        }
        for layer in [self.distantLayer, self.veinsLayer, self.strikeLayer, self.embers, self.farBuildings, self.nearBuildings] + self.windows {
            self.layer.addSublayer(layer)
        }
        self.distantVeins.install(in: self.distantLayer, widths: [6.2, 2.4, 1.05])
        self.veins.install(in: self.veinsLayer, widths: [8.2, 3.3, 1.6])
        self.flash.install(in: self.strikeLayer, widths: [11.0, 4.4, 2.25])
        self.strikeLayer.opacity = 0
        self.isHidden = true

        let notifications = NotificationCenter.default
        notifications.addObserver(self, selector: #selector(self.updateAnimation), name: UIApplication.didBecomeActiveNotification, object: nil)
        notifications.addObserver(self, selector: #selector(self.pauseAnimation), name: UIApplication.willResignActiveNotification, object: nil)
        notifications.addObserver(self, selector: #selector(self.updateAnimation), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        notifications.addObserver(self, selector: #selector(self.updateAnimation), name: .NSProcessInfoPowerStateDidChange, object: nil)
        notifications.addObserver(self, selector: #selector(self.sceneDidActivate(_:)), name: UIScene.didActivateNotification, object: nil)
        notifications.addObserver(self, selector: #selector(self.sceneWillDeactivate(_:)), name: UIScene.willDeactivateNotification, object: nil)
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        self.timer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    public func configure(active: Bool, animate: Bool, isDark: Bool = true, variant: GGFlashThemeVariant? = nil,
                          lightningFraction: Double? = nil, showsCity: Bool? = nil) {
        let variant = variant ?? Self.currentVariant
        let visible = active && isDark && variant != .off
        let intensity = min(1, max(0, lightningFraction ?? GGFlashState.shared.stormLightningFraction))
        let animate = visible && animate && intensity > 0
        let variantChanged = self.variant != variant
        let visibilityChanged = self.active != visible
        let intensityChanged = self.lightningFraction != intensity
        let changeAnimation = visibilityChanged || self.animated != animate || variantChanged || (animate && intensityChanged)
        let cityVisible = self.style != .call && (showsCity ?? GGFlashState.shared.showsCity)
        let cityChanged = self.cityVisible != cityVisible
        guard changeAnimation || intensityChanged || cityChanged else { return }
        self.lightningFraction = intensity
        self.active = visible
        self.animated = animate
        self.cityVisible = cityVisible
        if visibilityChanged { self.isHidden = !visible }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if variantChanged {
            self.variant = variant
            self.applyColors(reverse: variant == .reverseFlash)
        }
        if cityChanged || variantChanged {
            for layer in [self.farBuildings, self.nearBuildings] + self.windows {
                layer.isHidden = !cityVisible
            }
        }
        if self.timer == nil {
            self.veinsLayer.opacity = Float(0.31 * intensity)
            self.distantLayer.opacity = Float(0.24 * intensity)
        }
        CATransaction.commit()
        if changeAnimation { self.updateAnimation() }
    }

    private func applyColors(reverse: Bool) {
        let backdrop: [UInt32] = reverse ? [0x251800, 0x261304, 0x0d0703] : [0x250705, 0x4d0b06, 0x110403]
        self.backdrop.colors = backdrop.map { UIColor(rgb: $0).cgColor }
        let glow = UIColor(rgb: reverse ? 0xc58608 : 0xb01d0a)
        let warm = UIColor(rgb: reverse ? 0xf17c11 : 0xfa3910)
        self.clouds[0].colors = [glow.withAlphaComponent(0.52).cgColor, glow.withAlphaComponent(0.23).cgColor, UIColor.clear.cgColor]
        self.clouds[1].colors = [warm.withAlphaComponent(0.26).cgColor, warm.withAlphaComponent(0.13).cgColor, UIColor.clear.cgColor]
        self.clouds[2].colors = [glow.withAlphaComponent(0.66).cgColor, glow.withAlphaComponent(0.30).cgColor, UIColor.clear.cgColor]
        self.farBuildings.fillColor = UIColor(rgb: reverse ? 0x271a10 : 0x2d0b10, alpha: 0.90).cgColor
        self.nearBuildings.fillColor = UIColor(rgb: reverse ? 0x0c0907 : 0x0a0507).cgColor
        self.windows[0].fillColor = UIColor(rgb: 0xf1ad42, alpha: 0.56).cgColor
        self.windows[1].fillColor = UIColor(rgb: 0xcc3444, alpha: 0.64).cgColor
        self.embers.fillColor = UIColor(rgb: reverse ? 0xffd99d : 0xffc492, alpha: 0.52).cgColor
        let bloom = UIColor(rgb: reverse ? 0xf61727 : 0xff4a10, alpha: 0.20)
        let halo = UIColor(rgb: reverse ? 0xff2034 : 0xff681f, alpha: 0.82)
        let core = UIColor(rgb: reverse ? 0xffc7ba : 0xffdf9f, alpha: 0.98)
        self.veins.setColors(bloom: bloom, halo: halo, core: core)
        self.distantVeins.setColors(bloom: bloom.withAlphaComponent(0.14), halo: halo.withAlphaComponent(0.45),
                                    core: core.withAlphaComponent(0.40))
        self.flash.setColors(bloom: bloom, halo: halo, core: core)
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        self.updateAnimation()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        guard self.backdrop.frame != self.bounds else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let surface = [self.backdrop, self.distantLayer, self.veinsLayer, self.strikeLayer, self.embers, self.farBuildings, self.nearBuildings]
        for layer in surface + self.windows { layer.frame = self.bounds }
        // The cloud drift must keep the gradient covering the viewport on both sides.
        let cloudFrame = self.bounds.insetBy(dx: -self.bounds.width * 0.08, dy: 0)
        for cloud in self.clouds { cloud.frame = cloudFrame }
        var random = SceneRandom(seed: 531)
        self.drawVeins(random: &random, variance: 0)
        self.rebuildCityAndEmbers()
        CATransaction.commit()
        self.updateAnimation()
    }

    private func drawVeins(random: inout SceneRandom, variance: CGFloat) {
        let width = self.bounds.width
        let height = self.bounds.height
        let veins = CGMutablePath()
        let distant = CGMutablePath()
        for (start, end, reach) in [(0.18, 0.32, 0.81), (0.76, 0.62, 0.98)] as [(CGFloat, CGFloat, CGFloat)] {
            let shift = variance * (random.next() - 0.5)
            self.drawBolt(into: veins, from: CGPoint(x: width * (start + shift), y: 0),
                          to: CGPoint(x: width * (end + shift), y: height * reach), width: width, random: &random)
        }
        for (start, end) in [(0.03, 0.12), (0.48, 0.43), (0.95, 0.88)] as [(CGFloat, CGFloat)] {
            let shift = variance * (random.next() - 0.5)
            self.drawBolt(into: distant, from: CGPoint(x: width * (start + shift), y: height * 0.04),
                          to: CGPoint(x: width * (end + shift), y: height * 0.82), width: width, random: &random)
        }
        self.veins.setPath(veins, in: self.bounds)
        self.distantVeins.setPath(distant, in: self.bounds)
    }

    private func rebuildCityAndEmbers() {
        let width = self.bounds.width
        let height = self.bounds.height
        guard width > 1, height > 1 else { return }
        var random = SceneRandom(seed: 753)
        let paths = [CGMutablePath(), CGMutablePath()]
        let lights = [CGMutablePath(), CGMutablePath()]
        for (depth, path) in paths.enumerated() {
            let count = max(6, min(18, Int(width / (depth == 0 ? 43 : 54))))
            let step = width / CGFloat(count)
            for column in 0 ..< count {
                let x = step * CGFloat(column) - step * random.next() * 0.23
                let buildingWidth = step * (0.76 + random.next() * 0.40)
                let buildingHeight = height * (0.086 + random.next() * (depth == 0 ? 0.21 : 0.24))
                let top = height - buildingHeight
                path.addRect(CGRect(x: x, y: top, width: buildingWidth, height: buildingHeight))
                if random.next() > 0.36 {
                    let roofHeight = min(height * 0.024, buildingWidth * 0.24)
                    path.addRect(CGRect(x: x + buildingWidth * 0.18, y: top - roofHeight, width: buildingWidth * 0.57, height: roofHeight))
                    if random.next() > 0.46 {
                        let antennaHeight = roofHeight * (1.0 + random.next())
                        path.addRect(CGRect(x: x + buildingWidth * 0.48, y: top - roofHeight - antennaHeight,
                                            width: 1.25, height: antennaHeight))
                    }
                }
                guard depth == 1, buildingWidth > 13 else { continue }
                for row in 0 ..< Int(buildingHeight / 10) {
                    for window in 0 ..< max(1, Int(buildingWidth / 8) - 1) where random.next() > 0.72 {
                        let light = lights[random.next() > 0.60 ? 1 : 0]
                        light.addRect(CGRect(x: x + 5 + CGFloat(window) * 8, y: top + 5 + CGFloat(row) * 10, width: 2, height: 3))
                    }
                }
            }
        }
        self.farBuildings.path = paths[0]
        self.nearBuildings.path = paths[1]
        for (layer, path) in zip(self.windows, lights) { layer.path = path }
        let embers = CGMutablePath()
        for _ in 0 ..< 46 {
            let radius = random.next() * 1.10 + 0.38
            embers.addEllipse(in: CGRect(x: random.next() * width, y: random.next() * height, width: radius * 2, height: radius * 2))
        }
        self.embers.path = embers
    }

    private func drawBolt(into path: CGMutablePath, from start: CGPoint, to end: CGPoint, width: CGFloat,
                          random: inout SceneRandom) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        var position = start
        var drift: CGFloat = 0
        var bend: CGFloat = 0
        path.move(to: position)
        for index in 1 ... 28 {
            let step = CGFloat(index) / 28
            drift = drift * 0.80 + (random.next() - 0.5) * width * 0.095
            bend = bend * 0.52 + (random.next() - 0.5) * width * 0.038
            let previous = position
            position = CGPoint(x: start.x + dx * step + drift * sin(step * .pi),
                               y: start.y + dy * (step + (random.next() - 0.5) * 0.025 * sin(step * .pi)))
            path.addQuadCurve(to: position, control: CGPoint(x: (previous.x + position.x) * 0.5 + bend,
                                                             y: (previous.y + position.y) * 0.5))
            if [6, 13, 18, 23].contains(index) {
                let direction: CGFloat = random.next() < 0.5 ? -1 : 1
                self.drawFork(into: path, from: position, dx: direction * width * (0.08 + 0.17 * random.next()),
                              dy: dy * (0.09 + 0.16 * random.next()), random: &random)
                path.move(to: position)
            }
        }
    }

    private func drawFork(into path: CGMutablePath, from start: CGPoint, dx: CGFloat, dy: CGFloat,
                          random: inout SceneRandom) {
        for segment in 1 ... 6 {
            let fraction = CGFloat(segment) / 6
            let point = CGPoint(x: start.x + dx * (fraction + (random.next() - 0.5) * 0.28),
                                y: start.y + dy * (fraction + (random.next() - 0.5) * 0.09))
            path.addLine(to: point)
            if segment == 3 {
                path.addLine(to: CGPoint(x: point.x + dx * 0.08, y: point.y + dy * 0.21))
                path.addLine(to: CGPoint(x: point.x - dx * (0.06 + 0.18 * random.next()), y: point.y + dy * 0.51))
                path.move(to: point)
            }
        }
    }

    @objc private func sceneDidActivate(_ notification: Notification) {
        if let scene = notification.object as? UIWindowScene, scene === self.window?.windowScene {
            self.updateAnimation()
        }
    }

    @objc private func sceneWillDeactivate(_ notification: Notification) {
        if let scene = notification.object as? UIWindowScene, scene === self.window?.windowScene {
            self.pauseAnimation()
        }
    }

    @objc private func pauseAnimation() {
        self.timer?.invalidate()
        self.timer = nil
        self.strikeLayer.removeAllAnimations()
        self.veinsLayer.removeAllAnimations()
        self.distantLayer.removeAllAnimations()
        for cloud in self.clouds { cloud.removeAnimation(forKey: "stormDrift") }
        self.setVeinOpacity(visible: true)
    }

    private func setVeinOpacity(visible: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.veinsLayer.opacity = visible ? Float(0.31 * self.lightningFraction) : 0
        self.distantLayer.opacity = visible ? Float(0.24 * self.lightningFraction) : 0
        CATransaction.commit()
    }

    @objc private func updateAnimation() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.updateAnimation() }
            return
        }
        self.pauseAnimation()
        guard self.active, self.animated, let window = self.window, !self.bounds.isEmpty,
              window.windowScene.map({ $0.activationState == .foregroundActive }) ?? (UIApplication.shared.applicationState == .active),
              !UIAccessibility.isReduceMotionEnabled,
              !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        self.setVeinOpacity(visible: false)
        for (index, cloud) in self.clouds.enumerated() {
            let drift = CABasicAnimation(keyPath: "transform.translation.x")
            drift.fromValue = 0
            drift.toValue = self.bounds.width * (index.isMultiple(of: 2) ? 0.065 : -0.055)
            drift.duration = 9 + Double(index) * 2
            drift.autoreverses = true
            drift.repeatCount = .infinity
            drift.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            cloud.add(drift, forKey: "stormDrift")
        }
        self.strike()
    }

    private func scheduleStrike(after interval: TimeInterval) {
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            self?.strike()
        }
        timer.tolerance = 0.16
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func strike() {
        guard self.lightningFraction > 0 else { return }
        let interval = Double.random(in: 0.52 ... 0.92)
        self.scheduleStrike(after: interval * (1.35 - 0.35 * self.lightningFraction))
        self.lastStrikeLayer = (self.lastStrikeLayer + Int.random(in: 1 ... 2)) % 3
        var random = SceneRandom(seed: UInt64.random(in: 0 ... .max))
        let path = CGMutablePath()
        let width = self.bounds.width
        let height = self.bounds.height
        let startX = 0.05 + 0.90 * random.next()
        let endX = min(0.97, max(0.03, startX + (random.next() - 0.5) * 0.36))
        let start = CGPoint(x: width * startX, y: height * (-0.035 + 0.18 * random.next()))
        let end = CGPoint(x: width * endX, y: height * (0.56 + 0.42 * random.next()))
        self.drawBolt(into: path, from: start, to: end, width: width, random: &random)
        let (bolt, layer, brightness): (Bolt, CALayer, Double)
        switch self.lastStrikeLayer {
        case 0:
            (bolt, layer, brightness) = (self.distantVeins, self.distantLayer, 0.65)
        case 1:
            (bolt, layer, brightness) = (self.veins, self.veinsLayer, 0.78)
        default:
            (bolt, layer, brightness) = (self.flash, self.strikeLayer, 0.92)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bolt.setPath(path, in: self.bounds)
        CATransaction.commit()
        let strength = self.lightningFraction * brightness
        self.flicker(layer: layer, strength: strength, duration: Double.random(in: 0.95 ... 1.16), secondPeak: 0.46)
    }

    private func flicker(layer: CALayer, strength: Double, duration: Double, secondPeak: Double) {
        let flicker = CAKeyframeAnimation(keyPath: "opacity")
        flicker.values = [0, strength, strength * 0.23, strength * secondPeak, strength * 0.11, 0]
        flicker.keyTimes = [0, 0.07, 0.22, 0.38, 0.71, 1]
        flicker.duration = duration
        layer.add(flicker, forKey: "lightning")
    }
}
