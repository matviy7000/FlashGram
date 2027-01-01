import XCTest
@testable import GGMusic

/// What is remembered about the recordings of songs.
final class GGMusicRecordingBookTests: XCTestCase {
    private let song = GGMusicTrack(url: "https://open.spotify.com/track/1r9xUipOqoNwggBpENDsvJ", title: "Stayin' Alive", performer: "Bee Gees", duration: 285)

    private func book(_ entries: String? = nil) throws -> GGMusicRecordingBook {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        if let entries { try Data(entries.utf8).write(to: directory.appendingPathComponent("recordings.json")) }
        return GGMusicRecordingBook(directory: directory)
    }

    /// Earlier versions went by the words only and could be wrong. Their finds are kept, but looked up again.
    func testAnEarlierFindIsLookedUpAgain() throws {
        let book = try self.book("{\"https://open.spotify.com/track/1r9xUipOqoNwggBpENDsvJ\": {\"video\": \"YAsgypxAYuM\"}}")
        XCTAssertFalse(book.isSettled(self.song))
        XCTAssertFalse(book.isHeard(self.song))
        XCTAssertEqual(book.completed(self.song).recordingURL.flatMap(GGMusicSongSearch.videoID(ofURL:)), "YAsgypxAYuM")
        book.remember("z2qoihbzc3E", for: self.song, isChosen: false)
        XCTAssertTrue(book.isSettled(self.song))
        XCTAssertFalse(book.isHeard(self.song))
        book.remember("z2qoihbzc3E", for: self.song, isChosen: false, isHeard: true)
        book.remember("z2qoihbzc3E", for: self.song, isChosen: false)
        XCTAssertTrue(book.isHeard(self.song))
        // Another upload has not been listened to because this one was.
        book.remember("GbsFCYEJGZ0", for: self.song, isChosen: false)
        XCTAssertFalse(book.isHeard(self.song))
    }

    /// Found before the code, the duets and the censored cuts were looked at: once more. What was heard then stays heard.
    func testTheRulesBeforeTheCodeAreLookedUpAgain() throws {
        let book = try self.book("{\"https://open.spotify.com/track/1r9xUipOqoNwggBpENDsvJ\": {\"video\": \"YAsgypxAYuM\", \"heard\": true, \"rules\": 2}, \"https://www.deezer.com/track/116348452\": {\"video\": \"YAsgypxAYuM\", \"heard\": true, \"rules\": 2}}")
        XCTAssertFalse(book.isSettled(self.song))
        XCTAssertTrue(book.isHeard(self.song))
        // Without a clip of its service it only passed for heard.
        let other = GGMusicTrack(url: "https://www.deezer.com/track/116348452", title: "Stayin' Alive", performer: "Bee Gees", duration: 285)
        XCTAssertFalse(book.isHeard(other))
        book.remember("YAsgypxAYuM", for: other, isChosen: false)
        XCTAssertFalse(book.isHeard(other))
        book.remember("YAsgypxAYuM", for: other, isChosen: false, isHeard: true)
        XCTAssertTrue(book.isHeard(other))
        XCTAssertTrue(book.isSettled(other))
    }

    /// A file that was listened to by older rules may be some seconds too long. It plays meanwhile.
    func testAFileIsLookedAtAgainByNewRules() throws {
        let book = try self.book("{\"https://open.spotify.com/track/1r9xUipOqoNwggBpENDsvJ\": {\"video\": \"YAsgypxAYuM\", \"heard\": true, \"rules\": 3, \"ears\": 3}}")
        XCTAssertTrue(book.isHeard(self.song))
        XCTAssertFalse(book.isFileSettled(self.song))
        book.rememberHeard(self.song)
        XCTAssertTrue(book.isFileSettled(self.song))
    }

    func testASongWithoutSoundIsRemembered() throws {
        let book = try self.book("{}")
        XCTAssertFalse(book.isMissing(self.song))
        book.remember(self.song, isMissing: true)
        XCTAssertTrue(book.isMissing(self.song))
        XCTAssertFalse(book.isSettled(self.song))
        book.remember("YAsgypxAYuM", for: self.song, isChosen: false, isHeard: true)
        XCTAssertFalse(book.isMissing(self.song))
    }

    func testAChoiceStays() throws {
        let book = try self.book("{\"https://open.spotify.com/track/1r9xUipOqoNwggBpENDsvJ\": {\"video\": \"UNSP4wK3Wzw\", \"chosen\": true}}")
        XCTAssertTrue(book.isSettled(self.song))
        XCTAssertTrue(book.isHeard(self.song))
        book.remember("z2qoihbzc3E", for: self.song, isChosen: false, isHeard: true)
        book.forget([self.song])
        XCTAssertEqual(book.completed(self.song).recordingURL.flatMap(GGMusicSongSearch.videoID(ofURL:)), "UNSP4wK3Wzw")
    }

    /// The file on the device is right, while nobody has looked for an upload of the song yet.
    func testAFileThatWasHeardNeedsNoUpload() throws {
        let book = try self.book()
        book.rememberHeard(self.song)
        XCTAssertTrue(book.isHeard(self.song))
        XCTAssertFalse(book.isSettled(self.song))
        XCTAssertNil(book.completed(self.song).recordingURL)
    }
}
