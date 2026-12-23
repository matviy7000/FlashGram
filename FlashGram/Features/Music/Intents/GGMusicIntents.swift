#if os(iOS) && canImport(AppIntents)
import AppIntents
import Foundation
import GGMusicCarCore

// Compiled into GGFormula1Intents: App Intents metadata comes from one module per app.
// Playback intents run in the app, which iOS starts in the background if it is closed.

@available(iOS 17.0, *)
public struct GGMusicPlaylistEntity: AppEntity {
    public static var typeDisplayRepresentation: TypeDisplayRepresentation = "Playlist"
    public static var defaultQuery = GGMusicPlaylistQuery()

    public let id: String
    public let title: String
    public let detail: String

    public init(_ playlist: GGMusicCarPlaylist) {
        self.id = playlist.id
        self.title = playlist.title
        self.detail = playlist.detail
    }

    /// The names are hidden while FlashGram is locked with a passcode. A shortcut
    /// that already names a playlist still has to find it.
    fileprivate init(savedID: String) {
        self.id = savedID
        self.title = "FlashGram"
        self.detail = ""
    }

    public var displayRepresentation: DisplayRepresentation {
        return DisplayRepresentation(title: "\(self.title)", subtitle: "\(self.detail)")
    }
}

@available(iOS 17.0, *)
public struct GGMusicPlaylistQuery: EntityStringQuery {
    public init() {}

    private var playlists: [GGMusicPlaylistEntity] {
        return (GGMusicCarState.read(directory: GGMusicCarState.defaultDirectory)?.playlists ?? []).map(GGMusicPlaylistEntity.init)
    }

    public func entities(for identifiers: [String]) async throws -> [GGMusicPlaylistEntity] {
        let playlists = self.playlists
        return identifiers.map { id in playlists.first { $0.id == id } ?? GGMusicPlaylistEntity(savedID: id) }
    }

    public func entities(matching string: String) async throws -> [GGMusicPlaylistEntity] {
        return self.playlists.filter { $0.title.localizedCaseInsensitiveContains(string) }
    }

    public func suggestedEntities() async throws -> [GGMusicPlaylistEntity] {
        return self.playlists
    }
}

@available(iOS 17.0, *)
public enum GGMusicIntentError: Error, CustomLocalizedStringResourceConvertible {
    case unavailable

    public var localizedStringResource: LocalizedStringResource {
        return "FlashGram could not start the music. Open FlashGram once and try again."
    }
}

@available(iOS 17.0, *)
public struct GGMusicPlayIntent: AudioPlaybackIntent {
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
public struct GGMusicNextIntent: AudioPlaybackIntent {
    public static var title: LocalizedStringResource = "Next FlashGram Song"

    public init() {}

    public func perform() async throws -> some IntentResult {
        guard await GGMusicCarBus.send(.next) else { throw GGMusicIntentError.unavailable }
        return .result()
    }
}

#endif
