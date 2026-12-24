import CoreGraphics
import GGCore
import UIKit

/// The pictures of the living storm (`GGLivingStorm`), drawn once for a size and a theme, off the main thread: clouds
/// that go round without a seam, the clouds of the sky lit from inside, forked lightning, sparks and a speedster.
final class GGLivingStormArt {
    /// A part of the sky lit from inside, and the lightning that crawls through it. The frame is in the sky.
    struct Cell {
        let light: CGImage
        let arc: CGImage
        let frame: CGRect
    }

    struct Strike {
        let image: CGImage
        let frame: CGRect
        let start: CGPoint
        let end: CGPoint
    }

    /// One period of a picture that goes round sideways or upwards.
    struct Tile {
        let image: CGImage
        let size: CGSize
    }

    let bank: Tile
    let smoke: Tile
    let embers: Tile
    let cells: [Cell]
    let strikes: [Strike]
    let glow: CGImage
    let streak: Tile

    private init(bank: Tile, smoke: Tile, embers: Tile, cells: [Cell], strikes: [Strike], glow: CGImage, streak: Tile) {
        self.bank = bank
        self.smoke = smoke
        self.embers = embers
        self.cells = cells
        self.strikes = strikes
        self.glow = glow
        self.streak = streak
    }

    // MARK: Cache, main thread

    private static let cache: NSCache<NSString, GGLivingStormArt> = {
        let cache = NSCache<NSString, GGLivingStormArt>()
        cache.countLimit = 2
        return cache
    }()
    private static var waiting: [NSString: [(GGLivingStormArt) -> Void]] = [:]
    private static let queue = DispatchQueue(label: "flash.storm.living", qos: .userInitiated)

    private static func key(_ variant: GGFlashThemeVariant, _ size: CGSize) -> NSString {
        return "\(variant.rawValue):\(size.width)x\(size.height)" as NSString
    }

    static func cached(_ variant: GGFlashThemeVariant, size: CGSize) -> GGLivingStormArt? {
        return self.cache.object(forKey: self.key(variant, size))
    }

    static func make(_ variant: GGFlashThemeVariant, size: CGSize, clouds: CGImage, completion: @escaping (GGLivingStormArt) -> Void) {
        let key = self.key(variant, size)
        if self.waiting[key] != nil {
            self.waiting[key]?.append(completion)
            return
        }
        self.waiting[key] = [completion]
        let scale = UIScreen.main.scale
        self.queue.async {
            let art = self.draw(variant, size: size, clouds: clouds, scale: scale)
            DispatchQueue.main.async {
                let completions = self.waiting.removeValue(forKey: key) ?? []
                if let art {
                    self.cache.setObject(art, forKey: key)
                    for completion in completions {
                        completion(art)
                    }
                }
            }
        }
    }

    // MARK: Colours

    private typealias RGB = SIMD3<Float>

    private struct Palette {
        /// The haze that passes in front of the clouds.
        let shadow: RGB
        /// A cloud lit from inside: where it is thick, and where the light is.
        let deep: RGB
        let warm: RGB
        /// Lightning: around the channel and in it.
        let halo: RGB
        let core: RGB
        let ember: RGB
        /// The speedster.
        let suit: RGB
    }

    private static func rgb(_ value: UInt32) -> RGB {
        return RGB(Float((value >> 16) & 0xff), Float((value >> 8) & 0xff), Float(value & 0xff)) / 255.0
    }

    private static func palette(_ variant: GGFlashThemeVariant) -> Palette {
        if variant == .reverseFlash {
            return Palette(shadow: self.rgb(0x070402), deep: self.rgb(0xd81624), warm: self.rgb(0xff4a3a), halo: self.rgb(0xff2a34), core: self.rgb(0xffd9cf),
                           ember: self.rgb(0xffd98c), suit: self.rgb(0xffc21f))
        }
        return Palette(shadow: self.rgb(0x090203), deep: self.rgb(0xf04510), warm: self.rgb(0xff7c26), halo: self.rgb(0xff8a24), core: self.rgb(0xfff0bf),
                       ember: self.rgb(0xffb878), suit: self.rgb(0xff2a16))
    }

    private static func color(_ value: RGB, _ alpha: CGFloat) -> CGColor {
        return CGColor(srgbRed: CGFloat(value.x), green: CGFloat(value.y), blue: CGFloat(value.z), alpha: alpha)
    }

    // MARK: Noise

    private struct Random {
        var seed: UInt64

        mutating func next() -> CGFloat {
            self.seed = self.seed &* 2_862_933_555_777_941_757 &+ 3_037_000_493
            return CGFloat((self.seed >> 40) & 0x00ff_ffff) / 16_777_215
        }
    }

    /// Smooth noise that repeats after `period` cells sideways.
    private struct Noise {
        private let table: [Float]

        init(seed: UInt64) {
            var random = Random(seed: seed)
            self.table = (0 ..< 4096).map { _ in Float(random.next()) }
        }

        private func at(_ x: Int, _ y: Int) -> Float {
            return self.table[(x &* 73 &+ y &* 179 &+ (x &* y) &* 7) & 4095]
        }

        func value(_ x: Float, _ y: Float, period: Int) -> Float {
            let left = x.rounded(.down), top = y.rounded(.down)
            let u = x - left, v = y - top, s = u * u * (3.0 - 2.0 * u), t = v * v * (3.0 - 2.0 * v)
            func wrap(_ value: Int) -> Int { return ((value % period) + period) % period }
            let x0 = wrap(Int(left)), x1 = wrap(Int(left) + 1), y0 = Int(top) + 64, y1 = y0 + 1
            let upper = self.at(x0, y0) * (1.0 - s) + self.at(x1, y0) * s
            let lower = self.at(x0, y1) * (1.0 - s) + self.at(x1, y1) * s
            return upper * (1.0 - t) + lower * t
        }
    }

    private static func smooth(_ low: Float, _ high: Float, _ value: Float) -> Float {
        let part = min(1.0, max(0.0, (value - low) / (high - low)))
        return part * part * (3.0 - 2.0 * part)
    }

    // MARK: Pictures

    private static func image(_ width: Int, _ height: Int, _ pixel: (Int, Int) -> SIMD4<Float>) -> CGImage? {
        return self.context(width, height).flatMap { context in
            guard let data = context.data else { return nil }
            let bytes = data.assumingMemoryBound(to: UInt8.self), row = context.bytesPerRow
            for y in 0 ..< height {
                for x in 0 ..< width {
                    let value = pixel(x, y), alpha = min(1.0, max(0.0, value.w)), place = y * row + x * 4
                    bytes[place] = UInt8(min(1.0, max(0.0, value.z)) * alpha * 255.0)
                    bytes[place + 1] = UInt8(min(1.0, max(0.0, value.y)) * alpha * 255.0)
                    bytes[place + 2] = UInt8(min(1.0, max(0.0, value.x)) * alpha * 255.0)
                    bytes[place + 3] = UInt8(alpha * 255.0)
                }
            }
            return context.makeImage()
        }
    }

    private static func context(_ width: Int, _ height: Int) -> CGContext? {
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                         bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
    }

    /// In UIKit's coordinates.
    private static func drawing(_ size: CGSize, scale: CGFloat, _ draw: (CGContext) -> Void) -> CGContext? {
        guard let context = self.context(Int((size.width * scale).rounded(.up)), Int((size.height * scale).rounded(.up))) else { return nil }
        context.translateBy(x: 0.0, y: CGFloat(context.height))
        context.scaleBy(x: scale, y: -scale)
        draw(context)
        return context
    }

    /// Also draws the storm of the music widget (FlashGram/Features/Music/Tools/StormFilm).
    static func draw(_ variant: GGFlashThemeVariant, size: CGSize, clouds: CGImage, scale: CGFloat) -> GGLivingStormArt? {
        let palette = self.palette(variant)
        guard let bank = self.bankTile(size, clouds: clouds), let smoke = self.hazeTile(CGSize(width: size.width * 1.5, height: size.height), palette),
              let embers = self.emberTile(size, palette, scale: 1.0),
              let glow = self.image(96, 96, { x, y in
                  let distance = hypotf(Float(x) - 47.5, Float(y) - 47.5) / 47.5, light = powf(max(0.0, 1.0 - distance), 2.2)
                  let color = palette.halo + (palette.core - palette.halo) * light * 0.6
                  return SIMD4(color.x, color.y, color.z, light * 0.85)
              }),
              let streak = self.streak(size, palette, scale: min(2.0, scale)) else {
            return nil
        }
        let cells = self.cells(size, palette, clouds: clouds)
        let strikes = ([3, 19, 42, 71, 90] as [UInt64]).compactMap { self.strike(size, palette, seed: $0, scale: min(1.4, scale)) }
        guard !cells.isEmpty, !strikes.isEmpty else { return nil }
        return GGLivingStormArt(bank: bank, smoke: smoke, embers: embers, cells: cells, strikes: strikes, glow: glow, streak: streak)
    }

    /// The clouds of the photograph on their own, nearer than in the sky behind them: twice, the second time mirrored
    /// and lower. Nothing is left of them where the two meet, so it goes round without a seam.
    private static func bankTile(_ size: CGSize, clouds: CGImage) -> Tile? {
        // Larger than in the sky and higher: the same cloud is never above itself.
        let scale: CGFloat = 0.55, factor = max(size.width * 1.16 / CGFloat(clouds.width), size.height / CGFloat(clouds.height)) * 1.34
        let half = CGSize(width: (CGFloat(clouds.width) * factor).rounded(), height: size.height), full = CGFloat(clouds.height) * factor
        guard let picture = self.drawing(half, scale: scale, { context in
            context.translateBy(x: 0.0, y: full - size.height * 0.22)
            context.scaleBy(x: 1.0, y: -1.0)
            context.draw(clouds, in: CGRect(x: 0.0, y: 0.0, width: half.width, height: full))
        }), let data = picture.data else { return nil }
        let bytes = data.assumingMemoryBound(to: UInt8.self), row = picture.bytesPerRow, width = picture.width, height = picture.height
        var light = [Float](repeating: 0.0, count: width * height)
        for y in 0 ..< height {
            for x in 0 ..< width {
                let place = y * row + x * 4
                light[y * width + x] = (Float(bytes[place + 2]) * 0.55 + Float(bytes[place + 1]) * 0.35 + Float(bytes[place]) * 0.10) / 255.0
            }
        }
        // A cloud is where it is bright round about: its own dark folds belong to it.
        let near = self.blur(light, width, height, radius: max(2, Int(9.0 * scale))), wide = self.blur(light, width, height, radius: max(3, Int(30.0 * scale)))
        let noise = Noise(seed: 41)
        let middle = self.image(width * 2, height) { x, y in
            let first = x < width, source = first ? x : width * 2 - 1 - x, line = first ? y : max(0, y - height * 3 / 20), index = line * width + source, level = Float(y) / Float(height)
            let body = self.smooth(0.13, 0.27, near[index] * 0.55 + wide[index] * 0.45 + light[index] * 0.12)
            // It thins out towards the horizon, where the sky itself is bright, and here and there on its way.
            let u = Float(x) / Float(width * 2) * 6.0, holes = self.smooth(0.24, 0.58, noise.value(u, level * 5.0, period: 6) * 0.65 + noise.value(u * 2.0, level * 11.0, period: 12) * 0.35)
            let along = Float(source) / Float(width), alpha = body * holes * self.smooth(0.80, 0.50, level) * self.smooth(0.0, 0.16, min(along, 1.0 - along)) * (first ? 1.0 : self.smooth(0.15, 0.27, level)) * 0.96
            guard alpha > 0.004 else { return .zero }
            let place = line * row + source * 4
            return SIMD4(Float(bytes[place + 2]) / 255.0, Float(bytes[place + 1]) / 255.0 * 0.94, Float(bytes[place]) / 255.0 * 0.94, alpha)
        }
        return middle.map { Tile(image: $0, size: CGSize(width: half.width * 2.0, height: half.height)) }
    }

    /// A box blur, twice in both directions.
    private static func blur(_ source: [Float], _ width: Int, _ height: Int, radius: Int) -> [Float] {
        var from = source, to = source
        let share = 1.0 / Float(radius * 2 + 1)
        func pass(_ count: Int, _ length: Int, _ step: Int, _ jump: Int) {
            from.withUnsafeBufferPointer { from in
                to.withUnsafeMutableBufferPointer { to in
                    for line in 0 ..< count {
                        let base = line * jump
                        var sum: Float = 0.0
                        for i in -radius ... radius { sum += from[base + min(length - 1, max(0, i)) * step] }
                        for i in 0 ..< length {
                            to[base + i * step] = sum * share
                            sum += from[base + min(length - 1, i + radius + 1) * step] - from[base + max(0, i - radius) * step]
                        }
                    }
                }
            }
            swap(&from, &to)
        }
        for _ in 0 ..< 2 {
            pass(height, width, 1, width)
            pass(width, height, width, 1)
        }
        return from
    }

    /// Dark haze in front of everything: it dims one part of the sky after another, and the light seems to move.
    private static func hazeTile(_ size: CGSize, _ palette: Palette) -> Tile? {
        let noise = Noise(seed: 97), width = Int(size.width * 0.3), height = Int(size.height * 0.3)
        return self.image(width, height) { x, y in
            let u = Float(x) / Float(width) * 3.0, v = Float(y) / Float(height) * 4.0
            var value = noise.value(u, v, period: 3) * 0.52
            value += noise.value(u * 2.0, v * 2.0 + 7.0, period: 6) * 0.29
            value += noise.value(u * 4.0, v * 4.0 + 19.0, period: 12) * 0.19
            return SIMD4(palette.shadow.x, palette.shadow.y, palette.shadow.z, self.smooth(0.40, 0.74, value) * 0.62)
        }.map { Tile(image: $0, size: size) }
    }

    /// Where the photographed clouds are thick enough to be lit from inside: the middle and the radii, in the sky.
    private static let places: [(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat)] = [
        (0.16, 0.11, 0.40, 0.15), (0.17, 0.33, 0.38, 0.16), (0.55, 0.20, 0.42, 0.14), (0.22, 0.55, 0.40, 0.13), (0.82, 0.47, 0.34, 0.15),
        (0.76, 0.64, 0.40, 0.14), (0.36, 0.74, 0.42, 0.12), (0.80, 0.27, 0.36, 0.14), (0.62, 0.83, 0.42, 0.11)
    ]

    private static func cells(_ size: CGSize, _ palette: Palette, clouds: CGImage) -> [Cell] {
        // The same sky as `GGFlashStormArt` draws: the texture fills it from the middle.
        let sky = CGSize(width: size.width * 1.16, height: size.height)
        let factor = max(sky.width / CGFloat(clouds.width), sky.height / CGFloat(clouds.height))
        let fitted = CGSize(width: CGFloat(clouds.width) * factor, height: CGFloat(clouds.height) * factor)
        return self.places.enumerated().compactMap { index, place in
            let radii = CGSize(width: sky.width * place.width, height: sky.height * place.height)
            let frame = CGRect(x: sky.width * place.x - radii.width, y: sky.height * place.y - radii.height, width: radii.width * 2.0, height: radii.height * 2.0).integral
            let scale: CGFloat = 0.8
            guard let picture = self.drawing(frame.size, scale: scale, { context in
                context.translateBy(x: -frame.minX + (sky.width - fitted.width) * 0.5, y: -frame.minY + (sky.height + fitted.height) * 0.5)
                context.scaleBy(x: 1.0, y: -1.0)
                context.draw(clouds, in: CGRect(origin: .zero, size: fitted))
            }), let data = picture.data else { return nil }
            let bytes = data.assumingMemoryBound(to: UInt8.self), row = picture.bytesPerRow, noise = Noise(seed: UInt64(211 + index * 13))
            let width = picture.width, height = picture.height
            func fade(_ x: Int, _ y: Int) -> Float {
                let dx = Float(x) / Float(width) * 2.0 - 1.0, dy = Float(y) / Float(height) * 2.0 - 1.0
                let ragged = (noise.value(dx * 2.2 + 5.0, dy * 2.2, period: 64) - 0.5) * 0.55
                return self.smooth(1.0, 0.05, sqrtf(dx * dx + dy * dy) + ragged * min(1.0, sqrtf(dx * dx + dy * dy)))
                    * self.smooth(1.0, 0.86, max(abs(dx), abs(dy)))
            }
            func level(_ x: Int, _ y: Int) -> Float {
                let place = y * row + x * 4
                return (Float(bytes[place + 2]) * 0.50 + Float(bytes[place + 1]) * 0.40 + Float(bytes[place]) * 0.10) / 255.0
            }
            // The clouds of a dark corner count from their own brightest one.
            var peak: Float = 0.17
            for y in stride(from: 0, to: height, by: 4) { for x in stride(from: 0, to: width, by: 4) { peak = max(peak, level(x, y) * fade(x, y)) } }
            guard let light = self.image(width, height, { x, y in
                let fade = fade(x, y)
                guard fade > 0.004 else { return .zero }
                let own = level(x, y), thick = min(1.0, own / peak), glow = powf(thick, 0.85) * fade
                let color = palette.deep + (palette.warm - palette.deep) * self.smooth(0.10, 0.62, glow) + (palette.core - palette.warm) * self.smooth(0.55, 1.0, glow) * self.smooth(0.12, 0.42, own) * 0.85
                return SIMD4(color.x, color.y, color.z, min(1.0, 0.08 * fade + 1.10 * glow * (0.45 + 0.55 * fade)))
            }), let arc = self.crawler(frame.size, palette, seed: UInt64(17 + index * 29), hidden: { x, y in
                let place = noise.value(Float(x) * 7.0 + 31.0, Float(y) * 7.0, period: 64)
                return 0.12 + 0.88 * self.smooth(0.30, 0.62, place)
            }) else { return nil }
            return Cell(light: light, arc: arc, frame: frame)
        }
    }

    // MARK: Lightning

    /// A channel: points and how thick it is there.
    private struct Channel {
        let points: [CGPoint]
        let width: CGFloat
    }

    /// Midpoints moved aside again and again: a bolt that is crooked at every size.
    private static func path(from start: CGPoint, to end: CGPoint, rough: CGFloat, random: inout Random) -> [CGPoint] {
        var points = [start, end], reach = hypot(end.x - start.x, end.y - start.y) * rough
        while reach > 1.4 {
            var next: [CGPoint] = []
            for (a, b) in zip(points, points.dropFirst()) {
                let dx = b.x - a.x, dy = b.y - a.y, length = max(0.001, hypot(dx, dy)), shift = (random.next() - 0.5) * 2.0 * reach
                next.append(a)
                next.append(CGPoint(x: (a.x + b.x) * 0.5 - dy / length * shift, y: (a.y + b.y) * 0.5 + dx / length * shift))
            }
            next.append(end)
            points = next
            reach *= 0.54
            if points.count > 260 { break }
        }
        return points
    }

    private static func channels(from start: CGPoint, to end: CGPoint, width: CGFloat, rough: CGFloat, forks: Int, depth: Int, random: inout Random) -> [Channel] {
        let trunk = self.path(from: start, to: end, rough: rough, random: &random)
        var result = [Channel(points: trunk, width: width)]
        guard depth > 0 else { return result }
        let dx = end.x - start.x, dy = end.y - start.y
        for fork in 0 ..< forks {
            let place = 0.12 + (CGFloat(fork) + random.next() * 0.8) / CGFloat(forks) * 0.76
            let root = trunk[min(trunk.count - 1, Int(place * CGFloat(trunk.count)))]
            let turn = (0.35 + random.next() * 0.65) * (random.next() < 0.5 ? -1.0 : 1.0), length = (0.16 + random.next() * 0.26) * (1.15 - place * 0.6)
            let tip = CGPoint(x: root.x + (dx * cos(turn) - dy * sin(turn)) * length, y: root.y + (dx * sin(turn) + dy * cos(turn)) * length)
            result += self.channels(from: root, to: tip, width: width * (0.38 + random.next() * 0.2), rough: rough * 1.1, forks: 2, depth: depth - 1, random: &random)
        }
        return result
    }

    private static func stroke(_ channels: [Channel], _ palette: Palette, in context: CGContext, scale: CGFloat, glow: CGFloat) {
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for (blur, wide, color, light) in [(46.0 * glow, 3.4, palette.deep, 0.75), (20.0 * glow, 2.6, palette.halo, 0.80), (7.0 * glow, 1.7, palette.halo, 1.0), (2.4, 1.05, palette.core, 1.0)] as [(CGFloat, CGFloat, RGB, CGFloat)] {
            context.saveGState()
            context.setShadow(offset: .zero, blur: blur * scale, color: self.color(color, light))
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.setStrokeColor(self.color(color, light))
            for channel in channels {
                // Thinner towards the tip, in a few steps.
                let steps = 7, size = max(1, channel.points.count / steps)
                for step in 0 ... steps {
                    let first = step * size, last = min(channel.points.count - 1, first + size)
                    guard first < last else { continue }
                    context.setLineWidth(max(0.35, channel.width * wide * (1.0 - 0.80 * CGFloat(step) / CGFloat(steps))))
                    context.addLines(between: Array(channel.points[first ... last]))
                    context.strokePath()
                }
            }
            context.endTransparencyLayer()
            context.restoreGState()
        }
    }

    /// Lightning from point to point, for a picture (`GGStormPicture`).
    static func bolts(_ variant: GGFlashThemeVariant, size: CGSize, scale: CGFloat, lines: [(start: CGPoint, end: CGPoint)]) -> CGImage? {
        var random = Random(seed: 27)
        let palette = self.palette(variant)
        return self.drawing(size, scale: scale, { context in
            context.setBlendMode(.plusLighter)
            for line in lines {
                let channels = self.channels(from: line.start, to: line.end, width: 1.7, rough: 0.17, forks: 4, depth: 2, random: &random)
                self.stroke(channels, palette, in: context, scale: scale, glow: 0.5)
            }
        })?.makeImage()
    }

    /// From a cloud to the city.
    private static func strike(_ size: CGSize, _ palette: Palette, seed: UInt64, scale: CGFloat) -> Strike? {
        var random = Random(seed: seed)
        let start = CGPoint(x: size.width * (0.10 + random.next() * 0.36), y: size.height * (0.02 + random.next() * 0.16))
        let end = CGPoint(x: start.x + size.width * (0.04 + random.next() * 0.34), y: size.height * (0.74 + random.next() * 0.16))
        let channels = self.channels(from: start, to: end, width: 1.9, rough: 0.11, forks: 6, depth: 2, random: &random)
        var box = CGRect.null
        for point in channels.flatMap(\.points) { box = box.union(CGRect(origin: point, size: .zero)) }
        let frame = box.insetBy(dx: -34.0, dy: -34.0).intersection(CGRect(origin: .zero, size: size).insetBy(dx: -10.0, dy: -10.0)).integral
        guard frame.width > 1.0, frame.height > 1.0, let image = self.drawing(frame.size, scale: scale, { context in
            context.translateBy(x: -frame.minX, y: -frame.minY)
            self.stroke(channels, palette, in: context, scale: scale, glow: 1.0)
            // It comes out of the cloud: its beginning is not to be seen.
            guard let space = CGColorSpace(name: CGColorSpace.sRGB), let fade = CGGradient(colorsSpace: space, colors: [CGColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 1.0), CGColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.0)] as CFArray, locations: [0.15, 1.0]) else { return }
            context.setBlendMode(.destinationOut)
            context.drawRadialGradient(fade, startCenter: start, startRadius: 0.0, endCenter: start, endRadius: 64.0, options: [])
        })?.makeImage() else { return nil }
        return Strike(image: image, frame: frame, start: start, end: end)
    }

    /// Lightning that stays in its cloud: it spreads sideways, and thicker cloud covers parts of it.
    private static func crawler(_ size: CGSize, _ palette: Palette, seed: UInt64, hidden: (CGFloat, CGFloat) -> Float) -> CGImage? {
        var random = Random(seed: seed)
        let side: CGFloat = random.next() < 0.5 ? -1.0 : 1.0, middle = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
        let start = CGPoint(x: middle.x - side * size.width * (0.24 + random.next() * 0.10), y: middle.y - size.height * (0.10 + random.next() * 0.14))
        let end = CGPoint(x: middle.x + side * size.width * (0.24 + random.next() * 0.12), y: middle.y + size.height * (random.next() * 0.24))
        let channels = self.channels(from: start, to: end, width: 1.15, rough: 0.16, forks: 5, depth: 2, random: &random), scale: CGFloat = 1.2
        guard let context = self.drawing(size, scale: scale, { self.stroke(channels, palette, in: $0, scale: scale, glow: 0.8) }), let data = context.data else { return nil }
        let bytes = data.assumingMemoryBound(to: UInt8.self), row = context.bytesPerRow
        for y in 0 ..< context.height {
            let v = CGFloat(y) / CGFloat(context.height), edge = min(1.0, min(v, 1.0 - v) * 7.0)
            for x in 0 ..< context.width where bytes[y * row + x * 4 + 3] > 0 {
                let u = CGFloat(x) / CGFloat(context.width), part = hidden(u, v) * Float(edge * min(1.0, min(u, 1.0 - u) * 7.0))
                for channel in 0 ..< 4 { bytes[y * row + x * 4 + channel] = UInt8(Float(bytes[y * row + x * 4 + channel]) * part) }
            }
        }
        return context.makeImage()
    }

    // MARK: Sparks and the speedster

    private static func emberTile(_ size: CGSize, _ palette: Palette, scale: CGFloat) -> Tile? {
        var random = Random(seed: 612)
        return self.drawing(size, scale: scale) { context in
            for _ in 0 ..< 54 {
                let radius = 0.4 + random.next() * random.next() * 1.5, x = random.next() * size.width, y = random.next() * size.height, light = 0.25 + random.next() * 0.6
                context.saveGState()
                context.setShadow(offset: .zero, blur: radius * 4.0 * scale, color: self.color(palette.halo, light))
                context.setFillColor(self.color(palette.ember, light))
                // Whatever crosses an edge comes in again at the other one.
                for shift in [-size.height, 0.0, size.height] {
                    context.fillEllipse(in: CGRect(x: x - radius, y: y + shift - radius, width: radius * 2.0, height: radius * 2.6))
                }
                context.restoreGState()
            }
        }?.makeImage().map { Tile(image: $0, size: size) }
    }

    /// The speedster runs to the right: a point of light, a blur behind it and lightning that trails after it.
    private static func streak(_ size: CGSize, _ palette: Palette, scale: CGFloat) -> Tile? {
        let area = CGSize(width: size.width * 0.95, height: 44.0), line = area.height * 0.55, head = area.width - 18.0
        var random = Random(seed: 1956)
        return self.drawing(area, scale: scale) { context in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return }
            for (thick, color, light) in [(15.0, palette.suit, 0.34), (7.0, palette.suit, 0.75), (2.4, palette.core, 0.95)] as [(CGFloat, RGB, CGFloat)] {
                guard let gradient = CGGradient(colorsSpace: space, colors: [self.color(color, 0.0), self.color(color, light * 0.35), self.color(color, light)] as CFArray, locations: [0.0, 0.55, 1.0]) else { continue }
                context.saveGState()
                context.setShadow(offset: .zero, blur: thick * 0.7 * scale, color: self.color(color, light * 0.7))
                context.addPath(CGPath(roundedRect: CGRect(x: 6.0, y: line - thick * 0.5, width: head - 6.0, height: thick), cornerWidth: thick * 0.5, cornerHeight: thick * 0.5, transform: nil))
                context.clip()
                context.drawLinearGradient(gradient, start: CGPoint(x: 6.0, y: 0.0), end: CGPoint(x: head, y: 0.0), options: [])
                context.restoreGState()
            }
            for trail in 0 ..< 4 {
                let length = area.width * (0.42 + random.next() * 0.40), rise = (CGFloat(trail) - 1.5) * 8.0
                let points = self.path(from: CGPoint(x: head - 4.0, y: line), to: CGPoint(x: head - length, y: line + rise), rough: 0.055, random: &random)
                self.stroke([Channel(points: points, width: 1.1)], palette, in: context, scale: scale, glow: 0.5)
            }
        }?.makeImage().map { Tile(image: $0, size: area) }
    }
}
