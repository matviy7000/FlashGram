import CoreGraphics
import GGCore
import UIKit

/// The living storm (`GGLivingStorm`) in the moment of a strike, for a place where nothing can move: behind the cover of
/// a song on a car's screen.
public enum GGStormPicture {
    /// Lightning alone, on nothing. The lines are in shares of the side.
    public static func bolts(_ variant: GGFlashThemeVariant, side: CGFloat, lines: [(start: CGPoint, end: CGPoint)]) -> UIImage? {
        guard variant != .off else { return nil }
        let size = CGSize(width: 400.0, height: 400.0)
        func point(_ value: CGPoint) -> CGPoint { return CGPoint(x: value.x * size.width, y: value.y * size.height) }
        return GGLivingStormArt.bolts(variant, size: size, scale: side / size.width, lines: lines.map { (start: point($0.start), end: point($0.end)) }).map {
            UIImage(cgImage: $0, scale: side / size.width, orientation: .up)
        }
    }

    /// Takes a while: not for the main thread. The picture has `side` pixels both ways.
    public static func draw(_ variant: GGFlashThemeVariant, side: CGFloat) -> UIImage? {
        guard variant != .off, let clouds = GGFlashStormView.clouds(for: variant)?.cgImage else { return nil }
        let size = CGSize(width: 400.0, height: 400.0)
        guard let art = GGLivingStormArt.draw(variant, size: size, clouds: clouds, scale: 2.0), art.strikes.count > 3, art.cells.count > 8 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = side / size.width
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            context.interpolationQuality = .high
            func draw(_ image: CGImage, _ rect: CGRect, _ alpha: CGFloat, light: Bool = false, mirrored: Bool = false) {
                context.saveGState()
                context.setAlpha(alpha)
                if light { context.setBlendMode(.plusLighter) }
                context.translateBy(x: rect.midX, y: rect.midY)
                context.scaleBy(x: mirrored ? -1.0 : 1.0, y: -1.0)
                context.draw(image, in: CGRect(x: -rect.width * 0.5, y: -rect.height * 0.5, width: rect.width, height: rect.height))
                context.restoreGState()
            }
            (GGFlashStormView.fallbackColor(for: variant) ?? .black).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            // The sky of `GGLivingStormArt.cells`.
            let sky = CGSize(width: size.width * 1.16, height: size.height), left = -size.width * 0.08
            let factor = max(sky.width / CGFloat(clouds.width), sky.height / CGFloat(clouds.height))
            let fitted = CGSize(width: CGFloat(clouds.width) * factor, height: CGFloat(clouds.height) * factor)
            draw(clouds, CGRect(x: left + (sky.width - fitted.width) * 0.5, y: (sky.height - fitted.height) * 0.5, width: fitted.width, height: fitted.height), 0.92)
            for (index, alpha) in [(0, 0.9), (2, 1.0), (4, 0.8), (5, 0.7), (8, 0.9)] as [(Int, CGFloat)] {
                let cell = art.cells[index], frame = cell.frame.offsetBy(dx: left, dy: 0.0)
                draw(cell.light, frame, alpha)
                draw(cell.arc, frame, alpha * 0.8, light: true)
            }
            // One on each side: the cover hides the middle.
            for (index, middle, mirrored) in [(0, 0.09, false), (2, 0.91, true)] as [(Int, CGFloat, Bool)] {
                let strike = art.strikes[index], x = size.width * middle - strike.frame.width * 0.5
                draw(strike.image, CGRect(x: x, y: strike.frame.minY, width: strike.frame.width, height: strike.frame.height), 1.0, light: true, mirrored: mirrored)
            }
            draw(art.embers.image, CGRect(origin: .zero, size: art.embers.size), 1.0)
        }
    }
}
