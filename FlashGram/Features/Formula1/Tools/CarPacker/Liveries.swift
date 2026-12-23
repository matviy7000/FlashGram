import Foundation
import simd

func rgb(_ hex: Int) -> V3 { return V3(Float(hex >> 16 & 255), Float(hex >> 8 & 255), Float(hex & 255)) / 255 }

/// Height of a line through points, for borders between colours.
func line(_ x: Float, _ points: [(Float, Float)]) -> Float {
    guard let first = points.first, let last = points.last else { return 0 }
    if x <= first.0 { return first.1 }
    for (a, b) in zip(points, points.dropFirst()) where x <= b.0 { return a.1 + (b.1 - a.1) * (x - a.0) / (b.0 - a.0) }
    return last.1
}

enum Liveries {
    /// A ruler painted on the car, to read coordinates from renders.
    static let ruler = Livery(paint: { p, n, _ in
        func near(_ v: Float, _ step: Float, _ w: Float) -> Bool { let r = v / step; return abs(r - r.rounded()) * step < w }
        let side = abs(n.z) > 0.55 * abs(n.y), a = p.x, b = side ? p.y : p.z
        if near(a, 0.5, 0.008) || near(b, 0.5, 0.008) { return rgb(0xff0000) }
        if near(a, 0.1, 0.0035) || near(b, 0.1, 0.0035) { return rgb(0x202020) }
        return side ? rgb(0xe8e8e8) : rgb(0xbfd4ff)
    }, stickers: (-6 ... 6).flatMap { i -> [Livery.Sticker] in
        let x = Float(i) * 0.5
        return [0.25, 0.45, 0.65, 0.85, 1.05].map { Livery.Sticker(mark: Mark(String(format: "%.1f/%.2f", x, $0), font: "Helvetica-Bold"), view: .side, at: V2(x, $0), width: 0.14, color: V3(0, 0, 0.8)) }
            + [-0.75, -0.5, -0.25, 0, 0.25, 0.5, 0.75].map { Livery.Sticker(mark: Mark(String(format: "%.1f/%.2f", x, $0), font: "Helvetica-Bold"), view: .top, at: V2(x, $0), width: 0.14, color: V3(0.6, 0, 0)) }
    })
}

/// Places on the body the three repainted cars share.
private struct Body {
    static func halo(_ p: V3) -> Bool { return p.x > -1 && p.x < 0.07 && p.y > line(p.x, [(-0.95, 0.715), (-0.75, 0.745), (-0.45, 0.765), (0, 0.775), (0.07, 0.80)]) }
    static func mirror(_ p: V3) -> Bool { return abs(p.z) > 0.42 && p.y > 0.63 && p.x < -0.43 && p.x > -1.2 }
    static func pod(_ p: V3) -> Bool { return abs(p.z) > 0.30 && p.x > -0.62 && p.y < line(p.x, [(-0.5, 0.63), (0.5, 0.61), (1.0, 0.545), (1.6, 0.47)]) }
    /// The upper side of the nose, down to its tip.
    static func top(_ p: V3, _ n: V3) -> Bool { return p.x < -1.2 && n.y > 0.5 }
    static func rearWing(_ p: V3) -> Bool { return p.x > 1.5 }
    /// The faces of the end plates that look away from the car, and those that look at it.
    static func plate(_ p: V3, _ n: V3, _ outer: Bool) -> Bool { return abs(n.z) > 0.55 && abs(p.z) > 0.47 && (n.z * p.z > 0) == outer }
}

extension Liveries {
    static func williams() -> Livery {
        let blue = rgb(0x1779bf), black = rgb(0x0e0f12), white = rgb(0xeef1f6), indigo = rgb(0x20249a), gold = rgb(0xc8891c)
        typealias M = WilliamsMarks
        let navy = rgb(0x231f8a), galicia = Mark([(Mark("Galicia", font: "Georgia-Bold"), 0, 0, 1, nil), (Mark("Estrella", font: "Georgia-Bold"), 0, 0.36, 1, nil)])
        let nose: [(Mark, Float, Float)] = [(M.w, -2.50, 0.07), (AlpineMarks.pirelli, -2.41, 0.13), (M.vast, -2.33, 0.13), (M.brillio, -2.24, 0.11), (M.betway, -2.14, 0.13), (M.claude, -2.05, 0.15), (M.komatsu, -1.97, 0.17), (M.gulf, -1.85, 0.10), (M.number, -1.62, 0.17), (M.barclays, -1.46, 0.22), (M.atlassian, -1.29, 0.24), (M.peak, -1.18, 0.13)]
        var livery = Livery(paint: { p, n, wing in
            if wing {
                if Body.rearWing(p) { return Body.plate(p, n, true) ? (p.y > line(p.x, [(2.0, 0.755), (2.6, 0.785)]) ? indigo : white) : black }
                return p.x < -2.47 && n.x < 0 ? white : black
            }
            if Body.mirror(p) { return blue }
            if Body.halo(p) { return black }
            if p.y > 0.86, p.x > 0, p.x < 0.75 + (p.y - 0.86) * 0.25 {
                if p.x < 0.20 { return black }
                if p.x < 0.40 { return gold * (0.78 + 0.34 * pow(abs(sin(p.x * .pi / 0.018)), 0.6)) }
                return black
            }
            if p.x < -0.36, abs(p.z) < 0.46 {
                let edge = line(p.x, [(-2.6, 0.275), (-2.0, 0.40), (-1.0, 0.575), (-0.36, 0.60)])
                if Body.top(p, n) { return blue }
                if p.y < edge - 0.010 { return black }
                if p.y < edge { return rgb(0xf4dbe6) }
                return blue
            }
            if Body.pod(p) {
                let seam = p.x - (0.36 + (p.y - 0.20) * 1.25), low = line(p.x, [(-0.6, 0.38), (-0.1, 0.27), (0.4, 0.225), (1.2, 0.235), (1.6, 0.29)]), top = line(p.x, [(0.7, 0.60), (0.95, 0.50), (1.35, 0.475), (1.62, 0.36)])
                if p.y < low { return black }
                if seam > 0.012, p.y < top { return white }
                if seam > -0.012 && p.y < top + 0.012 || seam > 0 && p.y < top + 0.014 { return black }
                return p.x > 1.14 - (p.y - 0.5) * 0.25 ? black : blue
            }
            let hem = line(p.x, [(1.1, 0.607), (1.8, 0.645)])
            if p.x > 1.14 - (p.y - 0.5) * 0.25, p.y < hem { return p.y > hem - 0.007 ? rgb(0xf4dbe6) : black }
            return p.y < 0.24 ? black : blue
        })
        livery.stickers = [
            .init(mark: M.peak, view: .side, at: V2(0.99, 0.895), width: 0.125, to: 0.5), .init(mark: M.atlassian, view: .side, at: V2(1.25, 0.795), width: 0.60, turn: -2, to: 0.6),
            .init(mark: M.duracell, view: .side, at: V2(0.58, 0.955), width: 0.27, turn: 1, to: 0.4),
            .init(mark: M.claude, view: .side, at: V2(0.13, 0.705), width: 0.29, to: 0.8), .init(mark: M.kraken, view: .side, at: V2(0.60, 0.705), width: 0.27, to: 0.8),
            .init(mark: M.barclays, view: .side, at: V2(0.03, 0.435), width: 0.50, to: 1), .init(mark: M.komatsu, view: .side, at: V2(1.02, 0.36), width: 0.62, color: navy, turn: 1, to: 1),
            .init(mark: M.gulf, view: .side, at: V2(1.68, 0.535), width: 0.105, to: 0.6), .init(mark: M.brillio, view: .side, at: V2(-0.72, 0.655), width: 0.13, to: 0.41),
            .init(mark: M.stephens, view: .side, at: V2(-0.80, 0.50), width: 0.30, to: 0.45), .init(mark: M.nmc, view: .side, at: V2(-2.06, 0.325), width: 0.11, to: 0.35),
            .init(mark: M.sword, view: .side, at: V2(-2.28, 0.275), width: 0.13, to: 0.35), .init(mark: M.keeper, view: .side, at: V2(-0.745, 0.20), width: 0.29, from: 0.45, to: 1.1),
            .init(mark: M.betway, view: .side, at: V2(-2.08, 0.318), width: 0.16, from: 0.5, to: 1.1), .init(mark: M.jackpot, view: .side, at: V2(-2.09, 0.268), width: 0.18, from: 0.5, to: 1.1),
            .init(mark: M.airia, view: .inner, at: V2(-2.06, 0.285), width: 0.18, from: 0.45, to: 1.1),
            .init(mark: M.komatsu, view: .side, at: V2(2.29, 0.862), width: 0.34, from: 0.4, to: 0.8), .init(mark: galicia, view: .side, at: V2(2.35, 0.665), width: 0.20, color: rgb(0x8c1018), from: 0.4, to: 0.8),
            .init(mark: M.keeper, view: .side, at: V2(-0.19, 0.841), width: 0.13, turn: -16, from: 0.1, to: 0.6), .init(mark: M.airia, view: .side, at: V2(-0.37, 0.893), width: 0.075, turn: -12, from: 0.05, to: 0.6),
            .init(mark: M.atlassian, view: .top, at: V2(2.36, 0), width: 0.72, from: 0.6, to: 1.05), .init(mark: M.atlassian, view: .back, at: V2(0.885, 0), width: 0.72, from: 1.9, to: 3)
        ] + nose.map { .init(mark: $0.0, view: .top, at: V2($0.1, 0), width: $0.2, from: 0.2, to: 0.75) }
        let ring = Mark("JACKPOT CITY", font: "AvenirNext-Heavy")
        livery.wheel = { r, turn in
            if r > 0.36, r < 0.41 { return rgb(0xe2571d) }
            guard r > 0.74, r < 0.93 else { return nil }
            let half = (turn * 2).truncatingRemainder(dividingBy: 1)
            if half > 0.30, half < 0.70 { return simd_mix(rgb(0x1b1f22), white, V3(repeating: ring.sample((half - 0.32) / 0.36, (0.91 - r) / 0.15).w)) }
            return Int((half * 28).rounded(.down)) % 2 == 0 ? rgb(0x8a63d2) : rgb(0xe8e6f0)
        }
        livery.tyre = rgb(0xd8232a)
        return livery
    }

    static func haas() -> Livery {
        let white = rgb(0xeceef2), red = rgb(0xc8141f), black = rgb(0x0f1012)
        typealias M = HaasMarks
        let singha = Mark("SINGHA", font: "Copperplate-Bold", tracking: 0.02)
        let nose: [(Mark, Float, Float, Int)] = [(M.play, -2.49, 0.11, 0), (AlpineMarks.pirelli, -2.40, 0.13, 0x141416), (M.mphasis, -2.31, 0.13, 0x141416), (M.orion, -2.22, 0.15, 0), (M.chicago, -2.12, 0.15, 0x141416), (M.zoomex, -2.03, 0.16, 0x141416), (M.badge, -1.90, 0.12, 0), (M.flag, -1.76, 0.12, 0), (M.toyota, -1.64, 0.20, 0), (M.number, -1.47, 0.20, 0x141416)]
        var livery = Livery(paint: { p, n, wing in
            if wing {
                if Body.rearWing(p) {
                    if Body.plate(p, n, true) { return p.y < line(p.x, [(2.05, 0.60), (2.35, 0.50), (2.6, 0.50)]) + 0.02 || p.x > 2.575 ? black : white }
                    return abs(n.z) > 0.55 ? black : p.x > 2.26 ? red : black
                }
                if Body.plate(p, n, true) { return p.x > -1.93 - (p.y - 0.14) * 0.6 ? red : white }
                if Body.plate(p, n, false) { return red }
                return p.x < -2.47 && n.x < 0 ? white : p.x > -2.28 && abs(p.z) < 0.62 && n.y > 0 ? white : black
            }
            if Body.mirror(p) { return black }
            if Body.halo(p) { return white }
            if p.y > 0.86, p.x > 0, p.x < 0.72 + (p.y - 0.86) * 0.35 { return p.x < 0.20 ? black : red }
            if p.x < -0.36, abs(p.z) < 0.46 {
                let edge = line(p.x, [(-2.6, 0.285), (-2.0, 0.42), (-1.0, 0.625), (-0.42, 0.685)]), deep = line(p.x, [(-2.6, 0.012), (-1.6, 0.022), (-0.9, 0.055), (-0.42, 0.075)])
                // The dark cover in front of the cockpit, in a red frame.
                if n.y > 0.45, p.x > -1.36, p.y > edge {
                    let half = line(p.x, [(-1.36, 0.0), (-1.27, 0.10), (-0.5, 0.17)])
                    if abs(p.z) < half - 0.025 { return black }
                    if abs(p.z) < half { return red }
                }
                if p.y > edge || Body.top(p, n) { return white }
                if p.y > edge - deep, p.x < -0.50 - (edge - p.y) * 0.8 { return red }
                return p.x > -1.02 + (0.62 - p.y) * 0.9 ? (p.y < 0.36 ? black : white) : black
            }
            let swoop = line(p.x, [(0.02, 0.655), (1.0, 0.705), (1.75, 0.742)]), under = line(p.x, [(0.02, 0.650), (0.6, 0.635), (1.32, 0.60)])
            if p.x > 1.32 + (p.y - 0.60) * 0.35, p.y < swoop { return black }
            if p.x > 0.02, p.y < swoop + 0.011, p.y > swoop { return black }
            if p.x > 0.02, p.y < swoop, p.y > under { return red }
            if Body.pod(p) { return p.y < line(p.x, [(-0.6, 0.36), (-0.1, 0.25), (0.4, 0.205), (1.2, 0.22), (1.5, 0.30), (1.62, 0.44)]) || p.x > 1.60 ? black : white }
            return p.y < 0.24 ? black : white
        })
        livery.stickers = [
            .init(mark: M.gr, view: .side, at: V2(1.13, 0.845), width: 0.60, turn: -3, to: 0.6), .init(mark: M.haas, view: .side, at: V2(0.70, 0.375), width: 0.86, color: black, turn: 2, to: 1),
            .init(mark: M.ruckus, view: .side, at: V2(0.49, 0.965), width: 0.29, to: 0.4), .init(mark: M.orion, view: .side, at: V2(-0.74, 0.53), width: 0.27, to: 0.45),
            .init(mark: M.fix, view: .side, at: V2(-0.17, 0.47), width: 0.125, color: black, to: 1), .init(mark: M.zoomex, view: .side, at: V2(-0.745, 0.20), width: 0.28, from: 0.45, to: 1.1),
            .init(mark: M.infobip, view: .side, at: V2(-2.27, 0.275), width: 0.13, to: 0.35), .init(mark: M.chicago, view: .side, at: V2(-2.07, 0.325), width: 0.14, to: 0.35),
            .init(mark: M.tooling, view: .side, at: V2(-2.18, 0.265), width: 0.25, from: 0.5, to: 1.1), .init(mark: M.mphasis, view: .inner, at: V2(-2.06, 0.285), width: 0.19, from: 0.45, to: 1.1),
            .init(mark: M.play, view: .side, at: V2(2.28, 0.885), width: 0.31, from: 0.4, to: 0.8), .init(mark: M.lion, view: .side, at: V2(2.35, 0.735), width: 0.17, color: black, from: 0.4, to: 0.8),
            .init(mark: singha, view: .side, at: V2(2.36, 0.635), width: 0.22, color: black, from: 0.4, to: 0.8),
            .init(mark: M.orion, view: .side, at: V2(-0.36, 0.893), width: 0.10, turn: -12, from: 0.05, to: 0.6), .init(mark: M.play, view: .side, at: V2(-0.17, 0.836), width: 0.10, turn: -16, from: 0.1, to: 0.6),
            .init(mark: M.gazoo, view: .top, at: V2(2.36, 0), width: 0.80, from: 0.6, to: 1.05), .init(mark: M.gazoo, view: .back, at: V2(0.885, 0), width: 0.80, from: 1.9, to: 3),
            .init(mark: M.haas, view: .top, at: V2(-2.22, 0.40), width: 0.26, color: black, from: 0, to: 0.3), .init(mark: M.haas, view: .top, at: V2(-2.22, -0.40), width: 0.26, color: black, from: 0, to: 0.3)
        ] + nose.map { .init(mark: $0.0, view: .top, at: V2($0.1, 0), width: $0.2, color: rgb($0.3), from: 0.2, to: 0.75) }
        return livery
    }

    static func alpine() -> Livery {
        let pink = rgb(0xec6fb0), blue = rgb(0x0e69ab), black = rgb(0x0e0f12), navy = rgb(0x1c1c62), ink = rgb(0x1a1424)
        typealias M = AlpineMarks
        let outline = M.bwt.grown(0.045), name = Mark("ALPINE", font: "Futura-Medium", tracking: 0.28), indra = Mark("IndraMind", font: "HelveticaNeue-Light", tracking: 0.03)
        let grown = Float(outline.width) / Float(M.bwt.width)
        func bwt(_ view: Livery.View, _ at: V2, _ width: Float, turn: Float = 0, from: Float = 0, to: Float = 3) -> [Livery.Sticker] {
            return [.init(mark: Mark([(outline, 0, 0, grown, 0xf4f4f8), (M.bwt, (grown - 1) / 2, (grown - 1) / 2, 1, 0x1c1c62)], density: 1900), view: view, at: at, width: width, turn: turn, from: from, to: to)]
        }
        let nose: [(Mark, Float, Float, V3)] = [(M.a, -2.52, 0.09, V3(1, 1, 1)), (M.enilive, -2.31, 0.17, ink), (M.msc, -2.23, 0.16, ink), (M.pirelli, -2.15, 0.13, ink), (M.moser, -2.08, 0.17, ink), (M.bwt, -1.95, 0.17, navy), (M.ten, -1.68, 0.13, ink), (name, -1.36, 0.32, ink)]
        var livery = Livery(paint: { p, n, wing in
            if wing {
                if Body.rearWing(p) {
                    if Body.plate(p, n, true) { return p.y > line(p.x, [(2.0, 0.735), (2.6, 0.685)]) ? pink : black }
                    return abs(n.z) > 0.55 || p.x < 2.22 ? black : pink
                }
                if Body.plate(p, n, true) { return p.x > -2.16 - (p.y - 0.14) * 0.5 && p.x < -2.0 - (p.y - 0.14) * 0.5 ? rgb(0x7d3a62) : pink }
                return abs(p.z) < 0.62 && p.x > -2.34 && n.y > 0 ? pink : black
            }
            if Body.mirror(p) { return black }
            if Body.halo(p) { return pink }
            if p.y > 0.86, p.x < 0.20, p.x > 0 { return black }
            if p.x < -0.36, abs(p.z) < 0.46 {
                let edge = line(p.x, [(-2.6, 0.45), (-2.36, 0.40), (-2.0, 0.475), (-1.0, 0.675), (-0.36, 0.715)])
                if p.x < -2.36 { return p.y < 0.225 ? black : blue }
                if p.y > edge || Body.top(p, n) { return pink }
                if p.y > edge - 0.006, p.x > -2.36 { return rgb(0xb9c0c8) }
                return p.y < line(p.x, [(-2.6, 0.225), (-2.0, 0.315), (-1.0, 0.40), (-0.36, 0.43)]) ? black : blue
            }
            if Body.pod(p) {
                if p.y < line(p.x, [(-0.6, 0.38), (-0.1, 0.275), (0.4, 0.235), (1.1, 0.245), (1.5, 0.31), (1.6, 0.42)]) || p.x > 1.56 { return black }
                return p.x < -0.46 ? black : pink
            }
            // The leaning pink field with the A, black behind it and along the top.
            let lean = p.x - (p.y - 0.60) * 0.62
            if lean > 1.36 { return black }
            if p.y > line(p.x, [(0.70, 1.06), (1.36, 0.862)]), p.x > 0.7 { return black }
            if lean > 1.00 { return pink }
            return p.y < 0.24 ? black : blue
        })
        livery.stickers = bwt(.side, V2(0.66, 0.405), 0.62, turn: 1, to: 1) + bwt(.top, V2(2.365, 0), 0.46, from: 0.6, to: 1.05) + bwt(.back, V2(0.885, 0), 0.40, from: 1.9, to: 3)
            + bwt(.top, V2(-2.22, 0.40), 0.30, from: 0, to: 0.3) + bwt(.top, V2(-2.22, -0.40), 0.30, from: 0, to: 0.3) + [
            .init(mark: M.enilive, view: .side, at: V2(0.82, 0.835), width: 0.46, turn: 1, to: 0.6), .init(mark: M.a, view: .side, at: V2(0.36, 0.965), width: 0.13, to: 0.4),
            .init(mark: M.ten, view: .side, at: V2(1.64, 0.795), width: 0.085, to: 0.4), .init(mark: M.a, view: .side, at: V2(1.31, 0.79), width: 0.27, to: 0.7),
            .init(mark: M.modo, view: .side, at: V2(0.08, 0.705), width: 0.17, to: 0.8), .init(mark: M.avature, view: .side, at: V2(0.40, 0.705), width: 0.23, to: 0.8), .init(mark: M.wap, view: .side, at: V2(0.74, 0.70), width: 0.21, to: 0.8),
            .init(mark: M.msc, view: .side, at: V2(-0.02, 0.46), width: 0.42, color: ink, to: 1), .init(mark: M.world, view: .side, at: V2(1.16, 0.435), width: 0.115, color: navy, to: 1), .init(mark: M.ada, view: .side, at: V2(1.36, 0.42), width: 0.12, color: navy, to: 1),
            .init(mark: M.moser, view: .side, at: V2(-0.76, 0.58), width: 0.26, to: 0.45), .init(mark: M.etoro, view: .side, at: V2(-2.27, 0.265), width: 0.15, to: 0.35), .init(mark: M.fia, view: .side, at: V2(-2.06, 0.285), width: 0.065, to: 0.35),
            .init(mark: M.oakberry, view: .inner, at: V2(-2.06, 0.285), width: 0.17, from: 0.45, to: 1.1), .init(mark: M.businessolver, view: .side, at: V2(-0.745, 0.20), width: 0.30, from: 0.45, to: 1.1),
            .init(mark: M.enilive, view: .side, at: V2(2.34, 0.84), width: 0.40, color: ink, from: 0.4, to: 0.8), .init(mark: indra, view: .side, at: V2(2.38, 0.63), width: 0.20, from: 0.4, to: 0.8),
            .init(mark: M.businessolver, view: .side, at: V2(-0.20, 0.843), width: 0.15, color: ink, turn: -16, from: 0.1, to: 0.6)
        ] + nose.map { .init(mark: $0.0, view: .top, at: V2($0.1, 0), width: $0.2, color: $0.3, from: 0.2, to: 0.75) }
        livery.wheel = { r, _ in r > 0.76 && r < 0.92 ? rgb(0xff9ed4) : nil }
        livery.tyre = rgb(0xe6e6e6)
        return livery
    }
}
