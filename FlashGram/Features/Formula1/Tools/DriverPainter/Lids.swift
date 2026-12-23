import AppKit
import simd

/// The 22 helmets of 2026, each drawn over the coordinates of its photo in the grid's helmet gallery (see README.md).
enum Lids {
    static func star(_ hex: UInt32, points: Int = 5, hollow: Bool = false) -> Pixels {
        return Print.canvas(200, 200) { c in
            c.beginPath(); for i in 0 ..< points * 2 { let a = CGFloat(i) * .pi / CGFloat(points) + .pi / 2, r: CGFloat = i % 2 == 0 ? 96 : 40, p = CGPoint(x: 100 + cos(a) * r, y: 100 + sin(a) * r); i == 0 ? c.move(to: p) : c.addLine(to: p) }
            c.closePath(); if hollow { c.setStrokeColor(Print.color(hex)); c.setLineWidth(15); c.strokePath() } else { c.setFillColor(Print.color(hex)); c.fillPath() }
        }
    }
    static func sun() -> Pixels {
        return Print.canvas(240, 240) { c in
            c.setFillColor(Print.color(0xf2a900))
            for i in 0 ..< 16 { c.saveGState(); c.translateBy(x: 120, y: 120); c.rotate(by: CGFloat(i) * .pi / 8); c.move(to: CGPoint(x: -11, y: 40)); c.addLine(to: CGPoint(x: 0, y: 116)); c.addLine(to: CGPoint(x: 11, y: 40)); c.closePath(); c.fillPath(); c.restoreGState() }
            c.fillEllipse(in: CGRect(x: 72, y: 72, width: 96, height: 96)); c.setStrokeColor(Print.color(0x9a5b00)); c.setLineWidth(4); c.strokeEllipse(in: CGRect(x: 76, y: 76, width: 88, height: 88))
        }
    }
    /// The lion on the crown: a face in white strokes with a mane of blades, its chin towards the visor.
    static func lion(_ hex: UInt32, _ under: UInt32) -> Pixels {
        return Print.canvas(800, 900) { c in
            c.translateBy(x: 400, y: 900); c.scaleBy(x: 1, y: -1); c.setLineJoin(.miter); c.setMiterLimit(8)
            func both(_ v: [CGFloat], _ smooth: Bool, _ draw: (CGPath) -> Void) { for s in [CGFloat(1), -1] { var q = v; for i in stride(from: 0, to: q.count, by: 2) { q[i] *= s }; draw(Sketch.path(q, smooth: smooth, closed: true)) } }
            func fill(_ h: UInt32, _ v: [CGFloat], smooth: Bool = false) { both(v, smooth) { c.setFillColor(Print.color(h)); c.addPath($0); c.fillPath() } }
            // The mane: blades from the brow round to the chin.
            for (x0, y0, x1, y1, w) in [(CGFloat(30), CGFloat(210), CGFloat(70), CGFloat(10), CGFloat(46)), (90, 215, 190, 40, 46), (140, 250, 300, 110, 48), (175, 310, 370, 220, 50), (190, 380, 392, 350, 52), (190, 455, 380, 480, 52), (175, 530, 340, 610, 50), (150, 600, 280, 730, 48), (105, 660, 190, 820, 46), (45, 700, 80, 880, 44)] {
                let dx = x1 - x0, dy = y1 - y0, l = hypot(dx, dy), nx = -dy / l * w, ny = dx / l * w
                fill(hex, [x0 + nx, y0 + ny, x0 + dx * 0.6 + nx * 0.7, y0 + dy * 0.6 + ny * 0.7, x1, y1, x0 + dx * 0.45 - nx * 0.5, y0 + dy * 0.45 - ny * 0.5, x0 - nx * 0.8, y0 - ny * 0.8])
                fill(under, [x0 + nx * 0.45, y0 + ny * 0.45, x0 + dx * 0.55 + nx * 0.28, y0 + dy * 0.55 + ny * 0.28, x0 + dx * 0.86, y0 + dy * 0.86, x0 + dx * 0.42 - nx * 0.12, y0 + dy * 0.42 - ny * 0.12, x0 - nx * 0.2, y0 - ny * 0.2])
            }
            // The head.
            fill(hex, [0, 200, 110, 215, 180, 290, 196, 400, 170, 520, 130, 610, 80, 690, 0, 720], smooth: true); fill(hex, [130, 235, 190, 190, 226, 230, 210, 300, 170, 310], smooth: true)
            fill(under, [152, 250, 188, 216, 204, 240, 192, 282, 172, 288], smooth: true)
            // Brow, eyes, nose and mouth.
            fill(under, [26, 330, 60, 348, 132, 318, 160, 330, 150, 372, 104, 400, 58, 396, 40, 372]); fill(hex, [70, 366, 104, 350, 138, 352, 118, 380, 84, 386]); fill(under, [98, 354, 112, 353, 112, 382, 98, 384])
            fill(under, [14, 230, 34, 236, 24, 320, 8, 316]); fill(under, [56, 236, 80, 246, 62, 312, 46, 312]); fill(under, [98, 256, 122, 272, 96, 306, 82, 304])
            fill(under, [0, 520, 40, 508, 64, 530, 44, 566, 12, 584, 0, 586]); fill(under, [34, 420, 46, 420, 56, 500, 42, 496])
            fill(under, [0, 584, 8, 584, 9, 612, 48, 636, 92, 604, 104, 612, 60, 660, 0, 640]); fill(under, [0, 668, 40, 676, 22, 702, 0, 706])
            fill(under, [120, 470, 172, 452, 168, 468, 122, 486]); fill(under, [118, 506, 164, 506, 158, 520, 116, 520]); fill(hex, [26, 612, 40, 626, 34, 652, 24, 632])
        }
    }

    private typealias Marks = [(Float, Float, Float, Float)]
    private static func bell(_ tx: Float, _ ty: Float, _ bx: Float, _ by: Float, _ hx: Float, _ hy: Float, _ lx: Float, _ ly: Float) -> Marks { return [(0, 0.205, tx, ty), (0, -0.340, bx, by), (1.565, 0.105, hx, hy), (1.475, -0.075, lx, ly)] }
    private static func disc(_ tx: Float, _ ty: Float, _ bx: Float, _ by: Float, _ hx: Float, _ hy: Float) -> Marks { return [(0, 0.225, tx, ty), (0, -0.330, bx, by), (1.56, 0.110, hx, hy)] }
    private static func arm(_ tx: Float, _ ty: Float, _ bx: Float, _ by: Float, _ hx: Float, _ hy: Float) -> Marks { return [(0, 0.205, tx, ty), (0, -0.340, bx, by), (1.565, 0.105, hx, hy)] }

    static func lid(_ id: String) -> Lid {
        switch id {
        case "max_verstappen": return verstappen()
        case "hadjar": return hadjar()
        case "norris": return norris()
        case "piastri": return piastri()
        case "russell": return russell()
        case "antonelli": return antonelli()
        case "hamilton": return hamilton()
        case "leclerc": return leclerc()
        case "gasly": return gasly()
        case "colapinto": return colapinto()
        case "lawson": return lawson()
        case "arvid_lindblad": return lindblad()
        case "ocon": return ocon()
        case "bearman": return bearman()
        case "hulkenberg": return hulkenberg()
        case "bortoleto": return bortoleto()
        case "sainz": return sainz()
        case "albon": return albon()
        case "alonso": return alonso()
        case "stroll": return stroll()
        case "perez": return perez()
        default: return bottas()
        }
    }

    // MARK: Red Bull

    private static func bullSide(_ s: Sketch, _ sun: (CGFloat, CGFloat, CGFloat, CGFloat), _ bull: (Float, Float, Float, Float), _ word: (Float, Float, Float, Float)) {
        s.put(Mark.outlined(Mark.get("bull").on(.light), 0xffffff, 0.03), bull.0, bull.1, bull.2, bull.3)
        s.run(Mark.outlined(Print.logo("redbull"), 0xffffff, 0.06), word.0, word.1, word.2, word.3, 1.02)
    }

    private static func verstappen() -> Lid {
        let s = Sketch(.schuberth, base: 0xf3f4f6, marks: disc(402, 213, 352, 390, 738, 263), rim: [(316, 220), (300, 300), (285, 385), (277, 400), (270, 480), (285, 565), (300, 590), (335, 195), (350, 165), (375, 135), (480, 73), (540, 57), (600, 58), (640, 68), (700, 95), (740, 118), (775, 145), (818, 400), (800, 460), (750, 550)])
        // The crown, low-poly red.
        let crown: [CGFloat] = [400, 108, 430, 100, 485, 94, 540, 101, 586, 111, 556, 131, 650, 127, 700, 121, 740, 112, 830, 90, 700, 20, 480, 20, 380, 60]
        s.fill(0xc3101c, crown)
        s.inside(crown) { for (h, v) in [(UInt32(0xa50b16), [CGFloat(586), 111, 640, 80, 690, 112, 640, 127, 556, 131]), (0xdb1d29, [640, 80, 720, 84, 690, 112]), (0xb20d18, [690, 112, 760, 90, 790, 120, 700, 124]), (0xd21824, [440, 98, 500, 70, 540, 101, 485, 94])] { s.fill(h, v) } }
        s.line(0xb9bcc4, 3, [556, 131, 650, 127, 700, 121, 742, 112, 800, 100])
        s.bend(0xc3101c, 5, [547, 141, 640, 138, 720, 130, 775, 118])
        // The blue side with its lines.
        let side: [CGFloat] = [512, 207, 600, 203, 690, 199, 780, 193, 900, 180, 900, 432, 800, 440, 688, 441, 600, 449, 522, 453, 488, 404, 470, 330, 480, 230]
        s.fade(0x17398f, 0x112a78, 600, 205, 640, 450, side)
        s.bend(0x17398f, 5, [520, 196, 600, 195, 690, 190, 790, 178]); s.line(0xb9bcc4, 4, [510, 206, 600, 203, 690, 199, 790, 191])
        s.line(0xb9bcc4, 5, [520, 453, 600, 449, 688, 441, 800, 438])
        s.fill(0x17398f, [548, 503, 577, 467, 652, 468, 644, 480, 610, 480, 578, 512, 622, 512, 598, 537, 567, 539]); s.line(0xb9bcc4, 3, [648, 465, 577, 465, 546, 503, 566, 541])
        s.fill(0x17398f, [726, 545, 742, 500, 762, 470, 790, 456, 900, 440, 900, 560]); s.line(0xb9bcc4, 3, [724, 546, 741, 499, 761, 468, 790, 454])
        // The yellow sun.
        s.inside([683, 201, 780, 194, 900, 185, 900, 400, 683, 400]) { s.oval(0xf9b233, 748, 268, 63, 77) }
        // Red facets on both sides of the chin.
        let red: [CGFloat] = [396, 398, 488, 402, 509, 440, 530, 480, 563, 542, 600, 540, 650, 529, 714, 508, 760, 486, 762, 490, 716, 514, 650, 541, 600, 554, 540, 568, 480, 580, 468, 562, 444, 520, 440, 512, 424, 480, 398, 446, 410, 428]
        s.fill(0xc0101c, red)
        s.inside(red) { for (h, v) in [(UInt32(0xdb2430), [CGFloat(396), 398, 470, 400, 440, 440]), (0xa00b16, [440, 440, 470, 400, 509, 440, 480, 490]), (0xd01a26, [398, 446, 440, 440, 480, 490, 440, 512]), (0x8f0912, [480, 490, 509, 440, 563, 542, 520, 540]), (0xb20e19, [440, 512, 480, 490, 520, 540, 480, 580]), (0xd01a26, [520, 540, 563, 542, 540, 570, 490, 580])] { s.fill(h, v) } }
        s.line(0xb9bcc4, 3, [488, 402, 509, 440, 530, 480, 564, 543]); s.line(0xb9bcc4, 3, [424, 480, 445, 520, 469, 565, 478, 581])
        s.strip(0x23283a, [(0xf4f5f7, 556, 262, 650, 290), (0x2350b8, 650, 290, 735, 270)])
        s.onStrip("oracle", .dark, 314, 240, 543, 262, middle: true); s.onStrip("mobil1", .light, 568, 271, 640, 290); s.onStrip("visa", .dark, 672, 282, 712, 271)
        s.mid("redbull", .light, 368, 152, 512, 166)
        s.put("heinekenb", .light, 567, 163, 768, 148); s.put("fordracingw", .dark, 617, 226, 682, 226)
        s.put("viaplay", .light, 594, 497, 680, 487); s.put(Mark.word("DAMAC", 0, "AvenirNext-Heavy", tracking: 0.02, slant: 0.28, stretch: 1.6).on(.dark), 546, 436, 640, 433)
        s.put(Print.word("MAXVERSTAPPEN", 0x15171a, font: "AvenirNext-Bold", slant: 0.2), 696, 518, 750, 488)
        s.mid("gatesign", .light, 314, 500, 363, 502); s.mid("gateword", .light, 303, 548, 382, 552)
        bullSide(s, (0, 0, 0, 0), (762, 240, 836, 262), (684, 418, 790, 392))
        s.put("tagw", .dark, 453, 389, 582, 387, on: [.visor]); s.put(Mark.get("mauijim").on(.dark), 620, 385, 666, 378, on: [.visor])
        s.mid(plate(0x17398f, Print.word("VERSTAPPEN.COM", 0xffffff, font: "AvenirNext-DemiBold")), 318, 394, 432, 402, on: [.visor, .gasket, .paint])
        // The lion looks up from the crown.
        var l = s.lid(visor: 0x0b2f86, glow: 0x2f9fd0)
        l.decals.append(Decal(image: lion(0xf4f5f7, 0xc3101c), place: .flat(yaw: 0, pitch: 80), width: 0.70))
        return l
    }
    /// A word on a small plate of its own.
    private static func plate(_ hex: UInt32, _ p: Pixels) -> Pixels {
        return Print.canvas(900, 150) { c in
            c.setFillColor(Print.color(hex)); c.beginPath(); c.addLines(between: [CGPoint(x: 0, y: 0), CGPoint(x: 900, y: 0), CGPoint(x: 830, y: 150), CGPoint(x: 70, y: 150)]); c.closePath(); c.fillPath()
            let w: CGFloat = 680, h = w * CGFloat(p.h) / CGFloat(p.w); c.interpolationQuality = .high; c.draw(p.cg, in: CGRect(x: 110, y: (150 - h) / 2, width: w, height: h))
        }
    }

    private static func hadjar() -> Lid {
        let s = Sketch(.schuberth, bottom: true, base: 0x18203c, marks: disc(375, 882, 315, 1068, 708, 935), rim: [(285, 900), (270, 960), (256, 1050), (244, 1080), (243, 1140), (250, 1220), (270, 1250), (530, 731), (600, 740), (680, 770), (740, 810), (820, 950), (805, 1050), (735, 1230)])
        // Space: clouds, sparks, stars.
        for (h, x, y, r, a) in [(UInt32(0x6b2a80), CGFloat(560), CGFloat(770), CGFloat(110), CGFloat(0.9)), (0xd9603c, 500, 735, 60, 0.9), (0x8b3aa0, 470, 765, 90, 0.7), (0x1f5a86, 600, 860, 120, 0.7), (0x4a2a86, 420, 800, 90, 0.6), (0x9a2f6a, 560, 1120, 90, 0.9), (0xd4502f, 545, 1125, 46, 0.7), (0x274a9c, 330, 1240, 130, 0.7), (0x8a2a5a, 500, 1160, 70, 0.7), (0x1d6a9a, 660, 1070, 90, 0.7), (0x5a2a80, 470, 1200, 80, 0.7)] { s.glow(h, x, y, r, a) }
        for v in [[CGFloat(420), 755, 460, 760, 500, 785, 530, 800], [540, 740, 570, 770, 610, 760, 640, 775], [515, 1165, 540, 1130, 575, 1125, 600, 1160], [530, 1190, 560, 1140, 590, 1090]] { s.bend(0xff9ad8, 2, v, alpha: 0.8); s.bend(0xffffff, 0.8, v, alpha: 0.8) }
        for i in 0 ..< 150 { let a = CGFloat((i * 7919) % 1000) / 1000, b = CGFloat((i * 104729) % 1000) / 1000; s.oval(0xffffff, 300 + a * 500, b < 0.4 ? 730 + b * 400 : 1070 + (b - 0.4) * 330, i % 9 == 0 ? 1.6 : 0.8, i % 9 == 0 ? 1.6 : 0.8, alpha: 0.8) }
        // The forehead's frame and the flashes over the ear.
        s.line(0xc6f03c, 5, [474, 890, 492, 830, 516, 800, 548, 776, 522, 814, 600, 808, 700, 791, 726, 797])
        s.fill(0x141a33, [524, 812, 600, 806, 700, 792, 728, 797, 640, 818, 560, 830, 530, 838, 505, 860, 484, 892, 476, 890, 494, 830])
        s.fade(0xc8f53a, 0x3fae34, 540, 850, 740, 800, [486, 893, 506, 860, 530, 838, 560, 830, 640, 820, 730, 797, 752, 804, 720, 822, 640, 842, 560, 852, 530, 862, 508, 884, 500, 898]); s.line(0x9aa2ac, 3, [500, 898, 508, 884, 530, 862, 560, 852, 640, 842, 720, 822, 752, 806])
        s.fade(0x57c93e, 0x9bee3a, 650, 740, 700, 790, [624, 738, 760, 750, 780, 800, 700, 773, 640, 788, 628, 782]); s.line(0x9aa2ac, 3, [628, 784, 660, 786, 700, 773])
        s.fill(0x14284f, [500, 899, 530, 862, 640, 843, 706, 830, 724, 824, 690, 870, 660, 915, 640, 925, 610, 926]); s.glow(0x1c6a96, 590, 890, 70, 0.7); s.line(0x9aa2ac, 3, [606, 926, 640, 926, 660, 915, 690, 870, 706, 842, 726, 826])
        s.fade(0x57c93e, 0x2f8f3a, 700, 850, 780, 820, [706, 850, 726, 826, 760, 812, 790, 830, 760, 842]); s.fill(0x141a33, [690, 872, 706, 850, 760, 842, 800, 840, 800, 858, 740, 866])
        s.inside([686, 886, 740, 868, 900, 860, 900, 1100, 686, 1100]) { s.oval(0xf0b21d, 730, 950, 58, 87) }
        s.fill(0x1a2038, [690, 1036, 740, 1036, 790, 1000, 900, 900, 900, 1180, 700, 1160])
        // The green chin and the flash under the visor.
        s.fade(0x7be83a, 0xc9f55e, 380, 1060, 330, 1180, [240, 1066, 330, 1068, 440, 1070, 536, 1068, 500, 1100, 460, 1140, 418, 1184, 360, 1192, 330, 1194, 300, 1186, 262, 1175, 243, 1160]); s.line(0xe9f3ea, 3, [536, 1068, 500, 1100, 460, 1142, 420, 1184, 360, 1192])
        s.fill(0x101318, [252, 1186, 268, 1172, 330, 1176, 348, 1190, 330, 1200, 280, 1200]); s.line(0x3a4048, 2, [262, 1188, 330, 1188])
        s.fill(0x15203f, [606, 1098, 560, 1144, 520, 1180, 463, 1231, 486, 1240, 520, 1226, 560, 1184, 640, 1172, 700, 1156, 684, 1150, 590, 1164, 560, 1158]); s.line(0xc6f03c, 5, [606, 1092, 560, 1144, 520, 1182, 463, 1231, 486, 1241]); s.line(0xc6f03c, 5, [600, 1096, 556, 1160, 574, 1164, 680, 1148, 700, 1154])
        s.fade(0xa8f03a, 0x46c23a, 640, 1172, 640, 1220, [510, 1236, 540, 1206, 562, 1186, 640, 1176, 720, 1156, 750, 1142, 730, 1180, 696, 1220, 600, 1216]); s.line(0x9aa2ac, 3, [508, 1236, 540, 1206, 562, 1186, 640, 1176, 720, 1158]); s.fade(0x3fae34, 0x2f8f3a, 720, 1200, 760, 1200, [714, 1222, 740, 1178, 800, 1140, 800, 1220])
        s.strip(0x2b3040, [(0xf4f5f7, 518, 925, 620, 958), (0x2350b8, 620, 958, 706, 940)])
        s.onStrip("oracle", .dark, 287, 912, 508, 924, middle: true); s.onStrip("mobil1", .light, 531, 937, 606, 955); s.onStrip("visa", .dark, 632, 954, 682, 942)
        s.mid("redbull", .light, 334, 818, 474, 832); s.put("fordracingw", .dark, 580, 888, 640, 884)
        s.put(Mark.get("damac").on(.dark), 515, 1090, 612, 1083); s.put(Print.word("ISACK HADJAR", 0xc6f03c, font: "AvenirNext-Heavy", slant: 0.3, stretch: 1.4), 536, 1178, 680, 1158)
        bullSide(s, (0, 0, 0, 0), (752, 920, 812, 940), (674, 1100, 780, 1066))
        s.put("tagw", .dark, 407, 1050, 541, 1047, on: [.visor]); s.put(Mark.get("mauijim").on(.dark), 582, 1046, 630, 1040, on: [.visor])
        return s.lid(visor: 0x0a2c78, glow: 0x2c98cc)
    }

    // MARK: McLaren

    private static func norris() -> Lid {
        let lime: UInt32 = 0xc4ef28, ink: UInt32 = 0x0c0d0c
        let s = Sketch(.bell, base: lime, marks: bell(390, 241, 345, 389, 718, 293, 705, 338), rim: [(277, 262), (265, 330), (261, 388), (261, 410), (262, 470), (270, 530), (280, 575), (303, 245), (318, 200), (345, 150), (400, 98), (450, 71), (530, 62), (600, 72), (650, 92), (700, 122), (745, 160), (812, 350), (800, 420), (745, 555)])
        for (x, y) in [(CGFloat(300), CGFloat(480)), (430, 100), (640, 520), (760, 300), (560, 100)] { s.glow(0x7fe35a, x, y, 70, 0.35) }
        for v: [CGFloat] in [
            [392, 140, 400, 122, 424, 106, 462, 103, 476, 107, 452, 113, 430, 124, 416, 138, 402, 142], [530, 146, 548, 137, 566, 112, 578, 96, 594, 95, 604, 110, 597, 134, 566, 149, 544, 151],
            [622, 92, 660, 99, 690, 116, 666, 122, 636, 112], [716, 226, 736, 203, 766, 203, 790, 226, 778, 248, 750, 246, 738, 266, 722, 254], [270, 436, 292, 444, 326, 440, 350, 452, 350, 492, 322, 496, 292, 478, 274, 456],
            [548, 238, 553, 200, 560, 170, 580, 160, 582, 176, 570, 206, 562, 238], [360, 216, 384, 211, 402, 220, 430, 222, 456, 209, 472, 214, 456, 236, 430, 238, 404, 246, 380, 238],
            [690, 366, 712, 352, 742, 372, 722, 386], [738, 400, 750, 378, 786, 388, 790, 430, 770, 420, 752, 424], [440, 560, 428, 520, 446, 498, 486, 494, 474, 530, 470, 566], [310, 90, 350, 84, 380, 92]
        ] { s.bend(ink, 9, v, closed: true) }
        for v: [CGFloat] in [
            [452, 118, 460, 138, 490, 143, 524, 134, 546, 110, 560, 88], [488, 112, 520, 117, 540, 100, 552, 88], [336, 250, 326, 232, 336, 212, 345, 196], [462, 246, 494, 226, 508, 190, 520, 168, 534, 200, 544, 250], [500, 250, 524, 230], [324, 212, 330, 180, 352, 150],
            [325, 430, 324, 414, 350, 407, 374, 414, 378, 440], [376, 486, 374, 466, 392, 450, 440, 441, 486, 430, 522, 408, 560, 396, 640, 392], [376, 488, 400, 488, 452, 468, 520, 446, 560, 452, 590, 474, 618, 472, 634, 440, 668, 408, 720, 392], [420, 580, 420, 530, 432, 500, 480, 482, 550, 474], [476, 580, 484, 530, 498, 500, 556, 476],
            [262, 470, 276, 516, 296, 560], [265, 440, 278, 500, 300, 540], [586, 536, 580, 522, 610, 512, 648, 484, 672, 448, 706, 420, 734, 404], [586, 538, 620, 545, 656, 518, 690, 478, 722, 466, 756, 432, 790, 420], [640, 556, 660, 530, 692, 496, 716, 484, 752, 470, 780, 440], [672, 556, 694, 520, 716, 500, 752, 500, 742, 552],
            [700, 556, 712, 526, 730, 520], [668, 268, 676, 232, 700, 214, 712, 222, 704, 250, 690, 268], [640, 440, 670, 412, 706, 388, 740, 372], [745, 300, 760, 330, 750, 356, 770, 372], [760, 250, 792, 262, 806, 310, 800, 350], [770, 300, 800, 300, 800, 330, 776, 330, 776, 356, 806, 356], [262, 402, 266, 420, 262, 444], [560, 72, 600, 84, 640, 80, 700, 110, 750, 130], [420, 82, 470, 78, 520, 72]
        ] { s.bend(ink, 9.5, v) }
        s.curve(ink, [586, 262, 588, 200, 602, 158, 636, 132, 690, 129, 820, 150, 820, 196, 730, 194, 690, 206, 668, 232, 656, 290, 620, 280])
        s.strip(0x2a1d22, [(0xeef1f6, 290, 262, 506, 270), (0xeef1f6, 598, 296, 676, 310)])
        s.onStrip("mastercard", .light, 532, 281, 573, 286); s.onStrip("dropbox", .light, 610, 300, 667, 314)
        s.mid(Mark.get("okx").on(.light), 353, 176, 498, 180); s.mid("androidbot", .light, 304, 530, 398, 536); s.put("quadrant", .light, 513, 530, 564, 524)
        s.put("claw", .dark, 602, 214, 660, 218); s.run("monsterw", .dark, 628, 158, 720, 150, 0.98); s.mid(Print.word("PURE", 0x15171a, font: "AvenirNext-Bold", tracking: 0.1), 470, 80, 506, 80)
        return s.lid(visor: 0x33421c, glow: 0xa6b26a, plate: 0x1f5f6c)
    }

    private static func piastri() -> Lid {
        let red: UInt32 = 0xf23a2c, lime: UInt32 = 0xc9ef3a, edge: UInt32 = 0x86b8dc, navy: UInt32 = 0x10182c
        let s = Sketch(.bell, bottom: true, base: red, marks: bell(398, 921, 345, 1078, 714, 976, 703, 1022), rim: [(301, 930), (273, 1055), (266, 1120), (272, 1150), (283, 1215), (545, 732), (620, 742), (690, 775), (745, 1215)])
        // The crown: blue blades.
        let crown: [CGFloat] = [424, 772, 470, 744, 540, 726, 640, 730, 700, 768, 760, 800, 690, 782, 660, 784, 560, 784, 470, 782]
        s.fill(0x174e8c, crown); s.inside(crown) { for i in 0 ..< 16 { let x = 420 + CGFloat(i) * 20; s.line(0x0d1a33, 7, [x, 790, x + 46, 724]) } }
        s.bend(edge, 4, [424, 774, 470, 783, 560, 785, 640, 784, 690, 781, 730, 796])
        s.fade(0xe8ee55, lime, 460, 790, 420, 920, [420, 780, 456, 794, 540, 786, 534, 800, 520, 830, 500, 880, 488, 904, 462, 920, 380, 916, 350, 906, 346, 896, 360, 860, 384, 820]); s.bend(edge, 4, [540, 786, 534, 800, 520, 830, 500, 882, 488, 906, 462, 921, 400, 918, 358, 912, 345, 896, 360, 858, 384, 820, 420, 780])
        s.fill(0x0d0f16, [505, 897, 548, 838, 570, 805, 590, 780, 604, 764, 596, 806, 700, 800, 740, 802, 900, 840, 900, 860, 800, 874, 700, 890, 600, 898]); s.line(edge, 4, [600, 766, 588, 784, 548, 840, 505, 898, 600, 899, 700, 891, 800, 875, 860, 858]); s.line(edge, 4, [604, 760, 572, 811, 640, 810, 740, 798])
        // The dark flank with the flag.
        let flank: [CGFloat] = [574, 948, 590, 928, 620, 922, 700, 916, 760, 906, 900, 880, 900, 1050, 770, 1058, 756, 1128, 700, 1138, 640, 1142, 560, 1150, 580, 1110, 600, 1060, 640, 1000]
        s.fade(0x17213c, 0x0b0f1a, 740, 920, 700, 1130, flank); s.line(edge, 4, [574, 948, 590, 928, 620, 922, 700, 916, 760, 906, 860, 888])
        s.inside([582, 944, 594, 930, 728, 918, 720, 930, 670, 988, 640, 978]) { s.fill(0x1a2b63, [560, 900, 760, 900, 760, 1000, 560, 1000]); s.line(0xf3f4f6, 20, [580, 924, 700, 990]); s.line(0xf3f4f6, 20, [580, 978, 730, 916]); s.line(0xc8202e, 8, [580, 926, 700, 992]); s.line(0xc8202e, 8, [580, 980, 730, 918]); s.line(0xf3f4f6, 26, [640, 900, 650, 1000]); s.line(0xf3f4f6, 22, [560, 954, 740, 942]); s.line(0xc8202e, 16, [640, 900, 650, 1000]); s.line(0xc8202e, 12, [560, 954, 740, 942]) }
        for (x, y) in [(Float(778), Float(925)), (789, 939), (772, 947), (786, 975)] { s.put(star(0xf3f4f6, points: 7), x - 5, y, x + 5, y) }
        s.fade(lime, 0xe6d03a, 790, 1060, 740, 1150, [790, 1046, 850, 1036, 850, 1140, 760, 1146, 705, 1160, 692, 1142, 754, 1130, 776, 1078]); s.line(edge, 4, [850, 1036, 790, 1046, 772, 1090, 754, 1130, 692, 1142, 640, 1146])
        // Chin: lime above, red below, blue blades behind.
        s.fade(lime, 0xe8e24a, 380, 1070, 350, 1165, [262, 1062, 330, 1074, 440, 1082, 502, 1084, 486, 1112, 468, 1146, 440, 1156, 380, 1168, 330, 1168, 290, 1154, 264, 1130]); s.bend(edge, 4, [502, 1086, 486, 1112, 468, 1147, 440, 1157, 380, 1169, 330, 1169, 290, 1155, 264, 1130])
        s.fade(0xf08a2c, red, 540, 1080, 540, 1120, [504, 1084, 575, 1088, 566, 1130, 552, 1160, 520, 1170, 480, 1160, 490, 1112])
        let blades: [CGFloat] = [432, 1258, 468, 1204, 560, 1200, 640, 1196, 620, 1210, 604, 1230, 616, 1240, 520, 1262]
        for v in [blades, [548, 1168, 562, 1140, 640, 1148, 696, 1144, 706, 1160, 600, 1170, 530, 1182]] { s.fill(0x17477f, v); s.inside(v) { for i in 0 ..< 18 { let x = 420 + CGFloat(i) * 17; s.line(0x0c1730, 7, [x, 1270, x + 62, 1130]) } } }
        s.line(edge, 4, [436, 1262, 432, 1258, 468, 1204, 560, 1201, 700, 1184]); s.line(edge, 4, [575, 1088, 566, 1130, 550, 1162, 526, 1180, 620, 1172, 744, 1152, 760, 1176, 730, 1188, 690, 1200]); s.line(edge, 4, [700, 1184, 626, 1204, 604, 1230, 616, 1240])
        s.fill(0xf0a52c, [716, 1164, 742, 1156, 756, 1176, 724, 1182], alpha: 0.7); s.fill(lime, [690, 1212, 760, 1190, 752, 1214, 690, 1224])
        s.strip(0x2a1d22, [(0xeef1f6, 306, 940, 498, 950), (0xeef1f6, 585, 986, 665, 1000)])
        s.onStrip("mastercard", .light, 521, 973, 562, 978); s.onStrip("dropbox", .light, 598, 990, 660, 1004)
        s.mid(Mark.get("okx").on(.light), 363, 850, 500, 856); s.mid(Mark.get("androidbot").on(.dark), 293, 1190, 379, 1196)
        s.put("claw", .dark, 550, 855, 620, 862); s.run("monsterw", .dark, 630, 840, 740, 826, 0.98); s.put(Print.word("OSCAR", 0xf3f4f6, font: "AvenirNextCondensed-DemiBold", slant: 0.18, stretch: 1.3), 688, 1118, 756, 1107)
        return s.lid(visor: 0x6a1038, glow: 0xb84a44, plate: 0xa8481a)
    }

    // MARK: Mercedes

    private static func russell() -> Lid {
        let sky: UInt32 = 0x3ec0ea, line: UInt32 = 0x1c3fc8, ink: UInt32 = 0x101014
        let s = Sketch(.bell, base: sky, marks: bell(430, 252, 390, 412, 747, 312, 755, 358), rim: [(325, 265), (303, 385), (300, 400), (303, 470), (310, 540), (320, 575), (570, 62), (640, 72), (720, 105), (780, 150), (845, 330), (825, 430), (755, 560)])
        s.glow(0x1ea0dc, 700, 460, 120, 0.4); s.glow(0x72dcf6, 480, 130, 120, 0.5)
        // Crown: black, violet, blue.
        s.fill(ink, [440, 40, 560, 40, 760, 60, 780, 130, 700, 112, 600, 96, 540, 90]); s.inside([470, 90, 520, 68, 600, 78, 700, 92, 750, 114, 700, 112, 620, 98, 540, 90]) { s.fade(0xd83ab8, 0x2a4ad8, 490, 80, 640, 90, [440, 40, 800, 40, 800, 140, 440, 140]) }
        // The two black panels.
        for v: [CGFloat] in [[556, 188, 580, 140, 592, 130, 700, 128, 760, 128, 860, 150, 860, 184, 740, 184, 600, 184], [544, 252, 566, 210, 584, 201, 700, 203, 780, 197, 880, 200, 880, 278, 790, 280, 700, 284, 600, 280]] { s.line(line, 11, v, closed: true); s.fill(ink, v) }
        s.line(line, 4, [540, 268, 552, 228, 556, 214]); s.line(line, 5, [770, 460, 752, 460, 790, 300, 860, 290])
        // Panels low on the side and the plate on the chin.
        for v: [CGFloat] in [[566, 504, 590, 470, 600, 460, 736, 458, 706, 500, 640, 504], [560, 572, 586, 524, 690, 518, 720, 516, 690, 560, 640, 566]] { s.line(line, 9, v, closed: true); s.fill(ink, v) }
        s.line(line, 4, [760, 508, 716, 514, 690, 556]); s.bend(line, 4, [300, 476, 330, 492, 390, 502, 460, 504, 546, 494, 552, 470, 574, 448, 640, 446]); s.line(line, 5, [720, 452, 640, 446, 800, 436])
        s.bend(line, 4, [340, 448, 350, 460, 390, 465, 424, 462, 436, 448])
        s.fill(ink, [314, 508, 324, 498, 440, 516, 473, 536, 452, 578, 420, 588, 340, 582, 322, 560]); s.strip(sky)
        s.onStrip(Print.word("PETRONAS", 0x101014, font: "AvenirNext-Heavy"), 341, 276, 556, 302, middle: true); s.onStrip("adidas", .light, 588, 326, 636, 330); s.onStrip(Mark.get("g42t").on(.light), 666, 334, 706, 340)
        s.mid("star3", .light, 416, 195, 506, 195); s.put(Mark.get("solera").on(.dark), 580, 156, 780, 158); s.put(Mark.get("crowd").on(.dark), 568, 228, 776, 233)
        s.mid("nu", .dark, 338, 540, 422, 548); s.put(Mark.get("signify").on(.dark), 588, 486, 706, 478); s.put("akkodisw", .dark, 584, 546, 696, 536); s.mid("whatsapp", .light, 352, 436, 410, 440)
        s.put(Print.word("63", 0x1c3fc8, font: "AvenirNext-Bold"), 796, 370, 846, 340)
        return s.lid(visor: 0x1c3f8c, glow: 0x6f9fe0, plate: 0x1c3f9c)
    }

    private static func antonelli() -> Lid {
        let white: UInt32 = 0xe9ebf0, blue: UInt32 = 0x0f468e, green: UInt32 = 0x1fb52e, red: UInt32 = 0xee2f22, orange: UInt32 = 0xf26a21
        let s = Sketch(.bell, bottom: true, base: white, marks: bell(365, 922, 318, 1066, 694, 965, 697, 1008), rim: [(282, 940), (255, 1060), (250, 1085), (250, 1150), (262, 1200), (265, 1245), (520, 740), (600, 747), (660, 770), (740, 820), (745, 1235)])
        // Crown and the orange frame round the star.
        s.fade(0x1d56c8, 0x14307c, 420, 760, 620, 760, [380, 790, 430, 748, 520, 720, 640, 730, 700, 772, 600, 780, 530, 782, 500, 800, 470, 780])
        s.glow(0xd83ab8, 450, 750, 36, 0.8)
        s.line(orange, 13, [340, 1000, 300, 940, 316, 896, 350, 830, 400, 778]); s.fill(orange, [306, 930, 316, 896, 330, 900, 334, 906, 440, 902, 452, 888, 474, 840, 498, 794, 516, 780, 560, 776, 640, 774, 700, 782, 700, 788, 640, 782, 560, 784, 524, 790, 508, 806, 484, 850, 462, 924, 440, 926, 380, 920])
        s.line(0xffffff, 3, [700, 790, 640, 785, 560, 786, 526, 792, 510, 808]); s.fill(red, [494, 852, 520, 844, 600, 842, 700, 840, 756, 836, 766, 846, 700, 848, 600, 850, 520, 852, 496, 862, 474, 906, 464, 924, 474, 880])
        s.fade(0x1a4fc0, 0x23a3e6, 350, 800, 440, 890, [326, 894, 334, 862, 362, 816, 410, 770, 470, 766, 500, 786, 480, 826, 460, 876, 446, 892, 400, 900, 332, 903]); s.line(0xffffff, 4, [500, 786, 480, 826, 460, 877, 447, 893, 400, 901, 332, 904, 326, 894])
        // The side: blue, red, green.
        s.fill(green, [566, 943, 630, 943, 616, 958, 590, 958]); s.fill(blue, [616, 960, 632, 944, 700, 936, 820, 936, 900, 930, 900, 946, 720, 946, 640, 1000]); s.fade(0xf03a2c, 0xd8241c, 720, 960, 800, 1100, [708, 948, 820, 946, 900, 944, 900, 1106, 720, 1106, 652, 1106, 640, 1100, 700, 1040, 722, 1010, 716, 970])
        s.fill(green, [780, 1022, 900, 1018, 900, 1086, 700, 1092, 750, 1082, 764, 1062]); s.line(0xffffff, 3, [782, 1022, 766, 1062, 750, 1084, 690, 1094]); s.line(red, 8, [804, 1020, 790, 1090])
        // Below the visor.
        s.fill(blue, [440, 1070, 480, 1070, 472, 1120, 452, 1160, 430, 1206, 412, 1240, 400, 1250, 250, 1240, 240, 1150, 300, 1160, 400, 1158, 430, 1120]); s.fade(0x1764d0, 0x0c3a88, 440, 1110, 420, 1230, [440, 1070, 480, 1070, 456, 1150, 418, 1250, 404, 1250, 408, 1180, 396, 1160, 400, 1156, 440, 1120])
        s.fill(green, [474, 1070, 570, 1070, 566, 1104, 500, 1102, 474, 1130, 440, 1200, 462, 1120]); s.line(0xffffff, 3, [500, 1072, 478, 1120, 440, 1206, 470, 1140, 500, 1100, 570, 1106]); s.line(0xffffff, 3, [488, 1086, 570, 1092])
        s.fill(blue, [440, 1206, 480, 1140, 500, 1104, 510, 1104, 498, 1130, 508, 1156, 560, 1158, 760, 1150, 800, 1112, 900, 1104, 900, 1250, 420, 1250])
        s.fill(green, [432, 1246, 466, 1166, 500, 1160, 600, 1156, 750, 1152, 766, 1118, 900, 1110, 900, 1160, 780, 1172, 640, 1170, 540, 1176, 506, 1190, 464, 1246]); s.line(0xffffff, 4, [430, 1246, 466, 1165, 500, 1160, 600, 1155, 750, 1151, 768, 1116, 880, 1110]); s.line(0xffffff, 4, [466, 1246, 500, 1186, 524, 1172, 488, 1208, 540, 1180, 640, 1172, 780, 1172])
        s.fill(white, [500, 1108, 640, 1102, 670, 1108, 650, 1152, 560, 1156, 508, 1158, 498, 1130]); for i in 0 ..< 3 { let x = 662 + CGFloat(i) * 15; s.fill(0xffffff, [x + 16, 1108, x + 24, 1108, x + 2, 1152, x - 6, 1152]) }
        for i in 0 ..< 4 { let x = 646 + CGFloat(i) * 19; s.fill(red, [x + 14, 1190, x + 27, 1189, x + 13, 1222, x, 1223]) }; s.fill(red, [724, 1190, 772, 1186, 756, 1222, 706, 1222]); s.put(star(0x5fb8e8), 730, 1206, 762, 1200)
        s.fill(white, [262, 1186, 272, 1172, 380, 1170, 408, 1186, 406, 1248, 270, 1242]); s.line(0x2a49b8, 3, [274, 1112, 290, 1124, 344, 1124, 358, 1110])
        s.strip(white); s.onStrip(Print.word("PETRONAS", 0x101014, font: "AvenirNext-Heavy"), 280, 944, 461, 950, middle: true); s.onStrip("adidas", .light, 494, 972, 548, 976); s.onStrip(Mark.get("g42t").on(.light), 582, 980, 630, 984)
        s.mid(Mark.get("star3").on(.dark), 368, 860, 440, 863); s.put("solera", .light, 513, 813, 738, 812); s.put(Mark.get("crowd").on(.light), 486, 884, 722, 880)
        s.mid("nu", .light, 282, 1202, 356, 1206); s.mid("whatsapp", .light, 284, 1104, 338, 1108); s.put("signify", .light, 516, 1136, 652, 1126); s.put("akkodisw", .dark, 506, 1208, 641, 1200)
        return s.lid(visor: 0x1f4f9c, glow: 0x7fb4e8, plate: 0x16329a)
    }

    // MARK: Ferrari

    private static func hamilton() -> Lid {
        let red: UInt32 = 0xd2261c
        let s = Sketch(.bell, base: 0xe6d312, marks: bell(420, 256, 372, 417, 738, 305, 723, 350), rim: [(310, 270), (290, 390), (287, 410), (288, 460), (298, 530), (305, 570), (550, 47), (630, 52), (700, 75), (760, 110), (850, 290), (835, 380), (755, 545)])
        s.glow(0xf4ea4a, 460, 200, 130, 0.6)
        s.bend(red, 5, [383, 242, 374, 215, 376, 180, 392, 140, 414, 104, 436, 84]); s.line(red, 5, [383, 242, 366, 206, 350, 184])
        s.line(red, 6, [466, 252, 540, 214, 640, 210, 700, 206, 800, 186, 810, 172], alpha: 1); s.bend(red, 6, [466, 252, 500, 230, 516, 212, 530, 172, 560, 130, 586, 92]); s.line(red, 6, [586, 92, 563, 139, 640, 137, 720, 126, 744, 110])
        s.line(red, 6, [610, 288, 622, 276, 720, 268, 800, 248, 860, 220])
        for (y, d) in [(CGFloat(312), CGFloat(26)), (328, 30), (398, 44), (412, 48)] { s.bend(red, 4, [y > 390 ? 690 : 756, y + (y > 390 ? 8 : 0), 790, y - 8, 850, y - d]) }
        s.bend(red, 6, [288, 446, 320, 470, 380, 492, 430, 492, 500, 480, 530, 470, 560, 436, 576, 420]); s.line(red, 5, [610, 420, 560, 474, 524, 510, 570, 474, 700, 462, 800, 424, 850, 380]); s.line(red, 6, [580, 586, 516, 556, 574, 502, 700, 484, 784, 460, 800, 470])
        s.line(red, 6, [534, 596, 480, 568, 514, 536, 446, 584]); s.bend(red, 6, [298, 546, 330, 580, 380, 593, 420, 591, 450, 582])
        for (x, y) in [(Float(804), Float(284)), (812, 276), (824, 270), (786, 366), (800, 354), (818, 344), (768, 430)] { s.put(star(red, hollow: true), x - 9, y + 2, x + 13, y - 6) }
        s.strip(0xe6d312, [(0xf2f3f7, 326, 270, 536, 296)]); s.onStrip("hp", .light, 396, 288, 424, 291, middle: true); s.onStrip("richardmille", .light, 551, 309, 681, 336)
        s.mid("shield", .light, 416, 162, 498, 166); s.put("unicreditp", .light, 608, 176, 796, 152); s.put("bitdef", .light, 654, 242, 812, 216)
        s.mid("zyn", .light, 337, 446, 398, 452); s.mid("vpower", .light, 320, 530, 426, 542); s.mid("vistajet", .light, 323, 556, 430, 568)
        return s.lid(visor: 0x4a1424, glow: 0xb8823a, plate: 0x7a1018)
    }

    private static func leclerc() -> Lid {
        let red: UInt32 = 0xd3121c, white: UInt32 = 0xeeeff4, sky: UInt32 = 0x86c8ee
        let s = Sketch(.bell, bottom: true, base: white, marks: bell(392, 925, 337, 1074, 717, 992, 733, 1045), rim: [(295, 935), (264, 1060), (260, 1090), (260, 1160), (268, 1200), (278, 1265), (550, 741), (620, 748), (690, 775), (760, 820), (848, 950), (835, 1050), (745, 1245)])
        s.fade(0xe21a22, 0xbf0e18, 480, 780, 700, 960, [200, 1000, 300, 760, 520, 690, 800, 720, 900, 900, 900, 1040, 780, 1040, 740, 1046, 660, 1060, 560, 1000, 460, 960]); s.glow(0xff3a34, 380, 860, 110, 0.45)
        // Crown stripes and the hairlines.
        s.fill(white, [360, 814, 392, 776, 436, 740, 512, 730, 500, 756, 470, 786, 450, 816]); s.bend(white, 3, [484, 816, 510, 780, 560, 752]); s.bend(0xe9c9d4, 3, [386, 804, 420, 812, 520, 818, 620, 814, 724, 806]); s.bend(sky, 4, [650, 758, 672, 780, 690, 800, 724, 798])
        s.fill(sky, [552, 956, 570, 918, 586, 902, 610, 898, 760, 892, 812, 882, 838, 866, 812, 888, 760, 896, 612, 903, 596, 908, 584, 926, 570, 960]); s.bend(sky, 4, [812, 886, 850, 900, 838, 930, 800, 944, 750, 956, 716, 954]); s.fill(sky, [672, 992, 690, 962, 706, 952, 726, 954, 712, 962, 698, 980, 688, 996])
        s.fill(white, [726, 1052, 780, 1044, 850, 1032, 900, 1024, 900, 1100, 700, 1100])
        // Below: sky-blue bends and the red blade.
        s.bend(sky, 10, [508, 1096, 480, 1130, 448, 1164, 452, 1178, 480, 1180]); s.line(sky, 5, [460, 1180, 600, 1174, 720, 1162, 764, 1150, 772, 1128, 680, 1140, 616, 1148, 598, 1136]); s.fill(sky, [438, 1192, 452, 1192, 434, 1246, 410, 1274, 392, 1280, 330, 1282, 380, 1274, 402, 1258]); s.bend(sky, 4, [270, 1180, 276, 1240, 300, 1270, 340, 1282])
        s.fill(red, [654, 1250, 682, 1212, 700, 1186, 716, 1176, 780, 1164, 860, 1140, 860, 1200, 700, 1214, 678, 1240, 664, 1250]); s.line(white, 5, [690, 1212, 712, 1190, 730, 1184, 800, 1172])
        s.strip(red, [(0xf4f5f9, 306, 950, 490, 972)]); s.onStrip("hp", .light, 366, 958, 388, 960, middle: true); s.onStrip(Mark.get("richardmille").on(.dark), 516, 974, 650, 1008)
        s.mid("shield", .light, 385, 874, 466, 878); s.put("unicreditp", .light, 612, 850, 780, 844); s.put("bitdef", .dark, 660, 938, 808, 912)
        s.put("vistajet", .light, 491, 1155, 575, 1152); s.put("ibmk", .light, 494, 1228, 634, 1216); s.mid("vpower", .light, 284, 1196, 388, 1208); s.mid("bingx", .light, 292, 1232, 384, 1242); s.mid("zyn", .light, 302, 1112, 366, 1118)
        s.put(Print.word("16", 0xf4f5f9, font: "AvenirNext-Heavy", slant: 0.12, outline: 0x15171a), 752, 1034, 812, 1018); s.put("riva", .dark, 600, 1080, 658, 1086, on: [.visor, .paint]); s.put("jb17", .dark, 570, 808, 646, 808)
        return s.lid(visor: 0x4a2030, glow: 0xb87a50, plate: 0x7a1018)
    }

    // MARK: Alpine

    private static func gasly() -> Lid {
        let s = Sketch(.bell, base: 0x62cdeb, marks: bell(370, 236, 320, 385, 688, 300, 693, 345), rim: [(300, 245), (254, 375), (242, 395), (240, 440), (245, 500), (252, 555), (525, 56), (600, 65), (680, 90), (760, 140), (830, 370), (735, 555)])
        s.glow(0x94e6f4, 340, 480, 160, 0.8); s.glow(0x2aa8dc, 760, 430, 170, 0.7); s.glow(0x8fe4f4, 420, 160, 120, 0.6); s.glow(0x2aa6da, 720, 300, 110, 0.6)
        // Waves, as wind over water.
        for i in 0 ..< 30 { let k = CGFloat(i), y = 80 + k * 17, p = sin(k * 2.1) * 16, a: CGFloat = i % 3 == 0 ? 0.55 : 0.32; s.bend(0x169ad2, i % 3 == 0 ? 3.4 : 2, [235, y + 60 + p, 340, y + 22 - p, 440, y + 34 + p, 560, y + 6 - p, 690, y + 24 + p, 860, y - 6 - p], alpha: a) }
        for i in 0 ..< 14 { let k = CGFloat(i); s.bend(0x169ad2, 2.4, [430 + k * 30, 70 + k * 6, 460 + k * 28, 110 + k * 8, 560 + k * 22, 130 + k * 9, 700 + k * 12, 130 + k * 12], alpha: 0.45) }
        s.fade(0x1f94d6, 0x1a7fc6, 700, 300, 820, 350, [690, 310, 720, 298, 830, 298, 820, 346, 790, 354, 760, 398, 690, 400])
        for v: [CGFloat] in [[830, 298, 726, 298], [822, 346, 788, 353, 756, 396, 690, 398], [570, 275, 578, 246, 592, 228, 612, 226, 800, 224], [474, 250, 482, 220, 500, 172, 530, 148, 570, 140, 660, 140, 780, 146], [434, 246, 452, 190, 490, 122, 520, 92], [328, 230, 342, 180, 372, 128, 400, 100], [398, 134, 440, 134, 490, 128], [510, 402, 494, 450, 502, 468, 540, 472, 660, 470, 800, 466], [394, 418, 380, 452, 372, 500, 380, 530, 410, 546, 520, 544, 700, 538, 780, 530], [250, 418, 256, 444, 290, 456, 330, 450, 346, 420]] { s.bend(0xf2fbff, 4.5, v) }
        s.strip(0x101114); s.onStrip("mscl", .dark, 316, 254, 416, 262, middle: true); s.onStrip("enid", .dark, 551, 300, 636, 314)
        s.mid("moser", .light, 362, 180, 422, 185); s.put(Mark.outlined(Mark.get("bwt").on(.light), 0xffffff, 0.02), 650, 178, 776, 188); s.put("etorob", .light, 752, 326, 818, 324); s.put("sonic", .light, 650, 506, 726, 504)
        var l = s.lid(visor: 0x163a72, glow: 0x5a93cc, plate: 0x1a4aa0)
        l.decals.append(Decal(image: Print.canvas(90, 460) { c in for (i, h) in [UInt32(0x1b4bb0), 0xf6f8fa, 0xd8352f].enumerated() { c.setFillColor(Print.color(h)); c.fill(CGRect(x: i * 30, y: 0, width: 30, height: 460)) } }, place: .flat(yaw: 0, pitch: 56), width: 0.075))
        return l
    }

    private static func colapinto() -> Lid {
        let pink: UInt32 = 0xf0305a, sky: UInt32 = 0x55bdea, ink: UInt32 = 0x131316, white: UInt32 = 0xf0efec, blue: UInt32 = 0x1d6ad0
        let s = Sketch(.bell, bottom: true, base: white, marks: bell(387, 911, 330, 1072, 732, 976, 735, 1020), rim: [(303, 925), (270, 1060), (253, 1080), (254, 1130), (262, 1200), (270, 1250), (580, 718), (660, 728), (740, 765), (800, 805), (880, 1000), (850, 1130), (780, 1250)])
        // Triangles over the crown.
        s.inside([370, 796, 440, 740, 560, 690, 760, 720, 860, 812, 780, 802, 600, 798, 470, 796]) {
            s.fill(sky, [300, 680, 900, 680, 900, 830, 300, 830])
            for i in 0 ..< 13 { for j in 0 ..< 4 { let x = 380 + CGFloat(i) * 37 + CGFloat(j % 2) * 16, y = 716 + CGFloat(j) * 26, h = (i * 7 + j * 5) % 5, c = [pink, 0xf4f3f0, sky, pink, 0xf4f3f0][h]; s.fill(c, [x, y, x + 34, y + 6, x + 10, y + 30]); s.fill([0xf4f3f0, sky, pink, 0xf4f3f0, sky][h], [x + 34, y + 6, x + 40, y + 30, x + 10, y + 30]) } }
        }
        s.fade(0xf4506a, pink, 400, 800, 660, 810, [380, 791, 470, 796, 600, 797, 680, 800, 662, 824, 560, 820, 372, 812]); s.fill(ink, [680, 800, 790, 804, 860, 820, 900, 870, 812, 864, 802, 826, 662, 824])
        s.fill(blue, [810, 870, 900, 870, 900, 910, 808, 910]); s.fade(blue, sky, 812, 870, 860, 900, [810, 868, 900, 868, 900, 912, 806, 912])
        // Bands across the ear.
        s.fade(0xb7a58f, ink, 524, 920, 572, 920, [526, 904, 720, 906, 700, 938, 540, 934]); s.fill(ink, [562, 906, 720, 906, 700, 938, 545, 934]); s.fill(pink, [718, 910, 890, 908, 892, 938, 700, 940, 706, 924]); s.fill(sky, [520, 934, 900, 938, 900, 986, 700, 990, 600, 990]); s.fill(sky, [700, 1048, 890, 1040, 884, 1086, 700, 1088]); s.fill(blue, [850, 1086, 884, 1084, 890, 960, 896, 960, 896, 1100])
        s.fill(pink, [560, 1090, 816, 1088, 794, 1120, 520, 1122]); s.fill(ink, [520, 1122, 794, 1120, 778, 1140, 530, 1140]); s.fill(ink, [540, 1080, 572, 1080, 560, 1120, 528, 1138])
        // The chin and the slanted fields behind it.
        s.fade(pink, 0xf26a6a, 440, 1120, 300, 1150, [250, 1118, 300, 1130, 380, 1136, 470, 1136, 440, 1174, 380, 1176, 300, 1170, 256, 1150]); s.fade(ink, 0x1d1d22, 300, 1180, 420, 1240, [256, 1158, 300, 1172, 380, 1178, 440, 1172, 380, 1248, 330, 1284, 260, 1270]); s.fade(pink, ink, 410, 1156, 450, 1150, [400, 1138, 474, 1138, 440, 1176, 400, 1177])
        s.fade(blue, sky, 490, 1150, 430, 1220, [474, 1138, 530, 1138, 438, 1252, 376, 1250]); s.fade(pink, ink, 600, 1220, 690, 1220, [482, 1198, 690, 1198, 654, 1250, 438, 1254]); s.fade(blue, sky, 750, 1150, 690, 1230, [730, 1140, 778, 1140, 702, 1250, 652, 1252])
        s.fill(sky, [796, 1116, 816, 1090, 900, 1086, 900, 1110]); s.fill(pink, [760, 1256, 850, 1112, 900, 1110, 900, 1256])
        s.strip(ink); s.onStrip("mscl", .dark, 339, 934, 428, 940, middle: true); s.onStrip("enid", .dark, 600, 984, 682, 1002)
        s.mid("moser", .light, 388, 846, 472, 852); s.put(Mark.get("bwt").on(.light), 662, 860, 797, 868); s.put("etorob", .light, 792, 966, 858, 962); s.put(sun(), 838, 1012, 860, 1010)
        s.put("latin", .light, 522, 1170, 691, 1168); s.put("clarow", .dark, 472, 1232, 594, 1222); s.put("castorew", .light, 776, 1148, 800, 1146); s.put("bell", .light, 732, 1212, 798, 1208)
        return s.lid(visor: 0x1c3c84, glow: 0x7a92cc, plate: 0x2a4fae)
    }

    // MARK: Racing Bulls

    private static func swirls(_ s: Sketch, _ hex: UInt32, _ at: [(CGFloat, CGFloat, CGFloat, CGFloat)]) { for (x, y, r, a0) in at { for t in 0 ..< 3 { var v = [CGFloat](); for i in 0 ... 14 { let a = a0 + CGFloat(i) * 0.42, q = r * (1 - CGFloat(i) / 17) + CGFloat(t) * r * 0.32; v += [x + cos(a) * q, y + sin(a) * q * 0.86] }; s.bend(hex, r * 0.11, v, alpha: 0.75) } } }

    private static func lawson() -> Lid {
        let pink: UInt32 = 0xf77fc0, hot: UInt32 = 0xff2ea0, white: UInt32 = 0xe9ecf1, navy: UInt32 = 0x0f2034
        let s = Sketch(.bell, base: white, marks: bell(384, 244, 340, 390, 695, 293, 695, 340), rim: [(301, 262), (275, 375), (268, 395), (262, 450), (272, 520), (280, 560), (540, 62), (620, 72), (700, 108), (755, 550)])
        // The pink side of the crown with its curls.
        let upper: [CGFloat] = [440, 246, 460, 226, 486, 160, 520, 128, 556, 108, 600, 132, 690, 126, 780, 140, 800, 176, 730, 196, 640, 212, 520, 226, 486, 246]
        s.fade(0xfca6d4, pink, 560, 100, 640, 200, upper); s.inside(upper) { swirls(s, hot, [(480, 210, 34, 0.4), (540, 160, 44, 1.6), (700, 150, 34, 2.4), (640, 180, 38, 3.4), (760, 160, 30, 0)]) }
        s.fade(pink, 0xffd0e8, 380, 110, 340, 230, [420, 100, 398, 124, 360, 180, 330, 246, 316, 246, 340, 180, 380, 120]); s.fill(navy, [546, 121, 640, 114, 652, 120, 640, 126, 580, 134]); s.fill(navy, [668, 100, 700, 100, 740, 124, 672, 124]); s.line(hot, 4, [540, 122, 560, 100, 640, 72, 700, 92]); s.line(hot, 3, [538, 120, 640, 112])
        s.line(hot, 5, [388, 124, 440, 122, 506, 123]); s.line(hot, 4, [800, 176, 700, 200, 520, 230, 496, 262]); s.line(hot, 5, [664, 290, 672, 250, 690, 226, 730, 206, 860, 196])
        // The navy rear with the sun.
        s.fill(navy, [664, 292, 680, 246, 700, 226, 900, 190, 900, 466, 760, 470, 690, 480, 640, 470, 660, 440, 700, 400, 680, 340]); s.inside([674, 292, 690, 230, 900, 200, 900, 420, 674, 400]) { s.oval(0xd9a514, 730, 296, 74, 84) }
        s.fill(navy, [333, 246, 350, 196, 398, 126, 440, 126, 506, 125, 492, 170, 450, 246]); s.line(0xffffff, 2, [508, 126, 494, 170, 452, 246])
        // The chin, the pink arrow and the plates.
        s.fade(0xf6f8fa, white, 300, 420, 300, 500, [260, 390, 540, 392, 560, 430, 440, 442, 460, 460, 420, 520, 270, 510]); s.fill(hot, [426, 442, 500, 432, 640, 424, 672, 412, 640, 444, 560, 452, 500, 470, 468, 520, 490, 552, 440, 548, 420, 540, 430, 510, 462, 460])
        let low: [CGFloat] = [268, 516, 330, 522, 420, 522, 440, 500, 470, 520, 494, 552, 400, 562, 280, 566]; s.fill(pink, low); s.inside(low) { swirls(s, hot, [(300, 540, 26, 0), (376, 534, 22, 2), (450, 530, 24, 4)]) }; s.line(hot, 3, [268, 516, 330, 521, 414, 520, 462, 460])
        s.fill(navy, [532, 436, 560, 428, 660, 418, 660, 440, 630, 452, 540, 460]); s.line(hot, 4, [496, 556, 466, 518, 504, 468, 560, 462, 640, 450, 664, 446]); s.fill(navy, [620, 510, 700, 496, 716, 500, 700, 512, 640, 518]); s.fill(pink, [740, 470, 800, 460, 780, 540, 720, 546])
        s.strip(0xf2f3f6); s.onStrip(cash(), 312, 262, 418, 270, middle: true); s.onStrip("mobil1", .light, 526, 290, 608, 306)
        s.mid("vcarb", .dark, 368, 184, 432, 188); s.put("fordracing", .light, 551, 180, 664, 176); s.put(Mark.get("hugo").on(.light), 566, 248, 658, 242); s.put("zuru", .own2, 494, 508, 584, 504); s.put("confluent2", .light, 590, 502, 728, 482); s.put("bell", .light, 688, 512, 760, 504)
        bullSide(s, (0, 0, 0, 0), (762, 270, 850, 280), (668, 440, 780, 410))
        return s.lid(visor: 0x5a2436, glow: 0xb8788a, plate: 0x6a1f58)
    }
    private static func cash() -> Pixels { return Mark.pair(.file("cashapp", .own), .word("Cash App", 0x2a2d31, "HelveticaNeue-Medium"), gap: 0.2, share: 0.62).on(.light) }

    private static func lindblad() -> Lid {
        let sky: UInt32 = 0x35aede, lime: UInt32 = 0xc9f01e, navy: UInt32 = 0x14182f, white: UInt32 = 0xe8ebef, red: UInt32 = 0xf03c2e
        let s = Sketch(.schuberth, bottom: true, base: white, marks: disc(415, 890, 352, 1078, 730, 948), rim: [(308, 950), (288, 1050), (277, 1070), (268, 1150), (285, 1250), (545, 731), (620, 735), (700, 760), (825, 1010), (740, 1215)])
        // Crown.
        s.fill(sky, [380, 800, 440, 756, 540, 700, 760, 730, 790, 800, 740, 806, 640, 830, 560, 836, 540, 826]); s.fill(red, [680, 756, 740, 776, 790, 820, 730, 800, 712, 776]); s.fill(lime, [430, 762, 520, 740, 600, 726, 690, 744, 660, 752, 610, 754, 640, 780, 600, 782, 560, 762, 480, 760]); s.line(navy, 4, [540, 748, 610, 762, 650, 790, 692, 826]); s.line(lime, 5, [610, 762, 650, 786, 690, 820]); s.line(lime, 5, [526, 838, 600, 830, 680, 816, 740, 800])
        s.fade(0xffffff, sky, 560, 850, 500, 800, [520, 842, 640, 832, 740, 806, 800, 800, 800, 850, 700, 864, 600, 884, 504, 888]); s.fill(white, [560, 846, 660, 834, 750, 806, 800, 810, 790, 846, 700, 862, 600, 880, 510, 886])
        s.fill(lime, [500, 890, 600, 884, 700, 870, 750, 858, 706, 890, 690, 930, 680, 948, 640, 952, 560, 926, 494, 912]); s.line(navy, 4, [504, 888, 600, 882, 700, 866, 790, 840]); s.fill(sky, [712, 884, 780, 846, 850, 836, 850, 870, 780, 880, 744, 920, 690, 940]); s.line(navy, 4, [678, 948, 696, 900, 720, 876, 784, 846]); s.line(lime, 4, [742, 920, 756, 886, 800, 868, 850, 860])
        // The navy panel in front and the rear.
        s.fill(navy, [357, 888, 380, 830, 440, 762, 470, 756, 540, 764, 568, 774, 530, 830, 506, 880, 498, 908, 420, 892]); s.line(lime, 4, [498, 908, 506, 880, 530, 830, 570, 776]); s.line(lime, 4, [355, 888, 378, 830, 438, 762]); s.line(navy, 3, [330, 880, 346, 860, 354, 870]); s.fill(lime, [330, 884, 352, 866, 356, 890])
        s.fill(navy, [700, 940, 760, 880, 900, 860, 900, 1140, 760, 1146, 700, 1160, 640, 1166, 566, 1162, 596, 1086, 640, 1070]); s.inside([712, 1040, 744, 930, 760, 884, 900, 860, 900, 1100, 712, 1100]) { s.oval(0xd9940f, 752, 970, 56, 82) }
        // Chin: blue, lime edges, red lip.
        s.fill(sky, [277, 1066, 340, 1078, 490, 1090, 474, 1130, 440, 1152, 390, 1164, 356, 1190, 330, 1198, 300, 1170, 276, 1140]); s.line(lime, 4, [276, 1138, 300, 1170, 330, 1198, 392, 1184]); s.line(lime, 5, [496, 1086, 462, 1140, 440, 1152, 400, 1150, 560, 1160, 600, 1150]); s.fill(sky, [540, 1090, 594, 1088, 570, 1160, 480, 1158, 524, 1140]); s.fill(white, [496, 1090, 540, 1088, 530, 1130, 470, 1148]); s.line(lime, 5, [596, 1086, 566, 1162])
        s.fade(sky, white, 340, 1230, 340, 1200, [272, 1180, 330, 1200, 392, 1188, 470, 1186, 448, 1232, 380, 1234, 300, 1222, 272, 1206]); s.line(lime, 5, [440, 1176, 600, 1166]); s.line(lime, 4, [272, 1206, 300, 1222, 380, 1234, 446, 1232, 474, 1186])
        s.fill(red, [270, 1212, 300, 1226, 380, 1238, 450, 1234, 470, 1206, 600, 1186, 560, 1196, 530, 1220, 504, 1258, 400, 1290, 290, 1270]); s.fill(navy, [474, 1190, 600, 1172, 660, 1166, 740, 1160, 620, 1196, 600, 1196, 480, 1202]); s.fill(sky, [536, 1218, 600, 1206, 580, 1240, 504, 1256]); s.line(lime, 4, [504, 1258, 534, 1218, 600, 1204]); s.fill(lime, [596, 1236, 630, 1200, 720, 1172, 760, 1156, 700, 1200, 680, 1226]); s.fill(sky, [668, 1228, 690, 1198, 760, 1174, 730, 1222]); s.fill(red, [714, 1226, 760, 1192, 760, 1220])
        s.strip(0xf4f5f7); s.onStrip(cash(), 333, 914, 482, 928, middle: true); s.onStrip("mobil1", .light, 626, 980, 700, 962)
        s.mid("vcarb", .dark, 402, 824, 490, 828); s.put("fordracing", .light, 593, 852, 692, 854); s.put(Mark.get("hugo").on(.light), 582, 908, 682, 898); s.put(chip(Mark.get("confluent2").on(.light)), 509, 1190, 650, 1168); s.put(Print.word("A.LINDBLAD", 0xf4f5f7, font: "AvenirNextCondensed-Heavy", slant: 0.35, outline: 0x14182f, stretch: 1.4), 616, 1208, 722, 1176)
        bullSide(s, (0, 0, 0, 0), (770, 930, 826, 950), (657, 1120, 770, 1080))
        return s.lid(visor: 0x0c2468, glow: 0x3a78d8)
    }
    /// A mark on a white label with round ends.
    private static func chip(_ p: Pixels) -> Pixels {
        let h: CGFloat = 200, w = h * CGFloat(p.w) / CGFloat(p.h)
        return Print.canvas(Int(w + 60), 240) { c in c.setFillColor(Print.color(0xf4f5f7)); c.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: w + 60, height: 240), cornerWidth: 118, cornerHeight: 118, transform: nil)); c.fillPath(); c.fill(CGRect(x: 120, y: 30, width: w - 60, height: 180)); c.interpolationQuality = .high; c.draw(p.cg, in: CGRect(x: 30, y: 20, width: w, height: h)) }
    }

    // MARK: Haas

    private static func ocon() -> Lid {
        let line: UInt32 = 0xf4c9c6
        let s = Sketch(.bell, base: 0xe02a22, marks: bell(410, 238, 360, 388, 739, 290, 745, 330), rim: [(315, 250), (283, 380), (275, 400), (278, 460), (285, 530), (295, 575), (570, 56), (640, 64), (720, 100), (780, 150), (855, 300), (838, 430), (770, 555)])
        s.fade(0xef3a26, 0xb81420, 380, 300, 800, 340, [200, 0, 900, 0, 900, 700, 200, 700]); s.glow(0xff5a34, 420, 160, 120, 0.5)
        s.fill(0xc21420, [532, 214, 600, 202, 800, 196, 806, 226, 700, 226, 560, 228]); s.fill(0xc81722, [606, 440, 640, 468, 820, 460, 840, 470, 800, 484, 660, 498, 620, 500, 602, 470])
        for v: [CGFloat] in [[354, 234, 362, 190, 390, 130, 420, 96, 460, 84], [470, 234, 490, 224, 498, 196, 510, 150, 540, 106, 602, 74], [518, 232, 530, 170, 560, 120, 600, 92, 650, 82, 700, 98], [518, 232, 534, 206, 600, 202, 700, 202, 798, 196, 802, 234, 806, 160, 780, 140], [540, 244, 600, 238, 750, 238, 640, 228, 550, 226, 700, 224, 860, 212], [424, 104, 440, 112, 460, 118, 520, 112, 560, 96], [452, 96, 480, 84, 560, 88], [610, 100, 620, 114, 700, 116, 760, 110], [640, 270, 646, 254, 680, 246, 684, 262, 678, 280]] { s.line(line, 4, v) }
        for v: [CGFloat] in [[590, 390, 580, 430, 550, 480, 520, 520, 502, 552, 520, 500, 520, 480, 482, 450, 512, 442, 440, 444], [606, 440, 640, 470, 820, 458], [602, 470, 620, 502, 660, 498, 820, 484], [610, 428, 604, 470, 560, 520, 546, 548, 556, 566], [664, 470, 650, 496], [720, 404, 740, 402, 760, 366, 860, 356], [742, 400, 860, 390], [752, 260, 782, 266, 780, 306, 806, 306], [780, 556, 784, 510, 840, 494], [280, 450, 300, 458, 440, 462]] { s.line(line, 4, v) }
        s.strip(0xc91a2a); s.onStrip(Mark.get("haasauto").on(.dark), 316, 262, 506, 280, middle: true); s.onStrip(Mark.get("singhal").on(.dark), 543, 280, 630, 294); s.onStrip(Mark.get("vellamo").on(.dark), 640, 294, 698, 308)
        s.mid("haasbadge", .light, 388, 158, 488, 163); s.put(Mark.get("tgrp").on(.dark), 594, 166, 770, 160); s.mid(Mark.get("tgrp").on(.dark), 300, 516, 414, 524); s.mid("playngo", .light, 314, 550, 398, 556); s.mid(Mark.get("h10").on(.dark), 314, 418, 384, 424)
        s.put(Mark.get("orion").on(.dark), 583, 530, 700, 522); s.put("bell", .light, 706, 520, 778, 516); s.put(Mark.get("mansory").on(.dark), 678, 438, 776, 434); s.put(wheel(0xf4f5f7, 0xc81722), 800, 332, 844, 324)
        return s.lid(visor: 0x382a38, glow: 0x86707e, plate: 0x8a5a14)
    }
    /// Haas' ring with the H across it.
    private static func wheel(_ hex: UInt32, _ under: UInt32) -> Pixels {
        return Print.canvas(300, 300) { c in
            c.setStrokeColor(Print.color(hex)); c.setLineWidth(26); c.strokeEllipse(in: CGRect(x: 20, y: 20, width: 260, height: 260)); c.setFillColor(Print.color(hex)); c.fillEllipse(in: CGRect(x: 58, y: 58, width: 184, height: 184))
            c.setStrokeColor(Print.color(under)); c.setLineWidth(20); for v in [[CGFloat(118), 70, 134, 236], [172, 64, 188, 232], [60, 138, 240, 158]] { c.move(to: CGPoint(x: v[0], y: v[1])); c.addLine(to: CGPoint(x: v[2], y: v[3])); c.strokePath() }
        }
    }

    private static func bearman() -> Lid {
        let blue: UInt32 = 0x16388a, lime: UInt32 = 0xc9ea12, white: UInt32 = 0xe3e6ee, navy: UInt32 = 0x141c4c
        let s = Sketch(.bell, bottom: true, base: blue, marks: bell(385, 929, 338, 1074, 710, 970, 722, 1015), rim: [(283, 940), (247, 1060), (247, 1090), (245, 1120), (256, 1200), (262, 1250), (540, 729), (600, 738), (680, 770), (745, 810), (820, 1050), (740, 1250)])
        s.glow(0x2248a4, 420, 900, 130, 0.7); s.fade(0x182a70, navy, 700, 900, 780, 1200, [640, 880, 900, 860, 900, 1260, 560, 1260, 600, 1160])
        s.fill(navy, [500, 790, 620, 776, 740, 790, 760, 800, 700, 812, 600, 826, 520, 830], alpha: 0.5)
        s.fill(lime, [412, 766, 440, 750, 500, 744, 470, 760]); s.fill(lime, [490, 764, 540, 748, 620, 744, 700, 776, 680, 780, 600, 776]); s.fill(blue, [580, 752, 610, 752, 620, 766]); s.line(white, 5, [516, 776, 492, 814, 600, 796, 560, 806]); s.bend(white, 4, [576, 826, 590, 806, 630, 790])
        s.fill(lime, [330, 850, 306, 920, 296, 936, 304, 890]); s.fill(lime, [506, 932, 536, 846, 552, 838, 640, 828, 740, 808, 800, 800, 820, 846, 740, 868, 660, 888, 626, 894, 604, 906, 586, 956, 540, 946])
        s.fill(white, [650, 978, 668, 916, 682, 906, 760, 892, 830, 870, 900, 890, 900, 1060, 800, 1080, 740, 1098, 664, 1106, 640, 1096, 690, 1060, 780, 1050, 812, 1036, 820, 990, 812, 930, 780, 930, 700, 940, 680, 954]); s.fill(navy, [690, 946, 780, 930, 812, 932, 820, 990, 810, 1036, 760, 1050, 690, 1056])
        s.fill(lime, [470, 1072, 560, 1072, 574, 1110, 588, 1130, 700, 1112, 820, 1076, 900, 1056, 900, 1066, 820, 1086, 700, 1122, 560, 1150, 506, 1154, 490, 1130, 470, 1096]); s.line(white, 5, [474, 1126, 486, 1160, 506, 1180, 560, 1178, 700, 1148, 812, 1110]); s.line(lime, 6, [464, 1256, 560, 1236, 700, 1206, 780, 1188]); s.line(white, 4, [700, 1236, 770, 1214])
        s.fill(0x16307c, [262, 1160, 330, 1200, 300, 1230, 262, 1220]); s.fill(0x16307c, [420, 1170, 480, 1150, 450, 1210, 370, 1240])
        s.fill(lime, [247, 1074, 264, 1072, 258, 1100, 250, 1116])
        s.strip(0xf4f5f8); s.onStrip(Mark.get("haasauto").on(.light), 290, 946, 474, 958, middle: true); s.onStrip(Mark.get("singhal").on(.light), 513, 966, 600, 980); s.onStrip(Mark.get("vellamo").on(.light), 610, 982, 667, 994)
        s.mid("haasbadge", .light, 376, 806, 472, 812); s.put(Mark.get("tgrd").on(.light), 608, 860, 764, 838); s.mid(Mark.get("tgrp").on(.dark), 274, 1192, 388, 1200); s.mid("playngo", .light, 286, 1240, 364, 1244); s.mid(Mark.get("h10").on(.dark), 290, 1094, 358, 1098)
        s.put("im8", .light, 492, 1101, 552, 1101); s.put("orionr", .dark, 469, 1206, 604, 1196); s.put(Mark.get("deusx").on(.dark), 656, 1186, 772, 1172); s.put("olliew", .dark, 684, 1136, 796, 1112); s.put(wheel(0xf4f5f7, navy), 760, 988, 816, 980)
        return s.lid(visor: 0x1e252e, glow: 0x5c6874, plate: 0x1a3a8c)
    }

    // MARK: Audi

    private static func hulkenberg() -> Lid {
        let white: UInt32 = 0xedeef0, orange: UInt32 = 0xf5441f, ink: UInt32 = 0x17181a, grey: UInt32 = 0x9c9e9f
        let s = Sketch(.schuberth, base: white, marks: disc(427, 203, 372, 382, 755, 260), rim: [(305, 220), (290, 270), (273, 370), (275, 400), (264, 450), (263, 490), (278, 560), (300, 585), (620, 62), (700, 92), (760, 130), (817, 350), (800, 460), (745, 550)])
        // The silver middle with its orange edge.
        s.fade(0xb4b6b7, grey, 380, 200, 640, 60, [320, 214, 346, 160, 400, 100, 470, 40, 700, 30, 720, 90, 690, 96, 640, 100, 604, 130, 582, 170, 568, 220, 540, 222])
        s.bend(ink, 11, [570, 222, 584, 176, 606, 138, 640, 108, 676, 98, 720, 100]); s.bend(orange, 6, [577, 222, 590, 180, 612, 142, 644, 114, 678, 104, 720, 106]); s.bend(orange, 3, [330, 214, 352, 160, 378, 124])
        s.fill(0xf2603c, [404, 113, 456, 109, 450, 121, 404, 125]); s.fill(0xf2603c, [477, 109, 534, 114, 530, 128, 474, 119])
        for v: [CGFloat] in [[600, 135, 612, 156, 652, 150], [636, 218, 622, 184, 644, 166], [580, 214, 634, 220, 584, 206]] { s.line(ink, 4, v) }
        func bigStar(_ v: [CGFloat]) { s.fade(0xcfcac0, 0xe6e2da, v[0], v[1], v[4], v[5], v); s.line(ink, 5, v, closed: true) }
        bigStar([746, 186, 762, 210, 798, 206, 766, 224, 772, 246, 740, 232, 708, 246, 722, 220, 706, 216, 736, 214]); bigStar([556, 398, 600, 406, 616, 384, 634, 398, 672, 398, 640, 420, 642, 468, 612, 442, 560, 470, 596, 424])
        // The lights of the chin.
        s.fill(grey, [270, 396, 340, 390, 530, 392, 518, 440, 440, 446, 372, 470, 350, 474, 330, 460, 284, 434]); s.fade(0xd6d8d8, 0x8c8e8f, 440, 400, 500, 436, [444, 394, 524, 394, 512, 432, 440, 440]); s.fill(orange, [330, 396, 460, 390, 436, 440, 376, 468, 350, 474, 330, 456, 314, 440]); s.line(ink, 6, [282, 434, 330, 456, 356, 474, 380, 464, 440, 446, 514, 438, 526, 394]); s.line(orange, 3, [284, 438, 330, 462, 356, 479, 382, 469, 442, 451, 518, 443, 531, 394])
        s.fill(white, [336, 456, 362, 480, 386, 462, 372, 456, 350, 460])
        for v: [CGFloat] in [[814, 360, 730, 358, 724, 392], [810, 400, 790, 408], [780, 432, 722, 434, 700, 450, 668, 500], [800, 440, 780, 480, 712, 484, 696, 512], [770, 512, 740, 530, 736, 552], [646, 540, 642, 550]] { s.bend(0xf0564a, 3, v) }
        s.strip(0xf2f3f7, [(0x1a1f28, 736, 260, 770, 260)]); s.onStrip("audi", .light, 374, 222, 472, 226, middle: true); s.onStrip("audi", .light, 562, 250, 666, 270)
        s.mid(Mark.get("revolutw2").on(.light), 366, 158, 550, 166); s.put("perkw", .light, 645, 188, 722, 178); s.run("nexob", .light, 652, 124, 700, 121, 0.50); s.put(Mark.get("revolutw2").on(.light), 690, 412, 786, 400)
        s.put("visitqatar", .light, 454, 522, 568, 514); s.put("camozzi", .own2, 612, 512, 676, 510); s.put("adminby", .light, 696, 520, 758, 518); s.mid("adidas", .light, 334, 510, 378, 514); s.mid("audi", .light, 312, 548, 414, 554); s.put(Mark.get("castrol").on(.light), 776, 336, 840, 330)
        s.put(Mark.get("icberlin").on(.dark), 589, 365, 666, 364, on: [.visor])
        var l = s.lid(visor: 0x101216, mirror: 0.75)
        l.decals.append(Decal(image: Mark.get("paulaner").on(.light), place: .flat(yaw: 0, pitch: 70), width: 0.46))
        return l
    }

    private static func bortoleto() -> Lid {
        let green: UInt32 = 0x149a45, yellow: UInt32 = 0xf2d21a, navy: UInt32 = 0x171d38, white: UInt32 = 0xeef0ef
        let s = Sketch(.bell, bottom: true, base: white, marks: bell(387, 919, 337, 1074, 729, 988, 726, 1040), rim: [(301, 935), (268, 1050), (257, 1080), (255, 1120), (263, 1200), (268, 1235), (540, 722), (620, 728), (700, 755), (780, 810), (755, 1250)])
        // Crown: yellow with golden wings.
        s.fill(yellow, [540, 690, 760, 700, 800, 800, 706, 804, 700, 784, 640, 782, 556, 778, 550, 756, 530, 748]); s.line(green, 5, [530, 746, 550, 756, 552, 778, 640, 783, 700, 786, 708, 806, 770, 804])
        for i in 0 ..< 9 { let k = CGFloat(i); s.fill(0x9a7a1c, [570 + k * 6, 742 + k * 2, 620 + k * 14, 734 + k * 5, 650 + k * 15, 756 + k * 6, 612 + k * 12, 746 + k * 5, 584 + k * 8, 752 + k * 3]) }
        s.fill(yellow, [440, 748, 480, 734, 470, 750, 430, 762]); s.line(green, 4, [430, 764, 470, 750, 500, 742])
        // Green band and the navy side.
        s.fill(green, [330, 912, 344, 870, 362, 838, 400, 844, 500, 862, 620, 870, 740, 864, 810, 856, 900, 850, 900, 872, 740, 878, 610, 872, 580, 896, 510, 942, 420, 930]); s.line(green, 5, [362, 838, 440, 852, 560, 868, 680, 868, 810, 856])
        s.fill(navy, [512, 946, 556, 892, 580, 880, 640, 874, 740, 872, 816, 860, 900, 850, 900, 920, 800, 924, 740, 932, 708, 950, 676, 1004, 640, 1000, 560, 962]); s.line(0xffffff, 6, [514, 948, 556, 894, 578, 882, 616, 870]); s.line(0xffffff, 5, [676, 1004, 706, 948, 726, 936, 800, 928, 860, 916])
        s.fill(yellow, [680, 1000, 710, 950, 730, 938, 776, 936, 752, 978, 748, 1010, 900, 1002, 900, 1060, 760, 1086, 712, 1092, 700, 1040]); s.fill(green, [780, 936, 900, 922, 900, 994, 748, 1006, 754, 976]); s.line(0xffffff, 4, [748, 1008, 800, 1004, 900, 994]); s.line(green, 6, [710, 1092, 760, 1086, 860, 1066])
        s.fill(navy, [640, 1100, 720, 1094, 780, 1086, 900, 1064, 900, 1150, 720, 1164, 600, 1174, 640, 1130]); s.line(0xffffff, 4, [616, 1170, 700, 1164, 790, 1150])
        // The chin's navy lip and the green corner.
        s.fill(navy, [255, 1050, 330, 1072, 440, 1090, 584, 1100, 570, 1134, 480, 1136, 380, 1132, 300, 1118, 254, 1098]); s.bend(green, 5, [254, 1100, 300, 1120, 380, 1136, 480, 1140, 568, 1140]); s.fill(navy, [588, 1106, 700, 1100, 640, 1160, 560, 1174, 572, 1140]); s.line(green, 6, [582, 1108, 574, 1146, 552, 1170, 462, 1180])
        s.fill(navy, [634, 1240, 690, 1176, 760, 1166, 860, 1150, 860, 1200, 700, 1238]); s.line(green, 6, [632, 1240, 690, 1176, 760, 1166, 860, 1148]); s.bend(green, 5, [262, 1228, 320, 1250, 420, 1256, 560, 1252, 700, 1238]); s.fill(yellow, [264, 1234, 320, 1254, 420, 1260, 560, 1255, 700, 1240, 700, 1254, 560, 1270, 420, 1280, 270, 1262])
        s.strip(0xf2f3f7); s.onStrip("audi", .light, 338, 946, 416, 952, middle: true); s.onStrip("audi", .light, 558, 988, 652, 1010)
        s.mid("paulaner", .light, 402, 790, 536, 796); s.mid(Mark.get("revolutw2").on(.dark), 340, 878, 504, 896); s.put("nexob", .light, 600, 832, 788, 838); s.put(Mark.get("perkw").on(.dark), 576, 914, 706, 904); s.put(Mark.get("piquadro").on(.dark), 730, 904, 830, 896); s.put("kitkat", .own2, 780, 970, 830, 962); s.put(Mark.get("castrol").on(.light), 774, 1048, 850, 1036)
        s.put(Mark.get("revolutw2").on(.dark), 704, 1126, 812, 1110); s.put(Mark.get("porto").on(.dark), 680, 1202, 780, 1190); s.put("visitqatar", .light, 402, 1222, 516, 1216); s.put("camozzi", .own2, 550, 1214, 624, 1208); s.mid("audi", .light, 272, 1208, 362, 1216); s.mid("adidas", .light, 292, 1162, 328, 1164); s.put(Mark.get("icberlin").on(.dark), 484, 1116, 564, 1120)
        return s.lid(visor: 0x4c2440, glow: 0xa8708c, plate: 0x7a5a1a)
    }

    // MARK: Williams

    private static func sainz() -> Lid {
        let blue: UInt32 = 0x0b3ca4, red: UInt32 = 0xe60f14, yellow: UInt32 = 0xf8df0c, navy: UInt32 = 0x092a78
        let s = Sketch(.bell, base: red, marks: bell(395, 214, 345, 382, 758, 262, 765, 315), rim: [(300, 232), (278, 378), (268, 388), (264, 440), (285, 540), (297, 590), (640, 38), (720, 70), (770, 110), (775, 545)])
        s.fade(0x1048b8, blue, 420, 120, 640, 160, [200, 240, 300, 60, 480, 0, 760, 10, 900, 120, 900, 150, 780, 156, 756, 162, 700, 170, 688, 182, 640, 190, 622, 196, 612, 220, 580, 224, 470, 236, 320, 240]); s.glow(0x9ab4f2, 480, 60, 120, 0.5); s.line(0x8f0a10, 3, [576, 224, 612, 220, 622, 196, 640, 190, 688, 182, 700, 170, 780, 156])
        s.fill(yellow, [696, 252, 704, 232, 776, 222, 786, 208, 782, 186, 900, 160, 900, 244, 804, 250, 800, 300, 780, 380, 800, 440, 790, 470, 760, 480, 724, 476, 688, 412, 716, 376, 760, 372, 740, 300]); s.fill(0xf0a010, [756, 376, 780, 380, 802, 440, 860, 470, 860, 490, 790, 500, 770, 460]); s.fill(yellow, [740, 502, 800, 486, 860, 470, 860, 500, 748, 524]); s.fill(red, [806, 246, 900, 236, 900, 440, 806, 440, 782, 380])
        s.fill(0xb20b12, [660, 520, 724, 478, 760, 482, 740, 502, 748, 524, 690, 548]); s.fill(0xc00d13, [700, 170, 780, 156, 800, 182, 690, 192])
        s.fade(blue, navy, 400, 450, 520, 540, [262, 446, 330, 462, 420, 462, 516, 442, 530, 476, 558, 514, 524, 558, 440, 566, 340, 566, 284, 546]); s.fade(0x1448b0, navy, 480, 500, 540, 520, [440, 540, 460, 510, 530, 480, 558, 514, 524, 556])
        s.fill(0xc00d13, [286, 560, 340, 576, 460, 576, 700, 540, 780, 520, 780, 534, 700, 560, 460, 598, 330, 596])
        s.strip(0x111214, [(0x35cbea, 290, 238, 552, 262), (0xf2b24a, 552, 262, 597, 270)]); s.onStrip("barclaysl", .dark, 318, 236, 464, 244, middle: true); s.onStrip(Mark.get("duracell").on(.dark), 616, 274, 704, 288)
        s.mid(Mark.get("atlassians").on(.dark), 372, 146, 452, 151); s.run(Mark.get("atlassianl").on(.dark), 600, 126, 720, 118, 1.12)
        s.mid(Mark.get("krakens").on(.dark), 308, 494, 380, 500); s.put(Mark.get("neweras").on(.dark), 536, 418, 592, 424); s.put("estrella", .own2, 561, 508, 667, 502); s.put("wilk", .own2, 768, 466, 822, 452); s.put(Print.word("55", 0x2a4aa8, font: "AvenirNext-Heavy", slant: 0.1), 812, 340, 850, 330); s.put(Print.word("CARLOS SAINZ", 0xb20b12, font: "AvenirNext-DemiBold", tracking: 0.2), 784, 230, 850, 214)
        return s.lid(visor: 0x9c2c2a, glow: 0xf09a3c, plate: 0xb8781a)
    }

    private static func albon() -> Lid {
        let white: UInt32 = 0xdfe0e4, ink: UInt32 = 0x17191c, dark: UInt32 = 0x32393f
        let s = Sketch(.bell, bottom: true, base: white, marks: bell(368, 903, 318, 1064, 716, 940, 702, 1002), rim: [(285, 920), (250, 1055), (250, 1090), (256, 1180), (268, 1250), (560, 733), (640, 742), (700, 770), (760, 800), (740, 1240)])
        // Violet crown and the claw marks.
        s.fill(0x2e2178, [440, 756, 500, 738, 580, 700, 720, 730, 760, 800, 690, 800, 640, 798, 590, 790, 612, 776, 530, 772]); s.fade(dark, 0x8e9299, 600, 798, 520, 812, [520, 800, 600, 792, 740, 802, 730, 806, 600, 802, 530, 806, 500, 830])
        s.fill(ink, [466, 830, 482, 790, 510, 766, 550, 742, 580, 730, 640, 742, 540, 766, 510, 790, 494, 806, 476, 832]); s.fill(dark, [350, 832, 366, 796, 398, 764, 440, 742, 420, 768, 384, 798, 362, 830])
        // The dark maze.
        s.fill(ink, [590, 864, 780, 866, 850, 866, 860, 892, 900, 892, 900, 912, 782, 912, 772, 878, 700, 876, 600, 876, 584, 872]); s.fade(0xb9bcc3, white, 560, 880, 500, 900, [480, 902, 540, 896, 580, 864, 600, 868, 570, 890, 540, 906])
        s.fill(dark, [656, 1100, 664, 1080, 690, 1074, 780, 1084, 770, 1052, 900, 1050, 900, 1064, 806, 1066, 816, 1102, 760, 1098, 684, 1092, 680, 1110, 716, 1170, 736, 1210, 742, 1236, 620, 1236, 600, 1216, 580, 1170, 540, 1110, 510, 1090, 460, 1096, 440, 1090, 520, 1084, 540, 1086, 580, 1136, 620, 1200, 690, 1194, 696, 1180, 670, 1130])
        s.fill(white, [590, 1140, 676, 1142, 696, 1180, 690, 1194, 640, 1186, 608, 1176]); s.bend(dark, 6, [470, 1244, 460, 1226, 420, 1170, 400, 1150, 410, 1140, 440, 1137, 560, 1142]); s.bend(ink, 4, [560, 1142, 700, 1148, 830, 1152])
        s.fill(ink, [250, 1066, 350, 1064, 340, 1110, 300, 1114, 256, 1104]); s.fill(ink, [458, 1068, 470, 1066, 460, 1086, 440, 1098, 344, 1108, 440, 1090])
        s.strip(0x1a1d20, [(0x5fb4dc, 280, 930, 500, 944), (0xf0b684, 500, 944, 558, 958)]); s.onStrip("barclaysl", .dark, 283, 938, 458, 944, middle: true); s.onStrip(Mark.get("duracell").on(.dark), 565, 968, 638, 982)
        s.mid("atlassians", .light, 352, 816, 426, 821); s.put("atlassianl", .light, 566, 830, 774, 838); s.put("monsoon", .light, 586, 908, 666, 906); s.put("domo", .light, 724, 900, 770, 899); s.put("monsoon", .light, 450, 1182, 552, 1180)
        s.mid("krakens", .light, 284, 1174, 350, 1181); s.put("neweras", .light, 494, 1112, 532, 1116); s.put("albonname", .own2, 603, 1158, 670, 1162); s.put("wilk", .own2, 718, 1120, 772, 1116); s.put(albonMark(ink), 766, 980, 830, 980)
        return s.lid(visor: 0x1c1f24, glow: 0x5a6068, metal: 0.12)
    }
    private static func albonMark(_ hex: UInt32) -> Pixels {
        return Print.canvas(300, 440) { c in
            c.translateBy(x: 0, y: 440); c.scaleBy(x: 1, y: -1); c.setFillColor(Print.color(hex))
            for v: [CGFloat] in [[70, 0, 290, 0, 290, 420, 220, 420, 210, 130, 180, 110, 60, 110], [70, 190, 170, 170, 170, 420, 0, 420, 0, 300], [110, 300, 150, 300, 150, 380, 60, 380]] { c.addPath(Sketch.path(v, smooth: false, closed: true)); c.fillPath() }
        }
    }

    // MARK: Aston Martin

    private static func alonso() -> Lid {
        let blue: UInt32 = 0x1057aa, sky: UInt32 = 0x1c9fd6, yellow: UInt32 = 0xe6e030, red: UInt32 = 0xf03a24, ink: UInt32 = 0x14181c
        let s = Sketch(.bell, base: blue, marks: bell(385, 262, 335, 416, 700, 320, 685, 368), rim: [(305, 250), (270, 375), (256, 410), (254, 460), (262, 520), (268, 575), (540, 57), (620, 66), (700, 100), (760, 145), (750, 560)])
        s.glow(0x2478c8, 440, 170, 140, 0.8)
        // Yellow frame round the turquoise field.
        s.fill(yellow, [325, 224, 340, 236, 400, 252, 460, 256, 550, 254, 566, 236, 584, 188, 602, 174, 640, 168, 700, 152, 726, 112, 780, 130, 770, 150, 700, 164, 620, 180, 604, 194, 590, 252, 700, 248, 800, 230, 850, 216, 850, 236, 720, 256, 600, 268, 480, 268, 400, 266, 318, 250]); s.line(ink, 4, [550, 254, 566, 236, 582, 186, 600, 172, 700, 150, 724, 112]); s.line(ink, 3, [325, 224, 344, 238, 400, 253, 460, 256, 552, 254])
        s.fill(sky, [578, 256, 598, 208, 620, 184, 700, 168, 780, 144, 850, 170, 850, 208, 780, 230, 700, 246, 590, 257]); s.line(ink, 6, [580, 258, 600, 206, 622, 182, 700, 166, 784, 140]); s.line(ink, 4, [578, 258, 700, 248, 800, 232, 850, 216])
        s.fill(blue, [440, 268, 600, 270, 740, 258, 812, 236, 780, 266, 740, 280, 720, 300, 700, 380, 640, 330, 540, 290]); s.line(0xffffff, 3, [450, 267, 600, 270, 740, 258, 810, 238])
        for (h, v) in [(ink, [CGFloat(578), 146, 610, 120, 640, 108, 660, 100, 682, 98, 660, 116, 640, 120, 620, 132]), (UInt32(0xd8ecd0), [588, 140, 614, 122, 640, 112, 672, 101, 650, 114, 634, 118, 614, 130])] { s.fill(h, v) }
        // Yellow side with two red blades.
        s.fill(yellow, [712, 292, 740, 276, 800, 258, 850, 224, 850, 420, 800, 420, 760, 450, 620, 470, 600, 468, 660, 420, 716, 390, 724, 340]); s.fill(red, [720, 308, 780, 294, 830, 254, 834, 296, 790, 326, 726, 348, 722, 330]); s.fill(red, [630, 468, 700, 434, 780, 400, 846, 330, 846, 372, 790, 420, 750, 444, 660, 464]); s.line(0xffffff, 3, [722, 349, 790, 328, 840, 296]); s.line(0xffffff, 3, [630, 469, 750, 446, 790, 422, 850, 370])
        // Chin and the turquoise blade.
        s.fill(yellow, [250, 390, 330, 412, 440, 428, 560, 430, 560, 470, 440, 474, 404, 512, 382, 540, 416, 596, 380, 600, 300, 598, 262, 582, 250, 470]); s.line(ink, 4, [560, 432, 556, 470, 440, 474])
        s.fill(sky, [440, 476, 560, 470, 660, 464, 760, 446, 780, 430, 800, 420, 850, 400, 850, 460, 790, 440, 760, 470, 756, 504, 640, 530, 450, 546, 412, 578, 388, 540, 412, 512]); s.fill(blue, [414, 580, 452, 548, 640, 532, 756, 504, 760, 470, 790, 444, 850, 460, 850, 560, 640, 580, 440, 598, 418, 594]); s.line(0xffffff, 4, [412, 578, 452, 546, 640, 531, 752, 506]); s.line(ink, 5, [440, 476, 408, 512, 384, 540, 416, 596])
        s.fill(yellow, [632, 572, 672, 532, 760, 506, 756, 540, 740, 562]); s.line(ink, 3, [630, 572, 672, 531, 760, 504])
        s.strip(0x33363c, [(0x1a8a72, 300, 272, 456, 298), (0xeef0f2, 543, 316, 602, 330)]); s.onStrip(Mark.get("astonw").on(.dark), 303, 276, 452, 304, middle: true); s.onStrip(Mark.get("glenfiddich").on(.dark), 464, 308, 535, 322); s.onStrip("elemis", .light, 547, 332, 592, 338); s.onStrip(Mark.get("oakley").on(.dark), 603, 346, 646, 352)
        s.mid(Mark.get("aramcow").on(.dark), 342, 210, 500, 220); s.mid(Mark.get("hondah").on(.dark), 404, 146, 476, 154); s.put(Mark.get("valvolinew").on(.dark), 630, 208, 790, 194); s.put(Mark.get("finetwork").on(.dark), 584, 284, 700, 280)
        s.put(Mark.get("flexicar").on(.dark), 467, 520, 656, 500); s.put(Mark.get("cognizantl").on(.dark), 452, 566, 622, 548); s.put("bell", .light, 668, 492, 750, 480); s.put("alonsosign", .own2, 680, 542, 742, 532); s.put(Mark.get("sunreef").on(.dark), 748, 428, 842, 356)
        s.mid("maadenl", .light, 262, 486, 356, 498); s.mid("bo", .light, 294, 430, 320, 432); s.put("cetilar", .light, 461, 443, 530, 443)
        return s.lid(visor: 0x0c2c6c, glow: 0x3f7fc4, plate: 0x123c8c)
    }

    private static func stroll() -> Lid {
        let s = Sketch(.stilo, bottom: true, base: 0x101113, marks: arm(392, 874, 345, 1050, 734, 947), rim: [(330, 875), (262, 1040), (252, 1090), (256, 1150), (262, 1230), (270, 1265), (560, 732), (620, 735), (700, 765), (780, 830), (835, 920), (855, 1010), (850, 1060), (830, 1150), (765, 1250)])
        // Wings in satin black, thin green feathers.
        for i in 0 ..< 7 { let k = CGFloat(i); s.fill(0x23262a, [640 + k * 10, 900 + k * 30, 860, 880 + k * 34, 860, 898 + k * 34, 640 + k * 12, 912 + k * 30]) }
        for i in 0 ..< 7 { let x = 500 + CGFloat(i) * 46; s.fill(0x1c1f23, [x, 1086, x + 20, 1084, x + 70, 1180, x + 100, 1236, x + 76, 1240, x + 40, 1170]) }
        for v: [CGFloat] in [[544, 1174, 582, 1224], [616, 1156, 660, 1210], [696, 1130, 738, 1192], [754, 1106, 796, 1154], [790, 1068, 830, 1106]] { s.line(0x0f7f70, 6, v) }
        s.strip(0x101113, [(0x0f6e6c, 290, 890, 535, 930), (0xeceef0, 535, 930, 592, 950)]); s.onStrip(Mark.get("astonw").on(.dark), 308, 888, 470, 904, middle: true); s.onStrip("elemis", .light, 540, 940, 580, 956); s.onStrip(Mark.get("oakley").on(.dark), 590, 966, 628, 978)
        s.mid(Mark.get("aramcow").on(.dark), 346, 832, 511, 838); s.mid(Mark.get("hondah").on(.dark), 452, 762, 478, 764); s.put(Mark.get("valvolinew").on(.dark), 616, 840, 785, 854); s.put("jcbp", .own2, 757, 916, 802, 914)
        s.mid(Mark.get("maadenl").on(.dark), 260, 1130, 362, 1138); s.put(Mark.get("cognizantl").on(.dark), 481, 1206, 645, 1188); s.put("strollname", .own2, 688, 1176, 764, 1168); s.mid(Print.word("CROWN", 0xe8eaec, font: "AvenirNext-Heavy", slant: -0.06), 268, 1212, 336, 1222)
        return s.lid(visor: 0x2c3138, glow: 0x8a939c, mirror: 0.8)
    }

    // MARK: Cadillac

    private static func perez() -> Lid {
        let lime: UInt32 = 0xaaea14, ink: UInt32 = 0x121316, grey: UInt32 = 0xb4b8bd
        let s = Sketch(.schuberth, base: ink, marks: disc(412, 208, 350, 392, 726, 263), rim: [(335, 215), (318, 280), (294, 370), (280, 392), (270, 480), (280, 560), (300, 590), (555, 67), (640, 72), (700, 95), (760, 125), (840, 370), (755, 555)])
        s.glow(0x33363b, 480, 170, 110, 0.7); for i in 0 ..< 60 { let a = CGFloat((i * 7919) % 1000) / 1000, b = CGFloat((i * 104729) % 1000) / 1000, x = 440 + a * 170, y = 140 + b * 90; s.line(0x4a4f55, 1.6, [x, y, x + 5, y, x + 5, y + 4]) }
        // Lime crown, its edge breaking into chips.
        s.fill(lime, [380, 140, 420, 134, 480, 138, 560, 138, 640, 130, 690, 124, 706, 98, 690, 40, 480, 20, 380, 60]); s.fill(0x0f7a66, [690, 124, 706, 98, 760, 110, 790, 140, 730, 118]); s.line(grey, 4, [412, 132, 440, 136, 560, 138, 640, 131, 700, 122, 742, 112])
        for i in 0 ..< 46 { let a = CGFloat((i * 7919) % 997) / 997, b = CGFloat((i * 6101) % 991) / 991, x = 430 + a * 250, y = 72 + b * 56, w = 5 + b * 7; s.fill(0x16210c, [x, y, x + w, y - 3, x + w - 1, y + 4, x + 1, y + 7]) }
        // The frame over the ear.
        s.line(grey, 5, [555, 236, 600, 170, 616, 150, 640, 146, 720, 132, 768, 116]); s.line(grey, 4, [606, 254, 636, 208, 654, 192, 700, 188, 780, 168, 830, 160]); s.fill(lime, [612, 252, 640, 214, 660, 206, 720, 200, 800, 180, 850, 178, 850, 232, 790, 236, 740, 242, 690, 256]); s.line(grey, 3, [612, 254, 640, 213, 660, 205, 720, 199, 800, 179])
        for i in 0 ..< 3 { let y = 288 + CGFloat(i) * 14; s.line(0xdfe2e6, 6, [756, y, 800, y - 10]) }; for i in 0 ..< 3 { let y = 364 + CGFloat(i) * 12; s.line(0xc7cacf, 6, [690 + CGFloat(i) * 10, y + 8, 782, y - 12]) }; s.line(lime, 5, [752, 268, 812, 252, 800, 290, 790, 350, 770, 380, 680, 404, 548, 432]); s.line(grey, 3, [672, 428, 780, 406, 800, 380, 818, 340]); s.line(grey, 3, [780, 320, 850, 306])
        // Lime chin and the blade behind it.
        s.fade(0xc6f52a, lime, 380, 420, 500, 480, [276, 382, 340, 394, 440, 398, 576, 392, 540, 430, 500, 480, 470, 506, 400, 522, 330, 522, 290, 506, 268, 490]); s.fill(ink, [578, 392, 620, 396, 560, 424, 536, 456, 480, 512, 470, 508, 502, 480, 542, 430]); s.fade(0x2e3136, 0x15171a, 300, 520, 420, 580, [266, 494, 290, 510, 330, 526, 400, 526, 474, 510, 480, 540, 466, 570, 380, 594, 290, 592])
        s.line(grey, 5, [464, 534, 540, 490, 600, 482, 720, 472, 830, 446]); s.fill(lime, [466, 568, 500, 532, 534, 502, 560, 496, 720, 480, 830, 450, 830, 480, 720, 520, 760, 540, 760, 552, 600, 552]); s.line(grey, 4, [466, 570, 500, 532, 534, 502, 560, 496, 720, 480, 830, 452]); s.fill(ink, [718, 520, 800, 500, 770, 524, 760, 546])
        s.strip(0x121317); s.onStrip(Mark.get("caddyteam").on(.dark), 335, 226, 494, 240, middle: true); s.onStrip("tommyflag", .own2, 539, 268, 604, 272); s.onStrip("jimbeamw", .own2, 615, 284, 663, 288)
        s.mid(Mark.get("crest").on(.dark), 380, 172, 512, 178); s.run(Mark.get("caddyword").on(.dark), 638, 166, 740, 148, 0.92); s.put("mercado", .own2, 656, 450, 762, 434); s.put("kitkat", .own2, 652, 508, 708, 497); s.put(Mark.get("telcelw").on(.dark), 818, 362, 846, 352)
        return s.lid(visor: 0x0a2a7c, glow: 0x2f9ecf)
    }

    private static func bottas() -> Lid {
        let ink: UInt32 = 0x131417, blue: UInt32 = 0x1286e0, taupe: UInt32 = 0x5d5356, line: UInt32 = 0xc3c8cd, royal: UInt32 = 0x2f3fb4
        let s = Sketch(.stilo, bottom: true, base: ink, marks: arm(398, 875, 345, 1057, 760, 940), rim: [(265, 1060), (257, 1100), (263, 1200), (270, 1250), (580, 721), (500, 732), (660, 728), (720, 758), (790, 805), (885, 1000), (870, 1100), (790, 1260)])
        // Marbled swirls in blue, taupe and black.
        s.curve(taupe, [CGFloat(560), 890, 552, 830, 590, 770, 640, 748, 740, 760, 760, 800, 700, 800, 650, 830, 620, 880, 600, 910])
        s.curve(blue, [548, 870, 554, 810, 590, 770, 614, 750, 640, 754, 620, 790, 600, 800, 640, 840, 600, 830, 570, 820, 580, 860, 600, 900, 580, 896])
        s.curve(ink, [566, 800, 600, 800, 612, 850, 604, 880, 580, 850])
        s.curve(blue, [618, 752, 636, 752, 646, 800, 624, 834, 612, 870, 602, 850, 614, 820, 630, 790])
        s.curve(ink, [640, 760, 680, 780, 670, 810, 640, 830, 648, 790])
        s.curve(blue, [660, 760, 670, 790, 690, 820, 676, 800, 652, 764])
        s.curve(ink, [690, 740, 730, 760, 720, 790, 690, 780])
        s.curve(blue, [740, 790, 770, 800, 760, 780])
        s.curve(taupe, [700, 920, 740, 870, 800, 860, 860, 870, 880, 900, 820, 930, 790, 990, 760, 1010, 720, 1080, 690, 1090, 700, 1000])
        s.curve(blue, [790, 862, 840, 862, 830, 890, 860, 900, 800, 910, 806, 880])
        s.curve(blue, [716, 910, 740, 890, 780, 884, 790, 900, 740, 900])
        s.curve(blue, [736, 1000, 760, 1030, 744, 1040, 730, 1010])
        s.curve(blue, [810, 975, 860, 970, 850, 1000, 814, 996])
        s.curve(taupe, [470, 1066, 520, 1070, 500, 1100, 560, 1100, 640, 1080, 700, 1060, 720, 1086, 680, 1110, 640, 1170, 600, 1190, 700, 1194, 760, 1200, 700, 1230, 560, 1226, 540, 1190, 480, 1160, 440, 1180, 440, 1110])
        s.curve(blue, [460, 1090, 480, 1064, 486, 1110, 540, 1170, 490, 1150, 456, 1130])
        s.curve(ink, [500, 1120, 540, 1080, 560, 1070, 620, 1076, 600, 1130, 570, 1180, 560, 1220, 540, 1170])
        s.curve(taupe, [550, 1210, 560, 1150, 600, 1110, 590, 1160, 566, 1212])
        s.curve(blue, [600, 1060, 660, 1054, 664, 1080, 640, 1110, 630, 1150, 616, 1100, 624, 1072])
        s.curve(blue, [570, 1220, 590, 1170, 640, 1150, 660, 1150, 640, 1180, 600, 1190, 590, 1216])
        s.curve(blue, [420, 1250, 400, 1220, 430, 1180, 500, 1170, 540, 1200, 560, 1230, 520, 1200, 460, 1190, 440, 1220])
        s.curve(taupe, [440, 1240, 470, 1200, 520, 1210, 540, 1236])
        s.curve(ink, [600, 1230, 650, 1200, 700, 1200, 660, 1230])
        s.curve(blue, [730, 1200, 760, 1190, 756, 1240, 720, 1236])
        s.curve(blue, [350, 1258, 380, 1230, 400, 1240, 390, 1258])
        s.curve(taupe, [380, 1240, 420, 1200, 430, 1230, 400, 1260])
        s.curve(blue, [700, 1100, 726, 1080, 720, 1110, 704, 1116])
        s.curve(blue, [840, 1090, 870, 1060, 872, 1110, 850, 1120])
        // The black shields with silver edges.
        s.fill(ink, [320, 880, 340, 830, 380, 780, 440, 756, 588, 752, 560, 790, 536, 846, 520, 890, 430, 876]); s.line(royal, 7, [440, 756, 590, 752, 560, 790, 536, 846, 518, 890]); s.line(line, 5, [450, 750, 604, 747, 570, 790, 546, 846, 526, 892]); s.inside([440, 754, 480, 738, 560, 700, 700, 720, 700, 758, 600, 750]) { for i in 0 ..< 40 { let a = CGFloat((i * 7919) % 997) / 997, b = CGFloat((i * 6101) % 991) / 991, x = 450 + a * 230, y = 730 + b * 24; s.fill(0xe9ebee, [x, y, x + 11, y - 3, x + 9, y + 8, x + 1, y + 8]) } }
        func shield(_ v: [CGFloat], _ inner: [CGFloat]) { s.curve(ink, v); s.bend(line, 5, inner); var under = inner; for i in under.indices { under[i] += i % 2 == 0 ? 5 : 6 }; s.bend(royal, 3, under) }
        s.fill(ink, [598, 912, 640, 850, 690, 806, 740, 800, 800, 806, 860, 866, 900, 900, 900, 868, 800, 862, 750, 874, 700, 920, 640, 940]); s.bend(line, 5, [598, 910, 640, 848, 690, 806, 740, 798, 790, 798]); s.bend(royal, 3, [604, 916, 646, 854, 694, 812, 740, 804, 780, 804]); s.bend(line, 5, [700, 916, 750, 872, 800, 861, 852, 868])
        shield([766, 1004, 800, 940, 830, 896, 860, 890, 900, 900, 900, 986, 830, 974, 790, 986], [768, 1000, 796, 940, 826, 898, 852, 890]); s.bend(line, 4, [770, 994, 810, 972, 880, 980]); shield([706, 1086, 740, 1040, 780, 1000, 820, 992, 900, 1000, 900, 1084, 820, 1076], [704, 1086, 740, 1040, 776, 1002, 810, 990, 880, 992]); s.bend(line, 4, [706, 1086, 800, 1074, 880, 1088])
        shield([590, 1188, 650, 1150, 700, 1106, 740, 1094, 900, 1100, 840, 1110, 800, 1170, 760, 1196, 680, 1190], [586, 1190, 650, 1150, 696, 1108, 736, 1094, 870, 1100]); s.bend(line, 4, [590, 1190, 680, 1186, 760, 1192, 796, 1170, 830, 1112])
        // The plain chin.
        s.fill(ink, [255, 1060, 450, 1062, 440, 1100, 420, 1160, 400, 1210, 370, 1226, 264, 1226]); s.line(royal, 7, [450, 1064, 424, 1140, 404, 1200, 370, 1220, 300, 1224, 262, 1224]); s.line(line, 5, [462, 1066, 434, 1144, 412, 1206, 374, 1230, 300, 1234, 264, 1233]); s.fill(ink, [264, 1236, 340, 1240, 340, 1262, 270, 1260])
        s.strip(0x121317); s.onStrip(Mark.get("caddyteam").on(.dark), 310, 894, 480, 902, middle: true); s.onStrip("tommyflag", .own2, 495, 912, 564, 918); s.onStrip("jimbeamw", .own2, 588, 942, 640, 954)
        s.mid(Mark.get("crest").on(.dark), 372, 802, 516, 808); s.put(Mark.get("telcelw").on(.dark), 813, 1036, 874, 1036); s.put(Mark.get("twgw").on(.dark), 836, 938, 876, 942)
        return s.lid(visor: 0x262c34, glow: 0x7c8894, mirror: 0.8, matte: 0.15, plate: 0x15171a)
    }
}

private extension Ground { static var own2: Ground { return .light } }
