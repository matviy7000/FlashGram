import Foundation

/// Maps chooser names to the alternate-icon keys stored in the application bundle.
public enum GGAppIconNames {
    public static let defaultSelection = "FlashGram"
    public static let reverseFlash = "ReverseFlash"
    public static let classicPrefix = "FlashGramClassic"
    public static let classicSelections = ["", "Alt", "Bard", "Chibi", "Chibi2", "Discord", "Extera",
                                           "Extera2", "Nothing", "Spotify", "Win95", "Yaplus"].map { classicPrefix + $0 }
    public static let stockSelections = ["Blue", "BlueClassic", "BlueFilled", "Black", "BlackClassic", "BlackFilled", "WhiteFilled", "New1", "New2"]
    public static let premiumStockSelections = ["Premium", "PremiumBlack", "PremiumTurbo"]

    private static let suffixedSelections = Set(stockSelections.prefix(7))

    public static func alternateIconName(selectionName: String?) -> String? {
        guard let name = selectionName, name != self.defaultSelection, name != "Telegram" else { return nil }
        return self.suffixedSelections.contains(name) ? name + "Icon" : self.currentClassicName(name)
    }

    public static func selectionName(alternateIconName: String?) -> String {
        guard let name = alternateIconName else { return self.defaultSelection }
        if name.hasSuffix("Icon") {
            let selection = String(name.dropLast("Icon".count))
            if self.suffixedSelections.contains(selection) { return selection }
        }
        return self.currentClassicName(name)
    }

    public static func previewImageName(alternateIconName: String?) -> String {
        return self.alternateIconName(selectionName: alternateIconName) ?? self.defaultSelection
    }

    private static func currentClassicName(_ name: String) -> String {
        let legacyPrefix = "AyuGram"
        guard name.hasPrefix(legacyPrefix) else { return name }
        let updated = self.classicPrefix + name.dropFirst(legacyPrefix.count)
        return self.classicSelections.contains(updated) ? updated : name
    }
}
