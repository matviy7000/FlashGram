import Foundation
import GGCore
import SwiftSignalKit

/// Hears whether a recording is the wanted one. A karaoke, a cover or a concert can have the title, the artist and even the
/// length of the original; only the sound tells them apart. Spotify lets everybody hear half a minute of a song, and so does
/// the register (`GGMusicRegister`) for songs of other services and those Spotify has no clip of. That clip has to be
/// somewhere in the recording. Nothing of what is fetched here is kept.
enum GGMusicEar {
    enum Verdict: Equatable {
        case same(Double)
        /// The song, but not this very copy of it: another master, take or cut, or other words to the same music. The number is
        /// how far it is from the song, see `GGMusicFingerprint.Match`.
        case near(Double)
        case other
        /// Nobody has a clip of this song. Asking again will not help.
        case noClip
        /// Somebody has not answered.
        case noAnswer
    }

    static let clipHost = "p.scdn.co"

    private enum Clip {
        case known(GGMusicFingerprint)
        case absent
        case noAnswer
    }

    private static let clips = Atomic<[String: GGMusicFingerprint?]>(value: [:])
    private static let sounds = Atomic<[String: GGMusicFingerprint]>(value: [:])

    static func hears(_ track: GGMusicTrack, in videoID: String) -> Signal<Verdict, NoError> {
        return self.signal {
            async let clip = self.clip(of: track)
            async let sound = self.sound(of: videoID)
            switch await clip {
            case .absent: return .noClip
            case .noAnswer: return .noAnswer
            case let .known(clip): return self.verdict(await sound?.find(clip))
            }
        }
    }

    /// The same for a file on this device.
    static func hears(_ track: GGMusicTrack, in file: URL) -> Signal<Verdict, NoError> {
        return self.signal {
            switch await self.clip(of: track) {
            case .absent: return .noClip
            case .noAnswer: return .noAnswer
            case let .known(clip): return self.verdict(self.fingerprint(ofDownload: file)?.find(clip))
            }
        }
    }

    /// A downloaded song has a file name of its own, and the system opens a sound only under a name it knows. So it is read
    /// through a second name for the same file.
    static func fingerprint(ofDownload file: URL) -> GGMusicFingerprint? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        let head = (try? handle.read(upToCount: 12)) ?? Data()
        try? handle.close()
        guard head.count == 12 else { return nil }
        let isMPEG4 = head.dropFirst(4).prefix(4) == Data("ftyp".utf8)
        let named = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(isMPEG4 ? "m4a" : "mp3")
        defer { try? FileManager.default.removeItem(at: named) }
        if (try? FileManager.default.linkItem(at: file, to: named)) == nil {
            guard (try? FileManager.default.copyItem(at: file, to: named)) != nil else { return nil }
        }
        return GGMusicFingerprint(file: named)
    }

    private static func verdict(_ match: GGMusicFingerprint.Match?) -> Verdict {
        guard let match else { return .noAnswer }
        switch match.verdict {
        case .same: return .same(match.difference)
        case .near: return .near(match.difference)
        case .other: return .other
        }
    }

    private static func signal(_ listen: @escaping () async -> Verdict) -> Signal<Verdict, NoError> {
        return Signal { subscriber in
            let task = Task.detached(priority: .userInitiated) {
                let verdict = await listen()
                guard !Task.isCancelled else { return }
                subscriber.putNext(verdict)
                subscriber.putCompletion()
            }
            return ActionDisposable { task.cancel() }
        }
    }

    private static func value<T>(_ signal: Signal<T, NoError>) async -> T {
        return await withCheckedContinuation { continuation in
            let _ = (signal |> take(1)).start(next: { continuation.resume(returning: $0) })
        }
    }

    private static func clip(of track: GGMusicTrack) async -> Clip {
        guard let key = track.serviceURL else { return .absent }
        if let known = self.clips.with({ $0[key] }) { return known.map(Clip.known) ?? .absent }
        // The song's own service first: its clip is this very recording.
        var isAnswered = true
        if let page = GGMusicSongSearch.spotifyItem(track) {
            let item = await self.value(page)
            if let address = item?.clip, let clip = await self.fingerprint(ofClip: address, from: self.clipHost) {
                self.keep(clip, for: key)
                return .known(clip)
            }
            isAnswered = item != nil && item?.clip == nil
        }
        guard !Task.isCancelled else { return .noAnswer }
        let answer = await self.value(GGMusicRegister.entry(track))
        if let address = answer.entries.lazy.compactMap(\.clip).first {
            guard let clip = await self.fingerprint(ofClip: address, from: GGMusicRegister.clipHost) else { return .noAnswer }
            self.keep(clip, for: key)
            return .known(clip)
        }
        if answer == .noAnswer { isAnswered = false }
        guard isAnswered else { return .noAnswer }
        self.keep(nil, for: key)
        return .absent
    }

    private static func fingerprint(ofClip address: URL, from host: String) async -> GGMusicFingerprint? {
        let request = GGNetworkRequest(url: address, maxBytes: 2 * 1_024 * 1_024, allowedHosts: [host])
        let answer: Signal<Data?, NoError> = GGNetwork.shared.fetch(request)
        |> map { $0.data }
        |> `catch` { _ in .single(nil) }
        |> then(.single(nil))
        guard let data = await self.value(answer), !Task.isCancelled else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mp3")
        defer { try? FileManager.default.removeItem(at: file) }
        guard (try? data.write(to: file)) != nil else { return nil }
        return GGMusicFingerprint(file: file)
    }

    private static func keep(_ clip: GGMusicFingerprint?, for key: String) {
        let _ = self.clips.modify { clips in
            var clips = clips.count >= 200 ? [:] : clips
            clips.updateValue(clip, forKey: key)
            return clips
        }
    }

    private static func sound(of videoID: String) async -> GGMusicFingerprint? {
        if let known = self.sounds.with({ $0[videoID] }) { return known }
        let address: Signal<GGMusicYouTubeAudio.Stream?, NoError> = GGMusicSoundBook.shared.address(videoID)
        |> map { Optional($0) }
        |> `catch` { _ in .single(nil) }
        |> then(.single(nil))
        guard let stream = await self.value(address), let file = await GGMusicYouTubeAudio.lightFile(of: stream) else { return nil }
        defer { try? FileManager.default.removeItem(at: file) }
        guard !Task.isCancelled, let sound = GGMusicFingerprint(file: file) else { return nil }
        let _ = self.sounds.modify { sounds in
            var sounds = sounds.count >= 40 ? [:] : sounds
            sounds[videoID] = sound
            return sounds
        }
        return sound
    }
}
