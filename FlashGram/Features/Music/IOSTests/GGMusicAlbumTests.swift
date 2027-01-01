import XCTest
@testable import GGMusic

/// The page of a song names the album that it was added from.
final class GGMusicAlbumTests: XCTestCase {
    private func album(_ description: String) -> String? {
        return GGMusicServiceLink.album(inPage: Data("<html><head><meta property=\"og:title\" content=\"x\"/><meta property=\"og:description\" content=\"\(description)\"/></head></html>".utf8))
    }

    func testTheAlbumIsRead() {
        XCTAssertEqual(self.album("Ray Charles · True Genius · Song · 2021"), "True Genius")
        XCTAssertEqual(self.album("Bee Gees · Staying Alive (Original Motion Picture Soundtrack) · Song · 1977"), "Staying Alive (Original Motion Picture Soundtrack)")
        XCTAssertEqual(self.album("AC/DC · &quot;Who Made Who&quot; &amp; More &#x27;86 · Song · 1986"), "\"Who Made Who\" & More '86")
        XCTAssertEqual(self.album("Somebody · One · Two · Song · 2001"), "One · Two")
    }

    func testOtherPagesHaveNone() {
        XCTAssertNil(self.album("Soldier Boy Rapture · Episode"))
        XCTAssertNil(self.album("Listen to Stayin' Alive on Spotify."))
        XCTAssertNil(GGMusicServiceLink.album(inPage: Data("<html></html>".utf8)))
        XCTAssertNil(GGMusicServiceLink.album(inPage: Data([0xff, 0xfe])))
    }
}
