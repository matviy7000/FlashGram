import AppKit
import simd

/// A helmet's paint, drawn in the pixels of the picture it was traced from: the shell is unrolled through that picture's camera. The picture shows the left side; the right one is its mirror.
final class Sketch {
    let view: View, maker: Shell.Maker
    private static let k: CGFloat = 3
    private let x0: CGFloat = 200, y0: CGFloat, c: CGContext
    private(set) var decals: [Decal] = []
    private var bands: [(UInt32, Float, Float)] = [], bandMarks: [(Pixels, Float, Float, Float, Float)] = []
    private var bandBase: UInt32 = 0x08080a

    /// `marks`: places of the shell (longitude, height) and where the picture shows them; `rim`: points on the outline.
    init(_ maker: Shell.Maker, bottom: Bool = false, base: UInt32, marks: [(Float, Float, Float, Float)], rim: [(Float, Float)]) {
        Shell.maker = maker; self.maker = maker
        y0 = bottom ? 695 : 20
        let up: Float = bottom ? 675 : 0
        view = View.fit(marks.map { (Shell.seat($0.0, $0.1), V2($0.2, $0.3)) }, rim: rim.map { V2($0.0, $0.1) }, from: View(yaw: -41, pitch: -2, roll: 1.5, scale: 257, x: 555, y: 311 + up, distance: 10))
        c = CGContext(data: nil, width: Int(700 * Self.k), height: Int(640 * Self.k), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.translateBy(x: 0, y: CGFloat(c.height)); c.scaleBy(x: Self.k, y: -Self.k); c.translateBy(x: -x0, y: -y0)
        c.setFillColor(Print.color(base)); c.fill(CGRect(x: 0, y: 0, width: 1200, height: 1400)); c.setLineJoin(.miter); c.setLineCap(.butt)
    }

    // MARK: Paint

    /// Points as x, y, x, y…; smooth goes through them in a curve.
    static func path(_ v: [CGFloat], smooth: Bool, closed: Bool) -> CGPath {
        let p = stride(from: 0, to: v.count - 1, by: 2).map { CGPoint(x: v[$0], y: v[$0 + 1]) }, path = CGMutablePath(), n = p.count
        path.move(to: p[0])
        guard smooth, n > 2 else { for q in p.dropFirst() { path.addLine(to: q) }; if closed { path.closeSubpath() }; return path }
        func at(_ i: Int) -> CGPoint { return closed ? p[(i + n) % n] : p[max(0, min(n - 1, i))] }
        for i in 0 ..< (closed ? n : n - 1) {
            let a = at(i - 1), b = at(i), d = at(i + 1), e = at(i + 2)
            path.addCurve(to: d, control1: CGPoint(x: b.x + (d.x - a.x) / 6, y: b.y + (d.y - a.y) / 6), control2: CGPoint(x: d.x - (e.x - b.x) / 6, y: d.y - (e.y - b.y) / 6))
        }
        if closed { path.closeSubpath() }
        return path
    }
    func fill(_ hex: UInt32, _ v: [CGFloat], alpha: CGFloat = 1) { c.setFillColor(Print.color(hex, alpha)); c.addPath(Self.path(v, smooth: false, closed: true)); c.fillPath() }
    func curve(_ hex: UInt32, _ v: [CGFloat], alpha: CGFloat = 1) { c.setFillColor(Print.color(hex, alpha)); c.addPath(Self.path(v, smooth: true, closed: true)); c.fillPath() }
    func line(_ hex: UInt32, _ w: CGFloat, _ v: [CGFloat], closed: Bool = false, alpha: CGFloat = 1) { stroke(hex, w, Self.path(v, smooth: false, closed: closed), alpha) }
    func bend(_ hex: UInt32, _ w: CGFloat, _ v: [CGFloat], closed: Bool = false, alpha: CGFloat = 1) { stroke(hex, w, Self.path(v, smooth: true, closed: closed), alpha) }
    private func stroke(_ hex: UInt32, _ w: CGFloat, _ p: CGPath, _ alpha: CGFloat) { c.setStrokeColor(Print.color(hex, alpha)); c.setLineWidth(w); c.addPath(p); c.strokePath() }
    func oval(_ hex: UInt32, _ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat, alpha: CGFloat = 1) { c.setFillColor(Print.color(hex, alpha)); c.fillEllipse(in: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2)) }
    /// A gradient between two points, inside the outline.
    func fade(_ a: UInt32, _ b: UInt32, _ xa: CGFloat, _ ya: CGFloat, _ xb: CGFloat, _ yb: CGFloat, _ v: [CGFloat], smooth: Bool = false, _ from: CGFloat = 1, _ to: CGFloat = 1) {
        c.saveGState(); c.addPath(Self.path(v, smooth: smooth, closed: true)); c.clip()
        c.drawLinearGradient(CGGradient(colorsSpace: nil, colors: [Print.color(a, from), Print.color(b, to)] as CFArray, locations: [0, 1])!, start: CGPoint(x: xa, y: ya), end: CGPoint(x: xb, y: yb), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
    }
    /// A soft spot of light.
    func glow(_ hex: UInt32, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ alpha: CGFloat) {
        c.drawRadialGradient(CGGradient(colorsSpace: nil, colors: [Print.color(hex, alpha), Print.color(hex, 0)] as CFArray, locations: [0, 1])!, startCenter: CGPoint(x: x, y: y), startRadius: 0, endCenter: CGPoint(x: x, y: y), endRadius: r, options: [])
    }
    /// Draws only inside the outline.
    func inside(_ v: [CGFloat], smooth: Bool = false, _ draw: () -> Void) { c.saveGState(); c.addPath(Self.path(v, smooth: smooth, closed: true)); c.clip(); draw(); c.restoreGState() }

    // MARK: Marks

    private func seat(_ p: Pixels, _ l: V3, _ r: V3, _ parts: Set<Shell.Part>, middle: Bool, centre: V3? = nil, width: Float? = nil) -> Decal {
        var m = centre ?? (l + r) / 2; if middle { m.x = 0 }
        let d = simd_normalize(m), at = middle ? Shell.seat(0, m.y) : d * Shell.radius(d), n = Shell.normal(at)
        var x = middle ? V3(1, 0, 0) : r - l; x = simd_normalize(x - n * simd_dot(x, n))
        return Decal(image: p, place: .seat(at: at, right: x, up: simd_cross(n, x), out: n), width: width ?? simd_length(r - l), parts: parts)
    }
    private static let anywhere: Set<Shell.Part> = [.paint]
    /// From its left end to its right one, along its middle line; the same on the other side.
    func put(_ p: Pixels, _ xa: Float, _ ya: Float, _ xb: Float, _ yb: Float, on parts: Set<Shell.Part> = anywhere) {
        let a = V2(xa, ya), b = V2(xb, yb), l = view.place(a), r = view.place(b), k = V3(-1, 1, 1)
        // The spot on the photo's own line that is as far from one end as from the other.
        var low: Float = 0, high: Float = 1
        for _ in 0 ..< 18 { let t = (low + high) / 2, q = view.place(a + (b - a) * t); if simd_length(q - l) < simd_length(q - r) { low = t } else { high = t } }
        let m = view.place(a + (b - a) * low)
        decals.append(seat(p, l, r, parts, middle: false, centre: m)); decals.append(seat(p, r * k, l * k, parts, middle: false, centre: m * k))
    }
    func put(_ id: String, _ g: Ground, _ xa: Float, _ ya: Float, _ xb: Float, _ yb: Float, on parts: Set<Shell.Part> = anywhere) { put(Mark.get(id).on(g), xa, ya, xb, yb, on: parts) }
    /// In the middle of the front.
    func mid(_ p: Pixels, _ xa: Float, _ ya: Float, _ xb: Float, _ yb: Float, on parts: Set<Shell.Part> = anywhere) { decals.append(seat(p, view.place(V2(xa, ya)), view.place(V2(xb, yb)), parts, middle: true)) }
    func mid(_ id: String, _ g: Ground, _ xa: Float, _ ya: Float, _ xb: Float, _ yb: Float, on parts: Set<Shell.Part> = anywhere) { mid(Mark.get(id).on(g), xa, ya, xb, yb, on: parts) }
    /// A long word that goes round the side: its left end, a point further on, and its width in units.
    func run(_ p: Pixels, _ xa: Float, _ ya: Float, _ xb: Float, _ yb: Float, _ width: Float) {
        let l = view.place(V2(xa, ya)), r = view.place(V2(xb, yb)), a = atan2f(l.x, l.z), b = atan2f(r.x, r.z), slope = (r.y - l.y) / ((b - a) * 0.95), roll = atanf(slope), w = width * cosf(roll)
        decals.append(Decal(image: p, place: .wrap(a: a + w / 0.95 / 2, y: l.y + slope * w / 2), width: width, roll: roll * 180 / .pi))
        decals.append(Decal(image: p, place: .wrap(a: -a - w / 0.95 / 2, y: l.y + slope * w / 2), width: width, roll: -roll * 180 / .pi))
    }
    func run(_ id: String, _ g: Ground, _ xa: Float, _ ya: Float, _ xb: Float, _ yb: Float, _ width: Float) { run(Mark.get(id).on(g), xa, ya, xb, yb, width) }

    // MARK: The visor's strip

    private func longitude(_ x: Float, _ y: Float) -> Float { let p = view.place(V2(x, y)); return atan2f(p.x, p.z) }
    /// The strip's colour, then fields from one point to another.
    func strip(_ base: UInt32, _ fields: [(UInt32, Float, Float, Float, Float)] = []) { bandBase = base; for f in fields { bands.append((f.0, longitude(f.1, f.2), longitude(f.3, f.4))) } }
    func onStrip(_ p: Pixels, _ xa: Float, _ ya: Float, _ xb: Float, _ yb: Float, middle: Bool = false) {
        let l = longitude(xa, ya), r = longitude(xb, yb), w = simd_length(view.place(V2(xb, yb)) - view.place(V2(xa, ya))), h = w * Float(p.h) / Float(p.w)
        // Along the strip's own middle, never higher than the strip.
        let deep: Float = maker == .schuberth ? 0.185 : 0.165, k = min(1, deep * 0.80 / h), half = (r - l) / 2 * k, m = middle ? 0 : (l + r) / 2, y = deep / 2 + 0.004
        bandMarks.append((p, m, half, h * k, y)); if !middle { bandMarks.append((p, -m, half, h * k, y)) }
    }
    func onStrip(_ id: String, _ g: Ground, _ xa: Float, _ ya: Float, _ xb: Float, _ yb: Float, middle: Bool = false) { onStrip(Mark.get(id).on(g), xa, ya, xb, yb, middle: middle) }
    private var band: Decal {
        let width: Float = 3.0, height: Float = 0.21, W = 4200, H = Int(4200 * height / width), k = CGFloat(W) / CGFloat(width)
        let p = Print.canvas(W, H) { c in
            c.interpolationQuality = .high
            c.setFillColor(Print.color(bandBase)); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
            func x(_ a: Float) -> CGFloat { return CGFloat(a) * 0.95 * k + CGFloat(W) / 2 }
            for (hex, a, b) in bands { c.setFillColor(Print.color(hex)); for (l, r) in [(a, b), (-b, -a)] { c.fill(CGRect(x: x(l), y: 0, width: x(r) - x(l), height: CGFloat(H))) } }
            for (p, m, half, h, y) in bandMarks { let hh = CGFloat(h) * k; c.draw(p.cg, in: CGRect(x: x(m - half), y: CGFloat(H) - CGFloat(y) * k - hh / 2, width: x(m + half) - x(m - half), height: hh)) }
        }
        return Decal(image: p, place: .wrap(a: 0, y: -height / 2), width: width, parts: [.strip], strip: true)
    }

    /// The finished paint. `visor` is the mirror's colour.
    func lid(visor: UInt32, glow: UInt32? = nil, mirror: Float = 0.85, matte: Float = 0, metal: Float = 0, plate: UInt32 = 0x08080a) -> Lid {
        let image = Pixels(c.makeImage()!), view = self.view, k = Float(Self.k), x0 = Float(self.x0), y0 = Float(self.y0), w = Float(image.w), h = Float(image.h)
        var lid = Lid(paint: { s in
            let q = view.project(V3(abs(s.p.x), s.p.y, s.p.z)), c = image.at(min(0.999, max(0.001, (q.x - x0) * k / w)), min(0.999, max(0.001, (q.y - y0) * k / h)))
            return RGB(V3(c.x, c.y, c.z))
        }, decals: [band] + decals, visor: RGB(visor), glow: glow.map { RGB($0) }, mirror: mirror, maker: maker, matte: matte, metal: metal)
        lid.plate = RGB(plate); return lid
    }
}
