import Foundation
import GGCore
import SwiftSignalKit

/// Finds the upload that stands for a song of a service. It decides by itself whenever it can: the same recording, else the
/// closest one by the same artist, else the only one there is. A question is left only where several different ones remain.
/// Words can be wrong about a recording, so it listens as well (`GGMusicEar`): before anything doubtful is played, and to
/// everything that is remembered or downloaded.
enum GGMusicFinder {
    enum Found {
        /// The song with its recording, which gives its sound. It is not final when the catalogue was silent and an ordinary
        /// search had to do: the record itself may be found another time. `isHeard` when it sounds like the song, too.
        case settled(GGMusicTrack, GGMusicSound, isFinal: Bool, isHeard: Bool)
        /// Several recordings that all give their sound, the likeliest first.
        case choice(GGMusicTrack, [GGMusicTrack])
        /// None. The reason is known when the recording exists but is not given.
        case missing(GGMusicTrack, GGMusicRefusal?)
        /// Nobody has answered.
        case postponed(GGMusicTrack)
    }

    enum Listening {
        /// Somebody waits for the song: the artist's own record of exactly this name and length is played at once.
        case inDoubt
        case always
    }

    /// Never more than this many are offered.
    static let maximumChoices = 5
    /// Nor are more than so many listened to for one song.
    private static let maximumTries = 9

    /// What the song plays: the recording it names, or the one that is found for it. Somebody who waits for the song gets the
    /// answer of an ordinary search when the catalogue is silent; `isPatient` waits for the catalogue instead. `isTrusted`:
    /// the recording the song names was chosen by the listener or has been heard before.
    static func find(_ track: GGMusicTrack, except refused: Set<String> = [], isPatient: Bool = false, listening: Listening = .inDoubt,
                     isTrusted: Bool = false) -> Signal<Found, NoError> {
        let known = track.recordingURL.flatMap(GGMusicSongSearch.videoID(ofURL:)) ?? GGMusicSongSearch.videoID(of: track)
        let isEpisode = track.externalURL.flatMap(GGMusicServiceLink.init)?.isSpotifyEpisode == true
        let search: (GGMusicRefusal?, String?) -> Signal<Found, NoError> = { refusal, gone in
            if isEpisode { return self.episode(track) }
            return self.search(track, except: gone.map { refused.union([$0]) } ?? refused, refusal: refusal, isPatient: isPatient, listening: listening)
        }
        guard let known, !refused.contains(known) else { return search(nil, nil) }
        // A link to an upload means this upload.
        let isNamed = isTrusted || isEpisode || track.recordingURL == nil
        return GGMusicSoundBook.shared.sound(known)
        |> map { Result<GGMusicSound, GGMusicRefusal>.success($0) }
        |> `catch` { .single(.failure($0)) }
        |> take(1)
        |> mapToSignal { answer -> Signal<Found, NoError> in
            switch answer {
            case .failure(.network): return .single(.postponed(track))
            case let .failure(refusal): return search(refusal, known)
            case let .success(sound):
                if isNamed { return .single(.settled(track, sound, isFinal: true, isHeard: isEpisode)) }
                return self.hears(track, in: known, listening)
                |> mapToSignal { verdict in
                    // It was right by its name when it was found. Only a sound that is another one speaks against it.
                    verdict == .other ? search(nil, known) : .single(.settled(track, sound, isFinal: true, isHeard: verdict != .noAnswer))
                }
            }
        }
    }

    private static func episode(_ track: GGMusicTrack) -> Signal<Found, NoError> {
        return GGMusicYouTubeAudio.episodeVideo(track)
        |> mapToSignal { videoID -> Signal<Found, NoError> in
            guard let videoID, let settled = track.withRecording(videoID: videoID) else { return .single(.missing(track, nil)) }
            return GGMusicSoundBook.shared.sound(videoID)
            |> map { .settled(settled, $0, isFinal: true, isHeard: true) }
            |> `catch` { .single($0 == .network ? .postponed(track) : .missing(track, $0)) }
        }
    }

    private static func search(_ track: GGMusicTrack, except refused: Set<String>, refusal: GGMusicRefusal?, isPatient: Bool, listening: Listening) -> Signal<Found, NoError> {
        guard track.hasServiceAudioMetadata else { return .single(.missing(track, refusal)) }
        return GGMusicSongSearch.resolveDurations([track])
        |> map { $0.first ?? track }
        |> mapToSignal { track -> Signal<Found, NoError> in
            let query = GGMusicYouTubeAudio.searchQuery(track)
            let short = GGMusicYouTubeAudio.searchWords(track)
            let ordinary = { self.ordinary(query) }
            var sources: [() -> Signal<[GGMusicCatalogue.Row]?, NoError>] = [
                { GGMusicCatalogue.search(query, kind: .songs) },
                { GGMusicCatalogue.search(query, kind: .videos) }
            ]
            if !isPatient {
                sources[0] = { self.answer(of: { GGMusicCatalogue.search(query, kind: .songs) }, orAfter: 2.5, of: ordinary) }
            }
            // Classical music names its composer first, and then those who play it.
            let artists = GGMusicYouTubeAudio.artistNames(track.performer)
            if artists.count > 2 {
                let players = ([GGMusicYouTubeAudio.bareTitle(track.title)] + artists.dropFirst().prefix(3)).joined(separator: " ")
                sources.append { GGMusicCatalogue.search(players, kind: .songs) }
            }
            // A long title with its guests may find nothing: only the song and its first artist.
            if GGMusicWords.of(short) != GGMusicWords.of(query) { sources.append { GGMusicCatalogue.search(short, kind: .songs) } }
            sources.append(ordinary)
            return self.ask(sources[...], for: Search(track: track, refused: refused, refusal: refusal, isPatient: isPatient, listening: listening))
        }
    }

    private static func ordinary(_ query: String) -> Signal<[GGMusicCatalogue.Row]?, NoError> {
        return GGMusicSongSearch.videos(query) |> map { $0.map { $0.map { GGMusicCatalogue.Row(track: $0) } } }
    }

    /// The catalogue answers within a second. When it is silent for longer than that, somebody who waits for a song also gets
    /// the ordinary search, and whichever comes first.
    private static func answer(of main: @escaping () -> Signal<[GGMusicCatalogue.Row]?, NoError>, orAfter seconds: Double,
                               of other: @escaping () -> Signal<[GGMusicCatalogue.Row]?, NoError>) -> Signal<[GGMusicCatalogue.Row]?, NoError> {
        return Signal { subscriber in
            let queue = Queue.mainQueue()
            let disposables = DisposableSet()
            var isOtherAsked = false, silences = 0, isDone = false
            func finish(_ rows: [GGMusicCatalogue.Row]?) {
                guard !isDone else { return }
                if rows?.isEmpty != false {
                    silences += 1
                    if silences < 2 {
                        askOther()
                        return
                    }
                }
                isDone = true
                subscriber.putNext(rows)
                subscriber.putCompletion()
            }
            func askOther() {
                guard !isOtherAsked, !isDone else { return }
                isOtherAsked = true
                disposables.add((other() |> then(.single(nil)) |> take(1) |> deliverOn(queue)).start(next: { finish($0) }))
            }
            queue.async {
                disposables.add((main() |> then(.single(nil)) |> take(1) |> deliverOn(queue)).start(next: { finish($0) }))
                queue.after(seconds) { askOther() }
            }
            return disposables
        }
    }

    private struct Search {
        let track: GGMusicTrack
        let wanted: GGMusicTitle
        var refused: Set<String>
        var refusal: GGMusicRefusal?
        let isPatient: Bool
        let listening: Listening
        /// This recording in another cut: a radio edit, or a clip with a scene before the song.
        var cuts: [(track: GGMusicTrack, sound: GGMusicSound)] = []
        /// How many were listened to, and the ones that are another recording by their sound.
        var tries = 0
        var strangers = Set<String>()
        var rows: [GGMusicCatalogue.Row] = []
        var answers = 0
        var silences = 0

        init(track: GGMusicTrack, refused: Set<String> = [], refusal: GGMusicRefusal? = nil, isPatient: Bool = false, listening: Listening = .inDoubt) {
            self.track = track
            self.listening = listening
            self.wanted = GGMusicTitle(track.title, artists: GGMusicYouTubeAudio.artistNames(track.performer), credit: track.performer)
            self.refused = refused
            self.refusal = refusal
            self.isPatient = isPatient
        }

        /// The rows that may be the song, the likeliest first, each recording once.
        func ranked(withStrangers: Bool = false) -> [(row: GGMusicCatalogue.Row, likeness: GGMusicLikeness)] {
            var seen = Set<String>()
            return self.rows.enumerated().compactMap { index, row in
                guard let videoID = GGMusicSongSearch.videoID(of: row.track), !self.refused.contains(videoID), withStrangers || !self.strangers.contains(videoID),
                      let likeness = GGMusicLikeness.of(row, to: self.track, wanted: self.wanted, index: index) else { return nil }
                return (row, likeness)
            }.sorted { lhs, rhs in
                lhs.likeness.level != rhs.likeness.level ? lhs.likeness.level > rhs.likeness.level : lhs.likeness.score > rhs.likeness.score
            }.filter { item in
                let key = GGMusicTitle(item.row.track.title).words.joined(separator: " ") + "|" + GGMusicWords.compact(item.row.track.performer) + "|\(item.row.track.duration / 3)"
                return seen.insert(key).inserted
            }
        }
    }

    /// Asks one source after another until the recording is certain, and then chooses among all they have given.
    private static func ask(_ sources: ArraySlice<() -> Signal<[GGMusicCatalogue.Row]?, NoError>>, for search: Search) -> Signal<Found, NoError> {
        guard let source = sources.first else { return self.choose(search) }
        return source()
        |> then(.single(nil))
        |> take(1)
        |> mapToSignal { rows -> Signal<Found, NoError> in
            var search = search
            if let rows {
                search.answers += 1
                search.rows += rows
            } else {
                search.silences += 1
                if search.isPatient { return .single(.postponed(search.track)) }
            }
            return self.settle(search.ranked().filter { $0.likeness.level >= .likely }, of: search)
            |> mapToSignal { settled, search -> Signal<Found, NoError> in
                if let settled { return .single(settled) }
                return self.ask(sources.dropFirst(), for: search)
            }
        }
    }

    private typealias Candidate = (row: GGMusicCatalogue.Row, likeness: GGMusicLikeness)

    /// Somebody who waits for a song does not wait for a slow answer about it.
    private static func hears(_ track: GGMusicTrack, in videoID: String, _ listening: Listening) -> Signal<GGMusicEar.Verdict, NoError> {
        return GGMusicEar.hears(track, in: videoID)
        |> timeout(listening == .always ? 30.0 : 5.0, queue: .mainQueue(), alternate: .single(.noAnswer))
        |> take(1)
    }

    /// The first of the rows that gives its sound and is the song by it.
    private static func settle(_ rows: [Candidate], of search: Search) -> Signal<(Found?, Search), NoError> {
        guard let item = rows.first, let videoID = GGMusicSongSearch.videoID(of: item.row.track), let track = search.track.withRecording(videoID: videoID) else { return .single((nil, search)) }
        let rest = Array(rows.dropFirst())
        return GGMusicSoundBook.shared.sound(videoID)
        |> map { Result<GGMusicSound, GGMusicRefusal>.success($0) }
        |> `catch` { .single(.failure($0)) }
        |> take(1)
        |> mapToSignal { answer -> Signal<(Found?, Search), NoError> in
            var search = search
            switch answer {
            case .failure(.network):
                return .single((.postponed(search.track), search))
            case let .failure(refusal):
                search.refused.insert(videoID)
                search.refusal = search.refusal == .ageRestricted ? .ageRestricted : refusal
                return self.settle(rest, of: search)
            case let .success(sound):
                let isFinal = search.silences == 0
                let isDoubtful = search.listening == .always || item.likeness.level != .same || !item.row.isRecord || search.track.duration <= 0
                guard isDoubtful, search.tries < self.maximumTries else { return .single((.settled(track, sound, isFinal: isFinal, isHeard: false), search)) }
                search.tries += 1
                return self.hears(search.track, in: videoID, search.listening)
                |> mapToSignal { verdict -> Signal<(Found?, Search), NoError> in
                    var search = search
                    switch verdict {
                    case .same:
                        if search.track.duration <= 0 || abs(search.track.duration - sound.duration) <= 4 {
                            return .single((.settled(track, sound, isFinal: true, isHeard: true), search))
                        }
                        search.cuts.append((track, sound))
                    case .other:
                        break
                    case .noClip, .noAnswer:
                        return .single((.settled(track, sound, isFinal: isFinal, isHeard: verdict == .noClip), search))
                    }
                    search.strangers.insert(videoID)
                    return self.settle(rest, of: search)
                }
            }
        }
    }

    /// Nothing is certain by its name. What sounds like the song is the song, and best in the length that comes closest.
    /// Without a clip to compare with a single recording is taken without a question, and so is one that stands out: the only
    /// record of the artist with this title, or one much likelier than the rest.
    private static func choose(_ search: Search) -> Signal<Found, NoError> {
        guard search.answers > 0 else { return .single(.postponed(search.track)) }
        let rows = Array(search.ranked(withStrangers: true).prefix(self.maximumChoices + 2))
        // The words were not enough for these, so all of them are listened to.
        var listening = search
        if !search.strangers.isEmpty || !search.cuts.isEmpty { listening.tries = min(search.tries, self.maximumTries - 4) }
        return self.hear(rows, of: listening)
        |> mapToSignal { found, heard -> Signal<Found, NoError> in
            if let found { return .single(found) }
            let wanted = search.track.duration
            if let cut = heard.cuts.min(by: { abs($0.sound.duration - wanted) < abs($1.sound.duration - wanted) }) {
                return .single(.settled(cut.track, cut.sound, isFinal: heard.silences == 0, isHeard: true))
            }
            return self.offer(rows, of: heard)
        }
    }

    /// The first of the rows that sounds like the song in its own length. Nil when none does, or when nobody can tell.
    private static func hear(_ rows: [Candidate], of search: Search) -> Signal<(Found?, Search), NoError> {
        guard let item = rows.first, search.tries < self.maximumTries, let videoID = GGMusicSongSearch.videoID(of: item.row.track),
              let track = search.track.withRecording(videoID: videoID) else { return .single((nil, search)) }
        let rest = Array(rows.dropFirst())
        if search.strangers.contains(videoID) { return self.hear(rest, of: search) }
        return GGMusicSoundBook.shared.sound(videoID)
        |> map { Optional($0) }
        |> `catch` { _ in .single(nil) }
        |> take(1)
        |> mapToSignal { sound -> Signal<(Found?, Search), NoError> in
            guard let sound else { return self.hear(rest, of: search) }
            return self.hears(search.track, in: videoID, search.listening)
            |> mapToSignal { verdict -> Signal<(Found?, Search), NoError> in
                var search = search
                search.tries += 1
                switch verdict {
                case .same:
                    if search.track.duration <= 0 || abs(search.track.duration - sound.duration) <= 4 {
                        return .single((.settled(track, sound, isFinal: true, isHeard: true), search))
                    }
                    search.cuts.append((track, sound))
                case .other: search.strangers.insert(videoID)
                case .noAnswer: break
                case .noClip: return .single((nil, search))
                }
                return self.hear(rest, of: search)
            }
        }
    }

    /// What is left to the listener. A recording by somebody else, which is another one by its sound, is not offered.
    private static func offer(_ rows: [Candidate], of search: Search) -> Signal<Found, NoError> {
        let rows = rows.filter { item in
            GGMusicSongSearch.videoID(of: item.row.track).map { !search.strangers.contains($0) || item.likeness.isMade } ?? false
        }
        guard let best = rows.first else { return .single(.missing(search.track, search.refusal ?? (search.strangers.isEmpty ? nil : .unavailable))) }
        let next = rows.dropFirst().first?.likeness
        let standsOut = search.strangers.isEmpty && ((best.likeness.isOwnRecord && !rows.dropFirst().contains { $0.likeness.isOwnRecord })
            || next.map { best.likeness.score - $0.score >= 20 } ?? true)
        return combineLatest(rows.map(\.row.track).map { row -> Signal<(GGMusicTrack, GGMusicSound)?, NoError> in
            guard let videoID = GGMusicSongSearch.videoID(of: row) else { return .single(nil) }
            return GGMusicSoundBook.shared.sound(videoID)
            |> map { Optional((row, $0)) }
            |> `catch` { _ in .single(nil) }
            |> take(1)
        })
        |> take(1)
        |> map { answers -> Found in
            let sounding = answers.compactMap { $0 }
            guard let first = sounding.first else { return .missing(search.track, search.refusal ?? .unavailable) }
            if search.strangers.isEmpty, sounding.count == 1 || (standsOut && first.0.id == best.row.track.id), let settled = search.track.withRecording(videoID: first.1.videoID) {
                return .settled(settled, first.1, isFinal: search.silences == 0, isHeard: false)
            }
            return .choice(search.track, Array(sounding.prefix(self.maximumChoices).map(\.0)))
        }
    }

    /// The recordings of a song that has one already, for the listener who wants another. Every one of them gives its sound.
    static func others(_ track: GGMusicTrack) -> Signal<[GGMusicTrack], NoError> {
        let query = GGMusicYouTubeAudio.searchQuery(track)
        return self.answer(of: {
            combineLatest(GGMusicCatalogue.search(query, kind: .songs), GGMusicCatalogue.search(query, kind: .videos))
            |> map { songs, videos in songs == nil && videos == nil ? nil : (songs ?? []) + (videos ?? []) }
        }, orAfter: 2.5, of: { self.ordinary(query) })
        |> mapToSignal { rows -> Signal<[GGMusicTrack], NoError> in
            var search = Search(track: track)
            search.rows = rows ?? []
            return combineLatest(search.ranked().prefix(12).map { item -> Signal<GGMusicTrack?, NoError> in
                guard let videoID = GGMusicSongSearch.videoID(of: item.row.track) else { return .single(nil) }
                return GGMusicSoundBook.shared.sound(videoID)
                |> map { _ in Optional(item.row.track) }
                |> `catch` { .single($0 == .network ? item.row.track : nil) }
                |> take(1)
            })
            |> take(1)
            |> map { $0.compactMap { $0 } }
        }
    }
}
