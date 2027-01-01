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
            case let .failure(refusal):
                if refusal == .ageRestricted { GGMusicYouTubeAccount.remember(restricted: known, for: track) }
                return search(refusal, known)
            case let .success(sound):
                if isNamed { return .single(.settled(track, sound, isFinal: true, isHeard: isEpisode)) }
                return self.hears(track, in: known, listening)
                |> mapToSignal { verdict in
                    // It was right by its name when it was found. Only its sound speaks against it.
                    switch verdict {
                    case .other: return search(nil, known)
                    case .near: return search(nil, nil)
                    case .same, .noClip, .noAnswer: return .single(.settled(track, sound, isFinal: true, isHeard: verdict != .noAnswer))
                    }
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

    private struct Source {
        /// Its silence says nothing about the song, and neither does an empty answer. It ends the search only with a row that
        /// nothing tells from the song.
        var isExtra = false
        let ask: () -> Signal<[GGMusicCatalogue.Row]?, NoError>
    }

    private static func search(_ track: GGMusicTrack, except refused: Set<String>, refusal: GGMusicRefusal?, isPatient: Bool, listening: Listening) -> Signal<Found, NoError> {
        guard track.hasServiceAudioMetadata else { return .single(.missing(track, refusal)) }
        return GGMusicSongSearch.resolveDurations([track])
        |> map { $0.first ?? track }
        |> mapToSignal { track -> Signal<Found, NoError> in
            let query = GGMusicYouTubeAudio.searchQuery(track)
            let short = GGMusicYouTubeAudio.searchWords(track)
            let ordinary = { self.ordinary(query) }
            var sources = [
                Source { GGMusicCatalogue.search(query, kind: .songs) },
                Source { GGMusicCatalogue.search(query, kind: .videos) }
            ]
            if !isPatient {
                sources[0] = Source { self.answer(of: { GGMusicCatalogue.search(query, kind: .songs) }, orAfter: 2.5, of: ordinary) }
            }
            // The code of the recording finds exactly it, where the catalogue has it. Somebody who waits is answered by the
            // name first, and the code is asked when that leaves a doubt.
            sources.insert(Source(isExtra: true) { self.coded(track) }, at: listening == .always ? 0 : 1)
            sources.insert(Source(isExtra: true) { self.onAlbum(track) }, at: listening == .always ? 1 : 2)
            // Classical music names its composer first, and then those who play it.
            let artists = GGMusicYouTubeAudio.artistNames(track.performer)
            if artists.count > 2 {
                let players = ([GGMusicYouTubeAudio.bareTitle(track.title)] + artists.dropFirst().prefix(3)).joined(separator: " ")
                sources.append(Source { GGMusicCatalogue.search(players, kind: .songs) })
            }
            // A long title with its guests may find nothing: only the song and its first artist.
            if GGMusicWords.of(short) != GGMusicWords.of(query) { sources.append(Source { GGMusicCatalogue.search(short, kind: .songs) }) }
            sources.append(Source(ask: ordinary))
            // Somebody who waits does not wait for this.
            let isExplicit = GGMusicRegister.isExplicit(track)
            |> timeout(listening == .always ? 4.0 : 1.0, queue: .mainQueue(), alternate: .single(nil))
            |> take(1)
            return self.ask(sources[...], for: Search(track: track, refused: refused, refusal: refusal, isPatient: isPatient, listening: listening), knowing: isExplicit)
        }
    }

    /// The rows of the recording's own code. The catalogue fills the answer up with songs that have nothing to do with it, and
    /// gives only those when it does not know the code: the name has to agree as well.
    private static func coded(_ track: GGMusicTrack) -> Signal<[GGMusicCatalogue.Row]?, NoError> {
        return combineLatest(GGMusicRegister.entry(track), GGMusicRegister.isExplicit(track))
        |> mapToSignal { answer, isExplicit -> Signal<[GGMusicCatalogue.Row]?, NoError> in
            let isNamed: Bool
            if case .named = answer { isNamed = true } else { isNamed = false }
            let wanted = Search(track: track).wanted
            // Two recordings can have one name, artist and length: a song and its duet have. The second code is asked only when
            // the first one turns out to be another's.
            func ask(_ codes: ArraySlice<String>, found: [GGMusicCatalogue.Row]?) -> Signal<[GGMusicCatalogue.Row]?, NoError> {
                guard let code = codes.first else { return .single(found) }
                return GGMusicCatalogue.search(code, kind: .songs)
                |> mapToSignal { rows -> Signal<[GGMusicCatalogue.Row]?, NoError> in
                    guard let rows else { return .single(found) }
                    let coded = rows.prefix(4).map { $0.coded(isNamed ? .certain : .likely) }
                    let all = (found ?? []) + coded
                    if coded.contains(where: { GGMusicLikeness.of($0, to: track, wanted: wanted, isExplicit: isExplicit)?.isExact == true }) { return .single(all) }
                    return ask(codes.dropFirst(), found: all)
                }
            }
            return ask(answer.entries.compactMap(\.isrc).prefix(2), found: nil)
        }
    }

    /// The song as it is on the album that it was added from.
    private static func onAlbum(_ track: GGMusicTrack) -> Signal<[GGMusicCatalogue.Row]?, NoError> {
        return GGMusicSongSearch.album(of: track)
        |> mapToSignal { album -> Signal<[GGMusicCatalogue.Row]?, NoError> in
            guard let album else { return .single(nil) }
            let wanted = GGMusicWords.compact(album)
            return GGMusicCatalogue.search(GGMusicYouTubeAudio.searchWords(track) + " " + String(album.prefix(80)), kind: .songs)
            |> map { rows in rows?.filter { GGMusicWords.compact($0.album) == wanted }.map { $0.coded(.likely) } }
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
        /// What sounds like the song without being this copy of it: another master, or this one in another cut (a radio edit, or a
        /// clip with a scene before the song). The distance counts both.
        var near: [(track: GGMusicTrack, sound: GGMusicSound, distance: Double)] = []
        /// How many were listened to, and the ones that are another recording by their sound.
        var tries = 0
        var strangers = Set<String>()
        var rows: [GGMusicCatalogue.Row] = []
        var answers = 0
        var silences = 0
        /// Whether the song has rude words, when its service says so.
        var isExplicit: Bool?

        init(track: GGMusicTrack, refused: Set<String> = [], refusal: GGMusicRefusal? = nil, isPatient: Bool = false, listening: Listening = .inDoubt) {
            self.track = track
            self.listening = listening
            self.wanted = GGMusicTitle(track.title, artists: GGMusicYouTubeAudio.artistNames(track.performer), credit: track.performer)
            self.refused = refused
            self.refusal = refusal
            self.isPatient = isPatient
        }

        /// `isNamed`: its code or its album say that it is the song. Old recordings can sound so different on two albums that the
        /// sound alone would take a third one.
        mutating func keep(_ track: GGMusicTrack, _ sound: GGMusicSound, difference: Double, isNamed: Bool) {
            let gap = track.duration > 0 ? abs(track.duration - sound.duration) : 0
            self.near.append((track, sound, difference + Double(gap) * 0.01 - (isNamed ? 0.1 : 0)))
        }

        /// It sounds the same. When nobody waits, a copy that is some seconds longer or shorter (a clip with a scene before the
        /// song, another album's fade) only stands in until one of the song's own length is found.
        func isAsLong(_ sound: GGMusicSound) -> Bool {
            return self.track.duration <= 0 || abs(self.track.duration - sound.duration) <= (self.listening == .always ? 1 : 4)
        }

        /// The nearest copy, if it is near enough.
        func nearest(within limit: Double) -> Found? {
            guard let best = self.near.min(by: { $0.distance < $1.distance }), best.distance <= limit else { return nil }
            return .settled(best.track, best.sound, isFinal: self.silences == 0, isHeard: true)
        }

        /// The rows that may be the song, the likeliest first, each recording once. `isByAlbum`: also once for every album it is
        /// on, since each can have a master of its own.
        func ranked(withStrangers: Bool = false, isByAlbum: Bool = false) -> [(row: GGMusicCatalogue.Row, likeness: GGMusicLikeness)] {
            var seen = Set<String>()
            return self.rows.enumerated().compactMap { index, row in
                guard let videoID = GGMusicSongSearch.videoID(of: row.track), !self.refused.contains(videoID), withStrangers || !self.strangers.contains(videoID),
                      let likeness = GGMusicLikeness.of(row, to: self.track, wanted: self.wanted, index: index, isExplicit: self.isExplicit) else { return nil }
                return (row, likeness)
            }.sorted { lhs, rhs in
                lhs.likeness.level != rhs.likeness.level ? lhs.likeness.level > rhs.likeness.level : lhs.likeness.score > rhs.likeness.score
            }.filter { item in
                let key = GGMusicTitle(item.row.track.title).words.joined(separator: " ") + "|" + GGMusicWords.compact(item.row.track.performer) + "|\(item.row.track.duration / 3)" + (isByAlbum ? "|" + GGMusicWords.compact(item.row.album) : "")
                return seen.insert(key).inserted
            }
        }
    }

    /// Asks one source after another until the recording is certain, and then chooses among all they have given.
    private static func ask(_ sources: ArraySlice<Source>, for search: Search, knowing isExplicit: Signal<Bool?, NoError>? = nil) -> Signal<Found, NoError> {
        guard let source = sources.first else { return self.choose(search) }
        return combineLatest(source.ask() |> then(.single(nil)) |> take(1), isExplicit ?? .single(search.isExplicit))
        |> take(1)
        |> mapToSignal { rows, isExplicit -> Signal<Found, NoError> in
            var search = search
            search.isExplicit = isExplicit
            if source.isExtra, rows?.isEmpty != false { return self.ask(sources.dropFirst(), for: search) }
            if let rows {
                search.answers += 1
                search.rows += rows
            } else {
                search.silences += 1
                if search.isPatient { return .single(.postponed(search.track)) }
            }
            return self.settle(search.ranked(isByAlbum: true).filter { source.isExtra ? $0.likeness.isExact : $0.likeness.level >= .likely }, of: search)
            |> mapToSignal { settled, search -> Signal<Found, NoError> in
                if let settled { return .single(settled) }
                // All records of the catalogue were listened to. What else there is will hardly be nearer than another master.
                if !source.isExtra, let nearest = search.nearest(within: 0.2) { return .single(nearest) }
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
                if refusal == .ageRestricted, search.refusal != .ageRestricted { GGMusicYouTubeAccount.remember(restricted: videoID, for: search.track) }
                search.refusal = search.refusal == .ageRestricted ? .ageRestricted : refusal
                return self.settle(rest, of: search)
            case let .success(sound):
                let isFinal = search.silences == 0
                let isDoubtful = search.listening == .always || item.likeness.level != .same || !item.row.isRecord || search.track.duration <= 0
                guard isDoubtful else { return .single((.settled(track, sound, isFinal: isFinal, isHeard: false), search)) }
                guard search.tries < self.maximumTries else { return .single((search.near.isEmpty ? .settled(track, sound, isFinal: isFinal, isHeard: false) : nil, search)) }
                search.tries += 1
                return self.hears(search.track, in: videoID, search.listening)
                |> mapToSignal { verdict -> Signal<(Found?, Search), NoError> in
                    var search = search
                    switch verdict {
                    case let .same(difference):
                        if search.isAsLong(sound) {
                            return .single((.settled(track, sound, isFinal: true, isHeard: true), search))
                        }
                        search.keep(track, sound, difference: difference, isNamed: item.row.code != .none)
                    case let .near(difference):
                        // Somebody waits: another master will do for now, and the right one is looked for while it plays.
                        if search.listening == .inDoubt, difference <= 0.2 {
                            return .single((.settled(track, sound, isFinal: false, isHeard: false), search))
                        }
                        search.keep(track, sound, difference: difference, isNamed: item.row.code != .none)
                    case .other:
                        break
                    case .noClip:
                        return .single((.settled(track, sound, isFinal: isFinal, isHeard: true), search))
                    case .noAnswer:
                        // One of the others was heard.
                        guard search.near.isEmpty else { return self.settle(rest, of: search) }
                        return .single((.settled(track, sound, isFinal: isFinal, isHeard: false), search))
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
        if !search.strangers.isEmpty { listening.tries = min(search.tries, self.maximumTries - 4) }
        return self.hear(rows, of: listening)
        |> mapToSignal { found, heard -> Signal<Found, NoError> in
            if let found = found ?? heard.nearest(within: .infinity) { return .single(found) }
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
                case let .same(difference):
                    if search.isAsLong(sound) {
                        return .single((.settled(track, sound, isFinal: true, isHeard: true), search))
                    }
                    search.keep(track, sound, difference: difference, isNamed: item.row.code != .none)
                case let .near(difference): search.keep(track, sound, difference: difference, isNamed: item.row.code != .none)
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
            return combineLatest(search.ranked().prefix(12).map { item -> Signal<(track: GGMusicTrack?, restricted: String?), NoError> in
                guard let videoID = GGMusicSongSearch.videoID(of: item.row.track) else { return .single((nil, nil)) }
                return GGMusicSoundBook.shared.sound(videoID)
                |> map { _ in (item.row.track, nil) }
                |> `catch` { refusal in
                    .single((refusal == .network ? item.row.track : nil, refusal == .ageRestricted && item.likeness.isExact ? videoID : nil))
                }
                |> take(1)
            })
            |> take(1)
            |> map { answers in
                // The likeliest of those that are closed: the record rather than its video.
                if let videoID = answers.lazy.compactMap(\.restricted).first, GGMusicYouTubeAccount.restrictedUpload(of: track) == nil {
                    GGMusicYouTubeAccount.remember(restricted: videoID, for: track)
                }
                return answers.compactMap(\.track)
            }
        }
    }
}
