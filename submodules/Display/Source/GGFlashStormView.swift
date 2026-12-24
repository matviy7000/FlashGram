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
    private static let flashClouds = UIImage(named: "FlashStormClouds.jpg", in: .main, compatibleWith: nil)
    private static let reverseFlashClouds = UIImage(named: "ReverseFlashStormClouds.jpg", in: .main, compatibleWith: nil)

    private final class CityGeometry {
        let paths: [CGPath]
        init(paths: [CGPath]) { self.paths = paths }
    }
    private static let cityGeometryCache: NSCache<NSString, CityGeometry> = {
        let cache = NSCache<NSString, CityGeometry>()
        cache.countLimit = 12
        return cache
    }()

    public static var isDesignEnabled: Bool { GGFlashState.shared.isDesignEnabled }
    public static var isReverseFlash: Bool { GGFlashState.shared.isReverseFlash }
    public static var currentVariant: GGFlashThemeVariant { GGFlashState.shared.variant }
    public static var isAnimationsEnabled: Bool { GGFlashState.shared.isAnimationsEnabled }

    public static func fallbackColor(for variant: GGFlashThemeVariant) -> UIColor? {
        return variant.palette.map { UIColor(rgb: $0.surface) }
    }

    public static func folderSelectionColor(isDark: Bool) -> UIColor? {
        guard isDark else { return nil }
        switch self.currentVariant {
        case .flash: return UIColor(rgb: 0xca0006)
        case .reverseFlash: return UIColor(rgb: 0xa45300)
        case .off: return nil
        }
    }

    static func clouds(for variant: GGFlashThemeVariant) -> UIImage? {
        switch variant {
        case .flash: return self.flashClouds
        case .reverseFlash: return self.reverseFlashClouds
        case .off: return nil
        }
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
    /// The storm as pictures (`GGFlashStormArt`): the sky and the skyline are two images and a strike is one, where the
    /// layers below them are eleven, with strokes and shadows the render server drew again for every strike, under
    /// the glass of the bars and through every animation of the screen above. The layers stand in until the pictures of
    /// this size are ready.
    private let sky = CALayer()
    private let skyline = CALayer()
    private let strikeImage = CALayer()
    private let companionImage = CALayer()
    private let cloudArcImage = CALayer()
    /// The moving storm over `sky`, unless "Living storm" is off: then everything here is as it was before it.
    private var living: GGLivingStorm?
    private var isLiving = false
    private var art: GGFlashStormArt?
    private var artKey: GGFlashStormArt.Key?
    private let backdrop = CAGradientLayer()
    private let cloudTexture = CALayer()
    private let clouds = [CAGradientLayer(), CAGradientLayer(), CAGradientLayer()]
    private let cloudGlow = CAGradientLayer()
    private let cloudArcLayer = CALayer()
    private let headerShade = CAGradientLayer()
    private let footerShade = CAGradientLayer()
    private let strikeGlow = CAGradientLayer()
    private let farBuildings = CAShapeLayer()
    private let farWindows = CAShapeLayer()
    private let nearBuildings = CAShapeLayer()
    private let windows = [CAShapeLayer(), CAShapeLayer()]
    private let embers = CAShapeLayer()
    private let stillLayer = CALayer()
    private let companionLayer = CALayer()
    private let strikeLayer = CALayer()
    private let stillBolt = Bolt()
    private let companionBolt = Bolt()
    private let cloudArc = Bolt()
    private let flash = Bolt()
    private var variant: GGFlashThemeVariant?
    private var active = false
    private var lightningFraction: Double = 0
    private var animated = false
    private var cityVisible = false
    private var timer: Timer?
    private var primaryStartsOnLeft = true
    private var showsCompanion = false

    public init(style: GGFlashStormStyle) {
        self.style = style
        super.init(frame: .zero)
        self.isUserInteractionEnabled = false
        self.clipsToBounds = true
        self.layer.addSublayer(self.backdrop)
        self.backdrop.locations = [0, 0.62, 1]
        self.cloudTexture.contentsGravity = .resizeAspectFill
        self.layer.addSublayer(self.cloudTexture)
        self.sky.isHidden = true
        self.sky.isOpaque = true
        self.layer.addSublayer(self.sky)
        self.cloudGlow.type = .radial
        self.cloudGlow.startPoint = CGPoint(x: 0.5, y: 0.5)
        self.cloudGlow.endPoint = CGPoint(x: 1.0, y: 1.0)
        self.cloudGlow.locations = [0, 0.36, 1]
        self.layer.addSublayer(self.cloudGlow)
        self.layer.addSublayer(self.cloudArcLayer)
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
        self.strikeGlow.type = .radial
        self.strikeGlow.startPoint = CGPoint(x: 0.5, y: 0.5)
        self.strikeGlow.endPoint = CGPoint(x: 1.0, y: 1.0)
        self.strikeGlow.locations = [0, 0.46, 1]
        for layer in [self.strikeGlow, self.stillLayer, self.companionLayer, self.strikeLayer, self.embers,
                      self.farBuildings, self.farWindows, self.nearBuildings] + self.windows {
            self.layer.addSublayer(layer)
        }
        self.stillBolt.install(in: self.stillLayer, widths: [6.0, 2.2, 0.85])
        self.companionBolt.install(in: self.companionLayer, widths: [8.6, 3.3, 1.35])
        self.cloudArc.install(in: self.cloudArcLayer, widths: [7.0, 2.3, 0.72])
        self.flash.install(in: self.strikeLayer, widths: [12.0, 4.1, 1.85])
        self.strikeLayer.addSublayer(self.strikeImage)
        self.companionLayer.addSublayer(self.companionImage)
        self.cloudArcLayer.addSublayer(self.cloudArcImage)
        self.skyline.isHidden = true
        self.layer.addSublayer(self.skyline)
        for layer in [self.strikeLayer, self.companionLayer, self.strikeGlow, self.cloudGlow, self.cloudArcLayer] {
            layer.opacity = 0
        }
        if style == .chatList {
            // The navigation controls and rows share a single background instead of a separate wide glass band.
            self.headerShade.colors = [UIColor.black.withAlphaComponent(0.34).cgColor,
                                       UIColor.black.withAlphaComponent(0.20).cgColor, UIColor.clear.cgColor]
            self.headerShade.locations = [0, 0.18, 0.43]
            self.headerShade.startPoint = CGPoint(x: 0.5, y: 0.0)
            self.headerShade.endPoint = CGPoint(x: 0.5, y: 1.0)
            self.layer.addSublayer(self.headerShade)
            // The same shade under the tab bar: the skyline sinks into the dark instead of glowing below the last chat.
            self.footerShade.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.16).cgColor,
                                       UIColor.black.withAlphaComponent(0.40).cgColor]
            self.footerShade.locations = [0.48, 0.74, 1]
            self.footerShade.startPoint = CGPoint(x: 0.5, y: 0.0)
            self.footerShade.endPoint = CGPoint(x: 0.5, y: 1.0)
            self.layer.addSublayer(self.footerShade)
        }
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

    public func setChatListShadeOpacity(_ opacity: CGFloat) {
        guard self.style == .chatList else { return }
        let value = Float(max(0.0, min(1.0, opacity)))
        guard self.headerShade.opacity != value else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.headerShade.opacity = value
        self.footerShade.opacity = value
        CATransaction.commit()
    }

    public func configure(active: Bool, animate: Bool, isDark: Bool = true, variant: GGFlashThemeVariant? = nil,
                          lightningFraction: Double? = nil, showsCity: Bool? = nil, isLiving: Bool? = nil) {
        let variant = variant ?? Self.currentVariant
        let visible = active && isDark && variant != .off
        let intensity = min(1, max(0, lightningFraction ?? GGFlashState.shared.stormLightningFraction))
        let animate = visible && animate && intensity > 0
        let variantChanged = self.variant != variant
        let visibilityChanged = self.active != visible
        let intensityChanged = self.lightningFraction != intensity
        let changeAnimation = visibilityChanged || self.animated != animate || variantChanged || (animate && intensityChanged)
        let cityVisible = showsCity ?? GGFlashState.shared.showsCity
        let cityChanged = self.cityVisible != cityVisible
        let isLiving = isLiving ?? GGFlashState.shared.isLivingStorm
        let livingChanged = self.isLiving != isLiving
        guard changeAnimation || intensityChanged || cityChanged || livingChanged else { return }
        self.isLiving = isLiving
        self.lightningFraction = intensity
        self.active = visible
        self.animated = animate
        self.cityVisible = cityVisible
        if visibilityChanged { self.isHidden = !visible }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if variantChanged {
            self.variant = variant
            self.applyColors(for: variant)
        }
        if cityChanged || variantChanged || livingChanged {
            self.updateArt()
        }
        if self.timer == nil {
            self.stillLayer.opacity = Float(0.26 * intensity)
        }
        CATransaction.commit()
        if changeAnimation || livingChanged { self.updateAnimation() }
    }

    private func applyColors(for variant: GGFlashThemeVariant) {
        let reverse = variant == .reverseFlash
        switch variant {
        case .off: self.cloudTexture.contents = nil
        case .flash: self.cloudTexture.contents = Self.flashClouds?.cgImage
        case .reverseFlash: self.cloudTexture.contents = Self.reverseFlashClouds?.cgImage
        }
        self.cloudTexture.opacity = Float(GGFlashStormArt.cloudOpacity)
        let backdrop: [UInt32] = reverse ? [0x251800, 0x261304, 0x0d0703] : [0x250705, 0x4d0b06, 0x110403]
        self.backdrop.colors = backdrop.map { UIColor(rgb: $0).cgColor }
        let glow = UIColor(rgb: reverse ? 0xc58608 : 0xb01d0a)
        let warm = UIColor(rgb: reverse ? 0xf17c11 : 0xfa3910)
        self.clouds[0].colors = [glow.withAlphaComponent(0.21).cgColor, glow.withAlphaComponent(0.08).cgColor, UIColor.clear.cgColor]
        self.clouds[1].colors = [warm.withAlphaComponent(0.14).cgColor, warm.withAlphaComponent(0.05).cgColor, UIColor.clear.cgColor]
        self.clouds[2].colors = [glow.withAlphaComponent(0.27).cgColor, glow.withAlphaComponent(0.10).cgColor, UIColor.clear.cgColor]
        self.farBuildings.fillColor = UIColor(rgb: reverse ? 0x281b10 : 0x2d1010, alpha: 0.85).cgColor
        self.farWindows.fillColor = UIColor(rgb: reverse ? 0xf0b04c : 0xed883d, alpha: 0.35).cgColor
        self.nearBuildings.fillColor = UIColor(rgb: reverse ? 0x100b06 : 0x100708).cgColor
        self.windows[0].fillColor = UIColor(rgb: 0xfcc76b, alpha: 0.71).cgColor
        self.windows[1].fillColor = UIColor(rgb: 0xe94e38, alpha: 0.68).cgColor
        self.embers.fillColor = UIColor(rgb: reverse ? 0xffd99d : 0xffc492, alpha: 0.52).cgColor
        let bloom = UIColor(rgb: reverse ? 0xf61727 : 0xff4a10, alpha: 0.29)
        let halo = UIColor(rgb: reverse ? 0xff2938 : 0xff7926, alpha: 0.86)
        let core = UIColor(rgb: reverse ? 0xffc7ba : 0xffdf9f, alpha: 0.98)
        self.strikeGlow.colors = [halo.cgColor, halo.withAlphaComponent(0.36).cgColor, UIColor.clear.cgColor]
        self.cloudGlow.colors = [halo.withAlphaComponent(0.68).cgColor, halo.withAlphaComponent(0.21).cgColor, UIColor.clear.cgColor]
        self.cloudArc.setColors(bloom: bloom, halo: halo.withAlphaComponent(0.73), core: core.withAlphaComponent(0.54))
        self.companionBolt.setColors(bloom: bloom, halo: halo, core: core)
        self.stillBolt.setColors(bloom: bloom.withAlphaComponent(0.16), halo: halo.withAlphaComponent(0.54), core: core.withAlphaComponent(0.44))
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
        let surface = [self.backdrop, self.stillLayer, self.companionLayer, self.strikeLayer, self.cloudArcLayer,
                       self.headerShade, self.footerShade, self.embers, self.farBuildings, self.farWindows, self.nearBuildings]
        for layer in surface + self.windows { layer.frame = self.bounds }
        // The cloud drift must keep the gradient covering the viewport on both sides.
        let cloudFrame = self.bounds.insetBy(dx: -self.bounds.width * 0.08, dy: 0)
        self.cloudTexture.frame = cloudFrame
        for cloud in self.clouds { cloud.frame = cloudFrame }
        self.sky.frame = cloudFrame
        self.rebuildStillLightning()
        self.updateArt()
        CATransaction.commit()
        self.updateAnimation()
    }

    /// The pictures for the current size and theme: at once when they are there, otherwise the layers until they are.
    private func updateArt() {
        guard let variant = self.variant, variant != .off, self.bounds.width > 1, self.bounds.height > 1 else {
            return
        }
        self.updateLiving(variant)
        let key = GGFlashStormArt.Key(variant: variant, size: self.bounds.size, isCall: self.style == .call)
        self.artKey = key
        if let art = GGFlashStormArt.cached(key) {
            self.show(art)
            return
        }
        self.show(nil)
        self.rebuildCityAndEmbers()
        guard let geometry = Self.cityGeometryCache.object(forKey: self.cityKey), let clouds = self.cloudTexture.contents else {
            return
        }
        GGFlashStormArt.make(key, clouds: clouds as! CGImage, city: geometry.paths, colors: self.artColors, bolt: { size, seed in
            var random = SceneRandom(seed: seed)
            return Self.strikePath(in: size, random: &random)
        }, arc: { size, seed in
            var random = SceneRandom(seed: seed)
            return Self.arcPath(reach: size.width, random: &random)
        }, completion: { [weak self] art in
            guard let self, self.artKey == key else {
                return
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.show(art)
            CATransaction.commit()
        })
    }

    private func updateLiving(_ variant: GGFlashThemeVariant) {
        guard self.isLiving, let clouds = self.cloudTexture.contents else {
            self.living?.show(nil, size: self.bounds.size, isReverse: false)
            return
        }
        let living = self.living ?? GGLivingStorm(sky: self.sky)
        if self.living == nil {
            self.living = living
            self.layer.insertSublayer(living.layer, above: self.cloudArcLayer)
        }
        let size = self.bounds.size
        if let art = GGLivingStormArt.cached(variant, size: size) {
            living.show(art, size: size, isReverse: variant == .reverseFlash)
            return
        }
        living.show(nil, size: size, isReverse: false)
        GGLivingStormArt.make(variant, size: size, clouds: clouds as! CGImage) { [weak self] art in
            guard let self, self.isLiving, self.variant == variant, self.bounds.size == size else {
                return
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.living?.show(art, size: size, isReverse: variant == .reverseFlash)
            CATransaction.commit()
            self.updateAnimation()
        }
    }

    private func show(_ art: GGFlashStormArt?) {
        self.art = art
        let hasArt = art != nil
        self.sky.contents = art?.sky
        self.skyline.contents = art?.skyline.image
        if let art {
            self.skyline.frame = art.skyline.frame
        }
        self.sky.isHidden = !hasArt
        self.skyline.isHidden = !hasArt || !self.cityVisible
        for layer in [self.backdrop, self.cloudTexture, self.embers] + self.clouds {
            layer.isHidden = hasArt
        }
        for layer in [self.farBuildings, self.farWindows, self.nearBuildings] + self.windows {
            layer.isHidden = hasArt || !self.cityVisible
        }
        for layer in self.flash.layers + self.companionBolt.layers + self.cloudArc.layers {
            layer.isHidden = hasArt
        }
        for layer in [self.strikeImage, self.companionImage, self.cloudArcImage] {
            layer.isHidden = !hasArt
        }
        if hasArt {
            // Nothing behind them is drawn any more: the shapes' own pictures are let go.
            for layer in [self.embers, self.farBuildings, self.farWindows, self.nearBuildings] + self.windows {
                layer.path = nil
            }
        }
    }

    private var artColors: GGFlashStormArt.Colors {
        func color(_ value: CGColor?) -> CGColor { value ?? UIColor.clear.cgColor }
        return GGFlashStormArt.Colors(
            backdrop: self.backdrop.colors as? [CGColor] ?? [],
            clouds: self.clouds.map { ($0.colors as? [CGColor] ?? [], $0.startPoint, $0.endPoint) },
            city: [self.farBuildings, self.farWindows, self.nearBuildings].map { color($0.fillColor) } + self.windows.map { color($0.fillColor) },
            embers: color(self.embers.fillColor),
            bolt: self.flash.layers.map { (color($0.strokeColor), $0.lineWidth) },
            arc: self.cloudArc.layers.map { (color($0.strokeColor), $0.lineWidth) }
        )
    }

    private func rebuildStillLightning() {
        let width = self.bounds.width
        let height = self.bounds.height
        let path = CGMutablePath()
        var random = SceneRandom(seed: 531)
        for (start, end, reach) in [(0.03, 0.45, 0.82), (0.94, 0.55, 0.99)] as [(CGFloat, CGFloat, CGFloat)] {
            Self.drawBolt(into: path, from: CGPoint(x: width * start, y: 0),
                          to: CGPoint(x: width * end, y: height * reach), width: width, random: &random)
        }
        self.stillBolt.setPath(path, in: self.bounds)
    }

    private var cityKey: NSString {
        return "\(self.bounds.width)x\(self.bounds.height):\(self.style == .call)" as NSString
    }

    private func rebuildCityAndEmbers() {
        let width = self.bounds.width
        let height = self.bounds.height
        guard width > 1, height > 1 else { return }
        // The skyline is deterministic for a size and the call/non-call geometry.
        // Reuse immutable paths across tabs and profile/settings screens.
        let key = self.cityKey
        if let cached = Self.cityGeometryCache.object(forKey: key) {
            self.applyCityGeometry(cached)
            return
        }
        var random = SceneRandom(seed: 753)
        let paths = [CGMutablePath(), CGMutablePath()]
        let farLights = CGMutablePath()
        let lights = [CGMutablePath(), CGMutablePath()]
        for (depth, path) in paths.enumerated() {
            let count = max(6, min(24, Int(width / (depth == 0 ? 30 : 43))))
            let step = width / CGFloat(count)
            for column in 0 ..< count {
                let position = CGFloat(column) / CGFloat(count - 1)
                let district = max(0, 1 - abs(position - 0.82) * 4.2, 0.65 - abs(position - 0.19) * 3.2)
                let x = step * CGFloat(column) - step * random.next() * (depth == 0 ? 0.29 : 0.18)
                let buildingWidth = step * (0.70 + random.next() * 0.43)
                let reach: CGFloat = depth == 0 ? 0.20 : (self.style == .call ? 0.32 : 0.39)
                let buildingHeight = height * (0.078 + reach * district * (0.30 + random.next() * 0.70))
                let top = height - buildingHeight
                path.addRect(CGRect(x: x, y: top, width: buildingWidth, height: buildingHeight))
                if district > 0.35 || random.next() > 0.63 {
                    let roofHeight = min(height * 0.027, buildingWidth * 0.46)
                    let roofX = x + buildingWidth * (0.14 + random.next() * 0.13)
                    path.addRect(CGRect(x: roofX, y: top - roofHeight, width: buildingWidth * 0.63, height: roofHeight + 1))
                    if random.next() > 0.38 {
                        path.addRect(CGRect(x: roofX + buildingWidth * 0.16, y: top - roofHeight * 1.65,
                                            width: buildingWidth * 0.29, height: roofHeight * 0.7))
                        path.addRect(CGRect(x: roofX + buildingWidth * 0.30, y: top - roofHeight * 2.5,
                                            width: 1.25, height: roofHeight * 1.5))
                    }
                }
                let spacing: CGFloat = depth == 0 ? 5 : 6
                let windowHeight: CGFloat = depth == 0 ? 1.6 : 2.8
                for row in 0 ..< Int(buildingHeight / 8) {
                    for window in 0 ..< max(0, Int((buildingWidth - 5) / spacing)) where random.next() > 0.74 {
                        let light = depth == 0 ? farLights : lights[random.next() > 0.80 ? 1 : 0]
                        light.addRect(CGRect(x: x + 3 + CGFloat(window) * spacing, y: top + 3 + CGFloat(row) * 8,
                                             width: depth == 0 ? 1.1 : 1.8, height: windowHeight))
                    }
                }
            }
        }
        let embers = CGMutablePath()
        for _ in 0 ..< 46 {
            let radius = random.next() * 1.10 + 0.38
            embers.addEllipse(in: CGRect(x: random.next() * width, y: random.next() * height, width: radius * 2, height: radius * 2))
        }
        let geometry = CityGeometry(paths: [paths[0], farLights, paths[1], lights[0], lights[1], embers])
        Self.cityGeometryCache.setObject(geometry, forKey: key)
        self.applyCityGeometry(geometry)
    }

    private func applyCityGeometry(_ geometry: CityGeometry) {
        let layers = [self.farBuildings, self.farWindows, self.nearBuildings] + self.windows + [self.embers]
        for (layer, path) in zip(layers, geometry.paths) { layer.path = path }
    }

    private static func drawBolt(into path: CGMutablePath, from start: CGPoint, to end: CGPoint, width: CGFloat,
                          random: inout SceneRandom) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        var position = start
        var drift: CGFloat = 0
        path.move(to: position)
        for index in 1 ... 28 {
            let step = CGFloat(index) / 28
            drift = drift * 0.80 + (random.next() - 0.5) * width * 0.095
            position = CGPoint(x: start.x + dx * step + drift * sin(step * .pi),
                               y: start.y + dy * (step + (random.next() - 0.5) * 0.025 * sin(step * .pi)))
            path.addLine(to: position)
            if [6, 13, 18, 23].contains(index) {
                let direction: CGFloat = random.next() < 0.5 ? -1 : 1
                Self.drawFork(into: path, from: position, dx: direction * width * (0.08 + 0.17 * random.next()),
                              dy: dy * (0.09 + 0.16 * random.next()), random: &random)
                path.move(to: position)
            }
        }
    }

    private static func drawFork(into path: CGMutablePath, from start: CGPoint, dx: CGFloat, dy: CGFloat,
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
        for layer in [self.strikeLayer, self.companionLayer, self.strikeGlow, self.cloudGlow, self.cloudArcLayer] {
            layer.removeAnimation(forKey: "lightning")
        }
        self.sky.removeAnimation(forKey: "stormDrift")
        self.cloudTexture.removeAnimation(forKey: "stormDrift")
        for cloud in self.clouds { cloud.removeAnimation(forKey: "stormDrift") }
        self.living?.stop()
        self.setStillLightning(visible: true)
    }

    private func setStillLightning(visible: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.stillLayer.opacity = visible ? Float(0.26 * self.lightningFraction) : 0
        CATransaction.commit()
    }

    @objc private func updateAnimation() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.updateAnimation() }
            return
        }
        self.pauseAnimation()
        guard self.active, self.animated, let window = self.window, !self.bounds.isEmpty, self.backdrop.frame == self.bounds,
              window.windowScene.map({ $0.activationState == .foregroundActive }) ?? (UIApplication.shared.applicationState == .active),
              !UIAccessibility.isReduceMotionEnabled,
              !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        let driftingCloudLayers: [CALayer] = [self.sky, self.cloudTexture] + self.clouds
        for (index, cloud) in driftingCloudLayers.enumerated() {
            let drift = CABasicAnimation(keyPath: "transform.translation.x")
            drift.fromValue = 0
            drift.toValue = self.bounds.width * (index < 2 || !index.isMultiple(of: 2) ? 0.052 : -0.045)
            drift.duration = index < 2 ? 21 : 6 + Double(index) * 2
            // One point a second. At the display's own rate every frame of it had the bars' glass blur the storm anew.
            drift.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 12)
            drift.autoreverses = true
            drift.repeatCount = .infinity
            drift.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            cloud.add(drift, forKey: "stormDrift")
        }
        if self.isLiving {
            // Its pictures may still be on their way: `updateLiving` comes back here with them.
            self.setStillLightning(visible: false)
            self.living?.start(intensity: self.lightningFraction)
            return
        }
        // Keep the still lightning visible during the first frame. Build the
        // animated strike after the incoming tab has had time to draw.
        self.scheduleStrike(after: 0.30)
    }

    private func scheduleStrike(after interval: TimeInterval) {
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            self?.strike()
        }
        timer.tolerance = 0.20
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func strike() {
        guard self.active, self.animated, self.lightningFraction > 0, self.window != nil, !self.isHidden else {
            self.pauseAnimation()
            return
        }
        self.setStillLightning(visible: false)
        var random = SceneRandom(seed: UInt64.random(in: 0 ... .max))
        let timing = Self.strikeTiming(intensity: self.lightningFraction, variation: Double(random.next()))
        let startsOnLeft = self.primaryStartsOnLeft
        let showsCompanion = self.showsCompanion
        self.primaryStartsOnLeft.toggle()
        self.showsCompanion.toggle()
        self.scheduleStrike(after: timing.interval)

        let width = self.bounds.width
        let height = self.bounds.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let (start, end) = self.positionStrike(self.flash, image: self.strikeImage, onLeft: startsOnLeft, random: &random)
        self.strikeGlow.frame = CGRect(x: (start.x + end.x) * 0.5 - width * 0.42,
                                       y: start.y + (end.y - start.y) * 0.34 - height * 0.21,
                                       width: width * 0.84, height: height * 0.42)
        if showsCompanion {
            _ = self.positionStrike(self.companionBolt, image: self.companionImage, onLeft: !startsOnLeft, random: &random)
        }
        self.positionCloudArc(onLeft: !startsOnLeft, random: &random)
        CATransaction.commit()

        let intensity = self.lightningFraction
        self.flicker(layer: self.cloudGlow, strength: intensity * 0.49, duration: timing.cloudDuration, secondPeak: 0.58)
        self.flicker(layer: self.cloudArcLayer, strength: intensity * 0.52, duration: timing.cloudDuration, secondPeak: 0.43)
        self.flicker(layer: self.strikeLayer, strength: intensity * 0.91, duration: timing.primaryDuration, delay: timing.primaryDelay, secondPeak: 0.42)
        self.flicker(layer: self.strikeGlow, strength: intensity * 0.22, duration: timing.primaryDuration, delay: timing.primaryDelay, secondPeak: 0.42)
        if showsCompanion {
            self.flicker(layer: self.companionLayer, strength: intensity * 0.70, duration: timing.companionDuration, delay: timing.companionDelay, secondPeak: 0.40)
        }
    }

    private static func strikeTiming(intensity: Double, variation: Double) -> (
        interval: Double, cloudDuration: Double, primaryDelay: Double, primaryDuration: Double,
        companionDelay: Double, companionDuration: Double
    ) {
        let interval = (1.85 + variation * 0.67) * (1.30 - intensity * 0.30)
        return (interval, 0.72 + variation * 0.23, 0.12, 1.08 + variation * 0.28, 0.27 + variation * 0.14, 0.94 + variation * 0.22)
    }

    /// A strike from the upper left, in a surface of this size.
    private static func strikePath(in size: CGSize, random: inout SceneRandom) -> (path: CGPath, start: CGPoint, end: CGPoint) {
        let startX = 0.04 + random.next() * 0.31
        let endX = startX + 0.10 + random.next() * 0.24
        let start = CGPoint(x: size.width * startX, y: size.height * (-0.04 + 0.23 * random.next()))
        let end = CGPoint(x: size.width * endX, y: size.height * (0.66 + 0.33 * random.next()))
        let path = CGMutablePath()
        self.drawBolt(into: path, from: start, to: end, width: size.width, random: &random)
        return (path, start, end)
    }

    /// An arc between clouds around the origin.
    private static func arcPath(reach: CGFloat, random: inout SceneRandom) -> CGPath {
        let path = CGMutablePath()
        self.drawBolt(into: path, from: CGPoint(x: -reach * 0.55, y: -reach * 0.20), to: CGPoint(x: reach * 0.52, y: reach * 0.33),
                      width: reach * 1.65, random: &random)
        return path
    }

    private func positionStrike(_ bolt: Bolt, image: CALayer, onLeft: Bool, random: inout SceneRandom) -> (CGPoint, CGPoint) {
        let width = self.bounds.width
        func side(_ point: CGPoint) -> CGPoint { onLeft ? point : CGPoint(x: width - point.x, y: point.y) }
        if let art = self.art {
            var picture = art.strikes[Int(random.next() * 0.999 * CGFloat(art.strikes.count))]
            if image === self.companionImage, let main = self.strikeImage.contents, (main as! CGImage) === picture.image {
                picture = art.strikes.first(where: { $0.image !== picture.image }) ?? picture
            }
            image.transform = CATransform3DIdentity
            image.contents = picture.image
            image.frame = onLeft ? picture.frame : CGRect(origin: CGPoint(x: width - picture.frame.maxX, y: picture.frame.minY), size: picture.frame.size)
            image.transform = onLeft ? CATransform3DIdentity : CATransform3DMakeScale(-1.0, 1.0, 1.0)
            return (side(picture.start), side(picture.end))
        }
        let strike = Self.strikePath(in: self.bounds.size, random: &random)
        var path = strike.path
        if !onLeft {
            var mirror = CGAffineTransform(a: -1.0, b: 0.0, c: 0.0, d: 1.0, tx: width, ty: 0.0)
            path = path.copy(using: &mirror) ?? path
        }
        bolt.setPath(path, in: self.bounds)
        return (side(strike.start), side(strike.end))
    }

    private func positionCloudArc(onLeft: Bool, random: inout SceneRandom) {
        let width = self.bounds.width
        let height = self.bounds.height
        let x = width * (onLeft ? 0.18 + 0.14 * random.next() : 0.73 + 0.13 * random.next())
        let y = height * (onLeft ? 0.24 + 0.16 * random.next() : 0.45 + 0.17 * random.next())
        if let art = self.art {
            let picture = art.arcs[Int(random.next() * 0.999 * CGFloat(art.arcs.count))]
            self.cloudArcImage.contents = picture.image
            self.cloudArcImage.frame = picture.frame.offsetBy(dx: x, dy: y)
        } else {
            var place = CGAffineTransform(translationX: x, y: y)
            let arc = Self.arcPath(reach: min(94, width * 0.16), random: &random)
            self.cloudArc.setPath(arc.copy(using: &place) ?? arc, in: self.bounds)
        }
        self.cloudGlow.frame = CGRect(x: x - width * 0.24, y: y - height * 0.115, width: width * 0.48, height: height * 0.23)
    }

    private func flicker(layer: CALayer, strength: Double, duration: Double, delay: Double = 0, secondPeak: Double) {
        let flicker = CAKeyframeAnimation(keyPath: "opacity")
        flicker.values = [0, strength, strength * 0.23, strength * secondPeak, strength * 0.11, 0]
        flicker.keyTimes = [0, 0.10, 0.26, 0.44, 0.76, 1]
        flicker.duration = duration
        flicker.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 60, preferred: 30)
        if delay > 0 {
            flicker.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
        }
        layer.add(flicker, forKey: "lightning")
    }
}
