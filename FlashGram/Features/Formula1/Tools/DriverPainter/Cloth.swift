import AppKit
import simd

/// The five pictures the figures are made from.
enum Stance: String, CaseIterable {
    case touch = "Model", fist = "Teal", folded = "Navy", standing = "Papaya", gloves = "Scarlet"

    var pose: Pose {
        switch self { case .touch: return .touch; case .fist: return .fist; case .folded: return .folded; case .standing: return .standing; case .gloves: return .gloves }
    }

    /// What is printed on the picture's own suit: x0, y0, x1, y1.
    var prints: [SIMD4<Float>] {
        switch self {
        case .touch: return []
        case .gloves: return [SIMD4(288, 502, 354, 546), SIMD4(336, 543, 440, 647), SIMD4(350, 650, 452, 748), SIMD4(583, 508, 640, 550), SIMD4(546, 544, 623, 645), SIMD4(522, 660, 676, 714), SIMD4(98, 580, 180, 680), SIMD4(100, 681, 168, 730), SIMD4(824, 632, 876, 702), SIMD4(836, 703, 886, 742)]
        case .standing: return [SIMD4(333, 467, 436, 521), SIMD4(328, 530, 433, 583), SIMD4(341, 597, 618, 657), SIMD4(522, 467, 660, 510), SIMD4(519, 521, 644, 575)]
        case .folded: return [SIMD4(308, 602, 460, 655), SIMD4(554, 614, 663, 670), SIMD4(370, 665, 652, 724), SIMD4(418, 725, 636, 842), SIMD4(68, 656, 216, 738), SIMD4(90, 739, 232, 800), SIMD4(762, 697, 842, 738), SIMD4(772, 740, 868, 792), SIMD4(122, 533, 236, 580), SIMD4(676, 602, 748, 643)]
        case .fist: return [SIMD4(602, 565, 746, 664), SIMD4(608, 669, 742, 721), SIMD4(594, 723, 758, 771), SIMD4(392, 802, 730, 865), SIMD4(80, 605, 178, 702), SIMD4(74, 703, 180, 753), SIMD4(64, 754, 190, 793), SIMD4(842, 652, 928, 752), SIMD4(848, 756, 932, 803), SIMD4(828, 804, 945, 845)]
        }
    }

    /// The badges of the standing figure hang a little crooked: how far the right side is above the left one.
    func tilt(_ print: SIMD4<Float>) -> Float { return self == .standing ? (print.z - print.x) * 0.029 : 0 }
}

/// Colours of a suit: the body, the panels and the piping.
struct Cloth { let body: RGB, panel: RGB, piping: RGB; var glove: RGB? = nil }

enum Tailor {
    /// A picture 1100 pixels high, times the figure's scale, and a little crisper.
    static func picture(_ name: String, from folder: URL) -> Pixels {
        let url = folder.appendingPathComponent("Formula1Driver\(name).png")
        let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(url as CFURL, nil)!, 0, nil)!
        // The plain figure ends above its picture's edge.
        let z: CGFloat = image.height == 1100 ? 1 : 1100 / 985, k = CGFloat(Figure.k), w = Int(CGFloat(image.width) * z * k), h = Int(1100 * k)
        let dh = CGFloat(image.height) * z * k
        let p = Print.canvas(w, h) { c in c.interpolationQuality = .high; c.draw(image, in: CGRect(x: 0, y: CGFloat(h) - dh, width: CGFloat(w), height: dh)) }
        let soft = Figure.blur(p.px, w, h, 2)
        for i in p.px.indices { let c = p.px[i], v = c + (c - soft[i]) * 0.55; p.px[i] = SIMD4(simd_clamp(V3(v.x, v.y, v.z), V3(0, 0, 0), V3(repeating: c.w)), c.w) }
        return p
    }
    /// The stance's picture without anything printed on it.
    static func plain(_ stance: Stance, from folder: URL) -> Pixels {
        let p = picture(stance.rawValue, from: folder)
        heal(p, stance)
        return p
    }

    /// Whether a pixel is bare cloth of the stance's own suit.
    private static func bare(_ c: SIMD4<Float>, _ stance: Stance) -> Bool {
        guard c.w > 0.98 else { return false }
        let v = max(c.x, c.y, c.z), low = min(c.x, c.y, c.z), sat = v > 0 ? (v - low) / v : 0
        switch stance {
        case .touch: return true
        case .gloves: return sat > 0.62 && v > 0.16 && c.x > c.y * 2.4
        case .standing: return sat > 0.62 && v > 0.30 && c.x > c.z * 2 && c.y < c.x * 0.75
        case .folded: return v < 0.36 && c.x < c.z * 1.05
        case .fist: return v < 0.30 && sat < 0.42
        }
    }

    /// Fills whatever in the rectangles is not cloth. The light and the folds come from all the cloth around at once,
    /// so nothing can show where a rectangle ended; the weave comes from cloth elsewhere on the suit.
    private static func heal(_ p: Pixels, _ stance: Stance) {
        let k = Figure.k, w = p.w, h = p.h, grow = stance == .standing ? 4 : 7, n = w * h
        let cloth = p.px.map { bare($0, stance) }
        var hole = [Bool](repeating: false, count: n), boxes = [(Int, Int, Int, Int)]()
        for r in stance.prints {
            let x0 = Int(r.x * k), y0 = Int(r.y * k), x1 = min(w - 1, Int(r.z * k)), y1 = min(h - 1, Int(r.w * k))
            boxes.append((max(1, x0 - grow), max(1, y0 - grow), min(w - 2, x1 + grow), min(h - 2, y1 + grow)))
            let tilt = stance.tilt(r) * k
            for y in y0 ... y1 { for x in x0 ... x1 where (stance == .standing || !cloth[y * w + x]) && p.px[y * w + x].w > 0.98 {
                // Above and below a crooked badge there is cloth to keep.
                let slope = tilt * (Float(x - x0) / Float(x1 - x0))
                if Float(y - y0) < tilt - slope || Float(y1 - y) < slope { continue }
                for dy in -grow ... grow { for dx in -grow ... grow where dx * dx + dy * dy <= grow * grow {
                    let a = x + dx, b = y + dy
                    if a >= 0, b >= 0, a < w, b < h { hole[b * w + a] = true }
                } }
            } }
        }
        // Cloth to go by: away from the holes and from anything that is not cloth.
        let whole = Figure.blur((0 ..< n).map { SIMD4(cloth[$0] && !hole[$0] ? 1 : 0, 0, 0, 0) }, w, h, 3).map { $0.x > 0.97 }
        let seen = Figure.blur((0 ..< n).map { whole[$0] ? SIMD4(p.px[$0].x, p.px[$0].y, p.px[$0].z, 1) : .zero }, w, h, 9)
        // The light, on a grid of cells, spread from the known ones into the others.
        let cell = 6, cw = w / cell + 1, ch = h / cell + 1
        var light = [V3](repeating: V3(repeating: 0.4), count: cw * ch), known = [Bool](repeating: false, count: cw * ch), mean = V3.zero, count: Float = 0
        for y in 0 ..< ch { for x in 0 ..< cw {
            let i = min(h - 1, y * cell) * w + min(w - 1, x * cell)
            if seen[i].w > 0.35 { let c = V3(seen[i].x, seen[i].y, seen[i].z) / seen[i].w; light[y * cw + x] = c; known[y * cw + x] = true; mean += c; count += 1 }
        } }
        mean /= max(1, count)
        for i in light.indices where !known[i] { light[i] = mean }
        for _ in 0 ..< 900 { for parity in 0 ... 1 { for y in 1 ..< ch - 1 { var x = 1 + (y + parity) % 2; while x < cw - 1 {
            let i = y * cw + x
            if !known[i] { light[i] += ((light[i - 1] + light[i + 1] + light[i - cw] + light[i + cw]) / 4 - light[i]) * 1.9 }
            x += 2
        } } } }
        func lit(_ x: Int, _ y: Int) -> V3 {
            let u = Float(x) / Float(cell), v = Float(y) / Float(cell), a = min(cw - 2, Int(u)), b = min(ch - 2, Int(v)), s = u - Float(a), t = v - Float(b), i = b * cw + a
            let top = light[i] * (1 - s) + light[i + 1] * s, low = light[i + cw] * (1 - s) + light[i + cw + 1] * s
            return top * (1 - t) + low * t
        }
        // The weave: what cloth has beyond its light. Broad folds stay out of it, or they would end at the hole's edge.
        let near = Figure.blur((0 ..< n).map { whole[$0] ? SIMD4(p.px[$0].x, p.px[$0].y, p.px[$0].z, 1) : .zero }, w, h, 5)
        func weave(_ i: Int) -> SIMD4<Float> {
            guard whole[i], near[i].w > 0.5 else { return .zero }
            let c = p.px[i], b = near[i] / near[i].w; return SIMD4(c.x - b.x, c.y - b.y, c.z - b.z, 1)
        }
        let edge = Figure.blur(hole.map { SIMD4($0 ? 1 : 0, 0, 0, 0) }, w, h, 4)
        var out = p.px
        for (x0, y0, x1, y1) in boxes {
            var best = (Int.max, 0, 0)
            for dy in stride(from: -420, through: 420, by: 7) { for dx in stride(from: -420, through: 420, by: 7) {
                guard x0 + dx > 1, x1 + dx < w - 1, y0 + dy > 1, y1 + dy < h - 1 else { continue }
                var bad = 0
                for y in stride(from: y0, through: y1, by: 5) { for x in stride(from: x0, through: x1, by: 5) where !whole[(y + dy) * w + x + dx] { bad += 1 } }
                if bad < best.0 { best = (bad, dx, dy) }
            } }
            for y in y0 ... y1 { for x in x0 ... x1 {
                let i = y * w + x, f = step(0.12, 0.72, edge[i].x), a = p.px[i].w
                guard f > 0, a > 0.98 else { continue }
                let grain = best.0 < Int.max ? weave((y + best.2) * w + x + best.1) : .zero, c = lit(x, y) + V3(grain.x, grain.y, grain.z)
                let mixed = V3(p.px[i].x, p.px[i].y, p.px[i].z) * (1 - f) + simd_clamp(c, V3(0, 0, 0), V3(1, 1, 1)) * f
                out[i] = SIMD4(mixed * a, a)
            } }
        }
        p.px = out
    }

    /// The same cut in other colours.
    static func dye(_ p: Pixels, _ stance: Stance, _ cloth: Cloth) -> Pixels {
        var px = p.px
        let body = cloth.body.v, panel = cloth.panel.v, piping = cloth.piping.v
        func shaded(_ c: V3, _ s: Float) -> V3 {
            // Pale cloth keeps less of the folds' depth, and shines less.
            let pale = simd_dot(c, V3(0.3, 0.59, 0.11)), t = powf(max(0, s), mix(1.0, 0.72, pale)), over = max(0, t - 1)
            return simd_min(c * min(t, 1) + V3(repeating: over * mix(0.35, 0.12, pale)), V3(1, 1, 1))
        }
        for i in px.indices where px[i].w > 0.004 {
            let a = px[i].w, c = V3(px[i].x, px[i].y, px[i].z) / a, v = c.max(), low = c.min(), sat = v > 0 ? (v - low) / v : 0
            var out: V3
            switch stance {
            case .touch:
                let light = step(0.25, 0.37, v)
                out = shaded(panel, v / 0.16) * (1 - light) + shaded(body, v / 0.80) * light
            case .fist:
                let line = c.y > c.x * 1.35 ? step(0.30, 0.55, sat) * step(0.22, 0.36, v) : 0, silver = step(0.36, 0.50, v) * (1 - line)
                out = shaded(body, v / 0.17) * (1 - silver) + shaded(panel, v / 0.78) * silver
                out = out * (1 - line) + shaded(piping, v / 0.72) * line
            case .folded:
                let warm = c.x > c.z * 1.2 ? step(0.35, 0.6, sat) * step(0.18, 0.34, v) : 0, white = step(0.45, 0.62, v) * step(0.42, 0.25, sat)
                out = shaded(body, v / 0.27) * (1 - warm) + shaded(piping, v / 0.85) * warm
                out = out * (1 - white) + shaded(panel, v / 0.85) * white
            case .standing, .gloves:
                let warm = c.x > c.z * 1.15 ? step(0.38, 0.62, sat) : 0, white = step(0.42, 0.6, v) * step(0.40, 0.22, sat) * (1 - warm)
                out = shaded(panel, v / 0.24) * (1 - warm) + shaded(body, v / (stance == .standing ? 0.93 : 0.74)) * warm
                out = out * (1 - white) + shaded(piping, v / 0.9) * white
            }
            px[i] = SIMD4(out * a, a)
        }
        return Pixels(w: p.w, h: p.h, px: px)
    }
}
