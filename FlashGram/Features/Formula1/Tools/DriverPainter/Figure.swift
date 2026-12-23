import AppKit
import simd

/// The neck, from under the helmet down into the collar.
struct Neck {
    let top: V2, bottom: V2
    /// Half of its width.
    let half: Float
}

/// Where a figure's head sits, in the pixels of its picture.
struct Pose {
    /// The middle of the helmet.
    let x: Float
    /// Pixels in one unit of the helmet.
    let scale: Float
    let neck: Neck
    /// Down to here everything beside the old helmet goes with it.
    let sides: Float
    let yaw: Float, pitch: Float, roll: Float
    /// The outline of the helmet the picture came with.
    let old: [V2]
    /// The hand in front of the helmet.
    var hand: [V2] = []

    static let touch = Pose(x: 458, scale: 222, neck: Neck(top: V2(462, 440), bottom: V2(480, 620), half: 108), sides: 400, yaw: 0, pitch: 7, roll: 0,
        old: [V2(262, 432), V2(244, 380), V2(231, 330), V2(224, 280), V2(224, 230), V2(238, 180), V2(262, 125), V2(300, 80), V2(350, 45), V2(400, 18), V2(455, 5), V2(515, 14), V2(565, 38), V2(612, 78), V2(652, 130), V2(678, 185), V2(694, 240), V2(692, 300), V2(686, 360), V2(670, 420), V2(652, 465), V2(630, 505), V2(600, 536), V2(560, 562), V2(500, 580), V2(440, 581), V2(390, 572), V2(352, 552), V2(340, 520)],
        hand: [V2(264, 425), V2(278, 412), V2(293, 405), V2(316, 403), V2(343, 403), V2(367, 407), V2(387, 415), V2(396, 425), V2(396, 433), V2(389, 440), V2(379, 443), V2(361, 443), V2(368, 456), V2(376, 472), V2(377, 490), V2(375, 510), V2(368, 528), V2(360, 542), V2(351, 557), V2(337, 572), V2(318, 591), V2(316, 600), V2(306, 632), V2(270, 700), V2(100, 800), V2(80, 640), V2(180, 470), V2(230, 440)])
    static let fist = Pose(x: 495, scale: 200, neck: Neck(top: V2(495, 350), bottom: V2(495, 520), half: 103), sides: 318, yaw: 0, pitch: 6, roll: 0,
        old: [V2(280, 180), V2(296, 145), V2(320, 88), V2(360, 38), V2(420, 5), V2(495, -5), V2(572, 5), V2(632, 38), V2(678, 90), V2(698, 145), V2(711, 180), V2(708, 262), V2(692, 332), V2(672, 388), V2(632, 440), V2(570, 472), V2(495, 480), V2(430, 474), V2(366, 440), V2(326, 400), V2(302, 340), V2(286, 262)])
    static let folded = Pose(x: 468, scale: 208, neck: Neck(top: V2(452, 380), bottom: V2(414, 520), half: 106), sides: 343, yaw: 30, pitch: 9, roll: 6,
        old: [V2(224, 312), V2(236, 220), V2(258, 130), V2(296, 66), V2(314, 34), V2(345, 24), V2(420, 0), V2(500, -8), V2(562, 0), V2(624, 36), V2(664, 86), V2(694, 158), V2(712, 215), V2(710, 302), V2(694, 392), V2(664, 452), V2(634, 504), V2(592, 520), V2(540, 516), V2(470, 488), V2(400, 456), V2(340, 438), V2(288, 420), V2(258, 392), V2(236, 352)])
    static let standing = Pose(x: 530, scale: 151, neck: Neck(top: V2(520, 260), bottom: V2(494, 380), half: 74), sides: 247, yaw: 30, pitch: 8, roll: 5,
        old: [V2(352, 220), V2(364, 148), V2(386, 86), V2(418, 34), V2(470, 2), V2(530, -6), V2(592, 8), V2(644, 46), V2(672, 98), V2(696, 148), V2(692, 202), V2(680, 272), V2(654, 324), V2(622, 364), V2(580, 368), V2(530, 360), V2(470, 334), V2(430, 312), V2(392, 292), V2(366, 248)])
    static let gloves = Pose(x: 512, scale: 194, neck: Neck(top: V2(492, 340), bottom: V2(452, 470), half: 99), sides: 316, yaw: 33, pitch: 9, roll: 6,
        old: [V2(290, 272), V2(300, 190), V2(312, 98), V2(320, 54), V2(345, 38), V2(385, 24), V2(430, 0), V2(500, -8), V2(572, 6), V2(634, 40), V2(676, 92), V2(700, 158), V2(714, 188), V2(710, 262), V2(698, 342), V2(686, 402), V2(658, 464), V2(610, 472), V2(560, 460), V2(500, 436), V2(450, 410), V2(400, 382), V2(350, 358), V2(312, 336), V2(296, 298)])
}

/// Something sewn or printed on the suit, in the pixels of the picture.
struct Stamp {
    let art: Pixels
    let at: V2
    let width: Float
    /// Clockwise, in degrees.
    var turn: Float = 0
    /// Slant of the uprights.
    var lean: Float = 0
    var opacity: Float = 1

    func mirrored(in width: Float) -> Stamp { return Stamp(art: art, at: V2(width - at.x, at.y), width: self.width, turn: -turn, lean: -lean, opacity: opacity) }
}

final class Figure {
    static let k: Float = 1.4
    let w: Int, h: Int
    let base: Pixels
    let pose: Pose
    private let rim: [V2]
    /// The hand's own shift between pictures of one pose.
    private var shift = V2(0, 0)

    init(_ picture: Pixels, named name: String, pose: Pose, mirrored: Bool, like reference: Pixels? = nil) {
        w = picture.w; h = picture.h
        if let reference { shift = Self.align(picture, reference) }
        guard mirrored else { base = picture; self.pose = pose; rim = Self.rims[name]!; return }
        var px = picture.px
        for y in 0 ..< h { px[y * w ..< (y + 1) * w].reverse() }
        base = Pixels(w: w, h: h, px: px)
        let width = Float(w) / Self.k, flip = { (p: V2) in V2(width - p.x, p.y) }
        self.pose = Pose(x: width - pose.x, scale: pose.scale, neck: Neck(top: flip(pose.neck.top), bottom: flip(pose.neck.bottom), half: pose.neck.half), sides: pose.sides, yaw: -pose.yaw, pitch: pose.pitch, roll: -pose.roll, old: pose.old.map(flip), hand: pose.hand.map(flip))
        rim = Self.rims[name]!.map(flip).reversed()
        shift.x = -shift.x
    }

    private static func align(_ a: Pixels, _ b: Pixels) -> V2 {
        var best = (Float.infinity, V2(0, 0))
        for dy in stride(from: -24, through: 24, by: 2) { for dx in stride(from: -12, through: 12, by: 2) {
            var sum: Float = 0
            for y in stride(from: Int(430 * k), to: Int(640 * k), by: 3) { for x in stride(from: Int(180 * k), to: Int(330 * k), by: 3) {
                let e = a.px[min(a.h - 1, y + dy) * a.w + x + dx].w - b.px[y * b.w + x].w; sum += e * e
            } }
            if sum < best.0 { best = (sum, V2(Float(dx), Float(dy))) }
        } }
        return best.1
    }

    static func blur(_ px: [SIMD4<Float>], _ w: Int, _ h: Int, _ r: Int, passes: Int = 2) -> [SIMD4<Float>] {
        var a = px, b = px
        for _ in 0 ..< passes {
            a.withUnsafeBufferPointer { a in b.withUnsafeMutableBufferPointer { b in
                let a = UncheckedBox(a), b = UncheckedBox(b)
                let n = Float(2 * r + 1)
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    var s = SIMD4<Float>.zero
                    let row = y * w
                    for x in -r ... r { s += a.value[row + min(w - 1, max(0, x))] }
                    for x in 0 ..< w { b.value[row + x] = s / n; s += a.value[row + min(w - 1, x + r + 1)]; s -= a.value[row + max(0, x - r)] }
                }
            } }
            b.withUnsafeBufferPointer { b in a.withUnsafeMutableBufferPointer { a in
                let a = UncheckedBox(a), b = UncheckedBox(b), n = Float(2 * r + 1)
                DispatchQueue.concurrentPerform(iterations: w) { x in
                    var s = SIMD4<Float>.zero
                    for y in -r ... r { let row = min(h - 1, max(0, y)) * w; s += b.value[row + x] }
                    for y in 0 ..< h { a.value[y * w + x] = s / n; let down = min(h - 1, y + r + 1) * w, up = max(0, y - r) * w; s += b.value[down + x]; s -= b.value[up + x] }
                }
            } }
        }
        return a
    }

    private func mask(_ points: [V2], _ offset: V2 = .zero, wider: CGFloat = 0, above: Float = 0) -> [Float] {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        let p = points.map { CGPoint(x: CGFloat($0.x * Self.k + offset.x), y: CGFloat(h) - CGFloat($0.y * Self.k + offset.y)) }, path = CGMutablePath()
        // Rounded through the middles of the sides.
        path.move(to: CGPoint(x: (p[0].x + p[p.count - 1].x) / 2, y: (p[0].y + p[p.count - 1].y) / 2))
        for i in p.indices { let n = p[(i + 1) % p.count]; path.addQuadCurve(to: CGPoint(x: (p[i].x + n.x) / 2, y: (p[i].y + n.y) / 2), control: p[i]) }
        path.closeSubpath()
        c.setFillColor(gray: 1, alpha: 1); c.addPath(path); c.fillPath()
        if wider > 0 { c.clip(to: CGRect(x: 0, y: CGFloat(Float(h) - above * Self.k), width: CGFloat(w), height: CGFloat(h))); c.setStrokeColor(gray: 1, alpha: 1); c.setLineWidth(wider * 2); c.setLineJoin(.round); c.addPath(path); c.strokePath() }
        let raw = c.data!.assumingMemoryBound(to: UInt8.self)
        return (0 ..< w * h).map { Float(raw[$0]) / 255 }
    }

    private lazy var light: ([Float], [Float]) = {
        let l = base.px.map { c -> Float in c.w > 0.01 ? simd_dot(V3(c.x, c.y, c.z), V3(0.3, 0.59, 0.11)) / c.w : 0 }
        let fine = Self.blur(l.map { SIMD4($0, 0, 0, 0) }, w, h, 1), wide = Self.blur(l.map { SIMD4($0, 0, 0, 0) }, w, h, Int(17 * Self.k))
        return (fine.map(\.x), wide.map(\.x))
    }()

    private func print(_ s: Stamp, on px: inout [SIMD4<Float>]) {
        let k = Self.k, width = s.width * k, height = width * Float(s.art.h) / Float(s.art.w), a = s.turn * .pi / 180, r = V2(cosf(a), sinf(a)), at = s.at * k
        let art = Pixels(s.art.cg, side: max(8, Int(max(width, height).rounded(.up)))), reach = Int(simd_length(V2(width, height)) / 2 + abs(s.lean) * height) + 3
        let (fine, wide) = light
        for y in max(0, Int(at.y) - reach) ..< min(h, Int(at.y) + reach) { for x in max(0, Int(at.x) - reach) ..< min(w, Int(at.x) + reach) {
            func sample(_ q: V2) -> SIMD4<Float> {
                let v = q.y * r.x - q.x * r.y, u = q.x * r.x + q.y * r.y + s.lean * v
                return art.at(u / width + 0.5, v / height + 0.5)
            }
            let q = V2(Float(x) - at.x, Float(y) - at.y), i = y * w + x, under = px[i]
            guard under.w > 0.02, abs(q.x) < Float(reach), abs(q.y) < Float(reach) else { continue }
            let edge = sample(q - V2(0.8, 1.6)).w, c = sample(q)
            guard edge > 0.002 || c.w > 0.002 else { continue }
            var v = V3(under.x, under.y, under.z) * (1 - 0.35 * edge * (1 - c.w))
            let shade = min(1.16, max(0.62, (fine[i] + 0.09) / (wide[i] + 0.09))) * 0.94
            let ink = simd_min(V3(c.x, c.y, c.z) * shade, V3(repeating: c.w)) * under.w, cover = c.w * s.opacity
            v = v * (1 - cover) + ink * s.opacity
            px[i] = SIMD4(v, under.w)
        } }
    }

    /// The upper edge of the collar in each of the pictures, from the left: the neck goes down behind it.
    static let rims: [String: [V2]] = [
        "Teal": [V2(362, 432), V2(372, 450), V2(385, 467), V2(402, 480), V2(425, 486), V2(455, 490), V2(500, 490), V2(560, 488), V2(590, 483), V2(606, 472), V2(618, 455), V2(622, 440)],
        "Navy": [V2(286, 434), V2(293, 449), V2(307, 460), V2(329, 471), V2(351, 481), V2(380, 494), V2(402, 503), V2(428, 510), V2(450, 514), V2(490, 517), V2(527, 520), V2(549, 517), V2(560, 513)],
        "Papaya": [V2(404, 322), V2(411, 337), V2(425, 349), V2(441, 359), V2(459, 366), V2(476, 368), V2(518, 366), V2(545, 364), V2(580, 366), V2(600, 360)],
        "Scarlet": [V2(340, 382), V2(346, 394), V2(360, 404), V2(381, 415), V2(402, 424), V2(431, 436), V2(452, 445), V2(488, 452), V2(523, 458), V2(566, 462), V2(590, 462)],
        "Alpine": [V2(352, 574), V2(357, 588), V2(372, 601), V2(387, 610), V2(413, 609), V2(458, 605), V2(506, 599), V2(544, 590), V2(581, 570), V2(603, 542), V2(609, 523)],
        "Haas": [V2(357, 573), V2(360, 600), V2(370, 612), V2(385, 618), V2(425, 616), V2(481, 611), V2(537, 599), V2(575, 585), V2(612, 557), V2(625, 536)],
        "Model": [V2(357, 579), V2(362, 602), V2(373, 616), V2(387, 622), V2(447, 618), V2(503, 609), V2(559, 588), V2(596, 560), V2(611, 538)]
    ]

    /// The hollow between the helmet and the collar: only shadow, a little lighter where some light gets in.
    private func hollow() -> [SIMD4<Float>] {
        var out = [SIMD4<Float>](repeating: .zero, count: w * h)
        let k = Self.k, a = pose.neck.top * k, b = pose.neck.bottom * k, half = pose.neck.half * k, down = simd_normalize(b - a), side = V2(down.y, -down.x), rim = self.rim.map { $0 * k }
        for x in max(0, Int(min(a.x, b.x) - half * 1.2)) ..< min(w, Int(max(a.x, b.x) + half * 1.2)) {
            guard let i = rim.lastIndex(where: { $0.x <= Float(x) }), i + 1 < rim.count else { continue }
            let low = mix(rim[i].y, rim[i + 1].y, (Float(x) - rim[i].x) / (rim[i + 1].x - rim[i].x))
            for y in max(0, Int(a.y)) ..< min(h, Int(low) + 2) {
                let u = simd_dot(V2(Float(x), Float(y)) - a, side) / half
                guard abs(u) < 1.02 else { continue }
                let shade = 0.022 + 0.030 * step(1, -0.6, u) * step(0, 0.5, 1 - abs(u)), cover = step(1.02, 0.985, abs(u)) * step(1.2, -0.6, Float(y) - low)
                out[y * w + x] = SIMD4(shade, shade, shade * 1.1, 1) * cover
            }
        }
        return out
    }

    func compose(stamps: [Stamp], studio: HelmetStudio, lid: Lid, yaw: Float = 0, pitch: Float = 0) -> Pixels {
        var px = base.px
        let k = Self.k, hand = pose.hand.isEmpty ? nil : mask(pose.hand, shift), old = mask(pose.old, V2(0, shift.y), wider: 22, above: pose.sides)
        for s in stamps { print(s, on: &px) }
        // The head of the picture goes, and its neck with it.
        let neck = hollow()
        for i in px.indices {
            if old[i] > 0 { px[i] = px[i] * (1 - old[i]) }
            if neck[i].w > 0 { px[i] = neck[i] + px[i] * (1 - neck[i].w) }
        }
        // The new one, drawn twice as large.
        let unit = pose.scale * k * 2, side = Int(unit * 2 * HelmetStudio.reach)
        let big = studio.render(lid, yaw: pose.yaw + yaw, pitch: pose.pitch + pitch, roll: pose.roll, side: side), head = Pixels(big, side: side / 2)
        var layer = [SIMD4<Float>](repeating: .zero, count: w * h)
        let ox = Int(pose.x * k) - head.w / 2, oy = seat(head, ox)
        for y in 0 ..< head.h where y + oy >= 0 && y + oy < h { for x in 0 ..< head.w where x + ox >= 0 && x + ox < w { layer[(y + oy) * w + x + ox] = head.px[y * head.w + x] } }
        let cast = Self.blur(layer.map { SIMD4($0.w, 0, 0, 0) }, w, h, Int(8 * k)), drop = Int(13 * k)
        for y in 0 ..< h { for x in 0 ..< w {
            let i = y * w + x, d = y >= drop ? cast[i - drop * w].x : 0
            px[i] = SIMD4(V3(px[i].x, px[i].y, px[i].z) * (1 - 0.60 * d), px[i].w)
            let t = Self.camera(layer[i])
            px[i] = t + px[i] * (1 - t.w)
        } }
        if let hand {
            let near = Self.blur(hand.map { SIMD4($0, 0, 0, 0) }, w, h, Int(6 * k)), dx = Int(5 * k), dy = Int(7 * k)
            for y in 0 ..< h { for x in 0 ..< w {
                let i = y * w + x, d = x >= dx && y >= dy ? near[(y - dy) * w + x - dx].x : 0
                if layer[i].w > 0 { px[i] = SIMD4(V3(px[i].x, px[i].y, px[i].z) * (1 - 0.6 * d), px[i].w) }
                let g = base.px[i] * hand[i]; px[i] = g + px[i] * (1 - g.w)
            } }
        }
        // The crown stands out above the picture that the suit came with.
        var above = [SIMD4<Float>](repeating: .zero, count: w * Self.room)
        for y in 0 ..< Self.room { let row = y - Self.room - oy; if row >= 0, row < head.h { for x in 0 ..< head.w where x + ox >= 0 && x + ox < w { above[y * w + x + ox] = Self.camera(head.px[row * head.w + x]) } } }
        return Pixels(w: w, h: h + Self.room, px: above + px)
    }

    /// The first row of the helmet when it sits on the collar: its lower edge meets the collar's upper one, so that the
    /// whole collar shows and nothing of the neck does. The two curves differ, and most of the columns decide.
    private func seat(_ head: Pixels, _ ox: Int) -> Int {
        let rim = self.rim.map { $0 * Self.k }, first = rim.first!.x, last = rim.last!.x, inset = (last - first) * 0.14
        let gaps: [Float] = stride(from: Int(first + inset), to: Int(last - inset), by: 3).compactMap { x in
            guard x - ox >= 0, x - ox < head.w, let low = (0 ..< head.h).last(where: { head.px[$0 * head.w + x - ox].w > 0.9 }),
                  let i = rim.lastIndex(where: { $0.x <= Float(x) }), i + 1 < rim.count else { return nil }
            return mix(rim[i].y, rim[i + 1].y, (Float(x) - rim[i].x) / (rim[i + 1].x - rim[i].x)) - Float(low)
        }.sorted()
        let turned = abs(pose.yaw) > 0
        return Int(gaps[Int(Float(gaps.count - 1) * (turned ? 0.62 : 0.80))] + (turned ? 0 : 3) * Self.k)
    }

    /// Rows added above the picture.
    private static let room = 44

    /// A little of a camera's curve.
    private static func camera(_ t: SIMD4<Float>) -> SIMD4<Float> {
        guard t.w > 0 else { return t }
        var v = V3(t.x, t.y, t.z) / t.w; v = v * v * (3 - 2 * v) * 0.45 + v * 0.55
        return SIMD4(v * t.w, t.w)
    }
}
