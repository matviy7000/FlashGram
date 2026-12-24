#if os(iOS) && canImport(AppIntents)
import AppIntents
import Foundation
import GGMusicCarCore

// Compiled into GGFormula1Intents: App Intents metadata comes from one module per app.
// Playback intents run in the app, which iOS starts in the background if it is closed. `LiveActivityIntent` lets them
// put FlashGram's card beside the map of CarPlay (`GGCarActivityAttributes`) from there.

@available(iOS 17.0, *)
public struct GGMusicPlayIntent: AudioPlaybackIntent, LiveActivityIntent {
    public static var title: LocalizedStringResource = "Play FlashGram Music"
    public static var description = IntentDescription("Plays a FlashGram playlist, or continues the last one. Downloaded songs also play without a connection.")

    @Parameter(title: "Playlist") public var playlist: GGMusicPlaylistEntity?
    @Parameter(title: "Shuffle", default: false) public var shuffled: Bool

    public init() {}

    public init(playlist: GGMusicPlaylistEntity?, shuffled: Bool = false) {
        self.playlist = playlist
        self.shuffled = shuffled
    }

    public func perform() async throws -> some IntentResult {
        guard await GGMusicCarBus.send(.play(playlistID: self.playlist?.id, shuffled: self.shuffled)) else { throw GGMusicIntentError.unavailable }
        return .result()
    }
}

@available(iOS 17.0, *)
public struct GGMusicNextIntent: AudioPlaybackIntent, LiveActivityIntent {
    public static var title: LocalizedStringResource = "Next FlashGram Song"

    public init() {}

    public func perform() async throws -> some IntentResult {
        guard await GGMusicCarBus.send(.next) else { throw GGMusicIntentError.unavailable }
        return .result()
    }
}
#endif
