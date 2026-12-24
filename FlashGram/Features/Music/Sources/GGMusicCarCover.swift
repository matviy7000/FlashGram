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

/// The storm around a cover.
public final class GGMusicCarFrame {
    private let storm: UIImage
    private let look: GGFlashThemeVariant

    init(storm: UIImage, look: GGFlashThemeVariant) {
        self.storm = storm
        self.look = look
    }

    /// Without a cover it is the emblem of the theme. The system asks for the picture when and where it needs it.
    public func artwork(_ cover: UIImage?) -> MPMediaItemArtwork {
        let side = self.storm.size.width * self.storm.scale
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
            self.storm.draw(in: bounds)
            let light = UIColor(rgb: self.look == .reverseFlash ? 0xff2a34 : 0xff8a24)
            // Bright enough for a screen in daylight.
            UIColor(rgb: self.look == .reverseFlash ? 0x6b3a04 : 0x8a1a04).withAlphaComponent(0.55).setFill()
            context.setBlendMode(.plusLighter)
            context.fill(bounds)
            context.setBlendMode(.normal)
            guard let picture = cover ?? UIImage(named: self.look.emblemImageName, in: .main, compatibleWith: nil), picture.size.width > 0.0, picture.size.height > 0.0 else { return }
            let place = bounds.insetBy(dx: side * 0.16, dy: side * 0.16), shape = UIBezierPath(roundedRect: place, cornerRadius: side * 0.05)
            for blur in [0.11, 0.035] as [CGFloat] {
                context.saveGState()
                context.setShadow(offset: .zero, blur: side * blur, color: light.cgColor)
                UIColor.black.setFill()
                shape.fill()
                context.restoreGState()
            }
            context.saveGState()
            shape.addClip()
            let scale = max(place.width / picture.size.width, place.height / picture.size.height)
            let size = CGSize(width: picture.size.width * scale, height: picture.size.height * scale)
            picture.draw(in: CGRect(x: place.midX - size.width * 0.5, y: place.midY - size.height * 0.5, width: size.width, height: size.height))
            context.restoreGState()
            light.withAlphaComponent(0.75).setStroke()
            shape.lineWidth = max(1.0, side * 0.006)
            shape.stroke()
        }
    }
}
