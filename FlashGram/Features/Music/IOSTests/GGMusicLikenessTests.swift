import Foundation
import XCTest
@testable import GGMusic

/// Which row of YouTube Music's catalogue is the song of a service.
final class GGMusicLikenessTests: XCTestCase {
    private func song(_ title: String, _ performer: String, _ duration: Int) -> GGMusicTrack {
        return GGMusicTrack(url: "https://open.spotify.com/track/1r9xUipOqoNwggBpENDsvJ", title: title, performer: performer, duration: duration)
    }

    private func row(_ title: String, _ performer: String, _ duration: Int, album: String = "", plays: Double = 0, isRecord: Bool = true) -> GGMusicCatalogue.Row {
        return .init(track: GGMusicTrack(url: "https://music.youtube.com/watch?v=00000000001", title: title, performer: performer, duration: duration),
                     album: album, plays: plays, isRecord: isRecord)
    }

    private func likeness(_ row: GGMusicCatalogue.Row, to song: GGMusicTrack) -> GGMusicLikeness? {
        return .of(row, to: song, wanted: GGMusicTitle(song.title, artists: GGMusicYouTubeAudio.artistNames(song.performer), credit: song.performer))
    }

    func testTheRecordIsTheSongAndItsCoversAreNot() {
        let enemy = self.song("Enemy (with JID) - from the series Arcane League of Legends", "Imagine Dragons, JID, Arcane, League of Legends", 173)
        XCTAssertEqual(self.likeness(self.row("Enemy (from the series Arcane League of Legends)", "Imagine Dragons, JID & League of Legends", 174, album: "Mercury – Act 1"), to: enemy)?.level, .same)
        XCTAssertEqual(self.likeness(self.row("Enemy", "Imagine Dragons & JID", 173, album: "Mercury - Acts 1 & 2"), to: enemy)?.level, .same)
        XCTAssertNotEqual(self.likeness(self.row("Enemy", "Tommee Profitt", 173), to: enemy)?.level, .same)
        XCTAssertNil(self.likeness(self.row("Believer", "Imagine Dragons", 204), to: enemy))
    }

    func testOneSpellingOrAnotherIsTheSameTitle() {
        let alive = self.song("Stayin' Alive - From \"Saturday Night Fever\" Soundtrack", "Bee Gees", 285)
        for title in ["Stayin' Alive", "Staying Alive", "Stayin\u{2019} Alive (From \"Saturday Night Fever\" Soundtrack)"] {
            XCTAssertGreaterThanOrEqual(self.likeness(self.row(title, "Bee Gees", 285), to: alive)?.level ?? .possible, .likely, title)
        }
        XCTAssertEqual(GGMusicWords.of("STAYIN ALIVE"), GGMusicWords.of("Staying Alive"))
        XCTAssertEqual(GGMusicWords.compact("A$AP Rocky"), GGMusicWords.compact("ASAP Rocky"))
    }

    func testOneNameInTwoAlphabets() {
        for (name, latin) in [("Океан Ельзи", "Okean Elzy"), ("Антитіла", "Antytila"), ("Бумбокс", "Boombox"), ("Скрябін", "Skryabin"), ("Друга Ріка", "Druha Rika"),
                              ("Христина Соловій", "Khrystyna Soloviy"), ("Жадан і Собаки", "Zhadan i Sobaky"), ("Тіна Кароль", "Tina Karol"), ("Калуш", "KALUSH")] {
            XCTAssertTrue(GGMusicWords.isClose(GGMusicWords.latin(name), GGMusicWords.latin(latin)), "\(GGMusicWords.latin(name)) \(GGMusicWords.latin(latin))")
        }
        for (name, latin) in [("Океан Ельзи", "Boombox"), ("Скрябін", "Kalush"), ("Тіна Кароль", "Khrystyna Soloviy")] {
            XCTAssertFalse(GGMusicWords.isClose(GGMusicWords.latin(name), GGMusicWords.latin(latin)), name)
        }
    }

    /// A concert, a slowed upload or a remix is offered at most, and never taken for the record.
    func testAnotherVersionIsOnlyPossible() {
        let song = self.song("Numb", "Linkin Park", 185)
        XCTAssertEqual(self.likeness(self.row("Numb (Live)", "Linkin Park", 185), to: song)?.level, .possible)
        XCTAssertEqual(self.likeness(self.row("Numb", "Linkin Park", 186, album: "Live in Texas"), to: song)?.level, .possible)
        XCTAssertEqual(self.likeness(self.row("Linkin Park - Numb (slowed + reverb)", "Somebody", 200, isRecord: false), to: song)?.level, .possible)
        XCTAssertEqual(self.likeness(self.row("Numb", "Linkin Park", 184, album: "Meteora"), to: song)?.level, .same)
        // And the other way round: who asks for a concert does not get the studio.
        let live = self.song("Numb - Live", "Linkin Park", 193)
        XCTAssertEqual(self.likeness(self.row("Numb", "Linkin Park", 185, album: "Meteora"), to: live)?.level, .possible)
    }

    /// "Karaoke" can stand next to the artist's name, or be the name of whoever has uploaded it.
    func testAKaraokeWithTheArtistsNameIsNotTheSong() {
        let song = self.song("Hymn for the Weekend", "Coldplay", 258)
        for (title, uploader) in [("Hymn For The Weekend - Coldplay (Karaoke Songs With Lyrics - Original Key)", "Musisi Karaoke"),
                                  ("Coldplay - Hymn For The Weekend", "Sing King Karaoke"), ("Coldplay Tribute - Hymn For The Weekend", "Somebody")] {
            XCTAssertLessThan(self.likeness(self.row(title, uploader, 257, isRecord: false), to: song)?.level ?? .possible, .likely, title)
        }
        XCTAssertEqual(self.likeness(self.row("Hymn for the Weekend", "Karaoke Universe", 258), to: song)?.level ?? .possible, .possible)
        let clip = self.likeness(self.row("Coldplay - Hymn For The Weekend (Official Video)", "Coldplay", 261, isRecord: false), to: song)
        let upload = self.likeness(self.row("Coldplay - Hymn For The Weekend (Lyrics)", "7clouds", 258, isRecord: false), to: song)
        XCTAssertGreaterThanOrEqual(clip?.level ?? .possible, .likely)
        XCTAssertGreaterThan(clip?.score ?? 0, (upload?.score ?? 0) - 1)
    }

    func testAClipNamesItsArtistInTheTitle() {
        let song = self.song("Лампочки", "ARTIK & ASTI", 195)
        XCTAssertGreaterThanOrEqual(self.likeness(self.row("ARTIK & ASTI - Лампочки", "Somebody", 196, isRecord: false), to: song)?.level ?? .possible, .likely)
        XCTAssertNotEqual(self.likeness(self.row("Лампочки", "Another Singer", 195), to: song)?.level, .same)
        XCTAssertNil(self.likeness(self.row("Лампочки 1 година", "ARTIK & ASTI", 3_600), to: song), "an hour of the song is not a choice")
    }

    func testTheArtistsOwnRecordStandsOut() throws {
        let song = self.song("Fuck This World", "Night Angel", 150)
        let own = try XCTUnwrap(self.likeness(self.row("Fuck This World", "Night Angel", 190), to: song))
        XCTAssertTrue(own.isOwnRecord)
        let other = try XCTUnwrap(self.likeness(self.row("Fuck This World", "Somebody Else", 151), to: song))
        XCTAssertFalse(other.isOwnRecord)
    }

    func testCountsOfTheCatalogue() {
        XCTAssertEqual(GGMusicCatalogue.count("1.7B plays"), 1_700_000_000)
        XCTAssertEqual(GGMusicCatalogue.count("335M views"), 335_000_000)
        XCTAssertEqual(GGMusicCatalogue.count("954 plays"), 954)
        XCTAssertNil(GGMusicCatalogue.count("Mercury"))
    }
}
