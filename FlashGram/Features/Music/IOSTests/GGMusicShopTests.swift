import XCTest
@testable import GGMusic

/// Where a song that YouTube does not give can be bought.
final class GGMusicShopTests: XCTestCase {
    private func answer(_ title: String, _ artist: String, seconds: Int, price: Double) -> [String: Any] {
        return ["results": [["wrapperType": "collection", "collectionName": title],
                            ["kind": "song", "trackName": title, "artistName": artist, "trackTimeMillis": Double(seconds * 1000), "trackPrice": price, "currency": "USD",
                             "trackViewUrl": "https://music.apple.com/ua/album/a-song/6842258834?i=6842258835&uo=4"]]]
    }

    func testTheRightSongIsOffered() throws {
        let song = GGMusicTrack(url: "https://open.spotify.com/track/1r9xUipOqoNwggBpENDsvJ", title: "Fuck This World", performer: "Night Angel", duration: 202)
        let offer = try XCTUnwrap(GGMusicShop.offer(in: self.answer("Fuck This World", "Night Angel", seconds: 202, price: 0.99), for: song))
        XCTAssertEqual(offer.price, "0.99 USD")
        XCTAssertEqual(offer.url.absoluteString, "https://music.apple.com/ua/album/a-song/6842258834?i=6842258835&app=itunes")
        // Asterisks hide the title. The release is the right one then, and the length says which of its songs it is.
        let hidden = self.answer("F**k This World", "Night Angel", seconds: 202, price: 0.99)
        XCTAssertNil(GGMusicShop.offer(in: hidden, for: song))
        XCTAssertNotNil(GGMusicShop.offer(in: hidden, for: song, isRelease: true))
    }

    func testNothingElseIsOffered() {
        let song = GGMusicTrack(url: "https://open.spotify.com/track/1r9xUipOqoNwggBpENDsvJ", title: "Fuck This World", performer: "Night Angel", duration: 202)
        XCTAssertNil(GGMusicShop.offer(in: self.answer("Dance Monkey", "Tones And I", seconds: 209, price: 0.69), for: song))
        XCTAssertNil(GGMusicShop.offer(in: self.answer("Fuck This World", "Night Angel", seconds: 341, price: 0.99), for: song))
        // Only with the subscription, not as a file.
        XCTAssertNil(GGMusicShop.offer(in: self.answer("Fuck This World", "Night Angel", seconds: 202, price: -1), for: song))
        XCTAssertNil(GGMusicShop.offer(in: nil, for: song))
    }
}
