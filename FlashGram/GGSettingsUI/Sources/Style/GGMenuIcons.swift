import Foundation
import UIKit
import Display
import AppBundle
import TelegramPresentationData
import GGCore

// Monochrome settings glyphs share the same tint.
public func ggMenuIconColor(theme: PresentationTheme) -> UIColor {
    if theme.overallDarkAppearance {
        return UIColor(rgb: 0xE3E3E8)
    } else {
        return UIColor(rgb: 0xB6B6BD)
    }
}

/// The app emblem used for the root header and the Settings row.
private let ggBrandIconName = "FlashGramEmblem"

/// Side of the root header's mark.
let ggSettingsHeaderMarkSide: CGFloat = 64.0

private let ggMenuIconSize = CGSize(width: 24.0, height: 24.0)

/// Main-thread cache: menu screens are rebuilt on every settings change, and a fresh UIImage per
/// rebuild would make ItemList re-apply every icon (it compares images by identity).
private final class GGMenuIconCache {
    static let shared = GGMenuIconCache()

    private var images: [String: UIImage] = [:]
    // The tile is asked for by Telegram's Settings, which may build its rows off the main thread:
    // static lets are initialized once and thread-safely.
    private static let tile: UIImage? = ggRenderSettingsTile()

    func image(for icon: GGMenuIcon, color: UIColor) -> UIImage? {
        assert(Thread.isMainThread)
        let key = "\(icon)|\(color.ggHexKey)"
        if let image = self.images[key] {
            return image
        }
        guard let image = ggRenderMenuIcon(icon, color: color) else {
            return nil
        }
        self.images[key] = image
        return image
    }

    func settingsTile() -> UIImage? {
        return GGMenuIconCache.tile
    }

    func mark(variant: GGFlashThemeVariant, side: CGFloat) -> UIImage? {
        assert(Thread.isMainThread)
        let key = "headerMark.\(variant.rawValue).\(Int(side))"
        if let image = self.images[key] {
            return image
        }
        guard let image = ggRenderHeaderMark(iconName: variant.emblemImageName, side: side) else {
            return nil
        }
        self.images[key] = image
        return image
    }
}

private extension UIColor {
    var ggHexKey: String {
        var red: CGFloat = 0.0
        var green: CGFloat = 0.0
        var blue: CGFloat = 0.0
        var alpha: CGFloat = 0.0
        self.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return String(format: "%02x%02x%02x%02x", Int(red * 255.0), Int(green * 255.0), Int(blue * 255.0), Int(alpha * 255.0))
    }
}

/// Glyph for a menu row, 24 pt, tinted with `ggMenuIconColor(theme:)`.
public func ggMenuIcon(_ icon: GGMenuIcon, theme: PresentationTheme) -> UIImage? {
    return GGMenuIconCache.shared.image(for: icon, color: ggMenuIconColor(theme: theme))
}

/// Same glyph tinted with an arbitrary color (accent marks in previews).
func ggMenuIcon(_ icon: GGMenuIcon, color: UIColor) -> UIImage? {
    return GGMenuIconCache.shared.image(for: icon, color: color)
}

/// The «Telegram» row in Telegram's Settings: the standard 30 pt tile, like its neighbours.
public func ggSettingsTileIcon() -> UIImage? {
    return GGMenuIconCache.shared.settingsTile()
}

func ggSettingsHeaderMark(variant: GGFlashThemeVariant, side: CGFloat = ggSettingsHeaderMarkSide) -> UIImage? {
    return GGMenuIconCache.shared.mark(variant: variant, side: side)
}

private func ggRenderMenuIcon(_ icon: GGMenuIcon, color: UIColor) -> UIImage? {
    let tinted: UIImage?
    switch icon {
    case .brand:
        return ggSettingsTileIcon()
    case let .bundle(name):
        tinted = generateTintedImage(image: UIImage(bundleImageName: name), color: color)
    case let .system(name):
        let configuration = UIImage.SymbolConfiguration(pointSize: 18.0, weight: .regular)
        tinted = UIImage(systemName: name, withConfiguration: configuration)?.withTintColor(color, renderingMode: .alwaysOriginal)
    case let .category(symbol, fill):
        let configuration = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        let glyph = UIImage(systemName: symbol, withConfiguration: configuration)?.withTintColor(.white, renderingMode: .alwaysOriginal)
        let size = CGSize(width: 30, height: 30)
        return UIGraphicsImageRenderer(size: size).image { _ in
            UIColor(rgb: fill).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 8).fill()
            if let glyph {
                glyph.draw(at: CGPoint(x: (size.width - glyph.size.width) * 0.5,
                                       y: (size.height - glyph.size.height) * 0.5))
            }
        }
    }
    guard let tinted else {
        return nil
    }
    if tinted.size == ggMenuIconSize {
        return tinted
    }
    // Aspect-fit into the 24 pt canvas so every row's glyph sits on the same grid.
    let scale = min(ggMenuIconSize.width / max(1.0, tinted.size.width), ggMenuIconSize.height / max(1.0, tinted.size.height), 1.0)
    let fittedSize = CGSize(width: floor(tinted.size.width * scale), height: floor(tinted.size.height * scale))
    let renderer = UIGraphicsImageRenderer(size: ggMenuIconSize)
    return renderer.image { _ in
        tinted.draw(in: CGRect(origin: CGPoint(x: floor((ggMenuIconSize.width - fittedSize.width) / 2.0), y: floor((ggMenuIconSize.height - fittedSize.height) / 2.0)), size: fittedSize))
    }
}

private func ggRenderHeaderMark(iconName: String, side: CGFloat) -> UIImage? {
    guard let image = UIImage(bundleImageName: iconName) else {
        return nil
    }
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side))
    return renderer.image { _ in
        UIBezierPath(roundedRect: CGRect(x: 0.0, y: 0.0, width: side, height: side), cornerRadius: side * 0.2237).addClip()
        image.draw(in: CGRect(x: 0.0, y: 0.0, width: side, height: side))
    }
}

private func ggRenderSettingsTile() -> UIImage? {
    // The FlashGram icon through Telegram's tile renderer for app icons in Settings (30 pt,
    // corner radius 8, the same gloss as its neighbours).
    guard let image = UIImage(bundleImageName: ggBrandIconName) else {
        return nil
    }
    return renderAttachAppIcon(iconImage: image)
}
