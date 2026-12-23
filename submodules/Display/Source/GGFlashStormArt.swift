import CoreGraphics
import GGCore
import UIKit

/// The storm of `GGFlashStormView` drawn once into pictures, off the main thread, and shared by every screen of the same
/// size: the sky with its clouds, the skyline, a few strikes and a few arcs between clouds.
final class GGFlashStormArt {
    struct Key: Hashable {
        let variant: GGFlashThemeVariant
        let size: CGSize
        let isCall: Bool

        func hash(into hasher: inout Hasher) {
            hasher.combine(self.variant.rawValue)
            hasher.combine(self.size.width)
            hasher.combine(self.size.height)
            hasher.combine(self.isCall)
        }

        var string: NSString {
            return "\(self.variant.rawValue):\(self.size.width)x\(self.size.height):\(self.isCall)" as NSString
        }
    }

    struct Colors {
        let backdrop: [CGColor]
        let clouds: [(colors: [CGColor], start: CGPoint, end: CGPoint)]
        /// Far buildings and their windows, near buildings, their two kinds of windows.
        let city: [CGColor]
        let embers: CGColor
        /// Bloom, halo, core.
        let bolt: [(color: CGColor, width: CGFloat)]
        let arc: [(color: CGColor, width: CGFloat)]
    }

    struct Strike {
        let image: CGImage
        let frame: CGRect
        let start: CGPoint
        let end: CGPoint
    }

    /// One for every screen, so that the tabs, the chat and the settings share their pictures.
    static let cloudOpacity: CGFloat = 0.92

    let sky: CGImage
    let skyline: (image: CGImage, frame: CGRect)
    let strikes: [Strike]
    let arcs: [Strike]

    private init(sky: CGImage, skyline: (image: CGImage, frame: CGRect), strikes: [Strike], arcs: [Strike]) {
        self.sky = sky
        self.skyline = skyline
        self.strikes = strikes
        self.arcs = arcs
    }

    /// Main thread. A phone has one size and one theme at a time; the call and the other screens differ in the skyline.
    private static let cache: NSCache<NSString, GGFlashStormArt> = {
        let cache = NSCache<NSString, GGFlashStormArt>()
        cache.countLimit = 3
        return cache
    }()
    private static var waiting: [Key: [(GGFlashStormArt) -> Void]] = [:]
    private static let queue = DispatchQueue(label: "flash.storm.art", qos: .userInitiated)

    static func cached(_ key: Key) -> GGFlashStormArt? {
        return self.cache.object(forKey: key.string)
    }

    static func make(_ key: Key, clouds: CGImage, city: [CGPath], colors: Colors,
                     bolt: @escaping (CGSize, UInt64) -> (path: CGPath, start: CGPoint, end: CGPoint),
                     arc: @escaping (CGSize, UInt64) -> CGPath,
                     completion: @escaping (GGFlashStormArt) -> Void) {
        if self.waiting[key] != nil {
            self.waiting[key]?.append(completion)
            return
        }
        self.waiting[key] = [completion]
        let screenScale = UIScreen.main.scale
        self.queue.async {
            let art = self.draw(key, clouds: clouds, city: city, colors: colors, scale: screenScale, bolt: bolt, arc: arc)
            DispatchQueue.main.async {
                let completions = self.waiting.removeValue(forKey: key) ?? []
                if let art {
                    self.cache.setObject(art, forKey: key.string)
                    for completion in completions {
                        completion(art)
                    }
                }
            }
        }
    }

    private static func draw(_ key: Key, clouds: CGImage, city: [CGPath], colors: Colors, scale: CGFloat,
                             bolt: (CGSize, UInt64) -> (path: CGPath, start: CGPoint, end: CGPoint),
                             arc: (CGSize, UInt64) -> CGPath) -> GGFlashStormArt? {
        let size = key.size
        let bounds = CGRect(origin: .zero, size: size)
        // The sky reaches past the screen on both sides for its drift. Soft clouds need no more than 1.5 pixels a point.
        let skySize = CGSize(width: size.width * 1.16, height: size.height)
        guard let sky = self.image(size: skySize, scale: min(1.5, scale), opaque: true, { context in
            self.drawLinear(context, colors: colors.backdrop, size: skySize)
            context.saveGState()
            context.setAlpha(self.cloudOpacity)
            let factor = max(skySize.width / CGFloat(clouds.width), skySize.height / CGFloat(clouds.height))
            let fitted = CGSize(width: CGFloat(clouds.width) * factor, height: CGFloat(clouds.height) * factor)
            context.interpolationQuality = .high
            context.translateBy(x: (skySize.width - fitted.width) * 0.5, y: (skySize.height + fitted.height) * 0.5)
            context.scaleBy(x: 1.0, y: -1.0)
            context.draw(clouds, in: CGRect(origin: .zero, size: fitted))
            context.restoreGState()
            for cloud in colors.clouds {
                self.drawRadial(context, colors: cloud.colors, start: cloud.start, end: cloud.end, size: skySize)
            }
            // The sparks drift with the clouds.
            if city.count == 6 {
                context.translateBy(x: (skySize.width - size.width) * 0.5, y: 0.0)
                self.fill(context, city[5], colors.embers)
            }
        }) else {
            return nil
        }
        // `city`: far buildings, far windows, near buildings, two kinds of windows, embers (`rebuildCityAndEmbers`).
        guard city.count == 6, colors.city.count == 5 else {
            return nil
        }
        let cityFrame = city[0].boundingBoxOfPath.union(city[2].boundingBoxOfPath).intersection(bounds).integral
        guard !cityFrame.isEmpty, let skyline = self.image(size: cityFrame.size, scale: scale, opaque: false, { context in
            context.translateBy(x: -cityFrame.minX, y: -cityFrame.minY)
            for (path, color) in zip(city, colors.city) {
                self.fill(context, path, color)
            }
        }) else {
            return nil
        }
        var strikes: [Strike] = []
        for seed in [11, 29, 47, 83] as [UInt64] {
            let strike = bolt(size, seed)
            let frame = strike.path.boundingBoxOfPath.insetBy(dx: -16.0, dy: -16.0).intersection(bounds.insetBy(dx: -8.0, dy: -8.0)).integral
            if let image = self.boltImage(strike.path, frame: frame, strokes: colors.bolt, scale: min(2.0, scale)) {
                strikes.append(Strike(image: image, frame: frame, start: strike.start, end: strike.end))
            }
        }
        var arcs: [Strike] = []
        for seed in [5, 17, 31] as [UInt64] {
            let path = arc(CGSize(width: min(94.0, size.width * 0.16), height: 0.0), seed)
            let frame = path.boundingBoxOfPath.insetBy(dx: -12.0, dy: -12.0).integral
            if let image = self.boltImage(path, frame: frame, strokes: colors.arc, scale: min(2.0, scale)) {
                arcs.append(Strike(image: image, frame: frame, start: .zero, end: .zero))
            }
        }
        guard !strikes.isEmpty, !arcs.isEmpty else {
            return nil
        }
        return GGFlashStormArt(sky: sky, skyline: (skyline, cityFrame), strikes: strikes, arcs: arcs)
    }

    // MARK: Drawing, in UIKit's coordinates

    private static func image(size: CGSize, scale: CGFloat, opaque: Bool, _ draw: (CGContext) -> Void) -> CGImage? {
        let width = Int((size.width * scale).rounded(.up))
        let height = Int((size.height * scale).rounded(.up))
        let alpha: CGImageAlphaInfo = opaque ? .noneSkipFirst : .premultipliedFirst
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | alpha.rawValue) else {
            return nil
        }
        context.translateBy(x: 0.0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(width) / size.width, y: -CGFloat(height) / size.height)
        draw(context)
        return context.makeImage()
    }

    private static func fill(_ context: CGContext, _ path: CGPath, _ color: CGColor) {
        context.setFillColor(color)
        context.addPath(path)
        context.fillPath()
    }

    private static func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient? {
        guard colors.count == locations.count, let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        // A clear stop keeps its neighbour's colour, as a layer's gradient does with premultiplied colours.
        var stops = colors
        if let last = stops.last, last.alpha == 0.0, stops.count > 1 {
            stops[stops.count - 1] = stops[stops.count - 2].copy(alpha: 0.0) ?? last
        }
        return CGGradient(colorsSpace: space, colors: stops as CFArray, locations: locations)
    }

    private static func drawLinear(_ context: CGContext, colors: [CGColor], size: CGSize) {
        guard let gradient = self.gradient(colors, [0.0, 0.62, 1.0]) else {
            return
        }
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0.0, y: size.height), options: [])
    }

    /// `CAGradientLayer`'s radial kind: an ellipse around `start` whose radii are the distances to `end` on each axis.
    private static func drawRadial(_ context: CGContext, colors: [CGColor], start: CGPoint, end: CGPoint, size: CGSize) {
        guard let gradient = self.gradient(colors, [0.0, 0.35, 1.0]) else {
            return
        }
        context.saveGState()
        context.translateBy(x: start.x * size.width, y: start.y * size.height)
        context.scaleBy(x: max(1.0, abs(end.x - start.x) * size.width), y: max(1.0, abs(end.y - start.y) * size.height))
        context.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0.0, endCenter: .zero, endRadius: 1.0, options: [])
        context.restoreGState()
    }

    private static func boltImage(_ path: CGPath, frame: CGRect, strokes: [(color: CGColor, width: CGFloat)], scale: CGFloat) -> CGImage? {
        guard strokes.count == 3, frame.width > 1.0, frame.height > 1.0 else {
            return nil
        }
        return self.image(size: frame.size, scale: scale, opaque: false) { context in
            context.translateBy(x: -frame.minX, y: -frame.minY)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            for (index, stroke) in strokes.enumerated() {
                context.saveGState()
                if index == 1 {
                    // The halo's glow. A context's blur is about twice a layer's shadow radius and in pixels.
                    context.setShadow(offset: .zero, blur: 6.4 * scale, color: stroke.color.copy(alpha: stroke.color.alpha * 0.72))
                }
                context.setStrokeColor(stroke.color)
                context.setLineWidth(stroke.width)
                context.addPath(path)
                context.strokePath()
                context.restoreGState()
            }
        }
    }
}
