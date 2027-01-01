import XCTest
@testable import GGMusic

/// Which entry of the register is the song of a service.
final class GGMusicRegisterTests: XCTestCase {
    private func song(_ title: String, _ performer: String, _ duration: Int) -> GGMusicTrack {
        return GGMusicTrack(url: "https://open.spotify.com/track/1r9xUipOqoNwggBpENDsvJ", title: title, performer: performer, duration: duration)
    }

    private func entry(_ title: String, _ artist: String, _ duration: Int, _ isrc: String, rank: Int = 1, isExplicit: Bool = false, clip: String = "https://cdnt-preview.dzcdn.net/a.mp3") -> [String: Any] {
        return ["title": title, "artist": ["name": artist], "album": ["title": "Album"], "duration": Double(duration), "isrc": isrc, "rank": Double(rank), "explicit_lyrics": isExplicit, "preview": clip]
    }

    func testTheLengthAndTheMasterDecide() {
        let found = GGMusicRegister.best([
            self.entry("Smooth Criminal", "Michael Jackson", 258, "USSM18700001"),
            self.entry("Come Together (Live)", "The Beatles", 259, "GBAYE0000001"),
            self.entry("Come Together (Remastered 2015)", "The Beatles", 259, "GBAYE0000002", rank: 9),
            self.entry("Come Together (Remastered 2009)", "The Beatles", 259, "GBAYE0601690"),
            self.entry("Come Together (Remastered 2009)", "The Beatles", 258, "GBAYE0601690", rank: 5)
        ], for: self.song("Come Together - Remastered 2009", "The Beatles", 258))
        XCTAssertEqual(found.map(\.isrc), ["GBAYE0601690", "GBAYE0000002"])
    }

    /// Both are offered: which one is the duet is only known from the record itself.
    func testRecordingsWithOneNameAreAllNamed() {
        let found = GGMusicRegister.best([self.entry("Babydoll", "Jamie Miller", 178, "USUM72608481", rank: 9), self.entry("Babydoll", "Jamie Miller", 178, "USUM72606531")],
                                         for: self.song("Babydoll", "Jamie Miller", 178))
        XCTAssertEqual(found.map(\.isrc), ["USUM72608481", "USUM72606531"])
    }

    func testTheCensoredOneIsLeftOut() {
        let songs = [self.entry("Get Ur Freak On", "Missy Elliott", 236, "USEW20100037", rank: 9), self.entry("Get Ur Freak On", "Missy Elliott", 236, "USEW20100036", isExplicit: true)]
        let song = self.song("Get Ur Freak On", "Missy Elliott", 236)
        XCTAssertEqual(GGMusicRegister.best(songs, for: song, isExplicit: true).map(\.isrc), ["USEW20100036"])
        XCTAssertEqual(GGMusicRegister.best(songs, for: song).count, 2)
    }

    func testClipsComeFromTheRegisterOnly() {
        let song = self.song("Enemy", "Imagine Dragons", 173)
        for clip in ["https://example.com/a.mp3", "http://cdnt-preview.dzcdn.net/a.mp3", "https://dzcdn.net.example.com/a.mp3"] {
            XCTAssertNil(GGMusicRegister.best([self.entry("Enemy", "Imagine Dragons", 173, "USUM72119916", clip: clip)], for: song).first?.clip, clip)
        }
        XCTAssertNotNil(GGMusicRegister.best([self.entry("Enemy", "Imagine Dragons", 173, "USUM72119916")], for: song).first?.clip)
    }

    func testALinkOfTheRegisterNamesTheRecording() {
        XCTAssertEqual(GGMusicServiceLink("https://www.deezer.com/en/track/2202860")?.deezerTrackID, "2202860")
        XCTAssertNil(GGMusicServiceLink("https://www.deezer.com/album/2202860")?.deezerTrackID)
        XCTAssertNil(GGMusicServiceLink("https://open.spotify.com/track/1r9xUipOqoNwggBpENDsvJ")?.deezerTrackID)
    }
}
