import XCTest
@testable import GGMusic

/// Only the file of the song itself is taken from the page that plays it.
final class GGMusicPageSoundTests: XCTestCase {
    private func state(length: String? = "164", duration: Double = 164.6, isAd: Bool = false, source: String? = "https://rr1---sn-abc.googlevideo.com/videoplayback?id=1") throws -> GGMusicPageSound.State {
        var values: [String: Any] = ["videoID": "iLnOh70MTKw", "status": "OK", "isSignedIn": true, "isAd": isAd, "duration": duration]
        values["length"] = length
        values["source"] = source
        return try JSONDecoder().decode(GGMusicPageSound.State.self, from: JSONSerialization.data(withJSONObject: values))
    }

    func testTheSongIsTaken() throws {
        XCTAssertEqual(try self.state().address?.host, "rr1---sn-abc.googlevideo.com")
    }

    func testAnAdvertisementIsNotTheSong() throws {
        XCTAssertNil(try self.state(isAd: true).address)
        // The page can be late to say that it is one.
        XCTAssertNil(try self.state(duration: 20).address)
        XCTAssertNil(try self.state(duration: 0).address)
        XCTAssertNil(try self.state(length: nil).address)
    }

    func testOnlyFilesOfYouTubeAreLoaded() throws {
        for source in [nil, "", "blob:https://music.youtube.com/3806bbde", "http://rr1.googlevideo.com/videoplayback", "https://googlevideo.com.example.com/videoplayback",
                       "https://examplegooglevideo.com/videoplayback", "https://rr1.googlevideo.com/other"] {
            XCTAssertNil(try self.state(source: source).address, source ?? "nothing")
        }
    }
}
