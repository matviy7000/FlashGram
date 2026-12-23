import AppKit
import SceneKit
import simd

typealias V2 = SIMD2<Float>
typealias V3 = SIMD3<Float>

func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { return a + (b - a) * t }
func step(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }

/// A colour in sRGB, 0...1.
struct RGB {
    var v: V3
    init(_ v: V3) { self.v = v }
    init(_ hex: UInt32) { v = V3(Float((hex >> 16) & 255), Float((hex >> 8) & 255), Float(hex & 255)) / 255 }
    func over(_ under: RGB, _ alpha: Float) -> RGB { return RGB(under.v + (v - under.v) * alpha) }
    /// Stronger colour, and its middle tones deeper.
    func rich(_ saturation: Float, _ depth: Float) -> RGB {
        // What is strong already stays as it is.
        let l = simd_dot(v, V3(0.30, 0.59, 0.11)), s = v.max() > 0 ? 1 - v.min() / v.max() : 0, c = simd_clamp(V3(repeating: l) + (v - l) * (1 + (saturation - 1) * (1 - s * s)), V3(repeating: 0), V3(repeating: 1))
        return RGB(V3(powf(c.x, depth), powf(c.y, depth), powf(c.z, depth)))
    }
    static func * (a: RGB, k: Float) -> RGB { return RGB(simd_min(a.v * k, V3(repeating: 1))) }
}

/// The helmet as a surface around the origin: x to its left ear as seen from the front, y up, z forward. One unit is about 13 cm.
enum Shell {
    enum Part { case paint, visor, strip, gasket, mesh, rubber, plate }
    /// Who made it: their visors, vents and hinges differ.
    enum Maker { case bell, schuberth, stilo }
    nonisolated(unsafe) static var maker = Maker.bell

    struct Spot {
        /// On the smooth shell, before the plates and the cuts.
        var p: V3
        /// Longitude: 0 at the front, positive towards +x.
        var a: Float
        var lift: Float = 0
        var part = Part.paint
        /// To the edge of the visor, negative inside.
        var visor: Float
        /// Darkness of a cut or a seam, 0...1.
        var shade: Float = 0
    }

    /// The outline at a height: how far it reaches in front and behind, and half its width. Traced from side and front views of a 2026 Bell; the crown is at 0.95.
    private static let rows: [(y: Float, front: Float, back: Float, half: Float)] = [
        (0.950, 0.000, 0.000, 0.000), (0.928, 0.235, 0.303, 0.262), (0.873, 0.372, 0.446, 0.398), (0.736, 0.565, 0.675, 0.578), (0.598, 0.683, 0.826, 0.690), (0.460, 0.780, 0.950, 0.770),
        (0.322, 0.868, 1.047, 0.822), (0.185, 0.942, 1.116, 0.852), (0.047, 0.994, 1.157, 0.868), (-0.063, 1.030, 1.180, 0.874), (-0.174, 1.069, 1.174, 0.872), (-0.339, 1.124, 1.140, 0.862),
        (-0.435, 1.148, 1.090, 0.852), (-0.532, 1.172, 1.055, 0.840), (-0.614, 1.180, 1.020, 0.826), (-0.725, 1.174, 0.965, 0.802), (-0.862, 1.150, 0.895, 0.764), (-1.100, 1.080, 0.770, 0.690)
    ]
    /// The same rows, evenly spaced in the square root of the depth below the crown, where a dome is smooth.
    private static let table: [V3] = {
        let k = rows.map { sqrtf(0.950 - $0.y) }, v = rows.map { V3($0.front, $0.back, $0.half) }
        let m = v.indices.map { i -> V3 in i == 0 ? (v[1] - v[0]) / (k[1] - k[0]) : i == v.count - 1 ? (v[i] - v[i - 1]) / (k[i] - k[i - 1]) : (v[i + 1] - v[i - 1]) / (k[i + 1] - k[i - 1]) }
        return (0 ... 512).map { n in
            let x = Float(n) / 512 * k.last!, i = max(0, min(k.count - 2, (k.firstIndex { $0 >= x } ?? 1) - 1)), h = k[i + 1] - k[i], t = (x - k[i]) / h, t2 = t * t, t3 = t2 * t
            return v[i] * (2 * t3 - 3 * t2 + 1) + m[i] * h * (t3 - 2 * t2 + t) + v[i + 1] * (3 * t2 - 2 * t3) + m[i + 1] * h * (t3 - t2)
        }
    }()
    /// The lower edge, higher at the ears than at the chin.
    static func base(_ z: Float) -> Float { return -0.875 - (z > 0 ? 0.145 : 0.070) * z * z }

    /// Fitted to the outlines in three photos: the width, its change at the crown and at the jaw, and how square the plan is in front (crown, jaw) and behind.
    static let plan: [Float] = [1.02, 0.102, -0.022, 3.0, 2.545, 2.111]

    /// Below zero inside. Only the sign and the zero are exact.
    static func field(_ p: V3) -> Float {
        let x = min(511.99, max(0, sqrtf(max(0, 0.950 - p.y)) / sqrtf(2.050) * 512)), i = Int(x), r = simd_max(table[i] + (table[i + 1] - table[i]) * (x - Float(i)), V3(repeating: 0.001))
        let half = r.z * plan[0] * (1 + plan[1] * step(0.1, 0.9, p.y) + plan[2] * step(-0.3, -1.0, p.y))
        let middle: Float = -0.055, ahead = p.z > middle, reach = max(0.001, ahead ? r.x - middle : r.y + middle), n = ahead ? mix(plan[4], plan[3], step(-0.1, 0.7, p.y)) : plan[5]
        let side = (powf(powf(abs(p.x) / half, n) + powf(abs(p.z - middle) / reach, n), 1 / n) - 1) * min(half, reach)
        return max(p.y > 0.950 ? p.y - 0.950 : side, base(p.z) - 0.02 - p.y)
    }

    static func radius(_ d: V3) -> Float {
        var low: Float = 0.2, high: Float = 2.2
        for _ in 0 ..< 26 { let m = (low + high) / 2; if field(d * m) < 0 { low = m } else { high = m } }
        return (low + high) / 2
    }

    /// Signed distance to a rounded box.
    static func box(_ p: V2, _ size: V2, _ r: Float) -> Float {
        let q = simd_abs(p) - size + r
        return simd_length(simd_max(q, V2(0, 0))) + min(max(q.x, q.y), 0) - r
    }
    private static func visorBottom(_ a: Float) -> Float { return maker == .schuberth ? -0.330 + 0.250 * step(0.75, 1.60, abs(a)) : -0.340 + 0.185 * step(1.08, 1.46, abs(a)) }
    static func visorTop(_ a: Float) -> Float { return maker == .schuberth ? 0.235 - 0.095 * step(0.2, 1.20, abs(a)) + 0.09 * step(1.18, 1.5, abs(a)) : 0.205 - 0.081 * a * a }
    /// About the distance to the visor's outline, negative inside.
    static func visorDistance(_ a: Float, _ y: Float) -> Float {
        let u = y - visorTop(a), d = visorBottom(a) - y, e = (abs(a) - 1.54) * 0.90, q = V2(max(u, d), e) + 0.05
        return simd_length(simd_max(q, V2(0, 0))) + min(max(q.x, q.y), 0) - 0.05
    }
    /// The hinge: a black disc or a plate with two screws.
    static func plate(_ a: Float, _ y: Float) -> Float {
        if maker == .schuberth { return simd_length(V2((abs(a) - 1.56) * 0.88, y - 0.110)) - 0.135 }
        let p = V2(abs(a) * 0.88, y), u = V2(1.565 * 0.88, 0.105), v = V2(1.475 * 0.88, -0.075), w = v - u, t = min(1, max(0, simd_dot(p - u, w) / simd_length_squared(w)))
        return simd_length(p - u - w * t) - 0.112
    }

    /// The place at a longitude and a height.
    static func seat(_ a: Float, _ y: Float) -> V3 {
        var low = -Float.pi / 2, high = Float.pi / 2
        for _ in 0 ..< 22 { let m = (low + high) / 2, d = V3(sinf(a) * cosf(m), sinf(m), cosf(a) * cosf(m)); if d.y * radius(d) < y { low = m } else { high = m } }
        let d = V3(sinf(a) * cosf(low), sinf(low), cosf(a) * cosf(low)); return d * radius(d)
    }
    static func normal(_ p: V3) -> V3 {
        let d = simd_normalize(p), u = simd_normalize(simd_cross(abs(d.y) > 0.9 ? V3(0, 0, 1) : V3(0, 1, 0), d)), v = simd_cross(d, u)
        func at(_ q: V3) -> V3 { let e = simd_normalize(q); return e * radius(e) }
        let n = simd_normalize(simd_cross(at(d + u * 0.03) - at(d - u * 0.03), at(d + v * 0.03) - at(d - v * 0.03))); return simd_dot(n, d) < 0 ? -n : n
    }

    static func spot(_ direction: V3) -> Spot {
        let p = direction * radius(direction), a = atan2f(p.x, p.z)
        var s = Spot(p: p, a: a, visor: visorDistance(a, p.y))
        let front = abs(a) < 1.6, plate = Self.plate(a, p.y), across = abs(p.x)
        if front, s.visor < 0 {
            s.part = p.y > visorTop(a) - (maker == .schuberth ? 0.185 : 0.165) && abs(a) < (maker == .schuberth ? 1.46 : 1.30) ? .strip : .visor
            s.lift = 0.020 * step(0, -0.018, s.visor)
            if s.part == .strip { s.lift += 0.002 }
        } else if front, s.visor < 0.020 {
            let t = s.visor / 0.020
            s.part = .gasket; s.lift = -0.040 * t * (1 - t); s.shade = 0.5
        } else if front {
            // The shell stands a little over the visor.
            s.lift = 0.012 * step(0.020, 0.044, s.visor) * step(0.26, 0.06, s.visor)
            s.shade = 0.5 * step(0.040, 0.020, s.visor)
        }
        if plate < 0 {
            s.part = .plate; s.lift = 0.030 * step(0, -0.026, plate); s.shade = 0
        } else if plate < 0.03, s.part == .paint { s.shade = max(s.shade, 0.55 * step(0.03, 0, plate)) }
        if p.z > 0, s.part == .paint {
            // Air for the mouth.
            if maker == .schuberth {
                // Two meshed corners low on the chin.
                let m = V2(across, p.y), v = [V2(0.225, -0.640), V2(0.420, -0.655), V2(0.345, -0.545)]
                var d: Float = -1
                for i in 0 ..< 3 { let e = v[(i + 1) % 3] - v[i], n = simd_normalize(V2(e.y, -e.x)); d = max(d, simd_dot(m - v[i], n)) }
                if d < 0 { s.part = .mesh; s.lift = -0.026 * step(0, -0.02, d); s.shade = 0.3 * step(-0.02, 0, d) } else if d < 0.022 { s.lift += 0.010 * (1 - d / 0.022); s.shade = max(s.shade, 0.22 * (1 - d / 0.022)) }
                // The brow of the chin stands out below the visor.
                s.lift += 0.022 * step(-0.33, -0.40, p.y) * step(-0.62, -0.52, p.y) * step(0.75, 0.45, across)
            } else {
                // Meshed slots right under the visor, in a rim.
                let split = maker == .stilo, x = split ? abs(across - 0.300) - 0.085 : across - 0.300
                let slot = box(V2(x, p.y + 0.455 - 0.03 * across), V2(split ? 0.068 : 0.135, 0.026), 0.018)
                if slot < 0 { s.part = .mesh; s.lift = -0.030 * step(0, -0.016, slot); s.shade = 0.45 * step(-0.02, 0, slot) }
                else if slot < 0.022 { let t = slot / 0.022; s.lift += 0.016 * t * (1 - t) * 4; s.shade = max(s.shade, 0.15 * (1 - t)) }
                // A ridge around the chin.
                let ridge = abs(p.y + 0.560)
                s.lift += 0.014 * step(0.09, 0, ridge) * step(0.80, 0.55, across)
            }
        }
        if p.y > 0.5 {
            // Small holes on the crown, under the clear scoops.
            for (x, z) in [(Float(0.09), Float(0.50)), (0.24, 0.42)] { let d = simd_length(V2(across - x, p.z - z)) - 0.016; if d < 0 { s.part = .rubber; s.lift = -0.01 } }
        }
        // The rear wing, which shows past the crown from the side.
        if p.z < -0.5 { s.lift += 0.05 * step(0.09, 0, abs(p.y - 0.60)) * step(0.9, 0.5, across) }
        // The edge at the neck.
        let edge = p.y - base(p.z)
        if edge < 0.045 { s.part = .rubber; s.lift = 0.012 * step(0.045, 0.030, edge) }
        return s
    }
}

/// Something printed on the shell: a logo, a word, a number.
struct Decal {
    enum Place {
        /// Around the head at a longitude and a height: for the visor's strip and long words.
        case wrap(a: Float, y: Float)
        /// Flat on from a direction: yaw to +x and pitch up, in degrees.
        case flat(yaw: Float, pitch: Float)
        /// Flat on at a place of the shell.
        case seat(at: V3, right: V3, up: V3, out: V3)
    }
    let image: Pixels
    let place: Place
    let width: Float
    var roll: Float = 0
    /// Only on these parts.
    var parts: Set<Shell.Part> = [.paint]
    var opacity: Float = 1
    /// Follows the visor's upper edge.
    var strip = false
}

/// Premultiplied RGBA, 0...1.
final class Pixels {
    let w: Int, h: Int
    var px: [SIMD4<Float>]
    init(w: Int, h: Int, px: [SIMD4<Float>]) { self.w = w; self.h = h; self.px = px }
    convenience init(_ image: CGImage, side: Int = 0) {
        let k = side > 0 ? min(1, CGFloat(side) / CGFloat(max(image.width, image.height))) : 1
        let w = max(1, Int(CGFloat(image.width) * k)), h = max(1, Int(CGFloat(image.height) * k))
        var raw = [UInt8](repeating: 0, count: w * h * 4)
        let c = CGContext(data: &raw, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.interpolationQuality = .high
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var px = [SIMD4<Float>](repeating: .zero, count: w * h)
        for i in 0 ..< w * h { px[i] = SIMD4(Float(raw[i * 4]), Float(raw[i * 4 + 1]), Float(raw[i * 4 + 2]), Float(raw[i * 4 + 3])) / 255 }
        self.init(w: w, h: h, px: px)
    }
    func at(_ u: Float, _ v: Float) -> SIMD4<Float> {
        let x = u * Float(w) - 0.5, y = v * Float(h) - 0.5, x0 = Int(floorf(x)), y0 = Int(floorf(y)), fx = x - Float(x0), fy = y - Float(y0)
        func g(_ x: Int, _ y: Int) -> SIMD4<Float> { return x < 0 || y < 0 || x >= w || y >= h ? .zero : px[y * w + x] }
        return (g(x0, y0) * (1 - fx) + g(x0 + 1, y0) * fx) * (1 - fy) + (g(x0, y0 + 1) * (1 - fx) + g(x0 + 1, y0 + 1) * fx) * fy
    }
    var cg: CGImage {
        var raw = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0 ..< w * h { let c = simd_clamp(px[i], .zero, SIMD4(repeating: 1)) * 255 + 0.5; for k in 0 ..< 4 { raw[i * 4 + k] = UInt8(c[k]) } }
        return CGContext(data: &raw, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    }
}

struct Lid {
    /// The paint at a spot of the shell.
    var paint: (Shell.Spot) -> RGB
    var decals: [Decal] = []
    var strip = RGB(0x08080a)
    /// The visor arm over the ear.
    var plate = RGB(0x08080a)
    var visor = RGB(0x050607)
    /// The second hue of the mirror, where it turns to the light.
    var glow: RGB?
    /// How much of a mirror the visor is.
    var mirror: Float = 0.85
    var maker = Shell.Maker.bell
    /// 0 glossy, 1 matte.
    var matte: Float = 0
    var metal: Float = 0
}

final class HelmetStudio {
    static let columns = 2400, rows = 1200
    private let device = MTLCreateSystemDefaultDevice()!
    private lazy var renderer = SCNRenderer(device: device, options: nil)
    private static let texture = 2816
    private let texels: [Shell.Spot]
    private let geometry: SCNGeometry
    private let maker: Shell.Maker
    private let scene = SCNScene(), body = SCNNode(), camera = SCNNode()

    init(sky: URL, maker: Shell.Maker) {
        Shell.maker = maker
        let w = Self.columns + 1, h = Self.rows + 1
        var spots = [Shell.Spot](repeating: Shell.Spot(p: .zero, a: 0, visor: 1), count: w * h)
        spots.withUnsafeMutableBufferPointer { out in
            let out = UncheckedBox(out)
            DispatchQueue.concurrentPerform(iterations: h) { j in
                for i in 0 ..< w { out.value[j * w + i] = Shell.spot(Self.direction(Float(i) / Float(w - 1), Float(j) / Float(h - 1))) }
            }
        }
        let tw = Self.texture, th = tw / 2
        var texels = [Shell.Spot](repeating: Shell.Spot(p: .zero, a: 0, visor: 1), count: tw * th)
        texels.withUnsafeMutableBufferPointer { out in
            let out = UncheckedBox(out)
            DispatchQueue.concurrentPerform(iterations: th) { j in
                for i in 0 ..< tw { out.value[j * tw + i] = Shell.spot(Self.direction((Float(i) + 0.5) / Float(tw), (Float(j) + 0.5) / Float(th))) }
            }
        }
        self.texels = texels
        self.maker = maker
        let points = spots.map { s in s.p + simd_normalize(s.p) * s.lift }
        var normals = [V3](repeating: .zero, count: w * h)
        for j in 0 ..< h { for i in 0 ..< w {
            let l = i == 0 ? w - 2 : i - 1, r = i == w - 1 ? 1 : i + 1, u = max(0, j - 1), d = min(h - 1, j + 1)
            var n = simd_cross(points[d * w + i] - points[u * w + i], points[j * w + r] - points[j * w + l])
            if simd_length_squared(n) < 1e-14 { n = points[j * w + i] }
            n = simd_normalize(n); normals[j * w + i] = simd_dot(n, points[j * w + i]) < 0 ? -n : n
        } }
        var uv = [V2](); uv.reserveCapacity(w * h)
        for j in 0 ..< h { for i in 0 ..< w { uv.append(V2(Float(i) / Float(w - 1), Float(j) / Float(h - 1))) } }
        var index = [UInt32](); index.reserveCapacity((w - 1) * (h - 1) * 6)
        for j in 0 ..< h - 1 { for i in 0 ..< w - 1 { let a = UInt32(j * w + i), b = a + 1, c = a + UInt32(w), d = c + 1; index += [a, c, b, b, c, d] } }
        func source(_ d: Data, _ s: SCNGeometrySource.Semantic, _ n: Int, _ stride: Int) -> SCNGeometrySource {
            return SCNGeometrySource(data: d, semantic: s, vectorCount: w * h, usesFloatComponents: true, componentsPerVector: n, bytesPerComponent: 4, dataOffset: 0, dataStride: stride)
        }
        geometry = SCNGeometry(sources: [source(points.withUnsafeBytes { Data($0) }, .vertex, 3, 16), source(normals.withUnsafeBytes { Data($0) }, .normal, 3, 16), source(uv.withUnsafeBytes { Data($0) }, .texcoord, 2, 8)],
                               elements: [SCNGeometryElement(data: index.withUnsafeBytes { Data($0) }, primitiveType: .triangles, primitiveCount: index.count / 3, bytesPerIndex: 4)])
        body.geometry = geometry
        scene.rootNode.addChildNode(body)
        scene.lightingEnvironment.contents = sky
        scene.background.contents = NSColor.clear
        // Even light for the paint; its fall is painted in, so no lamp leaves a spot on a word.
        let even = SCNNode(); even.light = SCNLight(); even.light!.type = .ambient; even.light!.intensity = 780; even.light!.color = NSColor.white; scene.rootNode.addChildNode(even)
        for side in [Float(-1), 1] {
            if maker == .schuberth {
                body.addChildNode(Self.screw(side * 1.56, 0.110, 0.092, dark: true)); body.addChildNode(Self.screw(side * 1.36, -0.110, 0.055)); body.addChildNode(Self.post(side * 1.20, -0.030))
            } else {
                body.addChildNode(Self.screw(side * 1.565, 0.105, 0.062)); body.addChildNode(Self.screw(side * 1.475, -0.075, 0.046)); body.addChildNode(Self.post(side * 1.32, -0.130))
                body.addChildNode(Self.screw(side * 1.17, -0.390, 0.046)); body.addChildNode(Self.screw(side * 1.46, -0.42, 0.026))
            }
            body.addChildNode(Self.screw(side * 2.42, -0.640, 0.095))
            for x in maker == .schuberth ? [Float(0.15), 0.42] : [0.24] { body.addChildNode(Self.scoop(side * x, maker == .schuberth ? 0.42 : 0.38)) }
        }
        if maker != .stilo { body.addChildNode(Self.lip()) }
        if maker == .schuberth { body.addChildNode(Self.tab()) }
        camera.camera = SCNCamera()
        camera.camera!.fieldOfView = CGFloat(2 * atanf(Self.reach / 8.6) * 180 / .pi); camera.camera!.zNear = 1; camera.camera!.zFar = 40
        camera.camera!.wantsHDR = true; camera.camera!.exposureOffset = 0; camera.camera!.wantsExposureAdaptation = false
        scene.rootNode.addChildNode(camera)
    }

    static func direction(_ u: Float, _ v: Float) -> V3 {
        let a = (u - 0.5) * 2 * .pi, b = (0.5 - v) * .pi
        return V3(sinf(a) * cosf(b), sinf(b), cosf(a) * cosf(b))
    }

    /// A place on the shell and the turn that lays a cylinder's top on it.
    private static func seat(_ a: Float, _ y: Float) -> SCNNode {
        var b: Float = 0
        for _ in 0 ..< 12 { let d = direction(0.5 + a / (2 * .pi), 0.5 - b / .pi); b += (y - d.y * Shell.radius(d)) * 0.8 }
        func at(_ a: Float, _ b: Float) -> V3 { let d = direction(0.5 + a / (2 * .pi), 0.5 - b / .pi); return d * Shell.radius(d) }
        let p = at(a, b), n = simd_normalize(simd_cross(at(a + 0.02, b) - p, at(a, b + 0.02) - p))
        let node = SCNNode(); node.simdPosition = p; node.simdOrientation = simd_quatf(from: V3(0, 1, 0), to: n)
        return node
    }
    private static func disc(_ node: SCNNode, _ radius: CGFloat, _ height: CGFloat, _ white: CGFloat, _ metal: CGFloat, _ rough: CGFloat, _ y: CGFloat) {
        let c = SCNCylinder(radius: radius, height: height); c.radialSegmentCount = 96
        let m = SCNMaterial(); m.lightingModel = .physicallyBased; m.diffuse.contents = NSColor(white: white, alpha: 1); m.metalness.contents = metal; m.roughness.contents = rough; c.materials = [m]
        let k = SCNNode(geometry: c); k.position.y = y; node.addChildNode(k)
    }
    /// Clear plastic: nothing but its edges and a glint.
    private static func glass(_ body: Float) -> SCNMaterial {
        let m = SCNMaterial(); m.lightingModel = .constant; m.diffuse.contents = NSColor.white; m.blendMode = .alpha; m.isDoubleSided = true; m.writesToDepthBuffer = false
        m.shaderModifiers = [.fragment: """
        #pragma transparent
        #pragma body
        float3 n = normalize(_surface.normal), v = normalize(_surface.view);
        float e = 1.0 - abs(dot(n, v)), g = pow(max(0.0, abs(dot(n, normalize(v + float3(0.35, 0.80, 0.50))))), 60.0);
        float k = clamp(\(body) + 0.42 * e * e * e + 0.55 * g, 0.0, 0.85);
        _output.color = float4(float3(k), k);
        """]
        return m
    }
    /// A sheet given by its rows of points.
    private static func sheet(_ rows: [[V3]], body: Float = 0.05) -> SCNNode {
        let n = rows[0].count, p = rows.flatMap { $0 }
        var normals = [V3](repeating: .zero, count: p.count), index = [UInt32]()
        for j in 0 ..< rows.count { for i in 0 ..< n {
            let a = rows[j][max(0, i - 1)], b = rows[j][min(n - 1, i + 1)], c = rows[max(0, j - 1)][i], d = rows[min(rows.count - 1, j + 1)][i]
            normals[j * n + i] = simd_normalize(simd_cross(b - a, d - c))
            if j < rows.count - 1, i < n - 1 { let q = UInt32(j * n + i); index += [q, q + 1, q + UInt32(n), q + 1, q + UInt32(n) + 1, q + UInt32(n)] }
        } }
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: p.map { SCNVector3($0) }), SCNGeometrySource(normals: normals.map { SCNVector3($0) })], elements: [SCNGeometryElement(indices: index, primitiveType: .triangles)])
        g.materials = [glass(body)]
        let node = SCNNode(geometry: g); node.renderingOrder = 5
        return node
    }
    private static func skin(_ a: Float, _ y: Float) -> V3 {
        var b: Float = 0
        for _ in 0 ..< 12 { let d = direction(0.5 + a / (2 * .pi), 0.5 - b / .pi); b += (y - d.y * Shell.radius(d)) * 0.8 }
        let d = direction(0.5 + a / (2 * .pi), 0.5 - b / .pi); return d * Shell.radius(d)
    }
    /// The clear deflector around the chin.
    private static func lip() -> SCNNode {
        return sheet((0 ... 6).map { j in (0 ... 60).map { i in
            let a = (Float(i) / 60 - 0.5) * 2.1, t = Float(j) / 6, p = skin(a, -0.60 - 0.05 * t * (1 - t)), out = simd_normalize(V3(p.x, 0, p.z)), w = 0.080 * step(1.05, 0.70, abs(a)) + 0.012
            return p + out * (0.016 + w * t) + V3(0, -0.055 + 0.075 * t * t, 0)
        } })
    }
    /// A clear scoop on the crown.
    private static func scoop(_ x: Float, _ z: Float) -> SCNNode {
        func top(_ x: Float, _ z: Float) -> V3 { let d = simd_normalize(V3(x, 0.92, z)); return d * Shell.radius(d) }
        return sheet((0 ... 4).map { j in (0 ... 8).map { i in
            let u = Float(i) / 8 * 2 - 1, t = Float(j) / 4, p = top(x + u * mix(0.070, 0.030, t), z - 0.20 * t)
            return p + simd_normalize(p) * (0.004 + mix(0.075, 0.012, t) * (1 - u * u))
        } })
    }
    /// The clear latch in the middle, below the visor.
    private static func tab() -> SCNNode {
        let node = sheet((0 ... 8).map { j in (0 ... 8).map { i in
            let u = Float(i) / 8 * 2 - 1, t = Float(j) / 8, p = skin(u * mix(0.115, 0.045, t), -0.335 - 0.235 * t), n = simd_normalize(V3(p.x, 0, p.z))
            return p + n * (0.030 + 0.045 * (1 - u * u) * step(1.05, 0.5, t))
        } }, body: 0.14)
        for x in [Float(-0.062), 0.062] { let n = post(x, -0.355); n.scale = SCNVector3(0.42, 0.6, 0.42); node.addChildNode(n) }
        return node
    }
    private static func screw(_ a: Float, _ y: Float, _ r: CGFloat, dark: Bool = false) -> SCNNode {
        let node = seat(a, y)
        if dark {
            disc(node, r, 0.05, 0.02, 0.2, 0.30, 0.020); disc(node, r * 0.52, 0.05, 0.04, 0.4, 0.35, 0.030); disc(node, r * 0.26, 0.05, 0.10, 0.8, 0.3, 0.034)
            return node
        }
        disc(node, r, 0.05, 0.05, 0.6, 0.35, 0.020); disc(node, r * 0.84, 0.05, 0.62, 1, 0.24, 0.026)
        disc(node, r * 0.60, 0.05, 0.40, 1, 0.30, 0.030); disc(node, r * 0.50, 0.05, 0.70, 1, 0.22, 0.033)
        let slot = SCNBox(width: r * 0.95, height: 0.01, length: r * 0.13, chamferRadius: 0), m = SCNMaterial(); m.diffuse.contents = NSColor(white: 0.04, alpha: 1); slot.materials = [m]
        let k = SCNNode(geometry: slot); k.position.y = 0.055; k.eulerAngles.y = 0.6; node.addChildNode(k)
        return node
    }
    /// The post that holds the tear-offs.
    private static func post(_ a: Float, _ y: Float) -> SCNNode {
        let node = seat(a, y)
        disc(node, 0.026, 0.05, 0.55, 1, 0.3, 0.030); disc(node, 0.038, 0.022, 0.72, 1, 0.2, 0.058)
        return node
    }

    /// Colour and (roughness, metalness) of every vertex-dense texel.
    private func skin(_ lid: Lid, turn: simd_quatf) -> (CGImage, CGImage, CGImage, CGImage) {
        let w = Self.texture, h = w / 2, texels = self.texels, facing = turn.inverse.act(V3(0, 0, 1)), lamp = turn.inverse.act(simd_normalize(V3(-0.30, 0.72, 0.62)))
        let colour = Pixels(w: w, h: h, px: [SIMD4<Float>](repeating: .zero, count: w * h)), rough = Pixels(w: w, h: h, px: colour.px), metal = Pixels(w: w, h: h, px: colour.px), coat = Pixels(w: w, h: h, px: colour.px)
        let frames = lid.decals.map { d -> (V3, V3, V3) in
            if case let .seat(_, right, up, out) = d.place { return (out, right, up) }
            guard case let .flat(yaw, pitch) = d.place else { return (.zero, .zero, .zero) }
            let a = yaw * .pi / 180, b = pitch * .pi / 180, n = V3(sinf(a) * cosf(b), sinf(b), cosf(a) * cosf(b))
            var r = V3(cosf(a), 0, -sinf(a)), u = simd_cross(n, r)
            let t = d.roll * .pi / 180; (r, u) = (r * cosf(t) + u * sinf(t), u * cosf(t) - r * sinf(t))
            return (n, r, u)
        }
        colour.px.withUnsafeMutableBufferPointer { cp in rough.px.withUnsafeMutableBufferPointer { rp in metal.px.withUnsafeMutableBufferPointer { mp in coat.px.withUnsafeMutableBufferPointer { kp in
            let kp = UncheckedBox(kp), cp = UncheckedBox(cp), rp = UncheckedBox(rp), mp = UncheckedBox(mp)
            DispatchQueue.concurrentPerform(iterations: h) { j in
                for i in 0 ..< w {
                    let s = texels[j * w + i]
                    // The far side is never seen.
                    if simd_dot(simd_normalize(s.p), facing) < -0.30 { continue }
                    var c: RGB, r: Float, m: Float = 0, shine = 1 - lid.matte
                    switch s.part {
                    case .paint: c = lid.paint(s); r = mix(0.13, 0.55, lid.matte); m = lid.metal
                    case .visor:
                        // Darker towards the top, as a tinted mirror is.
                        let far = abs(s.a), sheen = expf(-powf((far - 0.78 + s.p.y * 0.25) / 0.42, 2)), g = lid.glow ?? lid.visor * 1.5
                        c = (g.over(lid.visor, 0.85 * sheen)) * mix(1.15, 0.42, step(-0.25, 0.26, s.p.y)); c = c * 0.80; r = 0.04; m = lid.mirror; shine = 0.7
                    case .strip: c = lid.strip; r = 0.22
                    case .gasket: c = RGB(0x060607); r = 0.6
                    case .mesh:
                        let q = V2(s.p.x + s.p.y, s.p.x - s.p.y) * 27, hole = simd_fract(q) - 0.5
                        c = simd_length(hole) < 0.36 ? RGB(0x020203) : RGB(0x85888c); r = 0.4; m = 0.4
                    case .rubber: c = RGB(0x0b0b0d); r = 0.5
                    case .plate: c = lid.plate; r = 0.16
                    }
                    for (d, f) in zip(lid.decals, frames) where d.parts.contains(s.part) {
                        var u: Float, t: Float
                        let height = d.width * Float(d.image.h) / Float(d.image.w)
                        switch d.place {
                        case let .wrap(a, y):
                            let q = V2((s.a - a) * 0.95, s.p.y - (d.strip ? Shell.visorTop(s.a) + y : y)), k = d.roll * .pi / 180
                            u = (q.x * cosf(k) + q.y * sinf(k)) / d.width + 0.5; t = 0.5 - (q.y * cosf(k) - q.x * sinf(k)) / height
                        case let .seat(at, right, up, out):
                            let q = s.p - at
                            guard simd_dot(q, out) > -0.45 else { continue }
                            u = simd_dot(q, right) / d.width + 0.5; t = 0.5 - simd_dot(q, up) / height
                        case .flat:
                            guard simd_dot(simd_normalize(s.p), f.0) > 0.45 else { continue }
                            u = simd_dot(s.p, f.1) / d.width + 0.5; t = 0.5 - (simd_dot(s.p, f.2) - simd_dot(f.0 * Shell.radius(f.0), f.2)) / height
                        }
                        guard u > 0, u < 1, t > 0, t < 1 else { continue }
                        let k = d.image.at(u, t) * d.opacity
                        c = RGB(V3(k.x, k.y, k.z) + c.v * (1 - k.w))
                    }
                    c = c * (1 - s.shade)
                    if s.part != .visor { c = c.rich(1.45, 1.10) * (0.56 + 0.40 * powf(max(0, simd_dot(simd_normalize(s.p), lamp) * 0.5 + 0.5), 1.3)) }
                    cp.value[j * w + i] = SIMD4(c.v, 1); rp.value[j * w + i] = SIMD4(r, r, r, 1); mp.value[j * w + i] = SIMD4(m, m, m, 1); kp.value[j * w + i] = SIMD4(shine, shine, shine, 1)
                }
            }
        } } } }
        return (colour.cg, rough.cg, metal.cg, coat.cg)
    }

    /// The helmet turned to the viewer's right, nodding down and leaning to the viewer's right, all in degrees.
    /// Units from the middle of the picture to its edges: enough for the chin of a helmet that looks down.
    static let reach: Float = 1.55

    func render(_ lid: Lid, yaw: Float, pitch: Float, roll: Float, side: Int) -> CGImage {
        Shell.maker = maker
        let k = Float.pi / 180, turn = simd_quatf(angle: -roll * k, axis: V3(0, 0, 1)) * simd_quatf(angle: pitch * k, axis: V3(1, 0, 0)) * simd_quatf(angle: yaw * k, axis: V3(0, 1, 0))
        let (colour, rough, metal, coat) = skin(lid, turn: turn), m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = colour; m.roughness.contents = rough; m.metalness.contents = metal
        for p in [m.diffuse, m.roughness, m.metalness, m.clearCoat] { p.mipFilter = .linear; p.maxAnisotropy = 16; p.wrapS = .repeat }
        m.clearCoat.contents = coat; m.clearCoatRoughness.contents = NSNumber(value: 0.03)
        m.isDoubleSided = true
        geometry.materials = [m]
        body.simdOrientation = turn
        camera.position = SCNVector3(0, 0, 8.6)
        renderer.scene = scene; renderer.pointOfView = camera
        renderer.autoenablesDefaultLighting = false
        let image = renderer.snapshot(atTime: 0, with: CGSize(width: side, height: side), antialiasingMode: .multisampling4X)
        return Self.grade(Pixels(image.cgImage(forProposedRect: nil, context: nil, hints: nil)!)).cg
    }

    /// The print's last touch: colour that does not fade where the lacquer shines, and firm darks.
    static func grade(_ p: Pixels, saturation: Float = 1.55, contrast: Float = 0.18) -> Pixels {
        p.px.withUnsafeMutableBufferPointer { b in
            let b = UncheckedBox(b), w = p.w
            DispatchQueue.concurrentPerform(iterations: p.h) { y in
                for i in y * w ..< (y + 1) * w {
                    let q = b.value[i]; guard q.w > 0.004 else { continue }
                    var c = V3(q.x, q.y, q.z) / q.w; let l = simd_dot(c, V3(0.30, 0.59, 0.11))
                    let full = c.max() > 0 ? 1 - c.min() / c.max() : 0
                    c = simd_clamp(V3(repeating: l) + (c - l) * (1 + (saturation - 1) * (1 - full * full)), V3(repeating: 0), V3(repeating: 1))
                    let s = c * c * (3 - 2 * c); c += (s - c) * contrast
                    b.value[i] = SIMD4(c * q.w, q.w)
                }
            }
        }
        return p
    }

    /// A photographer's room: a wide light above, tall ones at both sides, a dark floor. Radiance's own format, since eight bits have no lamps.
    static func writeSky(to url: URL) {
        let w = 1024, h = 512
        var out = Data("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y \(h) +X \(w)\n".utf8)
        func box(_ d: V3, _ yaw: Float, _ pitch: Float, _ width: Float, _ height: Float, _ soft: Float) -> Float {
            let a = yaw * .pi / 180, b = pitch * .pi / 180, n = V3(sinf(a) * cosf(b), sinf(b), cosf(a) * cosf(b)), r = V3(cosf(a), 0, -sinf(a)), u = simd_cross(n, r)
            let k = simd_dot(d, n); guard k > 0.01 else { return 0 }
            let x = abs(simd_dot(d, r) / k), y = abs(simd_dot(d, u) / k)
            return step(width + soft, width, x) * step(height + soft, height, y)
        }
        for j in 0 ..< h { for i in 0 ..< w {
            let d = direction((Float(i) + 0.5) / Float(w), (Float(j) + 0.5) / Float(h))
            var c = V3(repeating: 0.025 + 0.11 * step(-0.35, 0.9, d.y))
            c += V3(1.0, 0.99, 0.97) * 1.5 * box(d, 10, 66, 0.40, 0.07, 0.06)
            c += V3(0.96, 0.98, 1.0) * 1.5 * box(d, -78, 14, 0.10, 0.85, 0.05)
            c += V3(0.96, 0.98, 1.0) * 2.4 * box(d, 80, 12, 0.10, 0.95, 0.05)
            c += V3(1, 1, 1) * 3.2 * box(d, -20, 26, 0.055, 0.42, 0.035)
            c += V3(1, 1, 1) * 1.1 * box(d, 34, 20, 0.030, 0.50, 0.025)
            c += V3(1, 1, 1) * 0.22 * box(d, 0, 20, 0.9, 0.5, 0.6)
            c += V3(1, 1, 1) * 0.16 * box(d, 180, 30, 1.4, 0.5, 0.3)
            let m = c.max()
            var e = Int32(0); let f = frexpf(m, &e) * 256 / m
            out.append(contentsOf: [UInt8(min(255, c.x * f)), UInt8(min(255, c.y * f)), UInt8(min(255, c.z * f)), UInt8(e + 128)])
        } }
        try! out.write(to: url)
    }
}

struct UncheckedBox<T>: @unchecked Sendable { let value: T; init(_ value: T) { self.value = value } }

func save(_ image: CGImage, _ path: String, type: String = "public.png", quality: Double = 0.9) {
    let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, type as CFString, 1, nil)!
    CGImageDestinationAddImage(d, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    precondition(CGImageDestinationFinalize(d), path)
}
