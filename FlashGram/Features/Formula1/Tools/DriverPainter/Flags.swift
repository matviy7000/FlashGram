import AppKit

/// Small flags for the names on the suits, 90 by 60.
enum Flag: String {
    case it, gb, nl, fr, au, mc, ar, nz, de, br, es, th, ca, mx, fi

    var art: Pixels {
        return Print.canvas(180, 120) { c in
            c.scaleBy(x: 2, y: 2)
            func fill(_ hex: UInt32, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) { c.setFillColor(Print.color(hex)); c.fill(CGRect(x: x, y: y, width: w, height: h)) }
            func columns(_ a: UInt32, _ b: UInt32, _ d: UInt32) { fill(a, 0, 0, 30, 60); fill(b, 30, 0, 30, 60); fill(d, 60, 0, 30, 60) }
            func rows(_ list: [(UInt32, CGFloat)]) { var y: CGFloat = 60; for (hex, h) in list { y -= h; fill(hex, 0, y, 90, h) } }
            func disc(_ hex: UInt32, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat) { c.setFillColor(Print.color(hex)); c.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)) }
            func star(_ hex: UInt32, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ n: Int = 5) {
                c.beginPath(); for i in 0 ..< n * 2 { let a = CGFloat(i) * .pi / CGFloat(n) + .pi / 2, k = i % 2 == 0 ? r : r * 0.45, p = CGPoint(x: x + cos(a) * k, y: y + sin(a) * k); i == 0 ? c.move(to: p) : c.addLine(to: p) }
                c.closePath(); c.setFillColor(Print.color(hex)); c.fillPath()
            }
            func union(_ w: CGFloat, _ h: CGFloat, _ y: CGFloat) {
                c.saveGState(); c.clip(to: CGRect(x: 0, y: y, width: w, height: h)); fill(0x012169, 0, y, w, h)
                for (hex, t) in [(UInt32(0xffffff), h * 0.2), (0xc8102e, h * 0.08)] { c.setStrokeColor(Print.color(hex)); c.setLineWidth(t); c.strokeLineSegments(between: [CGPoint(x: 0, y: y), CGPoint(x: w, y: y + h), CGPoint(x: w, y: y), CGPoint(x: 0, y: y + h)]) }
                fill(0xffffff, 0, y + h * 0.33, w, h * 0.34); fill(0xffffff, w * 0.41, y, w * 0.18, h); fill(0xc8102e, 0, y + h * 0.4, w, h * 0.2); fill(0xc8102e, w * 0.445, y, w * 0.11, h)
                c.restoreGState()
            }
            switch self {
            case .it: columns(0x008c45, 0xf4f9ff, 0xcd212a)
            case .fr: columns(0x0055a4, 0xffffff, 0xef4135)
            case .nl: rows([(0xae1c28, 20), (0xffffff, 20), (0x21468b, 20)])
            case .mc: rows([(0xce1126, 30), (0xffffff, 30)])
            case .de: rows([(0x000000, 20), (0xdd0000, 20), (0xffce00, 20)])
            case .es: rows([(0xaa151b, 15), (0xf1bf00, 30), (0xaa151b, 15)]); fill(0xaa151b, 22, 24, 9, 12)
            case .th: rows([(0xa51931, 10), (0xf4f5f8, 10), (0x2d2a4a, 20), (0xf4f5f8, 10), (0xa51931, 10)])
            case .ar: rows([(0x74acdf, 20), (0xffffff, 20), (0x74acdf, 20)]); disc(0xf6b40e, 45, 30, 6)
            case .fi: fill(0xffffff, 0, 0, 90, 60); fill(0x003580, 0, 22, 90, 16); fill(0x003580, 25, 0, 16, 60)
            case .gb: union(90, 60, 0)
            case .au: fill(0x012169, 0, 0, 90, 60); union(45, 30, 30); star(0xffffff, 22, 14, 8, 7); for p in [(68.0, 50.0), (68, 10), (57, 32), (79, 36)] { star(0xffffff, p.0, p.1, 4.4, 7) }
            case .nz: fill(0x012169, 0, 0, 90, 60); union(45, 30, 30); for p in [(68.0, 50.0), (68, 10), (58, 32), (78, 36)] { star(0xffffff, p.0, p.1, 5.6); star(0xc8102e, p.0, p.1, 4) }
            case .br: fill(0x009739, 0, 0, 90, 60); c.setFillColor(Print.color(0xfedd00)); c.beginPath(); c.addLines(between: [CGPoint(x: 6, y: 30), CGPoint(x: 45, y: 55), CGPoint(x: 84, y: 30), CGPoint(x: 45, y: 5)]); c.closePath(); c.fillPath(); disc(0x012169, 45, 30, 13); c.setStrokeColor(Print.color(0xffffff)); c.setLineWidth(2.4); c.addArc(center: CGPoint(x: 41, y: 8), radius: 25, startAngle: 1.05, endAngle: 1.95, clockwise: false); c.strokePath()
            case .mx: columns(0x006847, 0xffffff, 0xce1126); disc(0x8c5a2b, 45, 31, 6); disc(0xffffff, 45, 34, 3)
            case .ca: columns(0xd80621, 0xffffff, 0xd80621); fill(0xffffff, 22, 0, 46, 60)
                let m: [(CGFloat, CGFloat)] = [(0, 20), (4, 12), (9, 14), (7, 5), (12, 9), (13, 6), (18, 7), (16, 2), (18, 0), (9, -7), (10, -11), (1, -9.5), (1, -18), (-1, -18), (-1, -9.5), (-10, -11), (-9, -7), (-18, 0), (-16, 2), (-18, 7), (-13, 6), (-12, 9), (-7, 5), (-9, 14), (-4, 12)]
                c.beginPath(); c.addLines(between: m.map { CGPoint(x: 45 + $0.0, y: 30 + $0.1) }); c.closePath(); c.setFillColor(Print.color(0xd80621)); c.fillPath()
            }
        }
    }
}
