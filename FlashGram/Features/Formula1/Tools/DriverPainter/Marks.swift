import AppKit
import simd

/// The cloth under a mark.
enum Ground { case light, dark, vivid }

/// A partner's mark and how it is printed on pale, dark and coloured cloth.
struct Mark {
    enum Ink {
        /// One ink: this one on pale cloth, white elsewhere.
        case mono(UInt32)
        /// Its own colours everywhere.
        case own
        /// Its own colours, with its dark parts turned white on dark cloth; white on coloured cloth.
        case smart
    }
    let ink: Ink
    private let draw: (Print.Tone) -> Pixels

    init(_ ink: Ink, _ draw: @escaping (Print.Tone) -> Pixels) { self.ink = ink; self.draw = draw }

    func on(_ ground: Ground) -> Pixels {
        switch (ink, ground) {
        case let (.mono(hex), .light): return draw(.flat(hex))
        case (.mono, _), (.smart, .vivid): return draw(.flat(0xffffff))
        case (.smart, .dark): return draw(.light)
        default: return draw(.own)
        }
    }

    static func file(_ name: String, _ ink: Ink, crop: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1), paper: UInt32? = nil) -> Mark {
        return Mark(ink) { Print.logo(name, $0, crop: crop, paper: paper) }
    }
    static func word(_ text: String, _ hex: UInt32, _ font: String = "HelveticaNeue-Bold", tracking: CGFloat = 0, slant: CGFloat = 0, stretch: CGFloat = 1) -> Mark {
        return Mark(.mono(hex)) { tone in
            var ink = hex
            if case let .flat(h) = tone { ink = h }
            return Print.word(text, ink, font: font, tracking: tracking, slant: slant, stretch: stretch)
        }
    }
    /// A sign with a word after it, or under it.
    static func pair(_ sign: Mark, _ word: Mark, below: Bool = false, gap: Float = 0.35, share: Float = 1) -> Mark {
        return Mark(sign.ink) { tone in
            let a = sign.draw(tone)
            var t = tone; if case .own = tone, case let .mono(hex) = word.ink { t = .flat(hex) }; if case .light = tone { t = .flat(0xffffff) }
            return Print.join(a, word.draw(t), below: below, gap: gap, share: share)
        }
    }
    /// A badge cut out of one of the pictures.
    static func lift(_ picture: String, _ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, _ ink: Ink, mono: Bool = false) -> Mark {
        return Mark(ink) { tone in
            let p = Print.lift(picture, x0, y0, x1, y1, mono: mono)
            if case let .flat(hex) = tone, mono { let k = RGB(hex).v; for i in p.px.indices { let a = p.px[i].w; p.px[i] = SIMD4(k * a, a) } }
            return p
        }
    }

    /// A mark on a sewn patch of its own.
    static func patch(_ hex: UInt32, _ mark: Mark, _ ground: Ground) -> Mark {
        return Mark(.own) { _ in
            let p = mark.on(ground), h: CGFloat = 200, w = h * CGFloat(p.w) / CGFloat(p.h), pad: CGFloat = 52
            return Print.canvas(Int(w + pad * 2), Int(h + pad * 1.5)) { c in
                let r = CGRect(x: 4, y: 4, width: w + pad * 2 - 8, height: h + pad * 1.5 - 8)
                c.setFillColor(Print.color(hex)); c.addPath(CGPath(roundedRect: r, cornerWidth: 34, cornerHeight: 34, transform: nil)); c.fillPath()
                c.interpolationQuality = .high; c.draw(p.cg, in: CGRect(x: pad, y: pad * 0.75, width: w, height: h))
            }
        }
    }

    static let table: [String: Mark] = [
        "petronas": file("petronas", .smart), "petronasw": file("petronas", .mono(0x00a19b), crop: CGRect(x: 0, y: 0.84, width: 1, height: 0.16)),
        "star": lift("Teal", 626, 568, 706, 640, .mono(0x101010), mono: true), "amg": lift("Teal", 606, 640, 742, 662, .mono(0x101010), mono: true),
        "ubs": file("ubs", .smart), "crowdstrike": file("crowdstrike", .smart), "adidas": file("adidas", .mono(0x0a0a0a)), "microsoft": file("microsoft", .smart), "ineos": file("ineos", .mono(0x0d1b3e)),
        "snapdragon": word("Snapdragon", 0xe21b22, "HelveticaNeue-Medium"), "teamviewer": file("teamviewerw", .smart), "sap": file("sapw", .own), "meta": file("metaw", .smart), "iwc": file("iwc", .mono(0x101010)),
        "hpe": file("hpe", .smart), "marriott": word("MARRIOTT BONVOY", 0x222222, "Futura-Medium", tracking: 0.05), "nu": file("nubank", .mono(0x820ad1)), "stripe": file("stripew", .mono(0x635bff)), "g42": word("G42", 0x111111, "Futura-Bold"),
        "pirelli": file("pirelli", .own), "pirelliw": Mark(.mono(0xd52b1e)) { t in let p = Print.logo("pirelli", .own, paper: 0xffdd00); if case let .flat(h) = t { let k = RGB(h).v; for i in p.px.indices { let a = p.px[i].w; p.px[i] = SIMD4(k * a, a) } }; return p },
        "hp": lift("Scarlet", 334, 541, 442, 649, .own), "shell": lift("Scarlet", 348, 648, 454, 750, .own), "sf": lift("Scarlet", 545, 542, 625, 647, .own), "cat": lift("Scarlet", 291, 503, 353, 545, .mono(0x101010), mono: true),
        "unicredit": file("unicredit", .smart), "ibm": file("ibm", .mono(0x0f62fe)), "richardmille": file("richardmille", .mono(0x101010)), "rayban": file("rayban", .own, crop: CGRect(x: 0, y: 0, width: 1, height: 0.84)), "bitdefender": word("Bitdefender", 0xed1c24, "HelveticaNeue-Bold"),
        "ceva": word("CEVA", 0x13294b, "HelveticaNeue-CondensedBlack", slant: 0.15), "peroni": word("Peroni 0.0%", 0x1a2b5c, "Snell Roundhand Bold"), "vgw": word("VGW PLAY", 0xd81e2c, "Futura-Bold"), "dxc": word("DXC", 0x111111, "Futura-Bold"),
        "mastercard": file("mastercardw", .own, crop: CGRect(x: 0, y: 0, width: 1, height: 0.8)), "mastercardp": patch(0x121214, file("mastercardw", .own, crop: CGRect(x: 0, y: 0, width: 1, height: 0.8)), .dark), "chromep": patch(0x121214, pair(file("chrome", .smart), word("Google Chrome", 0x202124, "HelveticaNeue-Medium"), gap: 0.2, share: 0.5), .dark), "dellp": patch(0x0a62b0, word("DELL Technologies", 0x0076ce, "HelveticaNeue-Medium"), .dark), "mclaren": file("mclaren", .mono(0x101010)), "okx": Mark(.mono(0x0a0a0a)) { Print.logo("okx", $0, paper: 0xffffff) }, "dell": file("dell", .mono(0x0076ce)), "chrome": pair(file("chrome", .own), word("Google Chrome", 0x202124, "HelveticaNeue-Medium"), gap: 0.2, share: 0.5),
        "cisco": file("ciscow", .mono(0x049fd9)), "airwallex": file("airwallex", .smart), "dpworld": file("dpworld", .mono(0x1e1450), crop: CGRect(x: 0, y: 0.66, width: 1, height: 0.34)), "hilton": file("hilton", .mono(0x002f61)), "monster": word("MONSTER ENERGY", 0x3f8f00, "Copperplate-Bold"), "puma": file("puma", .mono(0x0a0a0a)), "dropbox": pair(file("dropbox", .mono(0x0061ff)), word("Dropbox", 0x0061ff, "HelveticaNeue-Medium"), gap: 0.25, share: 0.75),
        "oracle": file("oraclew", .mono(0xc74634)), "bulls": lift("RB", 312, 852, 533, 948, .own), "redbullw": file("redbull", .own), "redbull": Mark(.own) { _ in Print.join(clean(table["bulls"]!.on(.light)), Print.logo("redbull"), below: true, gap: 0.10, share: 0.42) },
        "mobil1": file("mobil1", .smart), "visa": file("visaw", .mono(0x1434cb)), "tagheuer": file("tagheuer", .own), "att": file("att", .smart), "gate": word("Gate", 0x2354e6, "HelveticaNeue-Bold"), "ford": file("fordw", .own), "heineken": file("heineken", .smart), "castore": word("CASTORE", 0x111111, "Futura-Medium", tracking: 0.08),
        "siemens": file("siemens", .mono(0x009999)), "hardrock": file("hardrock", .own), "rokt": word("ROKT", 0xc20075, "Futura-Bold"), "1password": pair(file("1password", .mono(0x0a2540)), word("1Password", 0x0a2540, "HelveticaNeue-Bold"), gap: 0.2, share: 0.7), "yeti": file("yeti", .mono(0x0a2342)), "hexagon": file("hexagon", .smart), "newera": file("newera", .mono(0x0a0a0a)), "sparco": file("sparco", .own),
        "cashapp": pair(file("cashapp", .smart), word("Cash App", 0x111111, "HelveticaNeue-Medium"), gap: 0.2, share: 0.62), "tudor": word("TUDOR", 0xb01116, "Georgia-Bold", tracking: 0.06), "hugo": file("hugow", .mono(0xc8102e), crop: CGRect(x: 0, y: 0, width: 1, height: 0.74)), "salesforce": file("salesforce", .own), "randstad": file("randstad", .mono(0x2175d9)), "dynatrace": pair(file("dynatrace", .mono(0x1496ff)), word("dynatrace", 0x1a1a1a, "HelveticaNeue-Medium"), gap: 0.2, share: 0.65), "confluent": word("CONFLUENT", 0x173361, "Futura-Medium", tracking: 0.05), "nouryon": word("Nouryon", 0xf05a22, "HelveticaNeue-Bold"),
        "bwt": file("bwt", .smart), "bwtn": file("bwt", .mono(0x0a1a5a)), "alpine": file("alpinew", .mono(0x0b1a30), crop: CGRect(x: 0, y: 0, width: 1, height: 0.58)), "msc": file("msc", .mono(0x0b1f4b)), "eni": file("eni", .own), "castrol": file("castrol", .smart), "etoro": file("etoro", .mono(0x13c636)), "mercadolibre": word("mercado libre", 0x2d3277, "HelveticaNeue-Medium"), "alpinestars": file("alpinestars", .own),
        "haas": lift("Haas", 276, 822, 586, 906, .own), "haasw": lift("Haas", 276, 822, 586, 906, .mono(0xd0121f), mono: true), "tgr": file("tgr", .smart), "playngo": lift("Haas", 316, 938, 498, 992, .own), "ruckus": word("RUCKUS", 0x2b2b2b, "Futura-Medium", tracking: 0.03), "bradesco": file("bradesco", .smart), "infobip": word("infobip", 0xfc6423, "HelveticaNeue-Bold"), "mgm": word("MGM RESORTS", 0x8c6d2f, "Copperplate-Bold"), "singha": word("SINGHA", 0xb3892f, "Copperplate-Bold"), "mphasis": file("mphasis", .smart, crop: CGRect(x: 0, y: 0, width: 1, height: 0.66)), "zoomex": Mark(.own) { _ in Print.logo("zoomex") }, "commscope": file("commscope", .smart), "emburse": word("emburse", 0x1c3f3a, "HelveticaNeue-Bold"),
        "audi": file("audi", .mono(0x0a0a0a)), "revolut": file("revolutw", .mono(0x0a0a0a)), "bp": lift("Audi", 474, 860, 550, 936, .own), "qatar": lift("Audi", 466, 940, 584, 1022, .mono(0x6d1a3c), mono: true), "nexo": file("nexo", .smart), "ninjaone": word("ninjaOne", 0x0a2a3a, "HelveticaNeue-Bold"), "gillette": file("gillette", .mono(0x0b2265)), "hyatt": file("hyatt", .mono(0x0a4d8c)), "elevenlabs": file("elevenlabs", .mono(0x0a0a0a)),
        "atlassian": file("williamsw", .mono(0x0c4fd6), crop: CGRect(x: 0, y: 0, width: 1, height: 0.24)), "w": lift("Williams", 508, 696, 596, 756, .mono(0x0a4fd0), mono: true), "komatsu": file("komatsu", .mono(0x140a9a)), "duracell": file("duracell", .mono(0x1a1a1a)), "barclays": pair(file("barclays", .mono(0x00395d)), word("BARCLAYS", 0x00395d, "HelveticaNeue-Bold"), below: true, gap: 0.12, share: 0.5),
        "claude": file("claude", .smart), "kraken": word("kraken", 0x5741d9, "HelveticaNeue-Bold"), "gulf": file("gulf", .own), "betway": file("betway", .mono(0x0a0a0a)), "bny": word("BNY", 0x0b2d4e, "Georgia-Bold"), "vast": word("VAST", 0x0a0a0a, "Futura-Bold", tracking: 0.05), "wilkinson": word("WILKINSON SWORD", 0x111111, "HelveticaNeue-CondensedBlack", slant: 0.18), "stephens": file("stephens", .own),
        "aramco": lift("Aston", 270, 746, 394, 784, .mono(0x0a7f5a), mono: true), "wings": lift("Aston", 456, 734, 646, 788, .mono(0x0b3d2e), mono: true), "honda": file("honda", .mono(0xcc0000)), "valvoline": file("valvoline", .own), "boss": word("BOSS", 0x0a0a0a, "HelveticaNeue-Bold", tracking: 0.04), "cognizant": file("cognizant", .mono(0x000048)), "maaden": word("MA'ADEN", 0x1f4e79, "Futura-Bold"), "servicenow": file("servicenow", .mono(0x293e40)), "zscaler": word("zscaler", 0x0a5fd6, "HelveticaNeue-BoldItalic"), "coinbase": file("coinbase", .mono(0x0052ff)), "netapp": pair(file("netapp", .mono(0x0067c5)), word("NetApp", 0x0067c5, "HelveticaNeue-Medium"), gap: 0.25, share: 0.8), "pepperstone": word("pepperstone", 0x111111, "HelveticaNeue-Bold"), "tiktok": pair(file("tiktok", .mono(0x0a0a0a)), word("TikTok", 0x0a0a0a, "HelveticaNeue-Bold"), gap: 0.2, share: 0.7), "jcb": file("jcb", .mono(0x0a0a0a)), "xerox": file("xerox", .mono(0xd92231)), "breitling": word("BREITLING", 0x072c54, "Futura-Medium", tracking: 0.06), "arm": word("arm", 0x0091bd, "HelveticaNeue-Medium"),
        "cadillac": pair(file("cadillac", .mono(0x141416)), word("CADILLAC", 0x141416, "Futura-Medium", tracking: 0.10, stretch: 1.15), below: true, gap: 0.22, share: 0.30), "crest": file("cadillac", .mono(0x141416)), "tommy": pair(file("tommy", .own), word("TOMMY HILFIGER", 0x0a1f44, "HelveticaNeue-Medium", tracking: 0.02), gap: 0.3, share: 0.55), "twg": file("twg", .own, crop: CGRect(x: 0, y: 0, width: 1, height: 0.77)), "claro": file("claro", .own), "ifs": file("ifs", .smart), "jimbeam": Mark(.own) { _ in Print.logo("jimbeam") }, "corescientific": file("corescientific", .smart), "tenneco": file("tenneco", .mono(0x2a3f9d)), "viatris": file("viatris", .smart), "3m": file("3m", .mono(0xff0000)), "gm": file("gm", .smart), "frontieras": word("FRONTIERAS", 0x7a1f1f, "Futura-Bold", tracking: 0.03)
    ]
    static func get(_ id: String) -> Mark { guard let m = table[id] ?? ads[id] else { fatalError("no mark \(id)") }; return m }
}

extension Print {
    /// Two pictures as one: `share` is the word's height to the sign's, or its own height to its width's share when below.
    static func join(_ a: Pixels, _ b: Pixels, below: Bool, gap: Float, share: Float) -> Pixels {
        let h: Float = 260, aw = h * Float(a.w) / Float(a.h)
        if below {
            // The word as wide as asked, `share` being its height over the sign's.
            let bh = h * share, bw = bh * Float(b.w) / Float(b.h), w = max(aw, bw), total = h + bh + h * gap
            return canvas(Int(w), Int(total)) { c in
                c.interpolationQuality = .high
                c.draw(a.cg, in: CGRect(x: CGFloat((w - aw) / 2), y: CGFloat(total - h), width: CGFloat(aw), height: CGFloat(h)))
                c.draw(b.cg, in: CGRect(x: CGFloat((w - bw) / 2), y: 0, width: CGFloat(bw), height: CGFloat(bh)))
            }
        }
        let bh = h * share, bw = bh * Float(b.w) / Float(b.h), space = h * gap
        return canvas(Int(aw + space + bw), Int(h)) { c in
            c.interpolationQuality = .high
            c.draw(a.cg, in: CGRect(x: 0, y: 0, width: CGFloat(aw), height: CGFloat(h)))
            c.draw(b.cg, in: CGRect(x: CGFloat(aw + space), y: CGFloat((h - bh) / 2), width: CGFloat(bw), height: CGFloat(bh)))
        }
    }

    static let pictures = URL(fileURLWithPath: ProcessInfo.processInfo.environment["F1_PICTURES"] ?? ".")

    /// Everything in the rectangle that the cloth around it does not reach.
    static func lift(_ picture: String, _ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, mono: Bool) -> Pixels {
        let url = pictures.appendingPathComponent("Formula1Driver\(picture).png"), image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(url as CFURL, nil)!, 0, nil)!
        // Twice as large, so that the outline stays smooth.
        let cut = image.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))!, w = (x1 - x0) * 3, h = (y1 - y0) * 3
        let p = canvas(w, h) { c in c.interpolationQuality = .high; c.draw(cut, in: CGRect(x: 0, y: 0, width: w, height: h)) }
        func v(_ i: Int) -> V3 { return V3(p.px[i].x, p.px[i].y, p.px[i].z) }
        var rim = [V3]()
        for x in 0 ..< w { rim.append(v(x)); rim.append(v((h - 1) * w + x)) }
        for y in 0 ..< h { rim.append(v(y * w)); rim.append(v(y * w + w - 1)) }
        let cloth = rim.reduce(V3.zero, +) / Float(rim.count), bright = simd_dot(cloth, V3(0.3, 0.59, 0.11))
        if mono {
            let l = (0 ..< w * h).map { simd_dot(v($0), V3(0.3, 0.59, 0.11)) }, far = l.map { abs($0 - bright) }.sorted()[w * h * 97 / 100]
            for i in p.px.indices { let a = step(0.28, 0.72, abs(l[i] - bright) / far); p.px[i] = SIMD4(a, a, a, a) }
            return trimmed(p)
        }
        var outside = [Bool](repeating: false, count: w * h), stack = [Int]()
        func visit(_ i: Int) { if !outside[i], simd_length(v(i) - cloth) < 0.24 || (bright > 0.6 && v(i).min() > 0.55 && v(i).max() - v(i).min() < 0.12) { outside[i] = true; stack.append(i) } }
        for x in 0 ..< w { visit(x); visit((h - 1) * w + x) }
        for y in 0 ..< h { visit(y * w); visit(y * w + w - 1) }
        while let i = stack.popLast() { let x = i % w, y = i / w; if x > 0 { visit(i - 1) }; if x < w - 1 { visit(i + 1) }; if y > 0 { visit(i - w) }; if y < h - 1 { visit(i + w) } }
        let soft = Figure.blur(outside.map { SIMD4($0 ? 0 : 1, 0, 0, 0) }, w, h, 1)
        for i in p.px.indices { let a = step(0.45, 0.95, soft[i].x); p.px[i] = SIMD4(v(i) * a, a) }
        return trimmed(p)
    }
}
