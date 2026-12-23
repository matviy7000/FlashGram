import Foundation
import AccountContext
import GGCore
import GGHooks

/// Music for «FlashGram AI»: the same library and player as the tab, CarPlay and Siri use.
@MainActor
enum GGMusicAssistant {
    static func perform(_ command: GGAssistantHooks.Music, context: AccountContext, completion: @escaping (GGAssistantHooks.MusicResult) -> Void) -> Bool {
        guard let session = GGMusicCarPlayBridge.session, session.context.account.id == context.account.id else { return false }
        let finish: @MainActor (Bool) -> Void = { [weak session] started in
            guard started, let session else { completion(.failed); return }
            completion(self.playing(session))
        }
        switch command {
        case .play, .shuffle:
            guard session.playlists.contains(where: { !$0.tracks.isEmpty }) else { completion(.emptyLibrary); return true }
            GGMusicCarRemote.shared.perform(.play(playlistID: nil, shuffled: command == .shuffle), completion: finish)
        case .pause:
            guard session.isPlaying else { completion(.silent); return true }
            session.control(.playback(.pause))
            completion(.paused)
        case .next, .previous:
            guard session.playerState != nil else { completion(.silent); return true }
            session.control(command == .next ? .next : .previous)
            // The player publishes the new song a moment later.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak session] in
                MainActor.assumeIsolated {
                    completion(session.map(self.playing) ?? .failed)
                }
            }
        case let .named(name):
            guard let match = self.find(name, in: session.playlists) else { completion(session.playlists.isEmpty ? .emptyLibrary : .notFound); return true }
            guard let track = match.track else {
                GGMusicCarRemote.shared.perform(.play(playlistID: match.playlist.id, shuffled: false), completion: finish)
                return true
            }
            if track.externalURL == nil {
                let started = session.playCarPlayTrack(id: track.id, playlistID: match.playlist.id, downloadedOnly: false)
                completion(started ? .playing(title: track.title, detail: track.performer.isEmpty ? match.playlist.title : track.performer) : .failed)
            } else {
                session.playRecording(track, mayStart: { [weak session] in session != nil && GGMusicCarPlayBridge.session === session }) { started in
                    completion(started ? .playing(title: track.title, detail: track.performer.isEmpty ? match.playlist.title : track.performer) : .failed)
                }
            }
        }
        return true
    }

    private static func playing(_ session: GGMusicSession) -> GGAssistantHooks.MusicResult {
        guard let track = session.requestedTrack else { return .playing(title: GGStrings.Music.title, detail: nil) }
        let playlist = session.playlistId.flatMap { id in session.playlists.first { $0.id == id }?.title }
        return .playing(title: track.title, detail: track.performer.isEmpty ? playlist : track.performer)
    }

    /// A whole name before a part of one, a playlist before a song.
    private static func find(_ name: String, in playlists: [GGMusicPlaylist]) -> (playlist: GGMusicPlaylist, track: GGMusicTrack?)? {
        func key(_ text: String) -> String {
            return text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
        }
        let wanted = key(name)
        guard !wanted.isEmpty else { return nil }
        let available = playlists.filter { !$0.tracks.isEmpty }
        if let playlist = available.first(where: { key($0.title) == wanted }) { return (playlist, nil) }
        var partial: (playlist: GGMusicPlaylist, track: GGMusicTrack?)?
        for playlist in available {
            for track in playlist.tracks {
                let title = key(track.title)
                if title == wanted || key(track.performer + " " + track.title) == wanted || key(track.title + " " + track.performer) == wanted { return (playlist, track) }
                if partial == nil, wanted.count >= 3, title.contains(wanted) || key(track.performer) == wanted { partial = (playlist, track) }
            }
        }
        if wanted.count >= 3, let playlist = available.first(where: { key($0.title).contains(wanted) }) { return (playlist, nil) }
        return partial
    }
}
