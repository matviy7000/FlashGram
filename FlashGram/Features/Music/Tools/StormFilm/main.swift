import GGCore
import UIKit

// Films the living storm of the Flash themes and packs the film into fonts for the music widget (see README.md in this directory).
//   stormfilm <Telegram-iOS> <out>
//   stormfilm sheet <Telegram-iOS> <png> flash|reverse      a few frames side by side
let rate = 12, turn = 10.0, width = 600, height = 300
let quality = 0.5
/// In points: larger than a widget, so the lightning in it is finer than on a whole screen.
let stage = CGSize(width: 560, height: 280)

/// A cloud lit from inside, or a strike out of it. A small widget shows the middle half of the film.
struct Flash {
    let time: Double, cell: Int, strength: Double, length: Double
    var strike: (index: Int, middle: CGFloat, mirrored: Bool)?
}

// Never two strikes within a second and a half: quick flashing is hard on the eyes, and for some people dangerous.
let script = [
    Flash(time: 0.2, cell: 3, strength: 0.75, length: 1.1),
    Flash(time: 1.5, cell: 2, strength: 0.95, length: 1.2, strike: (0, 0.60, false)),
    Flash(time: 3.0, cell: 7, strength: 0.7, length: 1.1),
    Flash(time: 4.1, cell: 1, strength: 0.85, length: 1.2),
    Flash(time: 5.3, cell: 0, strength: 0.95, length: 1.2, strike: (2, 0.36, true)),
    Flash(time: 6.8, cell: 4, strength: 0.8, length: 1.1),
    Flash(time: 8.0, cell: 2, strength: 0.95, length: 1.2, strike: (3, 0.74, false)),
    Flash(time: 9.2, cell: 5, strength: 0.65, length: 1.1)
]

final class Storm {
    private let art: GGLivingStormArt, clouds: CGImage, backdrop: [UInt32], isReverse: Bool

    init(_ folder: URL, reverse: Bool) {
        self.isReverse = reverse
        self.clouds = UIImage(contentsOfFile: folder.appendingPathComponent(reverse ? "ReverseFlashStormClouds.jpg" : "FlashStormClouds.jpg").path)!.cgImage!
        // The colours of `GGFlashStormView`.
        self.backdrop = reverse ? [0x251800, 0x261304, 0x0d0703] : [0x250705, 0x4d0b06, 0x110403]
        self.art = GGLivingStormArt.draw(reverse ? .reverseFlash : .flash, size: stage, clouds: self.clouds, scale: 2)!
    }

    /// The course of `GGLivingStorm.flicker`.
    private func flicker(_ time: Double, _ length: Double) -> Double {
        let values = [0.0, 1.0, 0.28, 0.62, 0.20, 0.25, 0.0], times = [0.0, 0.07, 0.20, 0.36, 0.52, 0.66, 1.0], part = time / length
        guard part > 0, part < 1, let next = times.firstIndex(where: { $0 > part }) else { return 0 }
        let share = (part - times[next - 1]) / (times[next] - times[next - 1])
        return values[next - 1] + (values[next] - values[next - 1]) * share
    }

    func frame(_ time: Double) -> CGImage {
        let scale = CGFloat(width) / stage.width, w = stage.width, h = stage.height, angle = time / turn * 2 * .pi
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.interpolationQuality = .high
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        func draw(_ image: CGImage, _ rect: CGRect, _ alpha: Double, light: Bool = false, mirrored: Bool = false) {
            guard alpha > 0.003 else { return }
            context.saveGState()
            context.setAlpha(CGFloat(min(1, alpha)))
            if light { context.setBlendMode(.plusLighter) }
            context.translateBy(x: rect.midX, y: rect.midY)
            context.scaleBy(x: mirrored ? -1 : 1, y: -1)
            context.draw(image, in: CGRect(x: -rect.width / 2, y: -rect.height / 2, width: rect.width, height: rect.height))
            context.restoreGState()
        }
        let colors = self.backdrop.map { CGColor(srgbRed: CGFloat($0 >> 16 & 255) / 255, green: CGFloat($0 >> 8 & 255) / 255, blue: CGFloat($0 & 255) / 255, alpha: 1) }
        context.drawLinearGradient(CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: nil)!, start: .zero, end: CGPoint(x: 0, y: h), options: [])

        // Everything goes round in ten seconds: the first picture follows the last one.
        let sky = CGSize(width: w * 1.16, height: h), shift = CGFloat(sin(angle)) * w * 0.055
        let factor = max(sky.width / CGFloat(self.clouds.width), sky.height / CGFloat(self.clouds.height))
        let fitted = CGSize(width: CGFloat(self.clouds.width) * factor, height: CGFloat(self.clouds.height) * factor)
        let left = -w * 0.08 + shift
        draw(self.clouds, CGRect(x: left + (sky.width - fitted.width) / 2, y: (sky.height - fitted.height) / 2, width: fitted.width, height: fitted.height), 0.92)

        let flashes = script.map { flash in (flash, (time - flash.time + turn).truncatingRemainder(dividingBy: turn)) }
        for (flash, since) in flashes {
            let cell = self.art.cells[flash.cell], frame = cell.frame.offsetBy(dx: left, dy: 0)
            draw(cell.light, frame, flash.strength * self.flicker(since, flash.length))
            draw(cell.arc, frame, min(1, flash.strength + 0.15) * self.flicker(since - 0.05, flash.length * 0.8), light: true)
        }
        for (flash, since) in flashes {
            guard let hit = flash.strike else { continue }
            let strike = self.art.strikes[hit.index], x = w * hit.middle - strike.frame.width / 2, light = self.flicker(since - 0.1, flash.length)
            draw(strike.image, CGRect(x: x, y: strike.frame.minY, width: strike.frame.width, height: strike.frame.height), light, light: true, mirrored: hit.mirrored)
            let foot = x + (hit.mirrored ? strike.frame.maxX - strike.end.x : strike.end.x - strike.frame.minX), reach = w * 0.5
            draw(self.art.glow, CGRect(x: foot - reach, y: strike.end.y - reach * 0.6, width: reach * 2, height: reach * 1.2), 0.5 * light)
        }

        let bank = self.art.bank, smoke = self.art.smoke, embers = self.art.embers
        draw(bank.image, CGRect(x: -bank.size.width * 0.18 + CGFloat(cos(angle)) * w * 0.09, y: CGFloat(sin(angle)) * 5, width: bank.size.width, height: bank.size.height), 0.8 + 0.1 * cos(angle))
        draw(smoke.image, CGRect(x: -smoke.size.width * 0.16 - CGFloat(sin(angle)) * w * 0.14, y: 0, width: smoke.size.width, height: smoke.size.height), 0.8 - 0.2 * sin(angle))
        for step in 0 ..< 2 {
            draw(embers.image, CGRect(x: 0, y: h * CGFloat(step) - CGFloat(time / turn) * h, width: embers.size.width, height: embers.size.height), 0.9)
        }

        // The speedster, once a round. The Reverse-Flash runs the other way.
        let run = (time - 6.9) / 0.75
        if run > 0, run < 1 {
            let streak = self.art.streak, way = CGFloat(run * run), x = -streak.size.width / 2 + (w + streak.size.width) * way
            draw(streak.image, CGRect(x: (self.isReverse ? w - x : x) - streak.size.width / 2, y: h * 0.86 - streak.size.height / 2, width: streak.size.width, height: streak.size.height), 0.9 * min(1, (1 - run) * 4), mirrored: self.isReverse)
        }
        return context.makeImage()!
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 2 else { print("usage: stormfilm <Telegram-iOS> <out>"); exit(2) }
if arguments[0] == "sheet" {
    let storm = Storm(URL(fileURLWithPath: arguments[1]), reverse: arguments[3] == "reverse"), times = [0.0, 0.3, 1.7, 2.0, 4.2, 5.5, 7.2, 8.2]
    let sheet = CGContext(data: nil, width: width * 2, height: height * 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    for (index, time) in times.enumerated() { sheet.draw(storm.frame(time), in: CGRect(x: index % 2 * width, y: (3 - index / 2) * height, width: width, height: height)) }
    try encode(sheet.makeImage()!, "public.png", 1).write(to: URL(fileURLWithPath: arguments[2]))
    exit(0)
}
let out = URL(fileURLWithPath: arguments[1])
for (name, reverse) in [("storm_flash", false), ("storm_reverse", true)] {
    let storm = Storm(URL(fileURLWithPath: arguments[0]), reverse: reverse)
    let frames = (0 ..< rate * Int(turn)).map { index in autoreleasepool { bare(encode(storm.frame(Double(index) / Double(rate)), "public.jpeg", quality)) } }
    print(name, try PictureFont.write(film: name, frames: frames, rate: rate, width: width, height: height, to: out) / 1024, "KB")
    // Where nothing moves: a moment with lightning in it.
    try encode(storm.frame(1.78), "public.jpeg", 0.8).write(to: out.appendingPathComponent("F1Spin-\(name).jpg"))
}
