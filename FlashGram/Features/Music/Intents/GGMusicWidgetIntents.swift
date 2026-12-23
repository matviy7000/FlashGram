#if os(iOS) && canImport(AppIntents)
import AppIntents
import Foundation
import GGMusicCarCore

// Compiled into the app's module of intents and into the widget extension's: the extension draws the
// buttons, and iOS runs a playback intent in the app, which it starts in the background if it is closed.

/// "Edit Widget" of the music widget.
@available(iOS 17.0, *)
public struct GGMusicWidgetConfigurationIntent: WidgetConfigurationIntent {
    public static var title: LocalizedStringResource = "Music"
    public static var isDiscoverable = false

    /// Without one the widget goes on with the last playlist.
    @Parameter(title: "Playlist") public var playlist: GGMusicPlaylistEntity?

    public init() {}
}

/// A button of the music widget.
@available(iOS 17.0, *)
public struct GGMusicControlIntent: AudioPlaybackIntent {
    public static var title: LocalizedStringResource = "FlashGram Music"
    public static var isDiscoverable = false

    @Parameter(title: "Action") public var action: String
    @Parameter(title: "Playlist") public var playlistID: String?

    public init() {}

    public init(_ command: GGMusicCarCommand) {
        switch command {
        case let .play(playlistID, _):
            self.action = "play"
            self.playlistID = playlistID
        case let .toggle(playlistID):
            self.action = "toggle"
            self.playlistID = playlistID
        case .pause: self.action = "pause"
        case .next: self.action = "next"
        case .previous: self.action = "previous"
        }
    }

    public func perform() async throws -> some IntentResult {
        let command: GGMusicCarCommand
        switch self.action {
        case "play": command = .play(playlistID: self.playlistID, shuffled: false)
        case "pause": command = .pause
        case "next": command = .next
        case "previous": command = .previous
        default: command = .toggle(playlistID: self.playlistID)
        }
        guard await GGMusicCarBus.send(command) else { throw GGMusicIntentError.unavailable }
        return .result()
    }
}
#endif
