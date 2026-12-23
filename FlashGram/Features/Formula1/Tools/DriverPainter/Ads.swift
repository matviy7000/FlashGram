import AppKit
import simd

/// Marks that only the helmets carry, or carry in another form than the suits. The ones without a free vector are set in type.
extension Mark {
    /// The ink for a tone: the mark's own where it keeps its colours.
    private static func ink(_ t: Print.Tone, _ own: UInt32) -> UInt32 { switch t { case let .flat(h): return h; case .light: return 0xffffff; case .own: return own } }
    /// Rows of type, each as wide as its share, one under another.
    private static func stack(_ gap: CGFloat, _ rows: [(Pixels, CGFloat)]) -> Pixels {
        let W: CGFloat = 900, sizes = rows.map { p, share in CGSize(width: W * share, height: W * share * CGFloat(p.h) / CGFloat(p.w)) }, H = sizes.reduce(0) { $0 + $1.height } + gap * W * CGFloat(rows.count - 1)
        return Print.canvas(Int(W), Int(H)) { c in
            c.interpolationQuality = .high; var y = H
            for (r, s) in zip(rows, sizes) { y -= s.height; c.draw(r.0.cg, in: CGRect(x: (W - s.width) / 2, y: y, width: s.width, height: s.height)); y -= gap * W }
        }
    }
    /// Things in a row: each with its height's share, on one middle line.
    private static func row(_ gap: CGFloat, _ items: [(Pixels, CGFloat)]) -> Pixels {
        let H: CGFloat = 260, sizes = items.map { p, share in CGSize(width: H * share * CGFloat(p.w) / CGFloat(p.h), height: H * share) }, W = sizes.reduce(0) { $0 + $1.width } + gap * H * CGFloat(items.count - 1)
        return Print.canvas(Int(W), Int(H)) { c in
            c.interpolationQuality = .high; var x: CGFloat = 0
            for (r, s) in zip(items, sizes) { c.draw(r.0.cg, in: CGRect(x: x, y: (H - s.height) / 2, width: s.width, height: s.height)); x += s.width + gap * H }
        }
    }
    /// A small drawing; points as x, y, x, y… with y down.
    private static func art(_ w: CGFloat, _ h: CGFloat, _ draw: (CGContext, (UInt32, [CGFloat], Bool) -> Void, (UInt32, CGFloat, [CGFloat], Bool) -> Void) -> Void) -> Pixels {
        return Print.canvas(Int(w), Int(h)) { c in
            c.translateBy(x: 0, y: h); c.scaleBy(x: 1, y: -1); c.setLineJoin(.round); c.setLineCap(.round)
            draw(c, { hex, v, smooth in c.setFillColor(Print.color(hex)); c.addPath(Sketch.path(v, smooth: smooth, closed: true)); c.fillPath() }, { hex, w, v, smooth in c.setStrokeColor(Print.color(hex)); c.setLineWidth(w); c.addPath(Sketch.path(v, smooth: smooth, closed: false)); c.strokePath() })
        }
    }
    private static func w(_ s: String, _ hex: UInt32, _ font: String, _ tracking: CGFloat = 0, slant: CGFloat = 0, stretch: CGFloat = 1, outline: UInt32? = nil) -> Pixels { return Print.word(s, hex, font: font, tracking: tracking, slant: slant, outline: outline, stretch: stretch) }
    private static func ring(_ c: CGContext, _ hex: UInt32, _ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ line: CGFloat) { c.setStrokeColor(Print.color(hex)); c.setLineWidth(line); c.strokeEllipse(in: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2)) }
    private static func oval(_ c: CGContext, _ hex: UInt32, _ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) { c.setFillColor(Print.color(hex)); c.fillEllipse(in: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2)) }
    /// A picture put upright into a drawing whose y goes down.
    private static func set(_ c: CGContext, _ p: Pixels, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) { let h = width * CGFloat(p.h) / CGFloat(p.w); c.saveGState(); c.translateBy(x: x, y: y + h / 2); c.scaleBy(x: 1, y: -1); c.interpolationQuality = .high; c.draw(p.cg, in: CGRect(x: -width / 2, y: 0, width: width, height: h)); c.restoreGState() }

    static let ads: [String: Mark] = [
        // McLaren
        "androidbot": Mark(.mono(0x0a0a0a)) { t in let i = ink(t, 0x0a0a0a); return stack(0.05, [(w("Android", i, "AvenirNext-DemiBold"), 1), (Print.logo("android", .flat(i)), 0.54)]) },
        "claw": Mark(.own) { _ in art(260, 330) { c, fill, _ in
            for (x, top, low) in [(CGFloat(20), CGFloat(14), CGFloat(300)), (100, 34, 326), (178, 52, 296)] {
                fill(0x7ed321, [x - 16, top, x + 26, top + 6, x + 52, top + 20, x + 40, top + 44, x + 46, top + 92, x + 36, top + 122, x + 44, top + 170, x + 30, top + 206, x + 32, low - 46, x + 8, low, x + 14, low - 60, x + 6, top + 190, x + 16, top + 150, x + 6, top + 104, x + 14, top + 58, x + 4, top + 26], false)
                fill(0xd8ff63, [x + 14, top + 34, x + 28, top + 40, x + 30, top + 98, x + 24, top + 160, x + 20, low - 70, x + 18, top + 190, x + 24, top + 140, x + 16, top + 98], false)
            }
        } },
        "monsterw": Mark(.own) { _ in stack(0.035, [(w("MΦNSTER", 0xf2f2f2, "Skia-Regular_Bold", 0.02), 1), (w("ENERGY", 0x7ed321, "AvenirNext-Medium", 0.34, stretch: 1.25), 0.66)]) },
        "quadrant": Mark(.mono(0x0a0a0a)) { t in let i = ink(t, 0x0a0a0a); return stack(0.05, [(w("LNKART", i, "AvenirNextCondensed-Heavy", 0.02, slant: 0.08, stretch: 1.2), 0.94), (art(300, 170) { c, _, line in line(i, 30, [70, 150, 230, 30, 150, 22, 60, 60, 40, 104, 90, 124, 180, 90, 250, 40], true); line(i, 26, [120, 96, 250, 150], false) }, 0.80), (w("quadrant", i, "AvenirNext-Heavy", 0, stretch: 1.3), 1)]) },
        // Racing Bulls and Red Bull
        "bull": Mark(.own) { _ in half(table["bulls"]!.on(.light)) },
        "vcarb": Mark(.own) { _ in
            let b = half(table["bulls"]!.on(.light)); for i in b.px.indices { let a = b.px[i].w; b.px[i] = SIMD4(a, a, a, a) }
            let rb = art(520, 430) { c, _, _ in set(c, w("RB", 0xffffff, "AvenirNext-Heavy", -0.04, slant: 0.22), 290, 150, 420); set(c, outlined(b, 0x0e2036), 235, 300, 430) }
            return stack(0.02, [(Print.logo("visaw", .flat(0xffffff)), 0.46), (rb, 1), (row(0.2, [(Print.logo("cashapp", .flat(0xffffff)), 1), (w("Cash App", 0xffffff, "HelveticaNeue-Bold"), 0.7)]), 0.72), (w("FORMULA ONE TEAM", 0xffffff, "HelveticaNeue-Bold", 0.04, slant: 0.2), 0.72)])
        },
        "fordracing": Mark(.own) { _ in stack(0.05, [(Print.logo("fordw"), 1), (w("RACING", 0x20409a, "AvenirNext-Heavy", 0.06, stretch: 1.6), 1)]) },
        "fordracingw": Mark(.own) { _ in stack(0.05, [(Print.logo("fordw"), 0.9), (w("RACING", 0xffffff, "AvenirNext-Heavy", 0.06, stretch: 1.6), 1)]) },
        "zuru": Mark(.own) { _ in art(420, 230) { c, fill, _ in fill(0xffffff, [0, 30, 420, 0, 404, 200, 22, 230], false); fill(0xcf1126, [8, 38, 410, 9, 395, 192, 29, 221], false); set(c, w("ZURU", 0xffffff, "HelveticaNeue-Bold", 0.02), 212, 116, 290) } },
        "confluent2": Mark(.mono(0x111111)) { t in let i = ink(t, 0x111111); return row(0.25, [(art(200, 200) { c, _, line in ring(c, i, 100, 100, 88, 88, 13); for k in 0 ..< 10 { let a = CGFloat(k) * .pi / 5, r: CGFloat = k % 2 == 0 ? 56 : 34; line(i, 8, [100 + cos(a) * 8, 100 + sin(a) * 8, 100 + cos(a) * r, 100 + sin(a) * r], false) } }, 1), (w("CONFLUENT", i, "Futura-Medium", 0.06), 0.46)]) },
        "bell": Mark(.own) { _ in art(520, 290) { c, _, _ in oval(c, 0x101010, 260, 145, 256, 141); oval(c, 0xffffff, 260, 145, 246, 131); set(c, w("BELL", 0xd2122e, "Arial-Black", 0, slant: 0.16, stretch: 1.12), 262, 126, 360); set(c, w("HELMETS", 0x101010, "AvenirNext-Heavy", 0.06, stretch: 1.2), 252, 224, 230) } },
        "gates": Mark(.mono(0x0a0a0a)) { t in let i = ink(t, 0x0a0a0a); return stack(0.09, [(art(300, 300) { c, fill, _ in
            c.setStrokeColor(Print.color(i)); c.setLineWidth(64); c.setLineCap(.butt); c.addArc(center: CGPoint(x: 150, y: 150), radius: 112, startAngle: 0, endAngle: .pi * 1.5, clockwise: false); c.strokePath()
            fill(i, [166, 40, 262, 40, 262, 134, 166, 134], false)
        }, 0.58), (w("Gate", i, "AvenirNext-DemiBold"), 1)]) },
        "gatesign": Mark(.mono(0x0a0a0a)) { t in let i = ink(t, 0x0a0a0a); return art(300, 300) { c, fill, _ in c.setStrokeColor(Print.color(i)); c.setLineWidth(64); c.setLineCap(.butt); c.addArc(center: CGPoint(x: 150, y: 150), radius: 112, startAngle: 0, endAngle: .pi * 1.5, clockwise: false); c.strokePath(); fill(i, [166, 40, 262, 40, 262, 134, 166, 134], false) } },
        "gateword": word("Gate", 0x0a0a0a, "AvenirNext-DemiBold"),
        "tagw": Mark(.own) { _ in row(0.3, [(art(170, 180) { c, fill, _ in fill(0xffffff, [0, 0, 170, 0, 170, 100, 85, 180, 0, 100], false); fill(0x0a7a4b, [10, 10, 160, 10, 160, 78, 10, 78], false); fill(0xd2122e, [10, 90, 160, 90, 160, 98, 85, 166, 10, 98], false); set(c, w("TAG", 0xffffff, "HelveticaNeue-Bold"), 85, 45, 104) }, 1), (w("TAG", 0xffffff, "AvenirNext-Heavy", 0, stretch: 1.1), 0.72), (w("Heuer", 0xffffff, "AvenirNext-Medium", 0, stretch: 1.1), 0.72)]) },
        "mauijim": word("Maui Jim", 0x111111, "SignPainter-HouseScript", slant: 0.2),
        "damac": word("DAMAC", 0x111111, "AvenirNext-Heavy", tracking: 0.02, slant: 0.28, stretch: 1.6),
        "viaplay": Mark(.own) { _ in row(0.3, [(art(200, 200) { c, fill, line in oval(c, 0xd6225f, 100, 100, 98, 98); line(0xffffff, 17, [72, 52, 72, 148], false); line(0xffffff, 17, [72, 52, 146, 100, 72, 148], false) }, 1), (w("viaplay", 0x2b2140, "AvenirNext-Medium"), 0.86)]) },
        "heinekenb": Mark(.own) { _ in row(0.18, [(crop(Print.logo("heineken"), 0.205, 0, 0.965, 1, 0x1b3f95), 1), (Lids.star(0xd2122e), 0.92), (w("-0.0", 0x1b3f95, "Georgia-Bold"), 0.62)]) },
        "bullsw": Mark(.own) { _ in clean(table["bulls"]!.on(.light)) },
        // Mercedes
        "crowd": Mark(.mono(0x0f1013)) { t in
            let p = Print.logo("crowdstrike"), k = RGB(ink(t, 0x0f1013)).v, red = RGB(0xe8202a).v
            // The wings stay red, the word takes the ground's ink.
            for y in 0 ..< p.h { for x in 0 ..< p.w { let u = Float(x) / Float(p.w), v = Float(y) / Float(p.h), a = p.px[y * p.w + x].w; p.px[y * p.w + x] = SIMD4((v > 0.60 || u < 0.075 + v * 0.05 ? red : k) * a, a) } }
            return p
        },
        "whatsapp": Mark(.mono(0x111111)) { t in let i = ink(t, 0x111111); return stack(0.05, [(Print.logo("whatsapp", .flat(i)), 0.34), (w("WhatsApp", i, "HelveticaNeue-Medium"), 1)]) },
        "solera": Mark(.mono(0x111111)) { t in let i = ink(t, 0x111111); return row(0.22, [(art(300, 220) { _, fill, _ in fill(i, [90, 0, 200, 0, 176, 42, 66, 42], false); fill(i, [24, 58, 300, 58, 276, 100, 0, 100], false); fill(i, [110, 118, 260, 118, 236, 160, 86, 160], false); fill(i, [120, 178, 210, 178, 186, 220, 96, 220], false) }, 1), (w("SOLERA", i, "AvenirNext-Heavy", 0, stretch: 1.25), 0.72)]) },
        "signify": Mark(.mono(0x111111)) { t in let i = ink(t, 0x111111); return row(0.1, [(art(200, 200) { c, _, _ in ring(c, i, 100, 100, 86, 86, 20); set(c, w("s", i, "AmericanTypewriter-Bold"), 100, 100, 74) }, 0.86), (w("ignify", i, "Menlo-Bold", -0.04), 1)]) },
        "akkodis": Mark(.own) { t in let i = ink(t, 0x14253f); return row(-0.02, [(w("A", i, "AvenirNext-DemiBold", 0, slant: 0.24), 1), (w("KK", 0xf2a900, "AvenirNext-Heavy", -0.04, slant: 0.24), 1), (w("ODiS", i, "AvenirNext-DemiBold", 0, slant: 0.24), 1)]) },
        "akkodisw": Mark(.own) { _ in row(-0.02, [(w("A", 0xffffff, "AvenirNext-DemiBold", 0, slant: 0.24), 1), (w("KK", 0xf2a900, "AvenirNext-Heavy", -0.04, slant: 0.24), 1), (w("ODiS", 0xffffff, "AvenirNext-DemiBold", 0, slant: 0.24), 1)]) },
        "g42t": word("G42", 0x0a0a0a, "AvenirNext-Regular", tracking: -0.02),
        "star3": Mark(.mono(0x0a0a0a)) { t in let i = ink(t, 0x0a0a0a); return art(400, 400) { c, fill, _ in ring(c, i, 200, 200, 186, 186, 16); for k in 0 ..< 3 { let a = CGFloat(k) * .pi * 2 / 3 - .pi / 2; fill(i, [200 + cos(a) * 180, 200 + sin(a) * 180, 200 + cos(a + .pi / 3) * 26, 200 + sin(a + .pi / 3) * 26, 200, 200, 200 + cos(a - .pi / 3) * 26, 200 + sin(a - .pi / 3) * 26], false) } } },
        // Williams
        "atlassians": Mark(.mono(0x14161a)) { t in let i = ink(t, 0x14161a); return stack(0.07, [(atlas(i), 0.80), (w("ATLASSIAN", i, "AvenirNext-Heavy", 0.03, slant: 0.12), 1)]) },
        "atlassianl": Mark(.mono(0x14161a)) { t in let i = ink(t, 0x14161a); return row(0.25, [(atlas(i), 1), (w("ATLASSIAN", i, "AvenirNext-Heavy", 0.03), 0.92)]) },
        "barclaysl": Mark(.own) { _ in row(0.15, [(Print.logo("barclays", .flat(0xffffff)), 1), (w("BARCLAYS", 0xffffff, "GillSans-SemiBold", 0, slant: 0.18), 0.74)]) },
        "krakens": Mark(.mono(0x5b21c9)) { t in let i = ink(t, 0x5b21c9); return stack(0.07, [(art(320, 280) { c, fill, _ in
            c.setFillColor(Print.color(i)); c.beginPath(); c.move(to: CGPoint(x: 0, y: 160)); c.addArc(center: CGPoint(x: 160, y: 160), radius: 160, startAngle: .pi, endAngle: 0, clockwise: false); c.addLine(to: CGPoint(x: 320, y: 170)); c.addLine(to: CGPoint(x: 0, y: 170)); c.closePath(); c.fillPath()
            for x in [CGFloat(0), 90, 180, 270] { c.addPath(CGPath(roundedRect: CGRect(x: x, y: 140, width: 50, height: 140), cornerWidth: 25, cornerHeight: 25, transform: nil)); c.fillPath() }
        }, 0.92), (w("kraken", i, "AvenirNext-DemiBold"), 1)]) },
        "estrella": Mark(.own) { _ in art(520, 430) { c, fill, _ in
            oval(c, 0xffffff, 260, 240, 258, 180); oval(c, 0xffffff, 260, 66, 66, 64)
            c.saveGState(); c.addEllipse(in: CGRect(x: 12, y: 70, width: 496, height: 340)); c.clip(); c.setFillColor(Print.color(0x0c0c0e)); c.fill(CGRect(x: 0, y: 0, width: 520, height: 330)); c.setFillColor(Print.color(0x2f7fc6)); c.fill(CGRect(x: 0, y: 330, width: 520, height: 100)); c.restoreGState()
            oval(c, 0x0c0c0e, 260, 66, 58, 56); oval(c, 0xc8202e, 260, 66, 36, 36); set(c, Lids.star(0xffffff, points: 6), 260, 66, 44)
            set(c, w("Estrella", 0xffffff, "Luminari-Regular"), 262, 178, 340); set(c, w("Galicia", 0xffffff, "Luminari-Regular"), 262, 270, 310); set(c, w("0,0", 0xffffff, "SnellRoundhand-Bold"), 262, 366, 110)
        } },
        "monsoon": Mark(.mono(0x15171a)) { t in let i = ink(t, 0x15171a); return art(600, 330) { c, _, line in line(i, 9, [128, 250, 132, 130, 200, 40, 300, 14, 420, 50], true); set(c, w("MONSOON", i, "Copperplate-Bold", 0.02), 300, 110, 590); set(c, w("VALLEY", i, "Copperplate-Bold", 0.02), 300, 206, 320); set(c, w("— GRAPE JUICE —", i, "AvenirNext-Medium", 0.08), 300, 290, 420) } },
        "domo": word("DOMO", 0x15171a, "AvenirNext-Medium", tracking: -0.06),
        "neweras": file("newera", .mono(0x0a0a0a)),
        "wilk": Mark(.own) { _ in art(520, 330) { c, _, line in line(0x15171a, 16, [70, 20, 450, 310], false); line(0x15171a, 16, [450, 20, 70, 310], false); set(c, w("WILKINSON", 0xffffff, "AvenirNextCondensed-Heavy", 0, slant: 0.08, outline: 0x15171a), 260, 130, 500); set(c, w("SWORD", 0xffffff, "AvenirNextCondensed-Heavy", 0, slant: 0.08, outline: 0x15171a), 260, 240, 240) } },
        "albonname": Mark(.own) { _ in row(0.2, [(Flag.th.art, 0.92), (w("ALBON", 0x15171a, "AvenirNextCondensed-Heavy", 0.02, slant: 0.12), 0.86)]) },
        // Alpine
        "moser": Mark(.mono(0x16385c)) { t in let i = ink(t, 0x16385c); return moser(i) },
        "sonic": Mark(.mono(0x16385c)) { t in let i = ink(t, 0x16385c); return row(0.25, [(art(200, 200) { c, _, line in oval(c, i, 100, 100, 96, 96); c.setBlendMode(.clear); for k in 0 ..< 4 { let d = CGFloat(k); line(0, 11, [2, 96, 60 + d * 10, 60 + d * 24, 190, 10 + d * 52], true) }; c.setBlendMode(.normal) }, 1), (w("SONIC", i, "AvenirNext-Regular", 0.06, slant: 0.1), 0.42)]) },
        "etorob": Mark(.mono(0x1d3a7a)) { t in let i = ink(t, 0x1d3a7a); return art(640, 280) { c, fill, _ in set(c, w("etoro", i, "ArialRoundedMTBold"), 320, 180, 520); fill(i, [16, 10, 20, 90, 70, 120, 46, 78, 40, 50], true); fill(i, [624, 10, 620, 90, 570, 120, 594, 78, 600, 50], true) } },
        "enid": Mark(.mono(0xffffff)) { t in let i = ink(t, 0xffffff); return row(0.10, [(w("eni", i, "AvenirNext-DemiBold"), 0.66), (art(220, 200) { _, fill, line in
            // The dog with six legs, looking back.
            fill(i, [30, 84, 70, 72, 150, 78, 186, 70, 204, 92, 196, 122, 160, 124, 60, 122, 34, 116], true); fill(i, [150, 80, 160, 34, 196, 22, 206, 40, 188, 52, 196, 84], true); fill(i, [120, 40, 150, 26, 178, 30, 176, 46, 140, 52], true)
            for x in [CGFloat(46), 72, 98, 128, 156, 182] { line(i, 11, [x, 116, x - 6, 152, x + 4, 188], true) }; line(i, 9, [34, 90, 14, 66, 22, 44], true); line(i, 7, [122, 46, 96, 34, 78, 44], true)
        }, 1)]) },
        "latin": Mark(.own) { _ in row(0.18, [(art(120, 200) { _, fill, _ in fill(0x1764d8, [0, 20, 34, 0, 34, 150, 50, 200, 14, 190, 0, 160], false); fill(0x46b4f0, [40, 6, 120, 0, 120, 160, 96, 190, 40, 190], false) }, 1), (art(560, 220) { c, _, _ in set(c, w("LATIN", 0x25285a, "AvenirNext-Medium", 0.02, slant: 0.08), 150, 55, 290); set(c, w("SECURITIES", 0x25285a, "AvenirNext-Medium", 0.02, slant: 0.08), 280, 165, 556) }, 1)]) },
        "clarow": Mark(.mono(0xffffff)) { t in let i = ink(t, 0xffffff); return art(600, 260) { c, _, line in set(c, w("Claro", i, "AvenirNext-DemiBold"), 250, 170, 470); line(i, 17, [420, 60, 420, 12], false); line(i, 17, [468, 88, 520, 36], false); line(i, 17, [500, 140, 570, 132], false) } },
        "castorew": Mark(.mono(0x15171a)) { t in let i = ink(t, 0x15171a); return art(360, 360) { c, fill, _ in for s in [CGFloat(1), -1] { for k in 0 ..< 4 { let d = CGFloat(k); fill(i, [180 + s * 8, 200 - d * 6, 180 + s * (120 - d * 20), 10 + d * 34, 180 + s * (134 - d * 22), 70 + d * 34, 180 + s * 12, 250 - d * 6], true) } }; set(c, w("CASTORE", i, "AvenirNext-DemiBold", 0.16), 180, 320, 350) } },
        "mscl": Mark(.mono(0xffffff)) { t in let i = ink(t, 0xffffff); return row(0.12, [(art(240, 240) { c, fill, _ in for k in 0 ..< 16 { let a = CGFloat(k) * .pi / 8, r: CGFloat = k % 2 == 0 ? 118 : 96; fill(i, [120 + cos(a - 0.12) * 62, 120 + sin(a - 0.12) * 62, 120 + cos(a) * r, 120 + sin(a) * r, 120 + cos(a + 0.12) * 62, 120 + sin(a + 0.12) * 62], false) }; ring(c, i, 120, 120, 52, 52, 11) }, 1), (w("MSC", i, "TimesNewRomanPS-BoldMT", 0, slant: 0.1), 0.72)]) },
        // Audi
        "paulaner": Mark(.own) { _ in art(500, 500) { c, fill, line in
            oval(c, 0xead9b0, 250, 250, 249, 249); oval(c, 0x1c3a7a, 250, 250, 236, 236); oval(c, 0xead9b0, 250, 250, 158, 158); oval(c, 0xd8323a, 250, 250, 148, 148)
            c.saveGState(); c.addEllipse(in: CGRect(x: 102, y: 102, width: 296, height: 296)); c.clip()
            fill(0xead9b0, [120, 400, 140, 330, 200, 300, 260, 300, 330, 360, 350, 420], true); fill(0xf0cfa8, [220, 160, 280, 150, 320, 190, 340, 226, 316, 240, 316, 276, 280, 310, 230, 300, 206, 240], true)
            fill(0x7a4b2c, [206, 200, 230, 150, 290, 138, 322, 170, 262, 186, 240, 240, 250, 300, 220, 290, 200, 250], true); fill(0x7a4b2c, [270, 280, 320, 276, 316, 330, 290, 356, 262, 330], true); c.restoreGState()
            around(c, "PAULANER", 0xffffff, 250, 250, 180, 0, 44); around(c, "MÜNCHEN", 0xffffff, 250, 250, 180, .pi, 42)
        } },
        "perkw": Mark(.mono(0x0a0a0a)) { t in let i = ink(t, 0x0a0a0a); return art(600, 330) { c, _, line in set(c, w("perk", i, "AvenirNext-Bold"), 250, 200, 480); line(i, 15, [540, 30, 540, 130], false); line(i, 15, [490, 80, 590, 80], false) } },
        "camozzi": Mark(.own) { _ in art(500, 330) { c, _, line in set(c, w("CK", 0x15171a, "AvenirNext-Heavy", -0.1), 270, 70, 170); set(c, w("CAMOZZI", 0x15171a, "AvenirNext-Heavy", 0, slant: 0.05), 250, 200, 480); line(0xd2122e, 16, [12, 300, 488, 300], false) } },
        "visitqatar": Mark(.mono(0x15171a)) { t in let i = ink(t, 0x15171a); return stack(0.05, [(w("visit", i, "Optima-Bold", 0.10), 0.66), (w("QATAR", i, "Optima-Bold", 0.01), 1)]) },
        "icberlin": word("ic! berlin", 0xffffff, "DINAlternate-Bold", tracking: 0.02),
        "revolutw2": file("revolutw", .mono(0x0a0a0a)),
        "adminby": Mark(.mono(0x15171a)) { t in let i = ink(t, 0x15171a); return row(0.06, [(art(200, 200) { c, _, line in ring(c, i, 100, 100, 82, 82, 22); line(i, 20, [62, 104, 92, 134, 142, 70], false) }, 1), (art(330, 220) { c, _, _ in set(c, w("Admin", i, "AvenirNextCondensed-Medium", 0, slant: 0.1), 140, 62, 250); set(c, w("By Request", i, "AvenirNextCondensed-Medium", 0, slant: 0.1), 165, 165, 320) }, 0.9)]) },
        "piquadro": Mark(.mono(0x15171a)) { t in let i = ink(t, 0x15171a); return stack(0.06, [(art(120, 180) { c, _, _ in c.setStrokeColor(Print.color(i)); c.setLineWidth(11); for y in [CGFloat(10), 80] { c.addPath(CGPath(roundedRect: CGRect(x: 14, y: y, width: 92, height: 88), cornerWidth: 26, cornerHeight: 26, transform: nil)); c.strokePath() } }, 0.16), (w("PIQUADRO", i, "AvenirNext-Regular", 0.06, stretch: 1.3), 1)]) },
        "porto": Mark(.mono(0xffffff)) { t in let i = ink(t, 0xffffff); return row(0.12, [(art(200, 200) { c, _, line in c.setFillColor(Print.color(i)); c.addPath(CGPath(roundedRect: CGRect(x: 4, y: 4, width: 192, height: 192), cornerWidth: 34, cornerHeight: 34, transform: nil)); c.fillPath(); c.setBlendMode(.clear); for k in 0 ..< 3 { let y = 62 + CGFloat(k) * 42; line(0, 13, [30, y, 90, y - 18, 170, y - 30], true) }; c.setBlendMode(.normal) }, 1), (w("Porto", i, "AvenirNext-Medium", 0, slant: 0.1), 0.72)]) },
        "nexob": Mark(.mono(0x15171a)) { t in let i = ink(t, 0x15171a); return row(0.18, [(art(230, 200) { _, _, line in
            for k in 0 ..< 7 { let d = CGFloat(k); line(i, 4, [14 + d * 6, 10 + d * 4, 28 + d * 2, 194 - d * 14], false); line(i, 4, [206 - d * 2, 6 + d * 14, 216 - d * 6, 190 - d * 4], false); line(i, 6, [36 + d * 4, 12 + d * 3, 190 + d * 3, 160 + d * 5], false) }
        }, 1), (w("NEXO", i, "AvenirNext-Medium", 0.02, stretch: 1.15), 0.62)]) },
        // Haas
        "haasauto": Mark(.mono(0x15171a)) { t in w("Haas Automation Inc.", ink(t, 0x15171a), "HelveticaNeue-Medium", 0.01, stretch: 1.35) },
        "singhal": Mark(.mono(0x15171a)) { t in let i = ink(t, 0x15171a); return row(0.12, [(silhouette("lion-Lion-passant-svg", i) ?? w("♌︎", i, "HelveticaNeue"), 0.9), (stack(0.06, [(w("SINGHA", i, "AvenirNext-Heavy", 0.02), 1), (w("— LEMON SODA —", i, "AvenirNext-Medium", 0.02), 1)]), 0.86)]) },
        "vellamo": word("VELLAMO", 0x15171a, "Futura-Medium", tracking: 0.06),
        "h10": Mark(.mono(0xffffff)) { t in let i = ink(t, 0xffffff); return stack(0.05, [(w("H10", i, "Arial-Black", -0.02, slant: 0.2, stretch: 1.1), 0.9), (w("Your Trading Edge", i, "HelveticaNeue-Bold"), 1)]) },
        "tgrp": Mark(.own) { _ in
            // The badge as it is, the words white.
            let p = Print.logo("tgr"); for y in 0 ..< p.h { for x in 0 ..< p.w where Float(x) / Float(p.w) + 0.030 * Float(y) / Float(p.h) > 0.496 { let a = p.px[y * p.w + x].w; p.px[y * p.w + x] = SIMD4(a, a, a, a) } }
            return p
        },
        "haasbadge": Mark(.own) { _ in
            // The box white, the letters left to the paint under it.
            let p = crop(Print.logo("haas"), 0, 0, 1, 0.925, nil)
            for i in p.px.indices { let c = p.px[i], red = c.w > 0.01 ? step(0.25, 0.6, (c.x - c.y) / c.w) : 0; p.px[i] = SIMD4(repeating: c.w * red) }
            return p
        },
        "tgrd": Mark(.own) { _ in Print.logo("tgr") },
        "orion": Mark(.mono(0xffffff)) { t in let i = ink(t, 0xffffff); return stack(0.05, [(w("ORION180", i, "AvenirNext-Heavy", 0, slant: 0.14, stretch: 1.3), 1), (w("INSURANCE", i, "AvenirNext-Medium", 0.16), 0.95)]) },
        "orionr": Mark(.own) { _ in stack(0.05, [(row(0.05, [(w("ORION", 0xffffff, "AvenirNext-Heavy", 0, slant: 0.14, stretch: 1.3), 1), (w("180", 0xe0202e, "AvenirNext-Heavy", 0, slant: 0.14, stretch: 1.3), 1)]), 1), (w("INSURANCE", 0xffffff, "AvenirNext-Medium", 0.16), 0.95)]) },
        "mansory": Mark(.mono(0xffffff)) { t in let i = ink(t, 0xffffff); return row(0.12, [(wing(i, -1), 0.7), (w("MANSORY", i, "TimesNewRomanPS-BoldMT"), 0.8), (wing(i, 1), 0.7)]) },
        "im8": word("I·M·8", 0xd2202e, "Futura-Medium", tracking: 0.04),
        "deusx": word("DEUSX", 0xffffff, "Futura-Medium", tracking: 0.02, slant: 0.06),
        "olliew": Mark(.own) { _ in row(0.18, [(w("OLLIE", 0xffffff, "AvenirNext-Regular", 0.04), 0.7), (art(200, 200) { c, fill, _ in oval(c, 0xf4c21a, 42, 46, 32, 32); oval(c, 0xf4c21a, 158, 46, 32, 32); oval(c, 0xf4c21a, 100, 108, 88, 84); oval(c, 0x1a1a1a, 70, 92, 11, 13); oval(c, 0x1a1a1a, 130, 92, 11, 13); oval(c, 0xfff1b8, 100, 136, 42, 34); oval(c, 0x1a1a1a, 100, 122, 18, 12) }, 1), (w("BEARMAN", 0xffffff, "AvenirNext-DemiBold", 0.02), 0.7)]) },
        // Aston Martin
        "hondah": Mark(.mono(0x15171a)) { t in let i = ink(t, 0x15171a); return art(400, 240) { _, fill, _ in fill(i, [40, 0, 96, 0, 92, 60, 110, 92, 170, 104, 230, 104, 290, 92, 308, 60, 304, 0, 360, 0, 400, 236, 342, 236, 324, 170, 290, 148, 230, 142, 170, 142, 110, 148, 76, 170, 58, 236, 0, 236], false) } },
        "aramcow": Mark(.mono(0x0a7f5a)) { t in w("aramco", ink(t, 0x0a7f5a), "AvenirNext-DemiBold", -0.03, stretch: 1.12) },
        "finetwork": word("finetwork", 0xffffff, "AvenirNext-Heavy", tracking: -0.02),
        "valvolinew": Mark(.mono(0xffffff)) { t in Print.trimmed(crop(Print.logo("valvoline"), 0, 0.70, 1, 1, ink(t, 0xffffff))) },
        "cognizantl": word("cognizant", 0xffffff, "AvenirNext-DemiBold", tracking: -0.02),
        "sunreef": Mark(.mono(0xffffff)) { t in let i = ink(t, 0xffffff); return row(0.14, [(Lids.star(i, points: 5), 0.9), (w("Sunreef Yachts", i, "AvenirNext-Medium"), 0.7)]) },
        "flexicar": word("Flexicar", 0xffffff, "AvenirNext-DemiBold"),
        "maadenl": Mark(.mono(0x15171a)) { t in let i = ink(t, 0x15171a); return stack(0.06, [(art(320, 230) { c, _, line in line(i, 34, [30, 210, 30, 110, 90, 60, 220, 180, 280, 120, 230, 60, 90, 190, 30, 120], true); line(i, 34, [290, 210, 290, 120, 240, 60], true) }, 0.34), (w("MAADEN", i, "AvenirNext-DemiBold", 0.01, stretch: 1.1), 1)]) },
        "bo": word("B&O", 0x15171a, "AvenirNext-Regular", tracking: -0.12),
        "cetilar": word("Cetilar", 0x15171a, "AvenirNextCondensed-Heavy", slant: 0.18),
        "astonw": word("ASTON MARTIN", 0xffffff, "GillSans", tracking: 0.03),
        "glenfiddich": word("GLENFIDDICH", 0xffffff, "GillSans", tracking: 0.06),
        "elemis": word("ELEMIS", 0x15171a, "Futura-Medium", tracking: 0.03),
        "oakley": Mark(.mono(0xffffff)) { t in let i = ink(t, 0xffffff); return stack(0.07, [(art(300, 170) { c, _, _ in c.setFillColor(Print.color(i)); c.addEllipse(in: CGRect(x: 2, y: 2, width: 296, height: 166)); c.addEllipse(in: CGRect(x: 56, y: 40, width: 188, height: 90)); c.fillPath(using: .evenOdd) }, 0.62), (w("OAKLEY", i, "AvenirNext-Heavy", 0.10, stretch: 1.3), 1)]) },
        "alonsosign": Mark(.own) { _ in art(400, 230) { c, _, line in line(0x15171a, 9, [10, 150, 90, 120, 200, 40, 236, 14, 224, 80, 190, 110, 300, 84, 390, 76, 300, 100], true); set(c, w("ALONSO", 0x15171a, "AvenirNextCondensed-Heavy", 0, slant: 0.2), 280, 190, 150) } },
        "jcbp": Mark(.own) { _ in art(420, 260) { c, fill, _ in fill(0xf6a01a, [6, 10, 408, 0, 418, 246, 20, 258], false); fill(0x111214, [30, 34, 386, 24, 394, 222, 42, 234], false); set(c, w("JCB", 0xffffff, "AvenirNext-Heavy", -0.02), 226, 132, 260); fill(0xf6a01a, [50, 60, 82, 58, 82, 90, 50, 92], false) } },
        "strollname": Mark(.own) { _ in stack(-0.03, [(w("lance", 0xc8f000, "AvenirNextCondensed-Heavy", 0, slant: 0.35, stretch: 1.5), 0.62), (w("Stroll", 0xc8f000, "AvenirNextCondensed-Heavy", 0, slant: 0.35, stretch: 1.4), 0.9)]) },
        // Ferrari
        "zyn": word("ZYN", 0x33b5ea, "AvenirNext-Heavy", tracking: 0.01, stretch: 1.1),
        "vpower": Mark(.own) { _ in row(0.2, [(table["shell"]!.on(.light), 1), (w("V-Power", 0x15171a, "AvenirNext-Bold"), 0.66)]) },
        "vistajet": word("VISTAJET", 0x15171a, "Futura-Medium", tracking: -0.02),
        "bingx": word("BingX", 0x15171a, "AvenirNext-Bold"),
        "bitdef": Mark(.mono(0x15171a)) { t in w("Bitdefender", ink(t, 0x15171a), "AvenirNext-DemiBold", -0.01) },
        "unicreditp": Mark(.own) { _ in outlined(Print.logo("unicredit"), 0xffffff) },
        "ibmk": Mark(.own) { _ in Print.logo("ibm", .flat(0x15171a)) },
        "riva": word("Riva", 0xffffff, "SavoyeLetPlain", slant: 0.1, stretch: 1.3),
        "jb17": word("#JB17", 0xffffff, "AvenirNext-Heavy", slant: 0.25, stretch: 1.3),
        "shield": Mark(.own) { _ in clean(table["sf"]!.on(.light)) },
        // Cadillac
        "caddyteam": Mark(.mono(0xffffff)) { t in let i = ink(t, 0xffffff); return stack(0.045, [(w("CADILLAC", i, "Futura-Medium", 0.12, stretch: 1.3), 1), (w("FORMULA 1 TEAM", i, "Futura-Medium", 0.05, stretch: 1.2), 0.97)]) },
        "caddyword": word("CADILLAC", 0xffffff, "Futura-Medium", tracking: 0.12, stretch: 1.3),
        "tommyflag": Mark(.own) { _ in art(420, 330) { c, fill, _ in fill(0x1b2559, [0, 0, 420, 0, 420, 330, 0, 330], false); fill(0xffffff, [0, 84, 210, 84, 210, 246, 0, 246], false); fill(0xd2122e, [210, 84, 420, 84, 420, 246, 210, 246], false); set(c, w("TOMMY", 0xffffff, "AvenirNext-Medium", 0.5), 210, 42, 330); set(c, w("HILFIGER", 0xffffff, "AvenirNext-Medium", 0.4), 210, 288, 360) } },
        "jimbeamw": Mark(.own) { _ in stack(0.05, [(w("JIM BEAM", 0xffffff, "Rockwell-Bold", 0, stretch: 0.8), 1), (art(160, 160) { c, _, _ in oval(c, 0xc8202e, 80, 70, 64, 60); ring(c, 0x7a0f18, 80, 70, 42, 40, 7); ring(c, 0x7a0f18, 80, 70, 20, 18, 6); oval(c, 0xd8a53a, 56, 140, 14, 12); oval(c, 0xd8a53a, 104, 140, 14, 12) }, 0.38)]) },
        "mercado": Mark(.own) { _ in row(0.16, [(art(300, 220) { c, fill, line in oval(c, 0xffffff, 150, 110, 149, 109); oval(c, 0xf2b90f, 150, 110, 140, 100); fill(0xffffff, [20, 104, 90, 74, 150, 84, 214, 72, 282, 104, 220, 150, 150, 172, 84, 148], true); line(0x2d3277, 7, [30, 104, 92, 76, 150, 86, 120, 116, 150, 122, 178, 104, 226, 142], true); line(0x2d3277, 7, [84, 146, 150, 170, 220, 148, 276, 104], true) }, 1), (stack(0.03, [(w("mercado", 0xffffff, "AvenirNext-DemiBold"), 1), (w("libre", 0xffffff, "AvenirNext-DemiBold"), 0.52)]), 0.86)]) },
        "kitkat": Mark(.own) { _ in art(400, 300) { c, _, _ in c.translateBy(x: 200, y: 150); c.rotate(by: -0.22); oval(c, 0xffffff, 0, 0, 196, 118); oval(c, 0xd2122e, 0, 0, 186, 108); set(c, w("KitKat", 0xffffff, "AvenirNextCondensed-Heavy", -0.02, slant: 0.2), 0, 0, 320) } },
        "telcelw": word("telcel", 0xffffff, "AvenirNext-Bold", slant: 0.18),
        "twgw": Mark(.mono(0xffffff)) { t in w("TWG", ink(t, 0xffffff), "Didot-Bold", 0, stretch: 0.9) }
    ]

    /// Without the crumbs of what stood beside it: only parts that hold a fair share of the ink.
    static func clean(_ p: Pixels, share: Float = 0.03) -> Pixels {
        var part = [Int32](repeating: 0, count: p.px.count), sizes: [Int] = [0], total = 0
        for start in p.px.indices where part[start] == 0 && p.px[start].w > 0.25 {
            let id = Int32(sizes.count); var stack = [start], n = 0; part[start] = id
            while let i = stack.popLast() {
                n += 1; let x = i % p.w, y = i / p.w
                for (X, Y) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where X >= 0 && Y >= 0 && X < p.w && Y < p.h { let j = Y * p.w + X; if part[j] == 0, p.px[j].w > 0.25 { part[j] = id; stack.append(j) } }
            }
            sizes.append(n); total += n
        }
        // The soft rim goes with the part it touches.
        let r = max(2, p.h / 90); var out = p.px
        for y in 0 ..< p.h { for x in 0 ..< p.w {
            let i = y * p.w + x; guard p.px[i].w > 0 else { continue }
            var keep = part[i] > 0 && Float(sizes[Int(part[i])]) > share * Float(total)
            if part[i] == 0 { search: for Y in max(0, y - r) ... min(p.h - 1, y + r) { for X in max(0, x - r) ... min(p.w - 1, x + r) { let q = part[Y * p.w + X]; if q > 0, Float(sizes[Int(q)]) > share * Float(total) { keep = true; break search } } } }
            if !keep { out[i] = .zero }
        } }
        return Print.trimmed(Pixels(w: p.w, h: p.h, px: out))
    }
    private static func half(_ p: Pixels) -> Pixels { return Print.trimmed(crop(p, 0.50, 0, 1, 1, nil)) }
    /// A part of a picture, in one ink if asked.
    private static func crop(_ p: Pixels, _ x0: Float, _ y0: Float, _ x1: Float, _ y1: Float, _ ink: UInt32?) -> Pixels {
        let a = Int(Float(p.w) * x0), b = Int(Float(p.w) * x1), t = Int(Float(p.h) * y0), l = Int(Float(p.h) * y1), k = ink.map { RGB($0).v }
        var px = [SIMD4<Float>](); for y in t ..< l { for x in a ..< b { var c = p.px[y * p.w + x]; if let k { c = SIMD4(k * c.w, c.w) }; px.append(c) } }
        return Pixels(w: b - a, h: l - t, px: px)
    }
    /// A picture on its own outline, as a cut sticker.
    static func outlined(_ p: Pixels, _ hex: UInt32, _ share: Float = 0.05) -> Pixels {
        let r = max(3, Int(Float(p.h) * share)), w = p.w + r * 2, h = p.h + r * 2, k = RGB(hex).v
        var near = [Float](repeating: 0, count: w * h)
        for y in 0 ..< p.h { for x in 0 ..< p.w { near[(y + r) * w + x + r] = p.px[y * p.w + x].w } }
        // A square spread, twice, turned into a round one by its own average.
        func spread(_ v: [Float], _ dx: Int, _ dy: Int) -> [Float] { var o = v; for y in 0 ..< h { for x in 0 ..< w { var m: Float = 0; for i in -r ... r { let X = x + i * dx, Y = y + i * dy; if X >= 0, Y >= 0, X < w, Y < h { m = max(m, v[Y * w + X] * (1 - 0.55 * powf(abs(Float(i)) / Float(r), 4))) } }; o[y * w + x] = m } }; return o }
        near = spread(spread(near, 1, 0), 0, 1)
        var px = near.map { v -> SIMD4<Float> in let a = step(0.30, 0.50, v); return SIMD4(k * a, a) }
        for y in 0 ..< p.h { for x in 0 ..< p.w { let i = (y + r) * w + x + r, c = p.px[y * p.w + x]; px[i] = c + px[i] * (1 - c.w) } }
        return Pixels(w: w, h: h, px: px)
    }
    private static func atlas(_ hex: UInt32) -> Pixels { return art(300, 330) { _, fill, _ in fill(hex, [212, 0, 300, 330, 176, 330, 166, 280, 164, 200, 180, 90, 196, 40], false); fill(hex, [148, 128, 154, 230, 130, 330, 0, 330, 60, 240], false) } }
    private static func wing(_ hex: UInt32, _ s: CGFloat) -> Pixels { return art(150, 100) { _, fill, _ in for k in 0 ..< 3 { let y = CGFloat(k) * 34, l = 146 - CGFloat(k) * 36, a: CGFloat = s > 0 ? 4 : 146; fill(hex, [a, y + 4, a + s * l, y, a + s * (l - 14), y + 16, a, y + 20], false) } } }
    /// Letters round a circle; the angle is the middle of the word, clockwise from the top.
    private static func around(_ c: CGContext, _ text: String, _ hex: UInt32, _ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ middle: CGFloat, _ size: CGFloat) {
        let low = middle > 1, n = CGFloat(text.count), gap = size * 1.12 / r
        for (i, ch) in text.enumerated() {
            let p = w(String(ch), hex, "AvenirNext-Heavy"), a = low ? .pi - (CGFloat(i) - (n - 1) / 2) * gap : (CGFloat(i) - (n - 1) / 2) * gap, h = size * CGFloat(p.h) / 140, W = h * CGFloat(p.w) / CGFloat(p.h)
            c.saveGState(); c.translateBy(x: x + sin(a) * r, y: y - cos(a) * r); c.rotate(by: low ? a - .pi : a); set(c, p, 0, 0, W); c.restoreGState()
        }
    }
    static func moser(_ i: UInt32) -> Pixels {
        return stack(0.05, [(w("MOSER.WATCH", i, "Copperplate-Bold", 0.01, slant: 0.14), 1), (art(420, 520) { c, fill, line in
            line(i, 9, [14, 14, 406, 14, 406, 330, 380, 400, 260, 420, 210, 500, 160, 420, 40, 400, 14, 330, 14, 14], false)
            for k in 0 ..< 9 { let d = CGFloat(k) * 14; line(i, 6, [40, 300 - d, 210, 90 - d + 40, 380, 300 - d], false) }
            for (x, y) in [(CGFloat(80), CGFloat(76)), (340, 76), (210, 390)] { line(i, 13, [x - 26, y - 26, x + 26, y + 26], false); line(i, 13, [x + 26, y - 26, x - 26, y + 26], false); line(i, 11, [x, y - 36, x, y + 36], false) }
            set(c, w("HM", i, "Copperplate-Bold"), 210, 270, 130); set(c, w("&", i, "Copperplate-Bold"), 110, 370, 46); set(c, w("Cie", i, "Copperplate-Bold"), 312, 370, 86)
        }, 0.62)])
    }
    /// The one-colour shape of a picture on a plain ground, if the picture is there.
    static func silhouette(_ name: String, _ hex: UInt32) -> Pixels? {
        let url = Print.folder.appendingPathComponent("raw/\(name).png"); guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return Print.logo(name, .flat(hex))
    }
}
