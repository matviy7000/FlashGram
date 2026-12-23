import AppKit
import simd

/// A place on a stance's suit, in the pixels of its picture.
struct Slot {
    let at: V2, w: Float, h: Float
    var turn: Float = 0
    var panel = false
    init(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ turn: Float = 0, panel: Bool = false) { at = V2(x, y); self.w = w; self.h = h; self.turn = turn; self.panel = panel }

    func fit(_ p: Pixels) -> Stamp {
        let aspect = Float(p.w) / Float(p.h)
        return Stamp(art: p, at: at, width: min(w, h * aspect), turn: turn, lean: 0)
    }
}

extension Stance {
    /// Across the chest, for the title partner.
    var title: Slot {
        switch self {
        case .touch: return Slot(425, 850, 250, 56, -3)
        case .fist: return Slot(562, 832, 320, 54, -0.5)
        case .folded: return Slot(510, 696, 262, 46, 2)
        case .standing: return Slot(480, 625, 256, 56, -1)
        case .gloves: return Slot(480, 658, 250, 50, 1)
        }
    }
    /// The driver's own: name with a flag.
    var name: Slot {
        switch self {
        case .touch: return Slot(520, 712, 130, 20, -3)
        case .fist: return Slot(672, 588, 128, 21, 1)
        case .folded: return Slot(385, 628, 118, 20, 3)
        case .standing: return Slot(394, 878, 86, 15, -1)
        case .gloves: return Slot(392, 545, 118, 20, 2)
        }
    }
    /// The number on the shoulder.
    var number: Slot {
        switch self {
        case .touch: return Slot(752, 662, 84, 56, 24, panel: true)
        case .fist: return Slot(818, 598, 60, 46, 16, panel: true)
        case .folded: return Slot(168, 566, 80, 44, 26, panel: true)
        case .standing: return Slot(734, 428, 48, 34, 14, panel: true)
        case .gloves: return Slot(236, 556, 62, 44, 36, panel: true)
        }
    }
    /// The rest, from the most seen to the least.
    var slots: [Slot] {
        switch self {
        case .touch: return [Slot(530, 764, 140, 46, -2), Slot(335, 758, 112, 40, -2), Slot(797, 768, 96, 44, -2), Slot(340, 925, 108, 38, -2), Slot(488, 922, 104, 38, -2), Slot(335, 803, 100, 28, -2), Slot(806, 818, 94, 34), Slot(342, 975, 104, 34, -2), Slot(474, 972, 92, 34, -2), Slot(124, 868, 86, 38, -8), Slot(344, 1022, 100, 32, -1), Slot(464, 1020, 90, 32, -1), Slot(180, 692, 76, 40, 16, panel: true), Slot(600, 925, 78, 32, -4, panel: true), Slot(452, 642, 92, 22, -8, panel: true), Slot(86, 942, 86, 34, -6), Slot(590, 980, 84, 30, -4, panel: true), Slot(346, 1066, 96, 30), Slot(458, 1066, 84, 30)]
        case .fist: return [Slot(674, 636, 128, 48), Slot(130, 660, 88, 62, -2), Slot(672, 694, 118, 38), Slot(890, 700, 76, 58, -4), Slot(674, 746, 134, 36), Slot(482, 902, 120, 38), Slot(638, 902, 110, 38), Slot(128, 732, 92, 34), Slot(892, 776, 78, 32, -5), Slot(484, 958, 112, 36), Slot(636, 958, 108, 36), Slot(126, 778, 98, 30), Slot(892, 822, 92, 28, -5), Slot(486, 1012, 112, 34), Slot(634, 1012, 108, 34), Slot(560, 1062, 110, 32), Slot(126, 822, 92, 28), Slot(548, 520, 78, 20)]
        case .folded: return [Slot(527, 778, 190, 116, 2), Slot(612, 640, 84, 34, 3), Slot(148, 696, 122, 42, -8), Slot(160, 756, 122, 44, -8), Slot(802, 720, 72, 30, 9), Slot(824, 766, 76, 34, 9), Slot(168, 816, 108, 38, -9), Slot(740, 986, 140, 36, 9), Slot(400, 896, 1, 1), Slot(176, 872, 96, 34, -11), Slot(748, 924, 118, 26, 9), Slot(610, 1052, 1, 1), Slot(486, 549, 84, 19, 3), Slot(190, 926, 84, 32, -13), Slot(450, 1000, 90, 26, -4)]
        case .standing: return [Slot(388, 498, 100, 46), Slot(590, 494, 116, 40), Slot(384, 556, 96, 40), Slot(586, 552, 108, 42), Slot(404, 690, 112, 38, -1), Slot(544, 690, 112, 38, -1), Slot(214, 548, 64, 34, 6), Slot(786, 542, 76, 34, 14), Slot(406, 738, 110, 34), Slot(538, 738, 104, 34), Slot(196, 596, 62, 30, 8), Slot(814, 590, 74, 32, 18), Slot(404, 784, 106, 32), Slot(528, 782, 92, 30), Slot(392, 960, 112, 38, -2), Slot(566, 962, 92, 34, 2), Slot(178, 646, 60, 28, 8), Slot(404, 826, 100, 26), Slot(484, 392, 58, 16)]
        case .gloves: return [Slot(574, 588, 74, 66), Slot(392, 600, 118, 44, 1), Slot(140, 636, 92, 56, 3), Slot(394, 716, 118, 46, 1), Slot(598, 702, 130, 40), Slot(136, 700, 92, 38, 4), Slot(400, 768, 112, 40, 1), Slot(852, 668, 46, 44, 12), Slot(134, 752, 92, 36, 4), Slot(862, 722, 52, 32, 14), Slot(544, 756, 78, 32), Slot(400, 818, 108, 36), Slot(134, 802, 90, 34, 3), Slot(466, 1030, 128, 38), Slot(260, 934, 124, 34, 5), Slot(640, 1030, 110, 36), Slot(134, 850, 86, 30), Slot(526, 488, 66, 18, 4)]
        }
    }
}

struct Team {
    let title: String
    let marks: [String]
    /// What to add to the suit its own picture already has.
    var extra: [(String, Slot, Ground)] = []
}

struct Driver {
    let id: String, team: String, name: String, number: Int, flag: Flag, stance: Stance, mirrored: Bool
    /// The team's own suit as it is in the pictures, or a dyed one.
    var original: String? = nil
    var cloth: Cloth? = nil
    var body = Ground.dark, panel = Ground.dark
    var yaw: Float = 0, pitch: Float = 0
}

enum Grid {
    static let teams: [String: Team] = [
        "mercedes": Team(title: "petronasw", marks: ["star", "microsoft", "petronas", "crowdstrike", "ubs", "adidas", "snapdragon", "ineos", "teamviewer", "sap", "hpe", "meta", "pirelli", "iwc", "marriott", "nu", "g42", "stripe"],
                         extra: [("snapdragon", Slot(482, 902, 122, 34), .dark), ("microsoft", Slot(638, 902, 112, 34), .dark), ("ineos", Slot(484, 958, 104, 32), .dark), ("teamviewer", Slot(636, 958, 110, 32), .dark), ("sap", Slot(486, 1012, 60, 32), .dark), ("meta", Slot(634, 1012, 84, 28), .dark), ("iwc", Slot(560, 1062, 70, 32), .dark), ("adidas", Slot(128, 826, 50, 34), .dark), ("hpe", Slot(894, 868, 92, 26, -5), .dark), ("pirelliw", Slot(548, 520, 74, 18), .dark), ("nu", Slot(120, 874, 44, 24), .dark)]),
        "ferrari": Team(title: "unicredit", marks: ["sf", "hp", "sf", "shell", "ibm", "cat", "richardmille", "cat", "rayban", "hp", "bitdefender", "ceva", "vgw", "peroni", "dxc", "pirelli", "ibm", "cat", "pirelliw"],
                        extra: [("ibm", Slot(400, 778, 80, 34), .vivid), ("richardmille", Slot(405, 822, 118, 16), .vivid), ("ceva", Slot(136, 762, 74, 24, 4), .vivid), ("ibm", Slot(134, 806, 72, 30, 3), .vivid), ("bitdefender", Slot(260, 934, 124, 22, 5), .vivid), ("rayban", Slot(544, 756, 60, 36), .vivid), ("vgw", Slot(466, 1028, 124, 24), .vivid), ("peroni", Slot(640, 1030, 104, 28), .vivid), ("pirelliw", Slot(526, 488, 64, 16, 4), .vivid)]),
        "mclaren": Team(title: "okx", marks: ["mastercardp", "mclaren", "chromep", "dellp", "airwallex", "hilton", "puma", "mclaren", "richardmille", "dpworld", "monster", "cisco", "dropbox", "cisco", "pirelli", "mastercardp", "airwallex", "monster", "pirelliw"],
                        extra: [("airwallex", Slot(404, 690, 116, 26, -1), .light), ("cisco", Slot(544, 692, 62, 34, -1), .light), ("dpworld", Slot(404, 736, 100, 22), .light), ("hilton", Slot(540, 738, 74, 32), .light), ("richardmille", Slot(404, 780, 116, 18), .light), ("monster", Slot(528, 782, 96, 16), .light), ("okx", Slot(212, 552, 56, 20, 6), .light), ("puma", Slot(196, 598, 56, 20, 8), .light), ("mastercard", Slot(788, 540, 56, 32, 14), .light), ("dell", Slot(816, 594, 40, 40, 18), .light), ("dropbox", Slot(392, 958, 108, 28, -2), .light), ("mclaren", Slot(568, 962, 96, 24, 2), .light)]),
        "red_bull": Team(title: "oracle", marks: ["redbull", "visa", "mobil1", "ford", "tagheuer", "visa", "att", "gate", "hexagon", "heineken", "castore", "siemens", "mobil1", "rokt", "yeti", "1password", "hardrock", "pirelliw"],
                         extra: [("ford", Slot(172, 836, 84, 34, -9), .dark), ("att", Slot(182, 886, 86, 34, -11), .dark), ("tagheuer", Slot(196, 940, 40, 44, -13), .dark), ("gate", Slot(748, 922, 74, 24, 9), .dark), ("heineken", Slot(738, 986, 124, 26, 9), .dark), ("siemens", Slot(452, 1000, 84, 16, -4), .dark), ("pirelliw", Slot(486, 549, 80, 18, 3), .dark), ("castore", Slot(832, 812, 1, 1, 9), .dark)]),
        "rb": Team(title: "visa", marks: ["redbull", "ford", "cashapp", "hugo", "tudor", "mobil1", "visa", "bulls", "siemens", "salesforce", "dynatrace", "randstad", "mobil1", "nouryon", "pirelli", "confluent", "cashapp", "hugo", "pirelliw"]),
        "alpine": Team(title: "bwtn", marks: ["alpine", "msc", "bwt", "eni", "castrol", "bwt", "etoro", "mercadolibre", "msc", "castrol", "alpine", "eni", "etoro", "pirelli", "pirelliw"],
                       extra: [("bwt", Slot(797, 772, 98, 34, -2), .vivid), ("etoro", Slot(806, 820, 92, 26), .vivid), ("mercadolibre", Slot(410, 1068, 126, 22, -1), .vivid), ("bwt", Slot(126, 868, 78, 30, -8), .vivid), ("castrol", Slot(100, 926, 66, 24, -8), .vivid), ("pirelliw", Slot(452, 642, 92, 20, -8), .vivid), ("msc", Slot(800, 1010, 1, 1), .vivid), ("eni", Slot(592, 960, 52, 30, -4), .vivid)]),
        "haas": Team(title: "haas", marks: ["tgr", "ruckus", "haas", "playngo", "bradesco", "infobip", "tgr", "mgm", "zoomex", "castore", "mphasis", "singha", "haasw", "commscope", "alpinestars", "bradesco", "pirelli", "emburse", "pirelliw"],
                     extra: [("bradesco", Slot(350, 1034, 104, 28, -2), .light), ("infobip", Slot(474, 1030, 82, 24, -2), .light), ("tgr", Slot(797, 770, 98, 32, -2), .light), ("mgm", Slot(806, 816, 92, 16), .light), ("zoomex", Slot(730, 902, 62, 22, 0), .light), ("haas", Slot(122, 870, 78, 26, -8), .light), ("castore", Slot(88, 934, 78, 14, -6), .light), ("haasw", Slot(180, 692, 78, 26, 16), .dark), ("pirelliw", Slot(452, 642, 92, 20, -8), .dark), ("singha", Slot(410, 1074, 80, 16, -1), .light), ("mphasis", Slot(592, 962, 74, 20, -4), .dark), ("commscope", Slot(580, 1008, 78, 16, -4), .dark)]),
        "audi": Team(title: "revolut", marks: ["audi", "castrol", "audi", "bp", "qatar", "adidas", "revolut", "nexo", "ninjaone", "gillette", "hyatt", "elevenlabs", "audi", "castrol", "pirelli", "nexo", "adidas", "gillette", "pirelliw"]),
        "williams": Team(title: "atlassian", marks: ["w", "komatsu", "barclays", "duracell", "claude", "kraken", "gulf", "betway", "bny", "stephens", "wilkinson", "vast", "w", "newera", "pirelli", "gulf", "claude", "komatsu", "pirelliw"]),
        "aston_martin": Team(title: "aramco", marks: ["wings", "honda", "aramco", "valvoline", "boss", "cognizant", "puma", "coinbase", "servicenow", "maaden", "netapp", "tiktok", "wings", "zscaler", "pepperstone", "xerox", "breitling", "jcb", "pirelliw"]),
        "cadillac": Team(title: "cadillac", marks: ["tommy", "twg", "crest", "jimbeam", "gm", "claro", "ifs", "corescientific", "tenneco", "3m", "viatris", "frontieras", "alpinestars", "twg", "ifs", "tenneco", "pirelli", "claro", "pirelliw"])
    ]

    private static func cloth(_ body: UInt32, _ panel: UInt32, _ piping: UInt32) -> Cloth { return Cloth(body: RGB(body), panel: RGB(panel), piping: RGB(piping)) }

    static let drivers: [Driver] = [
        Driver(id: "antonelli", team: "mercedes", name: "ANTONELLI", number: 12, flag: .it, stance: .fist, mirrored: false, original: "Teal", yaw: 6),
        Driver(id: "russell", team: "mercedes", name: "RUSSELL", number: 63, flag: .gb, stance: .folded, mirrored: true, cloth: cloth(0x1e2024, 0xc9ced3, 0x00b5ab), yaw: 4),
        Driver(id: "norris", team: "mclaren", name: "NORRIS", number: 1, flag: .gb, stance: .standing, mirrored: false, original: "Papaya", body: .light),
        Driver(id: "piastri", team: "mclaren", name: "PIASTRI", number: 81, flag: .au, stance: .gloves, mirrored: true, cloth: cloth(0xff8000, 0x1d1e21, 0xffffff), body: .light),
        Driver(id: "leclerc", team: "ferrari", name: "LECLERC", number: 16, flag: .mc, stance: .gloves, mirrored: false, original: "Scarlet", body: .vivid),
        Driver(id: "hamilton", team: "ferrari", name: "HAMILTON", number: 44, flag: .gb, stance: .standing, mirrored: true, cloth: cloth(0xd3121c, 0x17181a, 0xffffff), body: .vivid, yaw: 4),
        Driver(id: "max_verstappen", team: "red_bull", name: "VERSTAPPEN", number: 3, flag: .nl, stance: .folded, mirrored: false, original: "Navy"),
        Driver(id: "hadjar", team: "red_bull", name: "HADJAR", number: 6, flag: .fr, stance: .fist, mirrored: true, cloth: cloth(0x14204a, 0xf2c500, 0xd6142a), panel: .light, yaw: -14),
        Driver(id: "albon", team: "williams", name: "ALBON", number: 23, flag: .th, stance: .folded, mirrored: false, cloth: cloth(0x0c2f9e, 0xffffff, 0x5ab8ff), body: .vivid, yaw: -4),
        Driver(id: "sainz", team: "williams", name: "SAINZ", number: 55, flag: .es, stance: .standing, mirrored: true, cloth: cloth(0xf2f4f8, 0x0c2f9e, 0x5ab8ff), body: .light, panel: .vivid, yaw: -4),
        Driver(id: "alonso", team: "aston_martin", name: "ALONSO", number: 14, flag: .es, stance: .gloves, mirrored: false, cloth: cloth(0x0b5b48, 0x0a2b23, 0xcddc1e), yaw: -4),
        Driver(id: "stroll", team: "aston_martin", name: "STROLL", number: 18, flag: .ca, stance: .fist, mirrored: false, cloth: cloth(0x0b4f3f, 0x1c7a62, 0xcddc1e), yaw: -10),
        Driver(id: "gasly", team: "alpine", name: "GASLY", number: 10, flag: .fr, stance: .touch, mirrored: false, original: "Alpine", body: .vivid, panel: .light, yaw: 8),
        Driver(id: "colapinto", team: "alpine", name: "COLAPINTO", number: 43, flag: .ar, stance: .folded, mirrored: true, cloth: cloth(0x1246b8, 0xffffff, 0xff5fae), body: .vivid),
        Driver(id: "ocon", team: "haas", name: "OCON", number: 31, flag: .fr, stance: .touch, mirrored: false, original: "Haas", body: .light, yaw: -9),
        Driver(id: "bearman", team: "haas", name: "BEARMAN", number: 87, flag: .gb, stance: .gloves, mirrored: true, cloth: cloth(0xf3f3f4, 0x1a1b1d, 0xd8141f), body: .light, yaw: 3),
        Driver(id: "lawson", team: "rb", name: "LAWSON", number: 30, flag: .nz, stance: .touch, mirrored: true, cloth: cloth(0xf4f5f8, 0x14204a, 0xffffff), body: .light, yaw: 10),
        Driver(id: "arvid_lindblad", team: "rb", name: "LINDBLAD", number: 41, flag: .gb, stance: .standing, mirrored: false, cloth: cloth(0xf4f5f8, 0x14204a, 0xd8142a), body: .light),
        Driver(id: "hulkenberg", team: "audi", name: "HULKENBERG", number: 27, flag: .de, stance: .gloves, mirrored: false, cloth: cloth(0xc3c7cc, 0x1a1b1d, 0xf50537), body: .light, yaw: 3),
        Driver(id: "bortoleto", team: "audi", name: "BORTOLETO", number: 5, flag: .br, stance: .fist, mirrored: true, cloth: cloth(0x1b1c1f, 0xc3c7cc, 0xf50537), panel: .light, yaw: 12),
        Driver(id: "perez", team: "cadillac", name: "PÉREZ", number: 11, flag: .mx, stance: .standing, mirrored: false, cloth: cloth(0xf1efe9, 0x17181a, 0xb9bcc2), body: .light, yaw: -5),
        Driver(id: "bottas", team: "cadillac", name: "BOTTAS", number: 77, flag: .fi, stance: .touch, mirrored: true, cloth: cloth(0xf1efe9, 0x17181a, 0xb9bcc2), body: .light, yaw: -8)
    ]

    static func stamps(_ d: Driver) -> [Stamp] {
        let team = teams[d.team]!, s = d.stance
        var out = [Stamp]()
        if d.original != nil {
            out = team.extra.map { $0.1.fit(Mark.get($0.0).on($0.2)) }
        } else {
            out.append(s.title.fit(Mark.get(team.title).on(d.body)))
            for (slot, id) in zip(s.slots, team.marks) where slot.w > 2 { out.append(slot.fit(Mark.get(id).on(slot.panel ? d.panel : d.body))) }
        }
        // Name and number, unless the picture has something there already.
        let ink: UInt32 = d.body == .light ? 0x101114 : 0xffffff
        let name = Print.join(d.flag.art, Print.word(d.name, ink, font: "HelveticaNeue-CondensedBlack", tracking: 0.02), below: false, gap: 0.22, share: 0.86)
        var at = s.name, number = s.number, free = true
        switch d.original {
        case "Teal": at = Slot(420, 690, 1, 1); free = true
        case "Alpine": at = Slot(0, 0, 1, 1)
        case "Haas": at = Slot(520, 712, 118, 18, -3)
        case "Scarlet": at = Slot(0, 0, 1, 1); number = Slot(0, 0, 1, 1); free = false
        case "Navy": at = Slot(0, 0, 1, 1); free = false
        default: break
        }
        if at.w > 2 { out.append(at.fit(name)) }
        if free { number.turn = s.number.turn; out.append(number.fit(Print.word("\(d.number)", d.panel == .light ? 0x101114 : 0xffffff, font: "HelveticaNeue-CondensedBlack", slant: 0.12))) }
        return out
    }
}
