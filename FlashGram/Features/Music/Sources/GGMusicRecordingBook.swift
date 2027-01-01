import Foundation
import GGCore

/// Which upload stands for a song of a service. One answer serves the song in every playlist, and keeping it apart from the
/// playlists leaves them (and the names of their downloaded files) untouched while songs are being looked up. Main thread only.
final class GGMusicRecordingBook {
    private struct Entry: Codable, Equatable {
        /// None when only the file on this device was listened to.
        var video: String?
        /// The listener's own choice, which no later search replaces.
        var chosen: Bool?
        /// It was compared with the song by its sound, or the song has no clip to compare it with.
        var heard: Bool?
        /// The rules that found it. What was found by older ones is looked up once more.
        var rules: Int?
        /// No sound was found for it when it was to be downloaded.
        var missing: Bool?
        /// The rules it was listened to by. Older ones had only Spotify's clips, and took other songs for heard.
        var ears: Int?
    }

    /// 3: by the code of the recording, without duets and censored cuts. 4: by its album, and as long as the song to a second.
    private static let rules = 4
    private static let limit = 20_000

    private let file: URL
    private var entries: [String: Entry]
    private var isSaving = false

    init(directory: URL) {
        self.file = directory.appendingPathComponent("recordings.json")
        self.entries = (try? Data(contentsOf: self.file)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    private func entry(_ track: GGMusicTrack) -> Entry? { return self.key(track).flatMap { self.entries[$0] } }

    private func key(_ track: GGMusicTrack) -> String? {
        guard let url = track.serviceURL, GGMusicSongSearch.videoID(ofURL: url) == nil else { return nil }
        return url
    }

    /// The song with the recording that is known for it.
    func completed(_ track: GGMusicTrack) -> GGMusicTrack {
        return self.entry(track)?.video.flatMap { track.withRecording(videoID: $0) } ?? track
    }

    /// Nothing has to be looked up for this song any more.
    func isSettled(_ track: GGMusicTrack) -> Bool {
        guard self.key(track) != nil else { return true }
        guard let entry = self.entry(track), entry.video != nil else { return false }
        return entry.chosen == true || entry.rules ?? 0 >= Self.rules
    }

    /// Its sound was compared with the song's, or the listener wants it like this.
    func isHeard(_ track: GGMusicTrack) -> Bool {
        guard self.key(track) != nil else { return true }
        return self.entry(track).map { $0.chosen == true || self.isHeard($0, key: self.key(track)) } ?? false
    }

    /// Its file was compared by the rules of today, so there is no better one to look for.
    func isFileSettled(_ track: GGMusicTrack) -> Bool {
        guard self.key(track) != nil else { return true }
        return self.entry(track).map { $0.chosen == true || ($0.heard == true && $0.ears ?? 0 >= Self.rules) } ?? false
    }

    private func isHeard(_ entry: Entry, key: String?) -> Bool {
        return entry.heard == true && (entry.ears != nil || key.flatMap(GGMusicServiceLink.init)?.service == .spotify)
    }

    func remember(_ videoID: String, for track: GGMusicTrack, isChosen: Bool, isHeard: Bool = false) {
        guard let key = self.key(track) else { return }
        let old = self.entries[key]
        if !isChosen, old?.chosen == true { return }
        let isHeard = isHeard || old.map { $0.video == videoID && self.isHeard($0, key: key) } == true
        self.write(Entry(video: videoID, chosen: isChosen ? true : nil, heard: isHeard ? true : nil, rules: Self.rules, ears: isHeard ? Self.rules : nil), for: key)
    }

    func isMissing(_ track: GGMusicTrack) -> Bool { return self.entry(track)?.missing == true }

    func remember(_ track: GGMusicTrack, isMissing: Bool) {
        guard let key = self.key(track) else { return }
        var entry = self.entries[key] ?? Entry()
        entry.missing = isMissing ? true : nil
        if entry != Entry() { self.write(entry, for: key) }
    }

    /// The file on this device is the song.
    func rememberHeard(_ track: GGMusicTrack) {
        guard let key = self.key(track) else { return }
        var entry = self.entries[key] ?? Entry()
        entry.heard = true
        entry.ears = Self.rules
        self.write(entry, for: key)
    }

    private func write(_ entry: Entry, for key: String) {
        guard self.entries[key] != entry else { return }
        if self.entries.count >= Self.limit { self.entries = self.entries.filter { $0.value.chosen == true } }
        self.entries[key] = entry
        self.save()
    }

    /// To be looked up anew. What was chosen stays.
    func forget(_ tracks: [GGMusicTrack]) {
        for key in tracks.compactMap(self.key) where self.entries[key]?.chosen != true { self.entries[key] = nil }
        self.save()
    }

    private func save() {
        guard !self.isSaving else { return }
        self.isSaving = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            self.isSaving = false
            let entries = self.entries, file = self.file
            DispatchQueue.global(qos: .utility).async {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let data = try? JSONEncoder().encode(entries) { try? data.write(to: file, options: .atomic) }
            }
        }
    }
}
