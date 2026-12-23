import CoreGraphics
import Foundation
import SceneKit
import simd
#if canImport(UIKit)
import UIKit
#endif

/// The materials of a circuit's scale model, all drawn in code.
extension F1TrackModel {
    static func vector(_ rgb: UInt32) -> SIMD3<Float> {
        return SIMD3(Float((rgb >> 16) & 255), Float((rgb >> 8) & 255), Float(rgb & 255)) / 255
    }

    static func color(_ rgb: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        return CGColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: alpha)
    }

    /// `contents` is a picture or a colour; vertex colours multiply it.
    static func material(_ contents: Any?, roughness: CGFloat = 0.8, clearCoat: CGFloat = 0, glow: CGFloat = 0) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = contents
        material.diffuse.wrapS = .repeat
        material.diffuse.wrapT = .repeat
        material.diffuse.mipFilter = .linear
        material.diffuse.maxAnisotropy = 8
        material.roughness.contents = roughness
        material.metalness.contents = CGFloat(0)
        if clearCoat > 0 {
            material.clearCoat.contents = clearCoat
            material.clearCoatRoughness.contents = CGFloat(0.12)
        }
        if glow > 0 {
            material.emission.contents = contents
            material.emission.intensity = glow
            material.emission.wrapS = .repeat
            material.emission.wrapT = .repeat
            material.emission.mipFilter = .linear
        }
        return material
    }

    static func addLights(to scene: SCNScene, isNight: Bool) {
        func add(_ intensity: CGFloat, _ color: UInt32, from position: SCNVector3) {
            let node = SCNNode()
            node.light = SCNLight()
            node.light?.type = .directional
            node.light?.intensity = intensity
            node.light?.color = self.color(color)
            node.position = position
            node.look(at: SCNVector3(0, 0, 0), up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
            scene.rootNode.addChildNode(node)
        }
        // The shadows on the ground are drawn for a sun in the north-west: keep the two together.
        add(isNight ? 210 : 1050, isNight ? 0xc4d0ff : 0xfff2de, from: SCNVector3(-6, 9, -5))
        add(isNight ? 90 : 220, isNight ? 0xffd9b0 : 0xb9d2ff, from: SCNVector3(5, 5, 8))
    }

    private static func bitmap(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        draw(context)
        return context.makeImage()
    }

    /// Soft gray clouds that repeat without a seam, to break up flat colours.
    private static func noise(_ side: Int, cells: [Int], seed: UInt64) -> CGImage? {
        var random = Random(seed: seed), values = [Float](repeating: 0, count: side * side), weight: Float = 1, total: Float = 0
        for count in cells {
            let grid = (0 ..< count * count).map { _ in Float(random.next()) }
            for y in 0 ..< side {
                let fy = Float(y) / Float(side) * Float(count), y0 = Int(fy), ty = fy - Float(y0), sy = ty * ty * (3 - 2 * ty), a = (y0 % count) * count, b = ((y0 + 1) % count) * count
                for x in 0 ..< side {
                    let fx = Float(x) / Float(side) * Float(count), x0 = Int(fx), tx = fx - Float(x0), sx = tx * tx * (3 - 2 * tx), c = x0 % count, d = (x0 + 1) % count
                    let top = grid[a + c] + (grid[a + d] - grid[a + c]) * sx, bottom = grid[b + c] + (grid[b + d] - grid[b + c]) * sx
                    values[y * side + x] += (top + (bottom - top) * sy) * weight
                }
            }
            total += weight
            weight *= 0.62
        }
        let bytes = values.map { UInt8(max(0, min(255, $0 / total * 255))) }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    // MARK: The ground

    static func ground(frame: Frame, path: Ribbon, pit: Ribbon?, props: Props, around: Surroundings, road: Double, side: Int) -> CGImage? {
        let most = max(frame.half.x, frame.half.y), scale = Double(side) / (most * 2)
        let width = max(64, Int(frame.half.x * 2 * scale)), height = max(64, Int(frame.half.y * 2 * scale))
        let base: UInt32, field: UInt32, trap: UInt32
        switch around.ground {
        case .grass: base = 0x5a7040; field = 0x74904d; trap = 0xb9a67c
        case .dry: base = 0x7c7a4a; field = 0x7d8a4a; trap = 0xbfa878
        case .desert: base = 0xb59a70; field = 0xa58d68; trap = 0x8d8272
        case .city: base = 0x6d7178; field = 0x7b7f85; trap = 0x8a8d92
        }
        return self.bitmap(width, height) { context in
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            context.setFillColor(self.color(base))
            context.fill(bounds)
            // From here on everything is in metres from the middle, north up.
            context.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
            context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            let area = CGRect(x: -frame.half.x, y: -frame.half.y, width: frame.half.x * 2, height: frame.half.y * 2)
            func point(_ at: SIMD2<Double>) -> CGPoint { return CGPoint(x: at.x, y: at.y) }
            func line(_ ribbon: Ribbon, _ offset: Double = 0) -> CGPath {
                let path = CGMutablePath()
                path.addLines(between: ribbon.points.indices.map { point(ribbon.offset($0, offset)) })
                if ribbon.closed { path.closeSubpath() }
                return path
            }
            func stroke(_ path: CGPath, _ width: Double, _ color: CGColor) {
                context.addPath(path)
                context.setLineWidth(CGFloat(width))
                context.setLineCap(.round)
                context.setLineJoin(.round)
                context.setStrokeColor(color)
                context.strokePath()
            }
            let track = line(path)
            func cloud(_ image: CGImage?, _ size: Double, _ alpha: CGFloat, _ mode: CGBlendMode) {
                guard let image else { return }
                context.saveGState()
                context.setBlendMode(mode)
                context.setAlpha(alpha)
                context.interpolationQuality = .high
                for x in stride(from: Double(area.minX), to: Double(area.maxX), by: size) {
                    for y in stride(from: Double(area.minY), to: Double(area.maxY), by: size) { context.draw(image, in: CGRect(x: x, y: y, width: size, height: size)) }
                }
                context.restoreGState()
            }
            cloud(self.noise(256, cells: [5, 11, 23, 47, 95], seed: 11), 1100, 0.42, .softLight)

            // Mown grass beside the road, in two tones.
            for (wide, alpha) in [(110.0, 0.22), (84, 0.30), (62, 0.45)] { stroke(track, wide, self.color(field, CGFloat(alpha))) }
            if around.ground == .grass || around.ground == .dry {
                context.saveGState()
                context.addPath(track.copy(strokingWithWidth: 60, lineCap: .round, lineJoin: .round, miterLimit: 2))
                context.clip()
                context.setFillColor(CGColor(gray: 1, alpha: 0.055))
                for x in stride(from: Double(area.minX) - Double(area.height), to: Double(area.maxX), by: 26) {
                    context.addLines(between: [CGPoint(x: x, y: Double(area.minY)), CGPoint(x: x + 13, y: Double(area.minY)), CGPoint(x: x + 13 + Double(area.height) * 0.6, y: Double(area.maxY)), CGPoint(x: x + Double(area.height) * 0.6, y: Double(area.maxY))])
                    context.fillPath()
                }
                context.restoreGState()
            }

            // Run-off outside every corner: painted asphalt, then gravel. The harder the corner, the deeper.
            let n = path.points.count
            func runoff(_ near: Double, _ deep: Double, _ color: CGColor, from bend: Double) {
                var index = 0
                while index < n {
                    guard abs(path.points[index].bend) > bend else { index += 1; continue }
                    var end = index
                    let left = path.points[index].bend > 0
                    while end + 1 < n, abs(path.points[end + 1].bend) > bend, (path.points[end + 1].bend > 0) == left { end += 1 }
                    let side: Double = left ? -1 : 1, first = index - 5, last = end + 9
                    if last - first > 9 {
                        var inner: [CGPoint] = [], outer: [CGPoint] = []
                        for i in first ... last {
                            let k = (i + n) % n, t = Double(i - first) / Double(last - first), swell = sin(.pi * min(1, max(0, pow(t, 0.8))))
                            inner.append(point(path.offset(k, side * (road + 1))))
                            outer.append(point(path.offset(k, side * (road + near + deep * swell))))
                        }
                        context.addLines(between: inner + outer.reversed())
                        context.closePath()
                        context.setFillColor(color)
                        context.fillPath()
                    }
                    index = end + 1
                }
            }
            if around.ground != .city {
                runoff(8, 40, self.color(trap), from: 1 / 190)
                runoff(6, 15, self.color(around.ground == .desert ? 0x7d8794 : 0x7c8087), from: 1 / 170)
            }

            // The paddock between the pit lane and the start straight, and behind the pits.
            if let pit {
                stroke(line(pit), 26, self.color(0x64686e))
                stroke(line(pit, 0), 60, self.color(0x64686e, 0.55))
                var ring: [CGPoint] = pit.points.map { point($0.at) }
                if let first = pit.points.first?.at, let last = pit.points.last?.at {
                    let a = path.points.indices.min { simd_distance_squared(path.points[$0].at, last) < simd_distance_squared(path.points[$1].at, last) } ?? 0
                    let b = path.points.indices.min { simd_distance_squared(path.points[$0].at, first) < simd_distance_squared(path.points[$1].at, first) } ?? 0
                    let span = (a - b + n) % n
                    if span < n / 2 { for i in 0 ... span { ring.append(point(path.points[(a - i + n) % n].at)) } }
                }
                context.addLines(between: ring)
                context.closePath()
                context.setFillColor(self.color(around.ground == .grass || around.ground == .dry ? 0x5d7c3c : 0x75797f))
                context.fillPath()
                stroke(line(pit), 22, self.color(0x64686e))
            }
            // A verge of dust right at the road, and a dark line where the road meets the ground.
            stroke(track, road * 2 + 9, self.color(around.ground == .city ? 0x595d63 : 0x7f8060, 0.75))
            stroke(track, road * 2 + 2, CGColor(gray: 0.05, alpha: 0.55))
            if let pit { stroke(line(pit), 11, CGColor(gray: 0.05, alpha: 0.5)) }
            cloud(self.noise(256, cells: [16, 41, 97], seed: 5), 210, 0.34, .overlay)

            // Shadows of a sun in the north-west.
            let sun = SIMD2(0.62, -0.52)
            context.setFillColor(CGColor(gray: 0, alpha: around.isNight ? 0.5 : 0.34))
            for (corners, tall) in props.footprints {
                let away = sun * min(60, tall * 1.05)
                for index in corners.indices {
                    let a = corners[index], b = corners[(index + 1) % corners.count]
                    context.addLines(between: [point(a), point(b), point(b + away), point(a + away)])
                    context.closePath()
                }
                context.addLines(between: corners.map { point($0 + away) })
                context.closePath()
            }
            context.fillPath(using: .winding)
            context.setFillColor(CGColor(gray: 0, alpha: 0.30))
            for (at, wide) in props.treeSpots {
                let middle = at + sun * wide * 0.8
                context.fillEllipse(in: CGRect(x: middle.x - wide, y: middle.y - wide * 0.85, width: wide * 2, height: wide * 1.7))
            }

            // At night the land is dark and the floodlights keep the track bright.
            if around.isNight, let space = CGColorSpace(name: CGColorSpace.sRGB),
               let glow = CGGradient(colorsSpace: space, colors: [self.color(0xffdca6, 0.62), self.color(0xffbd78, 0.24), self.color(0xffa860, 0)] as CFArray, locations: [0, 0.42, 1]) {
                context.setBlendMode(.multiply)
                context.setFillColor(self.color(0x4a4f66))
                context.fill(area)
                context.setBlendMode(.plusLighter)
                for at in props.lampSpots { context.drawRadialGradient(glow, startCenter: point(at), startRadius: 0, endCenter: point(at), endRadius: 98, options: []) }
                context.setBlendMode(.normal)
            }
        }
    }

    // MARK: Surfaces

    /// Asphalt with a white line at each edge and the dark line that the tyres leave.
    static func asphalt(isNight: Bool, isPit: Bool = false) -> SCNMaterial {
        let picture = self.bitmap(256, 256) { context in
            context.setFillColor(self.color(isPit ? 0x575b62 : isNight ? 0x6b6964 : 0x45484e))
            context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
            if let noise = self.noise(256, cells: [32, 64, 128], seed: 3) {
                context.setBlendMode(.overlay)
                context.setAlpha(0.5)
                context.draw(noise, in: CGRect(x: 0, y: 0, width: 256, height: 256))
                context.setBlendMode(.normal)
                context.setAlpha(1)
            }
            if !isPit, let space = CGColorSpace(name: CGColorSpace.sRGB),
               let rubber = CGGradient(colorsSpace: space, colors: [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 0.42), CGColor(gray: 0, alpha: 0)] as CFArray, locations: [0, 0.5, 1]) {
                context.drawLinearGradient(rubber, start: CGPoint(x: 58, y: 0), end: CGPoint(x: 198, y: 0), options: [])
            }
            context.setFillColor(self.color(0xf4f4f0))
            let wide: CGFloat = isPit ? 16 : 13
            context.fill(CGRect(x: 6, y: 0, width: wide, height: 256))
            context.fill(CGRect(x: 250 - wide, y: 0, width: wide, height: 256))
        }
        return self.material(picture, roughness: 0.72, glow: isNight ? 0.62 : 0)
    }

    static func chequer() -> CGImage? {
        return self.bitmap(64, 64) { context in
            context.setFillColor(self.color(0xf6f6f2))
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            context.setFillColor(self.color(0x101114))
            context.fill([CGRect(x: 0, y: 0, width: 32, height: 32), CGRect(x: 32, y: 32, width: 32, height: 32)])
        }
    }

    /// Rows of spectators.
    static func crowd() -> CGImage? {
        return self.bitmap(256, 128) { context in
            context.setFillColor(self.color(0x4a4f59))
            context.fill(CGRect(x: 0, y: 0, width: 256, height: 128))
            var random = Random(seed: 41)
            let shirts: [UInt32] = [0xe8e6e0, 0xd5342c, 0xf08a2a, 0x2d5fc4, 0x26323f, 0xf2cf4a, 0x36b39c, 0xc9ccd2, 0x8d2f3a]
            for row in 0 ..< 14 {
                for seat in 0 ..< 42 where random.next() < 0.84 {
                    context.setFillColor(self.color(shirts[Int(random.next() * Double(shirts.count))]))
                    context.fillEllipse(in: CGRect(x: Double(seat) * 6.1 + random(0 ... 1.4), y: Double(row) * 9.1 + 1.5, width: 4.6, height: 5.8))
                }
            }
        }
    }

    /// Windows: lit at night, dark glass by day. The corner of the picture is plain wall, for the roofs.
    static func windows(isNight: Bool) -> CGImage? {
        return self.bitmap(256, 256) { context in
            context.setFillColor(self.color(isNight ? 0x1b202b : 0xd3d6da))
            context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
            var random = Random(seed: 9)
            for row in 0 ..< 5 {
                for column in 0 ..< 5 {
                    let lit = random.next(), warm: UInt32 = random.next() < 0.7 ? 0xffd48a : 0xcfe4ff
                    context.setFillColor(isNight ? self.color(warm, lit < 0.36 ? CGFloat(0.35 + random.next() * 0.65) : 0.05) : self.color(random.next() < 0.3 ? 0x7e93a8 : 0x5f7286))
                    context.fill(CGRect(x: column * 51 + 12, y: row * 51 + 12, width: 30, height: 26))
                }
            }
        }
    }

    /// The light from above: a bright sky by day, a city's glow by night.
    static func sky(isNight: Bool) -> CGImage? {
        return self.bitmap(64, 128) { context in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return }
            let colors: [CGColor] = isNight
                ? [self.color(0x0b0d14), self.color(0x1c2030), self.color(0x4a4358), self.color(0x2a3350), self.color(0x1b2440)]
                : [self.color(0x4c4a44), self.color(0x77766f), self.color(0xe6ecf2), self.color(0xa9c8ea), self.color(0x86b2e6)]
            guard let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 0.48, 0.53, 0.72, 1]) else { return }
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: 128), options: [])
        }
    }
}
