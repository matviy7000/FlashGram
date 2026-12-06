import Foundation
import XCTest

final class GGTranscriptionWordsModelTests: XCTestCase {
    private let word = GGTranscriptionWord(location: 0, length: 5, start: 0.25, duration: 0.5)

    func testNewWordsBindToOriginalNotJustLength() {
        let model = GGTranscriptionWords(textLength: 5, words: [self.word], originalText: "hello")
        XCTAssertEqual(model.validatedWords(for: "hello"), [self.word])
        XCTAssertNil(model.validatedWords(for: "world"))
        XCTAssertNil(model.validatedWords(for: "hello!"))
    }

    func testLegacyLengthOnlyModelRemainsReadable() {
        let model = GGTranscriptionWords(textLength: 5, words: [self.word])
        XCTAssertEqual(model.validatedWords(for: "hello"), [self.word])
        XCTAssertEqual(model.validatedWords(for: "world"), [self.word])
        XCTAssertNil(model.validatedWords(for: "hi"))
    }

    func testExactBindingDoesNotTreatCanonicalEquivalenceAsIdenticalBytes() {
        let original = "a\u{301}\u{323}"
        let reordered = "a\u{323}\u{301}"
        XCTAssertEqual(original, reordered) // Swift's ordinary comparison normalizes Unicode.
        XCTAssertEqual(original.utf16.count, reordered.utf16.count)
        let word = GGTranscriptionWord(location: 0, length: original.utf16.count, start: 0, duration: 1)
        let model = GGTranscriptionWords(textLength: original.utf16.count, words: [word], originalText: original)
        XCTAssertNotNil(model.validatedWords(for: original))
        XCTAssertNil(model.validatedWords(for: reordered))
    }

    func testRejectsOverflowOutOfBoundsOverlapsAndSurrogateSplits() {
        for word in [
            GGTranscriptionWord(location: -1, length: 1, start: 0, duration: 1),
            GGTranscriptionWord(location: 0, length: 0, start: 0, duration: 1),
            GGTranscriptionWord(location: 4, length: 2, start: 0, duration: 1),
            GGTranscriptionWord(location: Int.max, length: Int.max, start: 0, duration: 1),
        ] {
            XCTAssertNil(GGTranscriptionWords(textLength: 5, words: [word]).validatedWords(for: "hello"))
        }
        XCTAssertNil(GGTranscriptionWords(textLength: 5, words: [self.word, self.word]).validatedWords(for: "hello"))
        for offset in 0 ... 1 {
            let split = GGTranscriptionWord(location: offset, length: 1, start: 0, duration: 1)
            XCTAssertNil(GGTranscriptionWords(textLength: 2, words: [split]).validatedWords(for: "🌍"))
        }
        let whole = GGTranscriptionWord(location: 0, length: 2, start: 0, duration: 1)
        XCTAssertNotNil(GGTranscriptionWords(textLength: 2, words: [whole]).validatedWords(for: "🌍"))
    }

    func testRejectsNonfiniteNegativeAndBeyondMediaTimings() {
        for (start, duration) in [(Double.nan, 1.0), (0.0, Double.infinity), (-0.1, 1.0), (0.0, -0.1), (299.0, 2.0)] {
            let word = GGTranscriptionWord(location: 0, length: 5, start: start, duration: duration)
            XCTAssertNil(GGTranscriptionWords(textLength: 5, words: [word]).validatedWords(for: "hello"))
        }
        XCTAssertNil(GGTranscriptionWords(textLength: 5, words: []).validatedWords(for: "hello"))
        XCTAssertNil(GGTranscriptionWords(textLength: 5, words: Array(repeating: self.word, count: 32769)).validatedWords(for: "hello"))
    }
}
