import Foundation
import UIKit
import Display
import GGCore
import TelegramPresentationData

/// The theme's storm behind the login screens. Each screen draws its own, as chats do, so that one can slide over another;
/// they all show the same clouds and the same lightning.
final class GGAuthorizationStorm {
    private var storm: GGFlashStormView?
    private let shade = CALayer()

    static func isShown(theme: PresentationTheme) -> Bool {
        return theme.overallDarkAppearance && GGFlashStormView.isDesignEnabled
    }

    static func backgroundColor(theme: PresentationTheme) -> UIColor {
        guard self.isShown(theme: theme), let color = GGFlashStormView.fallbackColor(for: GGFlashStormView.currentVariant) else {
            return theme.list.plainBackgroundColor
        }
        return color
    }

    /// The card over a login screen. The theme's own blocks let the storm through, and with it the texts they cover.
    static func cardColor(theme: PresentationTheme) -> UIColor {
        guard self.isShown(theme: theme), let variant = GGFlashStormView.currentVariant.palette else { return theme.list.itemBlocksBackgroundColor.withAlphaComponent(1.0) }
        return UIColor(rgb: variant.raised)
    }

    /// Puts the storm under everything in `view`. The number of views it takes at the bottom.
    @discardableResult
    func update(in view: UIView, size: CGSize, theme: PresentationTheme) -> Int {
        guard Self.isShown(theme: theme) else {
            self.storm?.removeFromSuperview()
            self.storm = nil
            return 0
        }
        let storm: GGFlashStormView
        if let current = self.storm {
            storm = current
        } else {
            storm = GGFlashStormView(style: .profile)
            // Texts and thin lines have to be read over it.
            self.shade.backgroundColor = UIColor.black.withAlphaComponent(0.34).cgColor
            self.storm = storm
            view.insertSubview(storm, at: 0)
            view.layer.insertSublayer(self.shade, above: storm.layer)
        }
        let frame = CGRect(origin: CGPoint(), size: size)
        if size.width > 0.0, storm.frame != frame {
            storm.frame = frame
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.shade.frame = frame
            CATransaction.commit()
        }
        storm.configure(active: true, animate: GGFlashStormView.isAnimationsEnabled)
        return 1
    }
}
