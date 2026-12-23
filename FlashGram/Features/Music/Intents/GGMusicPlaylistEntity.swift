#if os(iOS) && canImport(AppIntents)
import AppIntents
import Foundation
import GGMusicCarCore

// Compiled into the app's module of intents and into the widget extension's.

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
        // "Edit Widget" asks in the extension, which has only what the app shares with it.
        let playlists = GGMusicCarState.read(directory: GGMusicCarState.defaultDirectory)?.playlists
            ?? GGMusicWidgetState.read(directory: GGMusicWidgetState.sharedDirectory)?.playlists ?? []
        return playlists.map(GGMusicPlaylistEntity.init)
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
#endif
