import AppKit
import simd

/// Words, numbers and logos ready to be printed on a helmet or a suit.
enum Print {
    static let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["F1_LOGOS"] ?? ".")

    static func canvas(_ w: Int, _ h: Int, _ draw: (CGContext) -> Void) -> Pixels {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        draw(c)
        return Pixels(c.makeImage()!)
    }
    static func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
        return CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }

    /// A word cut to its ink.
    static func word(_ text: String, _ hex: UInt32, font: String = "HelveticaNeue-CondensedBlack", tracking: CGFloat = 0, slant: CGFloat = 0, outline: UInt32? = nil, stretch: CGFloat = 1) -> Pixels {
        let size: CGFloat = 190
        var m = CGAffineTransform(a: stretch, b: 0, c: slant, d: 1, tx: 0, ty: 0)
        let f = CTFontCreateCopyWithAttributes(CTFontCreateWithName(font as CFString, size, nil), size, &m, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: f, .foregroundColor: NSColor(cgColor: color(hex))!, .kern: tracking * size]))
        let b = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds), pad: CGFloat = outline == nil ? 3 : 18
        return canvas(Int(b.width + pad * 2), Int(b.height + pad * 2)) { c in
            c.textPosition = CGPoint(x: pad - b.minX, y: pad - b.minY)
            if let outline {
                c.saveGState(); c.translateBy(x: pad - b.minX, y: pad - b.minY); c.setStrokeColor(color(outline)); c.setLineWidth(26); c.setLineJoin(.round)
                for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                    let n = CTRunGetGlyphCount(run), font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
                    var glyphs = [CGGlyph](repeating: 0, count: n), at = [CGPoint](repeating: .zero, count: n); CTRunGetGlyphs(run, CFRange(), &glyphs); CTRunGetPositions(run, CFRange(), &at)
                    for (g, p) in zip(glyphs, at) { var m = CGAffineTransform(translationX: p.x, y: p.y); if let path = CTFontCreatePathForGlyph(font, g, &m) { c.addPath(path); c.strokePath() } }
                }
                c.restoreGState(); c.textPosition = CGPoint(x: pad - b.minX, y: pad - b.minY)
            }
            CTLineDraw(line, c)
        }
    }

    enum Tone { case own, flat(UInt32), light }

    /// A logo from the folder, trimmed. `flat` prints it in one ink; `light` turns its dark parts white for a dark cloth.
    static func logo(_ name: String, _ tone: Tone = .own, crop: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), paper: UInt32? = nil, side: Int = 700) -> Pixels {
        let url = ["raw/\(name).png", "own/\(name).png"].map { folder.appendingPathComponent($0) }.first { FileManager.default.fileExists(atPath: $0.path) }
        guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil), let whole = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fatalError("no logo \(name)") }
        let r = CGRect(x: crop.minX * CGFloat(whole.width), y: crop.minY * CGFloat(whole.height), width: crop.width * CGFloat(whole.width), height: crop.height * CGFloat(whole.height)).integral
        let p = Pixels(whole.cropping(to: r)!, side: side)
        if let paper {
            // An opaque picture: what differs from its paper is the ink.
            let k = RGB(paper).v
            for i in p.px.indices {
                let c = p.px[i], d = simd_length(V3(c.x, c.y, c.z) - k), a = step(0.10, 0.45, d)
                p.px[i] = SIMD4(c.x * a, c.y * a, c.z * a, a)
            }
        }
        switch tone {
        case .own: break
        case let .flat(hex): let k = RGB(hex).v; for i in p.px.indices { let a = p.px[i].w; p.px[i] = SIMD4(k * a, a) }
        case .light:
            for i in p.px.indices {
                let c = p.px[i]; guard c.w > 0.01 else { continue }
                let v = V3(c.x, c.y, c.z) / c.w, high = v.max(), low = v.min(), grey = 1 - step(0.12, 0.4, (high - low) / max(high, 0.05)), dark = max(grey, step(0.45, 0.25, simd_dot(v, V3(0.3, 0.59, 0.11)) + (high - low) * 0.25))
                p.px[i] = SIMD4((v + (V3(repeating: 1) - v) * dark) * c.w, c.w)
            }
        }
        return trimmed(p)
    }

    static func trimmed(_ p: Pixels) -> Pixels {
        var x0 = p.w, x1 = 0, y0 = p.h, y1 = 0
        for y in 0 ..< p.h { for x in 0 ..< p.w where p.px[y * p.w + x].w > 0.05 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
        guard x1 >= x0 else { return p }
        let w = x1 - x0 + 3, h = y1 - y0 + 3
        var px = [SIMD4<Float>](repeating: .zero, count: w * h)
        for y in y0 ... y1 { for x in x0 ... x1 { px[(y - y0 + 1) * w + x - x0 + 1] = p.px[y * p.w + x] } }
        return Pixels(w: w, h: h, px: px)
    }

    /// Pictures side by side on a panel, for the visor's strip.
    static func panel(_ w: Int, _ h: Int, _ fills: [(CGFloat, CGFloat, UInt32)], slant: CGFloat = 0, _ items: [(Pixels, CGFloat, CGFloat)]) -> Pixels {
        return canvas(w, h) { c in
            for (x0, x1, hex) in fills {
                let W = CGFloat(w), H = CGFloat(h), s = slant * H
                c.setFillColor(color(hex)); c.beginPath()
                c.addLines(between: [CGPoint(x: x0 * W - (x0 > 0 ? s : 0), y: 0), CGPoint(x: x1 * W + (x1 < 1 ? s : 0), y: 0), CGPoint(x: x1 * W, y: H), CGPoint(x: x0 * W, y: H)]); c.closePath(); c.fillPath()
            }
            for (p, x, height) in items {
                let hh = height * CGFloat(h), ww = hh * CGFloat(p.w) / CGFloat(p.h)
                c.interpolationQuality = .high
                c.draw(p.cg, in: CGRect(x: x * CGFloat(w) - ww / 2, y: (CGFloat(h) - hh) / 2, width: ww, height: hh))
            }
        }
    }
}
