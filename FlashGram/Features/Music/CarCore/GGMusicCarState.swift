import Foundation

public struct GGMusicCarPlaylist: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let detail: String

    public init(id: String, title: String, detail: String) {
        self.id = id
        self.title = title
        self.detail = detail
    }
}

/// What a car connection, Siri and Shortcuts need before the account has opened: the playlists
/// to choose from, and the playlist and song to continue.
public struct GGMusicCarState: Codable, Equatable, Sendable {
    public static let fileName = "flashgram-music-car-v1.json"
    public static let maximumPlaylists = 200

    public var playlists: [GGMusicCarPlaylist]
    public var playlistID: String?
    public var trackID: String?

    public init(playlists: [GGMusicCarPlaylist] = [], playlistID: String? = nil, trackID: String? = nil) {
        self.playlists = playlists
        self.playlistID = playlistID
        self.trackID = trackID
    }

    public static var defaultDirectory: URL? {
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("FlashGram", isDirectory: true)
    }

    public func write(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Readable while the phone is locked: that is how it usually connects to a car.
        try JSONEncoder().encode(self).write(to: directory.appendingPathComponent(Self.fileName),
                                             options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    public static func read(directory: URL?) -> GGMusicCarState? {
        guard let directory, let data = try? Data(contentsOf: directory.appendingPathComponent(Self.fileName)),
              data.count < 256 * 1024 else { return nil }
        return try? JSONDecoder().decode(GGMusicCarState.self, from: data)
    }
}
