import Foundation

/// How a window on a Mac is used. The screens of Telegram read it, and the Interface settings change it.
public enum GGMacLayout {
    /// The folders stand in a column at the left of the chats, as in Telegram for macOS, instead of in the header.
    public static let foldersAtSide = GGSetting<Bool>("interface.macFoldersAtSide", default: true)
}
