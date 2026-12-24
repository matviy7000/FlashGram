import Display
import Foundation
import GGAppearanceSettings
import GGCore
import MediaPlayer
import SwiftSignalKit
import UIKit

/// The covers of the player on a car's screen. The system draws that player, beside the map too, and leaves to the app
/// only the picture and the names: so the picture brings the storm of the theme.
public enum GGMusicCarCover {
    static let isConnected = ValuePromise<Bool>(false, ignoreRepeated: true)

    private static let queue = Queue(name: "GGMusicCarCover", qos: .userInitiated)
    private static let side: CGFloat = 640.0

    /// The frame of the covers, or `nil` away from a car and without a Flash theme. Drawn off the main thread, once for a theme.
    public static let frames: Signal<GGMusicCarFrame?, NoError> = {
        let look = combineLatest(GGMusicCarCover.isConnected.get(), GGMusicAppearance.showsInCar.signal, GGMusicAppearance.style.signal,
                                 GGMusicAppearance.followsFlash.signal, GGAppearanceSnapshot.signal)
        |> map { isConnected, isShown, _, _, _ -> GGFlashThemeVariant in
            return isConnected && isShown ? GGMusicAppearance.widgetVariant : .off
        }
        |> distinctUntilChanged
        return look
        |> mapToSignal { look -> Signal<GGMusicCarFrame?, NoError> in
            guard look != .off else { return .single(nil) }
            return Signal { subscriber in
                subscriber.putNext(GGStormPicture.draw(look, side: GGMusicCarCover.side).map { GGMusicCarFrame(storm: $0, look: look) })
                subscriber.putCompletion()
                return EmptyDisposable
            }
            |> runOn(GGMusicCarCover.queue)
        }
    }()
}

/// The storm around a cover. Nothing in it has an edge: the cover goes over into the storm, and the storm into the colour of
/// the player, which is glass over the wallpaper of CarPlay (red for the Flash, brown for the Reverse-Flash).
public final class GGMusicCarFrame {
    private static let coverInset: CGFloat = 0.18
    private static let coverRadius: CGFloat = 0.06

    /// From behind the cover to the edges of the picture, all around: no other part of the player is the app's to draw.
    private static let bolts: [(start: CGPoint, end: CGPoint)] = [
        (CGPoint(x: 0.38, y: 0.24), CGPoint(x: 0.20, y: 0.05)), (CGPoint(x: 0.72, y: 0.24), CGPoint(x: 0.93, y: 0.09)), (CGPoint(x: 0.77, y: 0.58), CGPoint(x: 0.97, y: 0.70)),
        (CGPoint(x: 0.56, y: 0.77), CGPoint(x: 0.66, y: 0.96)), (CGPoint(x: 0.25, y: 0.72), CGPoint(x: 0.06, y: 0.90)), (CGPoint(x: 0.23, y: 0.42), CGPoint(x: 0.03, y: 0.36))
    ]

    private let look: GGFlashThemeVariant
    private let side: CGFloat
    /// Under the cover.
    private let ground: UIImage
    /// Over its edges: the lightning that reaches into it.
    private let sparks: UIImage
    private let coverMask: CGImage?

    /// Takes a while: not for the main thread.
    init(storm: UIImage, look: GGFlashThemeVariant) {
        let side = storm.size.width * storm.scale, bounds = CGRect(x: 0.0, y: 0.0, width: side, height: side)
        let isReverse = look == .reverseFlash
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        self.look = look
        self.side = side
        self.coverMask = Self.mask { distance in Self.step(distance, from: -0.012, to: 0.05) }
        // From the edges of the picture.
        let stormMask = Self.mask(inset: 0.0, radius: 0.24) { distance in Self.step(distance, from: 0.0, to: 0.12) }
        let sparksMask = Self.mask { distance in Self.step(distance, from: 0.13, to: 0.0) * Self.step(distance, from: -0.05, to: 0.0) }
        self.sparks = UIGraphicsImageRenderer(bounds: bounds, format: format).image { renderer in
            if let sparksMask { renderer.cgContext.clip(to: bounds, mask: sparksMask) }
            storm.draw(in: bounds)
        }
        format.opaque = true
        self.ground = UIGraphicsImageRenderer(bounds: bounds, format: format).image { renderer in
            let context = renderer.cgContext
            UIColor(rgb: isReverse ? 0x2c1a08 : 0x3a0608).setFill()
            context.fill(bounds)
            context.saveGState()
            if let stormMask { context.clip(to: bounds, mask: stormMask) }
            storm.draw(in: bounds)
            // Bright enough for a screen in daylight.
            UIColor(rgb: isReverse ? 0x6b3a04 : 0x8a1a04).withAlphaComponent(0.55).setFill()
            context.setBlendMode(.plusLighter)
            context.fill(bounds)
            context.setBlendMode(.normal)
            // The light of the strikes behind the cover.
            context.setShadow(offset: .zero, blur: side * 0.09, color: UIColor(rgb: isReverse ? 0xff2a34 : 0xff8a24).cgColor)
            UIColor.black.setFill()
            UIBezierPath(roundedRect: bounds.insetBy(dx: side * (Self.coverInset + 0.03), dy: side * (Self.coverInset + 0.03)), cornerRadius: side * Self.coverRadius).fill()
            context.restoreGState()
            GGStormPicture.bolts(look, side: side, lines: Self.bolts)?.draw(in: bounds, blendMode: .plusLighter, alpha: 0.42)
        }
    }

    /// Without a cover it is the emblem of the theme. The system asks for the picture when and where it needs it.
    public func artwork(_ cover: UIImage?) -> MPMediaItemArtwork {
        let side = self.side
        return MPMediaItemArtwork(boundsSize: CGSize(width: side, height: side), requestHandler: { size in
            let wanted = min(size.width, size.height)
            return self.draw(cover, side: wanted.isFinite && wanted > 0.0 ? min(side, wanted) : side)
        })
    }

    func draw(_ cover: UIImage?, side: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let bounds = CGRect(x: 0.0, y: 0.0, width: side, height: side)
        return UIGraphicsImageRenderer(bounds: bounds, format: format).image { renderer in
            let context = renderer.cgContext
            self.ground.draw(in: bounds)
            guard let picture = cover ?? UIImage(named: self.look.emblemImageName, in: .main, compatibleWith: nil), picture.size.width > 0.0, picture.size.height > 0.0 else { return }
            let place = bounds.insetBy(dx: side * Self.coverInset, dy: side * Self.coverInset)
            context.saveGState()
            if let coverMask = self.coverMask { context.clip(to: bounds, mask: coverMask) }
            context.clip(to: place)
            let scale = max(place.width / picture.size.width, place.height / picture.size.height)
            let size = CGSize(width: picture.size.width * scale, height: picture.size.height * scale)
            picture.draw(in: CGRect(x: place.midX - size.width * 0.5, y: place.midY - size.height * 0.5, width: size.width, height: size.height))
            context.restoreGState()
            self.sparks.draw(in: bounds, blendMode: .plusLighter, alpha: 0.45)
        }
    }

    private static func step(_ value: CGFloat, from: CGFloat, to: CGFloat) -> CGFloat {
        let part = min(1.0, max(0.0, (value - from) / (to - from)))
        return part * part * (3.0 - 2.0 * part)
    }

    /// A grey picture for `CGContext.clip(to:mask:)`: how much is seen at a distance into a rounded square. All lengths are
    /// shares of the side.
    private static func mask(inset: CGFloat = GGMusicCarFrame.coverInset, radius: CGFloat = GGMusicCarFrame.coverRadius, _ value: (CGFloat) -> CGFloat) -> CGImage? {
        let count = 256
        var bytes = [UInt8](repeating: 0, count: count * count)
        let straight = 0.5 - inset - radius
        for y in 0 ..< count {
            for x in 0 ..< count {
                let dx = abs((CGFloat(x) + 0.5) / CGFloat(count) - 0.5) - straight, dy = abs((CGFloat(y) + 0.5) / CGFloat(count) - 0.5) - straight
                let outside = hypot(max(dx, 0.0), max(dy, 0.0)) + min(max(dx, dy), 0.0) - radius
                bytes[y * count + x] = UInt8(min(1.0, max(0.0, value(-outside))) * 255.0)
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: count, height: count, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: count, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
