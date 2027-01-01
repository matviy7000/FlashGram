import XCTest
@testable import GGMusic

/// The sound of a song comes from a page in pieces, not always in their order and not always whole.
final class GGMusicPageSoundTests: XCTestCase {
    private func box(_ name: String, _ body: Data = Data()) -> Data {
        return withUnsafeBytes(of: UInt32(body.count + 8).bigEndian) { Data($0) } + Data(name.utf8) + body
    }

    private func fragment(_ start: UInt64, _ sound: String, isLong: Bool = true) -> Data {
        let time = isLong ? withUnsafeBytes(of: start.bigEndian) { Data($0) } : withUnsafeBytes(of: UInt32(start).bigEndian) { Data($0) }
        let moof = self.box("moof", self.box("mfhd", Data(count: 8)) + self.box("traf", self.box("tfhd", Data(count: 8)) + self.box("tfdt", Data([isLong ? 1 : 0, 0, 0, 0]) + time)))
        return moof + self.box("mdat", Data(sound.utf8))
    }

    private var head: Data { return self.box("ftyp", Data("dash".utf8)) + self.box("moov", Data(count: 20)) }

    func testPiecesAreJoinedInTheirOrder() {
        let a = self.fragment(0, "first"), b = self.fragment(100, "second"), c = self.fragment(200, "third", isLong: false)
        let whole = self.head + a + b + c
        XCTAssertEqual(GGMusicFragments.files(from: [whole]), [whole])
        // The player has jumped, and has asked for one of them twice.
        XCTAssertEqual(GGMusicFragments.files(from: [self.head + a, self.head + c, b + c]), [whole])
    }

    func testACutOffPieceIsLeftOut() {
        let a = self.fragment(0, "first"), b = self.fragment(100, "second")
        XCTAssertEqual(GGMusicFragments.files(from: [self.head + a + b.prefix(b.count - 3)]), [self.head + a])
        XCTAssertEqual(GGMusicFragments.files(from: [self.head + a + b.prefix(b.count - 3), b]), [self.head + a + b])
        // A slice of other data keeps its own numbers.
        let slice = (Data(count: 7) + self.head + a).dropFirst(7)
        XCTAssertEqual(GGMusicFragments.files(from: [slice]), [self.head + a])
    }

    /// An advertisement plays through the same player before the song.
    func testAnAdvertisementIsAFileOfItsOwn() {
        let other = self.box("ftyp", Data("dash".utf8)) + self.box("moov", Data(repeating: 1, count: 20))
        let ad = other + self.fragment(0, "buy") + self.fragment(100, "now"), song = self.head + self.fragment(0, "first") + self.fragment(100, "second") + self.fragment(200, "third")
        XCTAssertEqual(GGMusicFragments.files(from: [ad + song]), [song, ad])
        XCTAssertEqual(GGMusicFragments.files(from: [self.head + self.fragment(0, "first"), ad, self.head + self.fragment(100, "second") + self.fragment(200, "third")]), [song, ad])
    }

    func testAHoleIsNoticed() {
        let pieces = [0, 100, 200, 300, 600, 700].map { self.fragment($0, "sound") }
        XCTAssertEqual(GGMusicFragments.files(from: [pieces.reduce(self.head, +)]), [])
    }

    func testWhatHasNoBeginningIsNoSong() {
        let a = self.fragment(0, "first"), b = self.fragment(100, "second")
        XCTAssertEqual(GGMusicFragments.files(from: []), [])
        XCTAssertEqual(GGMusicFragments.files(from: [a + b]), [])
        XCTAssertEqual(GGMusicFragments.files(from: [self.head + b]), [])
        XCTAssertEqual(GGMusicFragments.files(from: [Data("<html></html>".utf8)]), [])
        // A size that would lead out of the data, or nowhere.
        XCTAssertEqual(GGMusicFragments.files(from: [Data([0xff, 0xff, 0xff, 0xff]) + Data("moov".utf8)]), [])
        XCTAssertEqual(GGMusicFragments.files(from: [Data([0, 0, 0, 1]) + Data("moov".utf8) + Data(repeating: 0xff, count: 8)]), [])
        XCTAssertEqual(GGMusicFragments.files(from: [Data(count: 64)]), [])
    }
}
