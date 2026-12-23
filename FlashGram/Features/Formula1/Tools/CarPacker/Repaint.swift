import AppKit
import CoreText
import Foundation
import simd

/// A new livery for a model whose author painted an older one: colours chosen by the place on the car,
/// and logos stuck on as thin sheets that follow the body.
struct Livery {
    /// Where a logo is looked at from: outside, from in front and above, behind, or the inner faces of end plates.
    enum View { case side, top, back, inner }
    struct Sticker {
        var mark: Mark, view: View
        /// Centre on the car, metres: along and up for the sides, along and across for the top, up and across for the back.
        var at: V2, width: Float
        var color: V3 = V3(1, 1, 1)
        /// Degrees, anticlockwise as read from the left side of the car.
        var turn: Float = 0
        /// How deep the sheet may land: metres from the middle plane for the sides, height for the top, along the car for the back.
        var from: Float = 0, to: Float = 3
        var sides: [Float] = [1, -1]
    }
    /// Colour of a point, nil to keep what the author painted there.
    var paint: (_ p: V3, _ n: V3, _ wing: Bool) -> V3?
    var stickers: [Sticker] = []
    /// Colour of a wheel cover by distance from its middle, in shares of its radius, and angle in turns.
    var wheel: ((_ r: Float, _ turn: Float) -> V3?)?
    var tyre: V3?
}

/// A one-colour or full-colour logo.
final class Mark {
    let width: Int, height: Int
    /// RGBA, straight alpha; `tintable` marks carry only the shape.
    let pixels: [Float], tintable: Bool
    var aspect: Float { return Float(self.width) / Float(self.height) }

    init(width: Int, height: Int, pixels: [Float], tintable: Bool) { self.width = width; self.height = height; self.pixels = pixels; self.tintable = tintable }

    /// `light` takes what is bright, `grey` what has no hue, `red` what is mostly red, on a coloured or black base.
    enum Key { case alpha, light, grey, red, full }

    /// Cuts a logo out of a model's picture. `rect` is in pixels of a 4096 one from its top left corner;
    /// `turns` quarter turns clockwise make it upright. Edges are redrawn sharp at four times the size.
    convenience init(_ image: CGImage, _ rect: CGRect, turns: Int = 0, mirrored: Bool = false, key: Key, scale: CGFloat = 4) {
        let k = CGFloat(image.width) / 4096, cut = image.cropping(to: CGRect(x: rect.minX * k, y: rect.minY * k, width: rect.width * k, height: rect.height * k).integral)!
        let odd = turns % 2 != 0, w = Int(CGFloat(odd ? cut.height : cut.width) * scale), h = Int(CGFloat(odd ? cut.width : cut.height) * scale)
        let c = Mark.canvas(w, h)
        c.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2)
        if mirrored { c.scaleBy(x: -1, y: 1) }
        c.rotate(by: -CGFloat(turns) * .pi / 2)
        let size = CGSize(width: CGFloat(cut.width) * scale, height: CGFloat(cut.height) * scale)
        c.draw(cut, in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
        var pixels = Mark.read(c, w, h), tintable = true
        var shape = [Float](repeating: 0, count: w * h)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let rgb = V3(pixels[i], pixels[i + 1], pixels[i + 2])
            var a = pixels[i + 3]
            switch key {
            case .alpha: break
            case .light: a = rgb.max()
            case .grey: a = rgb.min() / (rgb.max() + 0.06)
            case .red: a = rgb.x / (rgb.max() + 0.06)
            case .full: tintable = false
            }
            shape[i / 4] = a
        }
        shape = Mark.soft(shape, w, h, Int(scale * 0.8))
        switch key { case .light, .grey, .red: shape = Mark.level(shape, w, h); default: break }
        for i in 0 ..< w * h { pixels[i * 4 + 3] = simd_smoothstep(0.34, 0.66, shape[i]) }
        self.init(width: w, height: h, pixels: pixels, tintable: tintable)
    }

    convenience init(svg: String, only: ((V3) -> Bool)? = nil, size: Int = 1600, full: Bool = false) {
        let image = NSImage(data: Data(svg.utf8))!, w = size, h = max(1, Int(CGFloat(size) * image.size.height / image.size.width)), c = Mark.canvas(w, h)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
        self.init(width: w, height: h, pixels: Mark.read(c, w, h), tintable: !full)
    }

    convenience init(_ text: String, font: String, tracking: CGFloat = 0, slant: CGFloat = 0, stretch: CGFloat = 1) {
        let f = CTFontCreateWithName(font as CFString, 300, nil)
        precondition((CTFontCopyPostScriptName(f) as String).lowercased() == font.lowercased(), "no font \(font)")
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: f, .kern: tracking * 300, .foregroundColor: NSColor.black]))
        let b = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds), lean = tan(slant * .pi / 180) * b.height
        let w = Int((b.width * stretch + abs(lean)) + 12), h = Int(b.height + 12), c = Mark.canvas(w, h)
        c.concatenate(CGAffineTransform(a: stretch, b: 0, c: tan(slant * .pi / 180), d: 1, tx: 6 - b.minX * stretch - tan(slant * .pi / 180) * b.minY, ty: 6 - b.minY))
        c.textPosition = .zero
        CTLineDraw(line, c)
        self.init(width: w, height: h, pixels: Mark.read(c, w, h), tintable: true)
    }

    /// Straightens a logo out of a photo: `quad` lists its corners clockwise from the top left one, in pixels
    /// of a 2400 wide picture. Only the inks are kept, whatever the light on the paper was.
    convenience init(_ photo: Photo, _ quad: [V2], paper: Int, inks: [Int], cut: Float = 0.5) {
        let k = Float(photo.width) / 2400, q = quad.map { $0 * k }
        let w = Int(max(length(q[1] - q[0]), length(q[2] - q[3])) * 4), h = Int(max(length(q[3] - q[0]), length(q[2] - q[1])) * 4)
        // The projective map from the unit square.
        let d1 = q[1] - q[2], d2 = q[3] - q[2], s = q[0] - q[1] + q[2] - q[3], det = d1.x * d2.y - d2.x * d1.y
        let g = (s.x * d2.y - d2.x * s.y) / det, i = (d1.x * s.y - s.x * d1.y) / det
        let a = q[1] - q[0] + q[1] * g, b = q[3] - q[0] + q[3] * i, base = rgb(paper), colors = inks.map(rgb)
        var pixels = [Float](repeating: 0, count: w * h * 4), shape = [Float](repeating: 0, count: w * h)
        for y in 0 ..< h { for x in 0 ..< w {
            let u = (Float(x) + 0.5) / Float(w), v = (Float(y) + 0.5) / Float(h), p = (a * u + b * v + q[0]) / (g * u + i * v + 1), c = photo.color(p)
            var best: (miss: Float, t: Float, ink: V3) = (9, 0, base)
            for ink in colors {
                let line = ink - base, t = dot(c - base, line) / dot(line, line), miss = length(c - base - line * min(max(t, 0), 1.2))
                if miss < best.miss { best = (miss, t, ink) }
            }
            let o = (y * w + x) * 4
            pixels[o] = best.ink.x; pixels[o + 1] = best.ink.y; pixels[o + 2] = best.ink.z
            shape[o / 4] = min(max(best.t, 0), 1.2)
        } }
        shape = Mark.level(Mark.soft(shape, w, h, 1), w, h)
        for i in 0 ..< w * h { pixels[i * 4 + 3] = simd_smoothstep(cut - 0.14, cut + 0.14, shape[i]) }
        self.init(width: w, height: h, pixels: pixels, tintable: inks.count == 1)
    }

    /// Several logos in one, each placed by its left bottom corner and width, in any one unit.
    convenience init(_ parts: [(mark: Mark, x: Float, y: Float, width: Float, color: Int?)], density: Float = 1200) {
        let right = parts.map { $0.x + $0.width }.max()!, top = parts.map { $0.y + $0.width / $0.mark.aspect }.max()!, k = density / right, w = Int(density), h = Int(top * k)
        var pixels = [Float](repeating: 0, count: w * h * 4)
        for part in parts {
            let pw = part.width, ph = part.width / part.mark.aspect
            for y in 0 ..< h { for x in 0 ..< w {
                let u = (Float(x) / k - part.x) / pw, v = 1 - (top - Float(y) / k - part.y) / ph
                if u < 0 || v < 0 || u > 1 || v > 1 { continue }
                let c = part.mark.sample(u, v), o = (y * w + x) * 4
                if c.w <= 0 { continue }
                // Later parts lie over earlier ones.
                let ink = part.color.map(rgb) ?? V3(c.x, c.y, c.z), under = pixels[o + 3], alpha = c.w + under * (1 - c.w)
                for k in 0 ..< 3 { pixels[o + k] = (ink[k] * c.w + pixels[o + k] * under * (1 - c.w)) / alpha }
                pixels[o + 3] = alpha
            } }
        }
        self.init(width: w, height: h, pixels: pixels, tintable: parts.allSatisfy { $0.color == nil && $0.mark.tintable })
    }

    private static func soft(_ a: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
        guard r > 0 else { return a }
        var from = a, to = a
        for _ in 0 ..< 2 {
            for y in 0 ..< h { for x in 0 ..< w { var s: Float = 0; for d in -r ... r { s += from[y * w + min(max(x + d, 0), w - 1)] }; to[y * w + x] = s / Float(2 * r + 1) } }
            for y in 0 ..< h { for x in 0 ..< w { var s: Float = 0; for d in -r ... r { s += to[min(max(y + d, 0), h - 1) * w + x] }; from[y * w + x] = s / Float(2 * r + 1) } }
        }
        return from
    }

    /// Stretches the contrast by neighbourhood, so that a shadow across a logo does not eat a part of it.
    private static func level(_ a: [Float], _ w: Int, _ h: Int) -> [Float] {
        let cell = max(6, h / 8), gw = (w + cell - 1) / cell, gh = (h + cell - 1) / cell, reach = 4
        var lo = [Float](repeating: 9, count: gw * gh), hi = [Float](repeating: -9, count: gw * gh)
        for y in 0 ..< h { for x in 0 ..< w { let g = y / cell * gw + x / cell; lo[g] = min(lo[g], a[y * w + x]); hi[g] = max(hi[g], a[y * w + x]) } }
        let sorted = a.sorted(), contrast = sorted[sorted.count * 97 / 100] - sorted[sorted.count * 5 / 100]
        var low = lo, high = hi
        for j in 0 ..< gh { for i in 0 ..< gw {
            for y in max(0, j - reach) ... min(gh - 1, j + reach) { for x in max(0, i - reach) ... min(gw - 1, i + reach) { low[j * gw + i] = min(low[j * gw + i], lo[y * gw + x]); high[j * gw + i] = max(high[j * gw + i], hi[y * gw + x]) } }
        } }
        func at(_ g: [Float], _ x: Int, _ y: Int) -> Float {
            let fx = min(max(Float(x) / Float(cell) - 0.5, 0), Float(gw - 1)), fy = min(max(Float(y) / Float(cell) - 0.5, 0), Float(gh - 1)), i = Int(fx), j = Int(fy), i1 = min(i + 1, gw - 1), j1 = min(j + 1, gh - 1), u = fx - Float(i), v = fy - Float(j)
            return (g[j * gw + i] * (1 - u) + g[j * gw + i1] * u) * (1 - v) + (g[j1 * gw + i] * (1 - u) + g[j1 * gw + i1] * u) * v
        }
        var out = a
        for y in 0 ..< h { for x in 0 ..< w { let l = at(low, x, y), t = at(high, x, y); out[y * w + x] = t - l < contrast * 0.3 ? 0 : (a[y * w + x] - l) / (t - l) } }
        return out
    }

    /// Removes what is not a part of the logo; boxes are left, top, right, bottom in shares of its size.
    func erasing(_ boxes: [(Float, Float, Float, Float)]) -> Mark {
        var out = self.pixels
        for b in boxes { for y in Int(b.1 * Float(self.height)) ..< Int(b.3 * Float(self.height)) { for x in Int(b.0 * Float(self.width)) ..< Int(b.2 * Float(self.width)) { out[(y * self.width + x) * 4 + 3] = 0 } } }
        return Mark(width: self.width, height: self.height, pixels: out, tintable: self.tintable).trimmed
    }

    /// The part that has ink.
    lazy var trimmed: Mark = {
        var lo = (self.width, self.height), hi = (0, 0)
        for y in 0 ..< self.height { for x in 0 ..< self.width where self.pixels[(y * self.width + x) * 4 + 3] > 0.5 { lo = (min(lo.0, x), min(lo.1, y)); hi = (max(hi.0, x), max(hi.1, y)) } }
        guard hi.0 > lo.0, hi.1 > lo.1 else { return self }
        lo = (max(0, lo.0 - 2), max(0, lo.1 - 2)); hi = (min(self.width - 1, hi.0 + 2), min(self.height - 1, hi.1 + 2))
        let w = hi.0 - lo.0 + 1, h = hi.1 - lo.1 + 1
        var out = [Float](); out.reserveCapacity(w * h * 4)
        for y in lo.1 ... hi.1 { let o = (y * self.width + lo.0) * 4; out += self.pixels[o ..< o + w * 4] }
        return Mark(width: w, height: h, pixels: out, tintable: self.tintable)
    }()

    /// The shape made fatter by `radius` of its height, for outlines.
    func grown(_ radius: Float) -> Mark {
        let r = Int(radius * Float(self.height)), w = self.width + r * 2, h = self.height + r * 2
        // Two passes of a distance transform are enough for an outline.
        var far = [Float](repeating: 1e6, count: w * h)
        for y in 0 ..< self.height { for x in 0 ..< self.width where self.pixels[(y * self.width + x) * 4 + 3] > 0.5 { far[(y + r) * w + x + r] = 0 } }
        let near: [(Int, Int, Float)] = [(-1, 0, 1), (0, -1, 1), (-1, -1, 1.4142), (1, -1, 1.4142), (-2, -1, 2.236), (-1, -2, 2.236), (1, -2, 2.236), (2, -1, 2.236)]
        for back in [false, true] {
            for j in 0 ..< h { for i in 0 ..< w {
                let x = back ? w - 1 - i : i, y = back ? h - 1 - j : j
                for (dx, dy, d) in near {
                    let nx = back ? x - dx : x + dx, ny = back ? y - dy : y + dy
                    if nx >= 0, ny >= 0, nx < w, ny < h { far[y * w + x] = min(far[y * w + x], far[ny * w + nx] + d) }
                }
            } }
        }
        var out = [Float](repeating: 0, count: w * h * 4)
        for k in 0 ..< w * h { out[k * 4 + 3] = simd_clamp(Float(r) - far[k] + 0.5, 0, 1) }
        return Mark(width: w, height: h, pixels: out, tintable: true)
    }

    func picture(_ ink: V3) -> CGImage {
        let c = Mark.canvas(self.width, self.height), raw = c.data!.assumingMemoryBound(to: UInt8.self)
        for i in 0 ..< self.width * self.height {
            let a = self.pixels[i * 4 + 3], color = self.tintable ? ink : V3(self.pixels[i * 4], self.pixels[i * 4 + 1], self.pixels[i * 4 + 2])
            for k in 0 ..< 3 { raw[i * 4 + k] = UInt8(simd_clamp(color[k] * a, 0, 1) * 255) }
            raw[i * 4 + 3] = UInt8(a * 255)
        }
        return c.makeImage()!
    }

    private static func canvas(_ w: Int, _ h: Int) -> CGContext {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.interpolationQuality = .high
        return c
    }
    private static func read(_ c: CGContext, _ w: Int, _ h: Int) -> [Float] {
        let raw = c.data!.assumingMemoryBound(to: UInt8.self)
        var out = [Float](repeating: 0, count: w * h * 4)
        for i in 0 ..< w * h { let a = Float(raw[i * 4 + 3]) / 255; out[i * 4 + 3] = a; for k in 0 ..< 3 { out[i * 4 + k] = a > 0 ? min(1, Float(raw[i * 4 + k]) / 255 / a) : 0 } }
        return out
    }

    /// Bilinear; u to the right and v down, both 0...1.
    func sample(_ u: Float, _ v: Float) -> SIMD4<Float> {
        let x = u * Float(self.width) - 0.5, y = v * Float(self.height) - 0.5, x0 = Int(x.rounded(.down)), y0 = Int(y.rounded(.down)), fx = x - Float(x0), fy = y - Float(y0)
        func at(_ i: Int, _ j: Int) -> SIMD4<Float> {
            guard i >= 0, j >= 0, i < self.width, j < self.height else { return .zero }
            let k = (j * self.width + i) * 4
            return SIMD4(self.pixels[k], self.pixels[k + 1], self.pixels[k + 2], self.pixels[k + 3])
        }
        let top = at(x0, y0) * (1 - fx) + at(x0 + 1, y0) * fx, low = at(x0, y0 + 1) * (1 - fx) + at(x0 + 1, y0 + 1) * fx
        return top * (1 - fy) + low * fy
    }
}

final class Photo {
    let width: Int, height: Int
    private let raw: [UInt8]
    init(_ image: CGImage) {
        self.width = image.width; self.height = image.height
        let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        self.raw = Array(UnsafeBufferPointer(start: c.data!.assumingMemoryBound(to: UInt8.self), count: image.width * image.height * 4))
    }
    /// Smooth sample: a cubic keeps edges cleaner than a straight line.
    func color(_ p: V2) -> V3 {
        let x = p.x - 0.5, y = p.y - 0.5, x0 = Int(x.rounded(.down)), y0 = Int(y.rounded(.down)), fx = x - Float(x0), fy = y - Float(y0)
        func weights(_ t: Float) -> [Float] { return [((-0.5 * t + 1) * t - 0.5) * t, (1.5 * t - 2.5) * t * t + 1, ((-1.5 * t + 2) * t + 0.5) * t, (0.5 * t - 0.5) * t * t] }
        let wx = weights(fx), wy = weights(fy)
        var out = V3.zero
        for j in 0 ..< 4 { for i in 0 ..< 4 {
            let o = (min(max(y0 + j - 1, 0), self.height - 1) * self.width + min(max(x0 + i - 1, 0), self.width - 1)) * 4
            out += V3(Float(self.raw[o]), Float(self.raw[o + 1]), Float(self.raw[o + 2])) / 255 * wx[i] * wy[j]
        } }
        return out
    }
}

enum Repaint {
    /// Bakes a livery into a picture for `mesh`, which must use its picture without overlaps.
    static func bake(_ mesh: Mesh, over original: CGImage, _ livery: Livery, wing: Bool, size: Int = 4096) -> CGImage {
        let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.interpolationQuality = .high
        c.draw(original, in: CGRect(x: 0, y: 0, width: size, height: size))
        let pixels = UncheckedPointer(c.data!.assumingMemoryBound(to: UInt8.self)), count = mesh.indices.count / 3
        // Bands of rows are painted in parallel; a triangle also covers a two-texel rim against seams.
        let bands = 64, rows = size / bands
        DispatchQueue.concurrentPerform(iterations: bands) { band in
            let first = band * rows, last = first + rows - 1
            var covered = [Float](repeating: 1e9, count: rows * size)
            for t in 0 ..< count {
                let v = (0 ..< 3).map { mesh.vertices[Int(mesh.indices[t * 3 + $0])] }
                let q = v.map { V2(($0.uv.x - $0.uv.x.rounded(.down)) * Float(size), ($0.uv.y - $0.uv.y.rounded(.down)) * Float(size)) }
                let lo = simd_min(q[0], simd_min(q[1], q[2])), hi = simd_max(q[0], simd_max(q[1], q[2]))
                if Int(hi.y) + 3 < first || Int(lo.y) - 3 > last || hi.x - lo.x > Float(size) / 2 || hi.y - lo.y > Float(size) / 2 { continue }
                let d = (q[1] - q[0]), e = (q[2] - q[0]), det = d.x * e.y - d.y * e.x
                if abs(det) < 1e-6 { continue }
                for y in max(first, Int(lo.y) - 2) ... max(max(first, Int(lo.y) - 2), min(last, Int(hi.y) + 2)) where y >= first && y <= last {
                    for x in max(0, Int(lo.x) - 2) ... min(size - 1, max(0, Int(hi.x) + 2)) {
                        let s = V2(Float(x) + 0.5, Float(y) + 0.5) - q[0]
                        var b = (s.x * e.y - s.y * e.x) / det, g = (d.x * s.y - d.y * s.x) / det
                        // Distance outside the triangle, in texels, by clamping to it.
                        let outside = max(0, max(-b, max(-g, b + g - 1)))
                        if outside > 0 {
                            b = max(0, b); g = max(0, g)
                            if b + g > 1 { let k = b + g; b /= k; g /= k }
                            let near = q[0] + d * b + e * g, far = length(near - V2(Float(x) + 0.5, Float(y) + 0.5))
                            if far > 2 || far >= covered[(y - first) * size + x] { continue }
                            covered[(y - first) * size + x] = far
                        } else { covered[(y - first) * size + x] = 0 }
                        let p = v[0].p * (1 - b - g) + v[1].p * b + v[2].p * g, n = normalize(v[0].n * (1 - b - g) + v[1].n * b + v[2].n * g)
                        guard let color = livery.paint(p, n, wing) else { continue }
                        for k in 0 ..< 3 { pixels.p[(y * size + x) * 4 + k] = UInt8(min(max(color[k], 0), 1) * 255) }
                    }
                }
            }
        }
        return c.makeImage()!
    }

    /// Wheel covers and tyre markings; both models share the layout of these pictures.
    static func wheels(_ image: CGImage, _ livery: Livery) -> CGImage {
        return self.edit(image, 2048) { uv, old in
            let d = uv - V2(0.2875, 0.320), r = length(d) / 0.247
            if r > 1.14 { return nil }
            // The author's lettering goes, the hub and the shading stay.
            let clean = r < 0.24 ? nil : r > 0.99 ? rgb(0x0d0e10) : rgb(0x1b1f22) as V3?
            var turn = atan2(d.x, -d.y) / (2 * .pi); if turn < 0 { turn += 1 }
            return livery.wheel?(r, turn) ?? clean
        }
    }
    static func tyres(_ image: CGImage, _ ink: V3) -> CGImage {
        return self.edit(image, 2048) { _, old in
            let yellow = min(old.x, old.y) - old.z
            return yellow > 0.12 ? simd_mix(rgb(0x131314), ink, V3(repeating: min(1, yellow / 0.62))) : nil
        }
    }
    private static func edit(_ image: CGImage, _ size: Int, _ change: @escaping (V2, V3) -> V3?) -> CGImage {
        let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.interpolationQuality = .high
        c.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        let pixels = UncheckedPointer(c.data!.assumingMemoryBound(to: UInt8.self))
        DispatchQueue.concurrentPerform(iterations: size) { y in for x in 0 ..< size {
            let o = (y * size + x) * 4, old = V3(Float(pixels.p[o]), Float(pixels.p[o + 1]), Float(pixels.p[o + 2])) / 255
            guard let color = change(V2(Float(x) + 0.5, Float(y) + 0.5) / Float(size), old) else { continue }
            for k in 0 ..< 3 { pixels.p[o + k] = UInt8(simd_clamp(color[k], 0, 1) * 255) }
        } }
        return c.makeImage()!
    }

    /// Cuts the logos out of one sheet and lays them on the car. The sheet is at most 4096 pixels wide and high.
    static func stick(_ stickers: [Livery.Sticker], on tracer: Tracer) -> (mesh: Mesh, sheet: CGImage) {
        struct Slot { var mark: Mark, color: V3, width: Int, height: Int, x = 0, y = 0 }
        var slots: [Slot] = [], slotOf: [Int] = []
        for s in stickers {
            if let i = slots.firstIndex(where: { $0.mark === s.mark && ($0.color == s.color || !s.mark.tintable) }) { slotOf.append(i); let w = self.pixels(s); if w > slots[i].width { slots[i].width = w; slots[i].height = Int(Float(w) / s.mark.aspect) + 1 }; continue }
            let w = self.pixels(s)
            slotOf.append(slots.count); slots.append(Slot(mark: s.mark, color: s.color, width: w, height: Int(Float(w) / s.mark.aspect) + 1))
        }
        // Shelves, tallest first; an 8 pixel margin keeps smaller copies of the picture from mixing neighbours.
        let size = 4096, gap = 8
        var x = gap, y = gap, row = 0
        for i in slots.indices.sorted(by: { slots[$0].height > slots[$1].height }) {
            if x + slots[i].width + gap > size { x = gap; y += row + gap; row = 0 }
            slots[i].x = x; slots[i].y = y; x += slots[i].width + gap; row = max(row, slots[i].height)
        }
        let height = [1024, 2048, 4096].first { $0 >= y + row + gap }!
        let c = CGContext(data: nil, width: size, height: height, bitsPerComponent: 8, bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.interpolationQuality = .high
        for s in slots { c.draw(s.mark.picture(s.color), in: CGRect(x: s.x, y: height - s.y - s.height, width: s.width, height: s.height)) }

        var mesh = Mesh()
        let stack = Tracer.Stack.allocate(capacity: 64)
        defer { stack.deallocate() }
        for (index, s) in stickers.enumerated() {
            let slot = slots[slotOf[index]], tall = s.width / s.mark.aspect, cell: Float = 0.008
            let nx = max(2, Int(s.width / cell)), ny = max(2, Int(tall / cell))
            for side in s.view == .side || s.view == .inner ? s.sides : [1] {
                let turn = s.turn * side * .pi / 180
                var ids = [Int32](repeating: -1, count: (nx + 1) * (ny + 1)), depths = [Float](repeating: 0, count: (nx + 1) * (ny + 1)), landed = 0
                for j in 0 ... ny { for i in 0 ... nx {
                    let a = (Float(i) / Float(nx) - 0.5) * s.width, b = (0.5 - Float(j) / Float(ny)) * tall, u = a * cos(turn) - b * sin(turn), v = a * sin(turn) + b * cos(turn)
                    let o: V3, d: V3, start: Float
                    switch s.view {
                    case .side: start = s.to; o = V3(s.at.x + u * side, s.at.y + v, side * start); d = V3(0, 0, -side)
                    // An inner face is read from the other side of the car.
                    case .inner: start = s.from; o = V3(s.at.x - u * side, s.at.y + v, side * start); d = V3(0, 0, side)
                    case .top: start = s.to; o = V3(s.at.x + v, start, s.at.y + u); d = V3(0, -1, 0)
                    case .back: start = s.to; o = V3(start, s.at.x + v, s.at.y - u); d = V3(-1, 0, 0)
                    }
                    // The body is made of two halves; a ray right between them would fall through.
                    let seam: [Float] = s.view == .top && abs(o.z) < 0.012 ? [-0.006, 0, 0.006] : [0]
                    guard let far = seam.compactMap({ tracer.hit(o + V3(0, 0, $0), d, 3, stack) }).min() else { continue }
                    let deep = s.view == .inner ? start + far : start - far
                    if deep < s.from || deep > s.to { continue }
                    ids[j * (nx + 1) + i] = Int32(mesh.vertices.count); depths[j * (nx + 1) + i] = far; landed += 1
                    let uv = V2((Float(slot.x) + Float(i) / Float(nx) * Float(slot.width)) / Float(size), (Float(slot.y) + Float(j) / Float(ny) * Float(slot.height)) / Float(height))
                    mesh.vertices.append(Vertex(p: o + d * (far - 0.0018), n: -d, uv: uv, ao: 0.92))
                } }
                if landed < ids.count * 9 / 10 { print("  sticker", index, "at", s.at, "side", side, "covers", landed * 100 / ids.count, "%") }
                let first = mesh.indices.count
                for j in 0 ..< ny { for i in 0 ..< nx {
                    let q = [j * (nx + 1) + i, j * (nx + 1) + i + 1, (j + 1) * (nx + 1) + i + 1, (j + 1) * (nx + 1) + i], z = q.map { depths[$0] }
                    guard q.allSatisfy({ ids[$0] >= 0 }), z.max()! - z.min()! < 0.045 else { continue }
                    let k = q.map { UInt32(ids[$0]) }, n = cross(mesh.vertices[Int(k[1])].p - mesh.vertices[Int(k[0])].p, mesh.vertices[Int(k[3])].p - mesh.vertices[Int(k[0])].p)
                    mesh.indices += dot(n, mesh.vertices[Int(k[0])].n) > 0 ? [k[0], k[1], k[2], k[0], k[2], k[3]] : [k[0], k[2], k[1], k[0], k[3], k[2]]
                } }
                // Normals follow the body, so that the logos catch the same light as the paint.
                var sums: [UInt32: V3] = [:]
                for t in stride(from: first, to: mesh.indices.count, by: 3) {
                    let k = [mesh.indices[t], mesh.indices[t + 1], mesh.indices[t + 2]], n = cross(mesh.vertices[Int(k[1])].p - mesh.vertices[Int(k[0])].p, mesh.vertices[Int(k[2])].p - mesh.vertices[Int(k[0])].p)
                    for i in k { sums[i, default: .zero] += n }
                }
                for (i, n) in sums where length(n) > 0 { mesh.vertices[Int(i)].n = normalize(n) }
            }
        }
        return (mesh, c.makeImage()!)
    }
    private static func pixels(_ s: Livery.Sticker) -> Int { return min(Int(s.width * 2400), 1900, max(s.mark.width, 256)) }
}
