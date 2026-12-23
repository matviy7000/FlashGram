import AppKit
import simd

/// The sponsors' logos. Sources, all in the folder given by F1_ART: photos of the real cars (Lukas Raich,
/// CC BY-SA 4.0), pictures of the CC BY models the cars are made from, and CC0 icon sets.
enum Art {
    static let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["F1_ART"] ?? ".")
    static func image(_ name: String) -> CGImage { return readImage(folder.appendingPathComponent(name)) ?? { fatalError("no \(name)") }() }
    static func svg(_ name: String) -> String { return try! String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) }
    static let alpinePhoto = Photo(image("alpine.jpg")), haasPhoto = Photo(image("haas.jpg")), williamsPhoto = Photo(image("williams.jpg"))
    static let alpineTexture = image("alpine-chassis.png"), alpineDecals = image("alpine-decals.png"), haasDecals = image("haas-decals.png"), haasWings = image("haas-wings.png")
    static let williamsDecals = image("williams-decals.png"), williamsWings = image("williams-wings.png")

    static func quad(_ a: Float, _ b: Float, _ c: Float, _ d: Float, _ e: Float, _ f: Float, _ g: Float, _ h: Float) -> [V2] { return [V2(a, b), V2(c, d), V2(e, f), V2(g, h)] }
    static func box(_ x: Float, _ y: Float, _ r: Float, _ b: Float) -> [V2] { return [V2(x, y), V2(r, y), V2(r, b), V2(x, b)] }
    /// Corners as seen on a contact sheet with a scale of 4096 / side.
    static func rect(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ b: CGFloat, _ k: CGFloat) -> CGRect { return CGRect(x: x * k, y: y * k, width: (r - x) * k, height: (b - y) * k) }
}

enum AlpineMarks {
    static let enilive = Mark(Art.alpinePhoto, Art.quad(2101, 432, 2265, 404, 2266, 452, 2102, 466), paper: 0xd96aa6, inks: [0x1a1420]).trimmed
    static let ten = Mark(Art.alpinePhoto, Art.box(1792, 390, 1860, 474), paper: 0x101114, inks: [0xf0f0f0]).erasing([(0.86, 0, 1, 0.12), (0, 0.94, 0.1, 1)])
    static let modo = Mark(Art.alpinePhoto, Art.quad(1284, 548, 1360, 542, 1361, 575, 1286, 581), paper: 0x1a6da3, inks: [0xf2f6fa]).trimmed
    static let avature = Mark(Art.alpinePhoto, Art.quad(1394, 546, 1498, 533, 1499, 560, 1396, 570), paper: 0x1a6da3, inks: [0xf2f6fa]).trimmed
    static let wap = Mark(Art.alpinePhoto, Art.quad(1518, 528, 1618, 520, 1619, 548, 1520, 556), paper: 0x1a6da3, inks: [0xf2f6fa, 0xf7d04a]).trimmed
    static let etoro = Mark(Art.alpinePhoto, Art.quad(378, 766, 484, 748, 486, 782, 380, 798), paper: 0x0c0d10, inks: [0xe8e8e8]).trimmed
    static let bwt = Mark(Art.alpineTexture, Art.rect(212, 28, 432, 112, 3.195), key: .red).erasing([(0.965, 0, 1, 0.12)])
    static let msc = Mark(Art.alpineTexture, Art.rect(430, 14, 534, 52, 3.195), key: .grey).trimmed
    static let a = Mark(Art.alpineDecals, Art.rect(905, 996, 1040, 1078, 3.195), key: .alpha, scale: 8).trimmed
    static let oakberry = Mark(Art.alpineTexture, Art.rect(826, 888, 920, 930, 3.195), key: .light).trimmed
    static let moser = Mark(Art.alpineTexture, Art.rect(456, 132, 522, 148, 3.195), key: .grey).trimmed
    static let row = Mark(Art.alpineTexture, Art.rect(136, 118, 374, 135, 3.195), key: .grey).trimmed
    static let world = Mark(Art.alpineTexture, Art.rect(164, 58, 206, 98, 3.195), key: .grey).trimmed
    static let ada = Mark(Art.alpineTexture, Art.rect(108, 70, 154, 96, 3.195), key: .grey).trimmed
    static let businessolver = Mark(Art.alpineDecals, Art.rect(470, 860, 704, 905, 3.195), key: .alpha, scale: 6).trimmed
    static let rsturbo = Mark(Art.alpineTexture, Art.rect(800, 296, 872, 308, 3.195), key: .light).trimmed
    static let fia = Mark(Art.alpineTexture, Art.rect(920, 52, 950, 70, 3.195), key: .light).trimmed
    static let pirelli = Mark(Art.williamsDecals, Art.rect(174, 618, 228, 640, 4.26), key: .alpha).trimmed
    static let all: [(String, Mark)] = [("enilive", enilive), ("ten", ten), ("modo", modo), ("avature", avature), ("wap", wap), ("etoro", etoro), ("bwt", bwt), ("bwt+", bwt.grown(0.05)), ("msc", msc), ("a", a), ("oak", oakberry), ("moser", moser), ("row", row), ("world", world), ("ada", ada), ("bs", businessolver), ("rs", rsturbo), ("fia", fia), ("pirelli", pirelli)]
}

enum HaasMarks {
    static let gr = Mark(Art.haasPhoto, Art.quad(1480, 400, 1854, 397, 1854, 516, 1480, 504), paper: 0xe9ebee, inks: [0x141416, 0xc4141f]).erasing([(0.56, 0, 1, 0.022), (0.975, 0, 1, 0.1)])
    static let haas = Mark(Art.haasPhoto, Art.quad(1255, 645, 1662, 662, 1662, 764, 1255, 758), paper: 0xe4e6ea, inks: [0x141416], cut: 0.62).erasing([(0.9, 0.93, 1, 1)])
    static let ruckus = Mark(Art.haasPhoto, Art.quad(1336, 420, 1466, 406, 1468, 446, 1338, 460), paper: 0xc0141f, inks: [0xf6f2f2]).erasing([(0, 0, 0.24, 0.16)])
    static let orion = Mark(Art.haasPhoto, Art.quad(872, 659, 1012, 651, 1012, 690, 872, 696), paper: 0xdfe1e5, inks: [0x18181a, 0xc4202a]).trimmed
    static let fix = Mark(Art.haasPhoto, Art.box(1170, 654, 1237, 707), paper: 0xdfe1e5, inks: [0x18181a], cut: 0.66).trimmed
    static let mphasis = Mark(Art.haasPhoto, Art.quad(210, 716, 328, 704, 330, 744, 213, 760), paper: 0xc0141f, inks: [0xf6f2f2]).trimmed
    static let zoomex = Mark(Art.haasPhoto, Art.quad(1104, 804, 1218, 782, 1220, 810, 1107, 834), paper: 0x17181a, inks: [0xeeeeee]).trimmed
    static let lion = Mark(Art.haasPhoto, Art.box(2144, 484, 2224, 538), paper: 0xc9ccd2, inks: [0x22242a]).trimmed
    static let infobip = Mark(Art.haasPhoto, Art.quad(298, 812, 368, 794, 372, 816, 302, 834), paper: 0x26282b, inks: [0xd8d8d8]).trimmed
    static let chicago = Mark(Art.haasPhoto, Art.quad(374, 786, 448, 762, 456, 788, 380, 810), paper: 0x26282b, inks: [0xd8d8d8]).trimmed
    static let play = Mark(Art.haasDecals, Art.rect(466, 436, 546, 470, 4.26), key: .full).trimmed
    static let tooling = Mark(Art.haasDecals, Art.rect(380, 560, 476, 600, 4.26), key: .full).trimmed
    static let number = Mark(Art.haasDecals, Art.rect(164, 356, 236, 400, 4.26), key: .alpha).trimmed
    static let badge = Mark(Art.haasDecals, Art.rect(172, 614, 226, 664, 4.26), key: .full).trimmed
    static let flag = Mark(Art.haasDecals, Art.rect(180, 474, 220, 502, 4.26), key: .full).trimmed
    static let toyota = Mark(Art.haasDecals, Art.rect(162, 304, 238, 334, 4.26), key: .full).trimmed
    static let gazoo = Mark(Art.haasWings, Art.rect(603, 460, 629, 758, 5.22), turns: 3, key: .light).trimmed
    static let all: [(String, Mark)] = [("gr", gr), ("haas", haas), ("ruckus", ruckus), ("orion", orion), ("fix", fix), ("mphasis", mphasis), ("zoomex", zoomex), ("lion", lion), ("infobip", infobip), ("chicago", chicago), ("play", play), ("tooling", tooling), ("number", number), ("badge", badge), ("flag", flag), ("toyota", toyota), ("gazoo", gazoo)]
}

enum WilliamsMarks {
    static let atlassian = Mark(Art.williamsPhoto, Art.quad(1570, 522, 1868, 498, 1870, 544, 1572, 568), paper: 0x1b78b8, inks: [0xf4f8fc], cut: 0.3).trimmed
    static let peak = Mark(Art.williamsPhoto, Art.box(1642, 412, 1736, 492), paper: 0x1b78b8, inks: [0xf4f8fc]).trimmed
    static let duracell = Mark(Art.williamsPhoto, Art.quad(1418, 432, 1532, 422, 1533, 448, 1420, 458), paper: 0x15161a, inks: [0xeeeeee]).trimmed
    static let sword = Mark(Art.williamsPhoto, Art.quad(1770, 420, 1844, 416, 1845, 448, 1772, 452), paper: 0x1b78b8, inks: [0xe4eef6]).trimmed
    static let claude = Mark(Art.williamsPhoto, Art.quad(1260, 562, 1394, 554, 1395, 586, 1262, 595), paper: 0x1b78b8, inks: [0xf4f8fc, 0xe07b4a]).trimmed
    static let kraken = Mark(Art.williamsPhoto, Art.quad(1422, 552, 1535, 543, 1536, 573, 1424, 582), paper: 0x1b78b8, inks: [0xf4f8fc]).trimmed
    static let barclays = Mark(Art.williamsPhoto, Art.quad(1226, 670, 1450, 658, 1452, 698, 1228, 710), paper: 0x3a8cc4, inks: [0xf4f8fc]).trimmed
    static let komatsu = Mark(Art.williamsWings, Art.rect(661, 592, 699, 896, 4.26), turns: 1, key: .light).trimmed
    static let keeper = Mark(Art.williamsPhoto, Art.quad(1024, 806, 1176, 784, 1178, 818, 1026, 842), paper: 0x2a2620, inks: [0xeeeeee, 0xd8c020]).trimmed
    static let brillio = Mark(Art.williamsPhoto, Art.quad(934, 603, 1003, 598, 1004, 626, 935, 632), paper: 0x1b78b8, inks: [0xf4f8fc]).trimmed
    static let stephens = Mark(Art.williamsPhoto, Art.quad(840, 648, 1004, 642, 1005, 682, 842, 692), paper: 0x121316, inks: [0xeeeeee]).trimmed
    static let nmc = Mark(Art.williamsPhoto, Art.quad(392, 743, 456, 732, 460, 758, 396, 772), paper: 0x15161a, inks: [0xeeeeee]).trimmed
    static let airia = Mark(Art.williamsPhoto, Art.quad(236, 682, 338, 668, 341, 704, 239, 718), paper: 0x17181a, inks: [0xeeeeee]).erasing([(0.34, 0.06, 0.425, 0.36), (0.925, 0.06, 1, 0.34)])
    static let betway = Mark(Art.williamsPhoto, Art.box(343, 850, 446, 886), paper: 0x1c1c1e, inks: [0xf0f0f0]).trimmed
    static let jackpot = Mark(Art.williamsPhoto, Art.quad(331, 896, 468, 888, 468, 914, 332, 922), paper: 0x1c1c1e, inks: [0xf0f0f0, 0x6f9fd8]).trimmed
    static let gulf = Mark(Art.williamsPhoto, Art.box(1729, 594, 1800, 678), paper: 0x15161a, inks: [0xf06a1c, 0xf4f4f8, 0x1c2f6e]).erasing([(0, 0.62, 0.2, 1), (0, 0.8, 0.32, 1)])
    static let number = Mark(Art.williamsDecals, Art.rect(166, 396, 238, 452, 4.26), key: .alpha).trimmed
    static let vast = Mark(Art.williamsDecals, Art.rect(170, 588, 234, 612, 4.26), key: .alpha).trimmed
    static let w = Mark(Art.williamsDecals, Art.rect(178, 646, 222, 684, 4.26), key: .alpha).trimmed
    static let all: [(String, Mark)] = [("atlassian", atlassian), ("peak", peak), ("duracell", duracell), ("sword", sword), ("claude", claude), ("kraken", kraken), ("barclays", barclays), ("komatsu", komatsu), ("keeper", keeper), ("brillio", brillio), ("stephens", stephens), ("nmc", nmc), ("airia", airia), ("betway", betway), ("jackpot", jackpot), ("gulf", gulf), ("number", number), ("vast", vast), ("w", w)]
}
