import Foundation

/// Words of a title or a name, so that two services' spelling of it compares equal: "Stayin' Alive", "Staying Alive" and
/// "STAYIN ALIVE" are one title, "A$AP" and "ASAP" one name.
enum GGMusicWords {
    static func of(_ text: String) -> [String] {
        var text = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "re-record", with: "rerecord")
        for (mark, replacement) in [("'", ""), ("\u{2019}", ""), ("\u{2018}", ""), ("`", ""), ("\u{02BC}", ""), ("&", " and "), ("$", "s"), ("+", " and ")] {
            text = text.replacingOccurrences(of: mark, with: replacement)
        }
        return text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { word in
            if word.count > 5, word.hasSuffix("ing") { return String(word.dropLast()) }
            return word == "pt" ? "part" : String(word)
        }
    }

    static func compact(_ text: String) -> String { return self.of(text).joined() }

    /// "Океан Ельзи" and "Okean Elzy" are told apart by their letters only. Latin letters stand for Cyrillic ones in several
    /// ways ("ya" and "ia", "kh" and "h"), so each group of them becomes one.
    static func latin(_ text: String) -> String {
        var text = self.compact((text.applyingTransform(.toLatin, reverse: false) ?? text).filter { !"\u{02B9}\u{02BA}".contains($0) })
        for (group, letter) in self.latinGroups { text = text.replacingOccurrences(of: group, with: letter) }
        return text.reduce(into: "") { if $0.last != $1 { $0.append($1) } }
    }

    private static let latinGroups: [(String, String)] = [
        ("shch", "s"), ("sch", "s"), ("sh", "s"), ("zh", "z"), ("ch", "c"), ("kh", "h"), ("ts", "c"), ("ya", "a"), ("ia", "a"), ("ja", "a"), ("yu", "u"),
        ("iu", "u"), ("ju", "u"), ("ye", "e"), ("ie", "e"), ("je", "e"), ("yo", "o"), ("io", "o"), ("jo", "o"), ("yi", "i"), ("oo", "u"),
        ("y", "i"), ("j", "i"), ("g", "h"), ("w", "v"), ("x", "ks"), ("ph", "f")
    ]

    static func isLatin(_ text: String) -> Bool {
        return !text.unicodeScalars.contains { $0.properties.isAlphabetic && $0.value > 0x24F }
    }

    /// Differs by a letter or two of a long word.
    static func isClose(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return !lhs.isEmpty }
        let allowed = min(lhs.count, rhs.count) / 7
        guard allowed > 0, abs(lhs.count - rhs.count) <= allowed else { return false }
        let left = Array(lhs), right = Array(rhs)
        var row = Array(0 ... right.count)
        for i in left.indices {
            var diagonal = row[0]
            row[0] = i + 1
            for j in right.indices {
                let above = row[j + 1]
                row[j + 1] = min(above + 1, row[j] + 1, diagonal + (left[i] == right[j] ? 0 : 1))
                diagonal = above
            }
        }
        return row[right.count] <= allowed
    }
}

/// What a title says: which song it is, and which recording of the song.
struct GGMusicTitle {
    /// The title up to its first bracket or dash.
    let name: [String]
    let words: [String]
    let versions: Set<String>

    /// `credit` is whoever has made or uploaded it, and what else the title says about it. An album of the artist is no
    /// "Tribute" to the artist, whatever its name: John Newman's is called so.
    init(_ title: String, album: String = "", isOwnAlbum: Bool = false, artists: [String] = [], credit: String = "") {
        var title = title
        // "Pachelbel: Canon in D" by Johann Pachelbel.
        if let colon = title.range(of: ": "), !artists.isEmpty {
            let head = GGMusicWords.of(String(title[..<colon.lowerBound]))
            let names = Set(artists.flatMap(GGMusicWords.of))
            if !head.isEmpty, head.count <= 3, head.allSatisfy({ names.contains($0) || $0.count == 1 }) { title = String(title[colon.upperBound...]) }
        }
        let bare = GGMusicYouTubeAudio.bareTitle(title)
        self.words = GGMusicWords.of(bare)
        var name = self.words
        for mark in [" - ", " \u{2013} ", " \u{2014} ", "(", "["] {
            guard let range = bare.range(of: mark) else { continue }
            let start = GGMusicWords.of(String(bare[..<range.lowerBound]))
            if !start.isEmpty, start.count < name.count { name = start }
        }
        self.name = name
        var versions = Set(self.words.compactMap { Self.versions[$0] })
        // A concert's songs often say so only by their album.
        for word in GGMusicWords.of(album) {
            if let version = Self.versions[word], Self.albumVersions.contains(version), !(isOwnAlbum && version == "cover") { versions.insert(version) }
        }
        // "Hymn For The Weekend - Coldplay (Karaoke Songs With Lyrics)" by Musisi Karaoke.
        for word in GGMusicWords.of(credit) {
            if let version = Self.versions[word], Self.creditVersions.contains(version) { versions.insert(version) }
        }
        self.versions = versions
    }

    private static let albumVersions: Set<String> = ["live", "karaoke", "cover", "instrumental", "acoustic"]
    private static let creditVersions: Set<String> = ["karaoke", "cover", "instrumental"]

    /// Words that name another recording of a song, in the spelling of `GGMusicWords`.
    private static let versions: [String: String] = {
        let kinds: [(String, [String])] = [
            ("live", ["live", "concert", "unplugged", "session", "sessions", "наживо", "живои", "живии", "концерт"]),
            ("remix", ["remix", "rmx", "remixed", "mix", "bootleg", "flip", "rework", "remake", "mashup", "phonk", "hardstyle", "techno", "ремикс", "ремікс"]),
            ("acoustic", ["acoustic", "stripped", "акустика", "акустична", "акустическая"]),
            ("slowed", ["slowed", "slowd", "reverb", "сповільнена", "замедленная"]),
            ("sped", ["sped", "nightcore", "speed", "ускоренная", "прискорена"]),
            ("instrumental", ["instrumental", "instrumentals", "minus", "backin", "минус", "минусовка", "мінус", "мінусовка"]),
            ("karaoke", ["karaoke", "караоке"]),
            ("cover", ["cover", "covers", "tribute", "кавер"]),
            ("demo", ["demo", "демо"]),
            ("extended", ["extended"]),
            ("8d", ["8d", "16d"]),
            ("boosted", ["boosted"]),
            ("medley", ["medley"]),
            ("lofi", ["lofi"]),
            ("orchestral", ["orchestral", "symphonic"]),
            ("piano", ["piano"]),
            ("acapella", ["acapella", "acappella", "cappella"]),
            ("reprise", ["reprise"]),
            ("taylors", ["taylors"]),
            ("again", ["rerecorded", "rerecordin", "rerecord"]),
            ("loop", ["loop", "hour", "hours"]),
            ("about", ["reaction", "tutorial", "lesson", "explained", "teaser", "trailer", "interview"])
        ]
        var result: [String: String] = [:]
        for (version, words) in kinds {
            for word in words.flatMap(GGMusicWords.of) { result[word] = version }
        }
        return result
    }()
}

/// How sure one can be that a row of the catalogue is the wanted recording.
struct GGMusicLikeness {
    enum Level: Int, Comparable {
        /// Another version or another artist's recording of a song with this title.
        case possible
        /// The song by its artist, in a slightly different length.
        case likely
        /// This recording.
        case same

        static func < (lhs: Self, rhs: Self) -> Bool { return lhs.rawValue < rhs.rawValue }
    }

    let level: Level
    let score: Double
    /// The artist's own record with this very title. Only its length is another.
    let isOwnRecord: Bool
    /// By the artist, as far as it says so.
    let isMade: Bool
    /// Nothing tells it from the song: nobody else sings in it, and the rude words are there or not as in the song.
    let isExact: Bool

    private enum Credit: Int { case other = -1, unknown, guest, main }

    /// Nil when the row is another song. `isExplicit`: whether the song has rude words, when its service says so.
    static func of(_ row: GGMusicCatalogue.Row, to track: GGMusicTrack, wanted: GGMusicTitle, index: Int = 0, isExplicit: Bool? = nil) -> Self? {
        let artists = GGMusicYouTubeAudio.artistNames(track.performer)
        var credit = self.credit(row.track.performer, artists)
        var title = row.track.title, rest = ""
        let isOwnUpload = credit == .main
        if !row.isRecord {
            title = title.components(separatedBy: " | ")[0].components(separatedBy: " // ")[0]
                .replacingOccurrences(of: "{", with: "(").replacingOccurrences(of: "}", with: ")")
            // "Artist - Song", as clips are called, and "Song - Artist".
            for mark in [" - ", " \u{2013} ", " \u{2014} ", ": "] {
                guard let range = title.range(of: mark) else { continue }
                let head = String(title[..<range.lowerBound]), tail = String(title[range.upperBound...])
                let named = self.credit(head, artists)
                if named.rawValue > 0 {
                    (title, rest) = (tail, head)
                    credit = credit.rawValue < named.rawValue ? named : credit
                    break
                }
                let closing = self.credit(GGMusicYouTubeAudio.bareTitle(tail), artists)
                if closing.rawValue > 0 {
                    (title, rest) = (head, tail)
                    credit = credit.rawValue < closing.rawValue ? closing : credit
                    break
                }
            }
        }
        let other = GGMusicTitle(title, album: row.album, isOwnAlbum: credit == .main, artists: artists, credit: rest + " " + row.track.performer)
        guard !wanted.words.isEmpty, !other.words.isEmpty else { return nil }

        let sameVersion = wanted.versions == other.versions
        let relation: Double
        let isSameTitle: Bool
        if wanted.words == other.words || Set(wanted.words) == Set(other.words) {
            (relation, isSameTitle) = (30, true)
        } else if GGMusicWords.isClose(wanted.words.joined(), other.words.joined()) {
            (relation, isSameTitle) = (24, true)
        } else if wanted.name == other.name {
            (relation, isSameTitle) = (22, true)
        } else if (" " + other.words.joined(separator: " ") + " ").contains(" " + wanted.name.joined(separator: " ") + " ")
                    || (other.name.count > 1 && (" " + wanted.words.joined(separator: " ") + " ").contains(" " + other.name.joined(separator: " ") + " ")) {
            (relation, isSameTitle) = (8, false)
        } else if !GGMusicWords.isLatin(wanted.words.joined()) || !GGMusicWords.isLatin(other.words.joined()),
                  GGMusicWords.isClose(GGMusicWords.latin(wanted.words.joined(separator: " ")), GGMusicWords.latin(other.words.joined(separator: " "))) {
            (relation, isSameTitle) = (20, true)
        } else {
            return nil
        }

        let gap: Double? = track.duration > 0 && row.track.duration > 0 ? Double(abs(track.duration - row.track.duration)) : nil
        let isMade = credit.rawValue > 0 || artists.isEmpty
        // The same name in another alphabet does not always read the same.
        let isTranslated = credit == .other && GGMusicWords.isLatin(track.performer) != GGMusicWords.isLatin(row.track.performer)
        let level: Level
        if isSameTitle, sameVersion, isMade || isTranslated {
            let near = max(row.isRecord ? 12 : 20, Double(track.duration) * 0.07)
            if let gap {
                if gap <= 3 { level = isMade ? .same : .likely }
                else if gap <= near, isMade { level = .likely }
                else { level = .possible }
            } else {
                level = isMade && row.isRecord ? .same : (isMade ? .likely : .possible)
            }
        } else if isMade || (isSameTitle && sameVersion) {
            level = .possible
        } else {
            return nil
        }
        // Half a song, or an hour of it, is not a choice, unless it is the artist's own: a service may have a short cut of a song.
        if let gap, gap > max(60, Double(track.duration) * 0.6), !(isMade && isSameTitle && sameVersion && (60 ... 720).contains(row.track.duration)) { return nil }

        var score = relation
        switch credit {
        case .main: score += 25
        case .guest: score += 12
        case .unknown: break
        case .other: score -= isTranslated ? 0 : 10
        }
        score += sameVersion ? 15 : -15 * Double(wanted.versions.symmetricDifference(other.versions).count)
        switch gap {
        case nil: break
        case let gap? where gap <= 1: score += 20
        case let gap? where gap <= 3: score += 17
        case let gap? where gap <= 6: score += 10
        case let gap? where gap <= 12: score += 5
        case let gap? where gap <= 25: break
        default: score -= 15
        }
        if row.isRecord { score += 6 } else if isOwnUpload { score += 8 }
        // A duet has the title and the length of the song, and half a minute of it can sound the same. So does a song with its
        // rude words cut out. Only the record says which of them it is.
        let isDuet = row.isRecord && self.hasOtherArtist(row.track, than: track, artists)
        let isOtherCut = row.isRecord && isExplicit != nil && isExplicit != row.isExplicit
        if row.code != .certain {
            if isDuet { score -= 20 }
            if isOtherCut { score -= 20 }
        }
        // The name and the code say the same.
        if level >= .likely, row.code != .none { score += row.code == .certain ? 50 : 15 }
        score += min(10, log10(max(1, row.plays)))
        let extra = Set(wanted.words).symmetricDifference(other.words).subtracting(["the", "a", "and"]).count
        score -= min(10, Double(extra) * 2) + Double(index) * 0.3
        return Self(level: level, score: score, isOwnRecord: row.isRecord && isSameTitle && sameVersion && credit == .main, isMade: isMade,
                    isExact: level == .same && (row.code == .certain || (!isDuet && !isOtherCut)))
    }

    /// Somebody the song does not name, neither as its artist nor in its title.
    private static func hasOtherArtist(_ row: GGMusicTrack, than track: GGMusicTrack, _ artists: [String]) -> Bool {
        guard !artists.isEmpty, GGMusicWords.isLatin(row.performer) == GGMusicWords.isLatin(track.performer) else { return false }
        let title = GGMusicWords.compact(track.title), performer = GGMusicWords.compact(track.performer)
        return GGMusicYouTubeAudio.artistNames(row.performer).contains { name in
            let compact = GGMusicWords.compact(name)
            return compact.count >= 2 && !title.contains(compact) && !performer.contains(compact) && self.credit(name, artists) == .other
        }
    }

    private static let commonWords: Set<String> = ["the", "of", "and", "de", "la", "el", "official", "music", "topic", "channel", "records", "vevo", "band", "feat", "orchestra", "lil", "young", "dj", "mc"]

    private static func credit(_ credit: String, _ artists: [String]) -> Credit {
        let words = GGMusicWords.of(credit), compact = words.joined()
        guard !artists.isEmpty, !compact.isEmpty else { return .unknown }
        var best = Credit.other
        for (index, artist) in artists.enumerated() {
            let own = GGMusicWords.of(artist), name = own.joined()
            guard !name.isEmpty else { continue }
            let isSame: Bool
            if name.count <= 3 {
                isSame = words.contains(name) || compact == name
            } else {
                isSame = compact.contains(name) || (compact.count >= 4 && name.contains(compact))
                    || GGMusicWords.isClose(name, compact)
                    || !Set(own.filter { $0.count >= 4 }).subtracting(self.commonWords).isDisjoint(with: words)
                    || (GGMusicWords.isLatin(artist) != GGMusicWords.isLatin(credit) && GGMusicWords.isClose(GGMusicWords.latin(artist), GGMusicWords.latin(credit)))
            }
            guard isSame else { continue }
            if index == 0 { return .main }
            best = .guest
        }
        return best
    }
}
