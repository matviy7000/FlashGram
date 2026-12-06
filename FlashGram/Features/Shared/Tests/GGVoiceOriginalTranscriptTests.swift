import Foundation
import XCTest

final class GGVoiceOriginalTranscriptTests: XCTestCase {
    func testMultilingualOriginalAndLegacyLocaleAreValid() {
        for language in ["uk", "zh", "en-US"] {
            XCTAssertTrue(GGVoiceOriginalTranscript(text: "Привіт 世界 🌍", localeIdentifier: language).isValid)
        }
    }

    func testRejectsEmptyOversizedOrMalformedOriginal() {
        for text in ["", " \n\t", String(repeating: "a", count: 256 * 1024 + 1)] {
            XCTAssertFalse(GGVoiceOriginalTranscript(text: text, localeIdentifier: "uk").isValid)
        }
        for language in ["", "en_US", "en1", "uk\n", String(repeating: "a", count: 33)] {
            XCTAssertFalse(GGVoiceOriginalTranscript(text: "Привіт", localeIdentifier: language).isValid)
        }
        XCTAssertTrue(GGVoiceOriginalTranscript(text: String(repeating: "a", count: 256 * 1024), localeIdentifier: "uk").isValid)
    }
}
