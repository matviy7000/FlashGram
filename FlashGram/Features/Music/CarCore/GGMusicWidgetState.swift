import Foundation
import GGFormula1Core

/// What the music widget shows. The app writes it to the App Group; a sideload may come without one, and
/// then the widget still has its buttons, which run in the app.
public struct GGMusicWidgetState: Codable, Equatable, Sendable {
    public static let kind = "FlashGram.Music"
    public static let fileName = "flashgram-music-widget-v1.json"
    public static let coverName = "flashgram-music-widget-cover.jpg"

    public var language: String
    /// The Flash theme of the app and its player: "flash", "reverseFlash" or "off".
    public var look: String
    /// To choose from in "Edit Widget"; none while FlashGram is locked with its passcode.
    public var playlists: [GGMusicCarPlaylist] = []
    public var playlistID: String?
    public var trackID: String?
    public var title: String?
    public var performer: String?
    /// The revision of the picture in `coverName`; `nil` when it is not this song's.
    public var cover: Int?
    /// The length of the song, 0 when it is not known, and where it stands: the moment at which it would have begun
    /// while it plays, the seconds behind it in a pause.
    public var duration: Double = 0
    public var startedAt: Date?
    public var position: Double = 0
    /// A little after the end of the song. The app says when the next one starts, unless iOS has closed it.
    public var playingUntil: Date?

    public init(language: String, look: String) {
        self.language = language
        self.look = look
    }

    public func isPlaying(at date: Date) -> Bool {
        return self.playingUntil.map { date < $0 } ?? false
    }

    /// The same place for the app and its extension, whatever a sideloader has called the group.
    #if os(iOS)
    public static let sharedDirectory: URL? = F1WidgetState.sharedContainer(isExtension: Bundle.main.bundleURL.pathExtension == "appex")
    #else
    public static let sharedDirectory: URL? = nil
    #endif

    public func write(directory: URL) throws {
        // CarPlay draws its widgets while the phone is locked.
        try JSONEncoder().encode(self).write(to: directory.appendingPathComponent(Self.fileName),
                                             options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    public static func read(directory: URL?) -> GGMusicWidgetState? {
        guard let directory, let data = try? Data(contentsOf: directory.appendingPathComponent(Self.fileName)),
              data.count < 256 * 1024 else { return nil }
        return try? JSONDecoder().decode(GGMusicWidgetState.self, from: data)
    }
}
