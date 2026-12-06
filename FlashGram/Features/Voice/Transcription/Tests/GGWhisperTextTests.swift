import Foundation
import XCTest

final class GGWhisperTextTests: XCTestCase {
    private func piece(_ text: String, start: Double = 0.25, end: Double = 0.75, probability: Float = 0.5) -> GGWhisperPiece {
        return GGWhisperPiece(bytes: Data(text.utf8), start: start, end: end, probability: probability)
    }

    func testSplitUTF8ScalarsTrimAndUTF16WordRanges() throws {
        let original = " \nПривіт 🌍 cafe\u{301}!\t "
        let pieces = original.utf8.map { GGWhisperPiece(bytes: Data([$0]), start: 0.25, end: 0.75, probability: 0.5) }
        let transcript = try XCTUnwrap(GGWhisperText.assemble(pieces, language: "uk"))
        XCTAssertEqual(transcript.text, "Привіт 🌍 cafe\u{301}!")
        XCTAssertEqual(transcript.localeIdentifier, "uk")
        let text = transcript.text as NSString
        for wordText in ["Привіт", "cafe\u{301}"] {
            let expected = text.range(of: wordText)
            let word = try XCTUnwrap(transcript.words.first(where: { $0.range == expected }))
            XCTAssertEqual(text.substring(with: word.range), wordText)
            XCTAssertEqual(word.start, 0.25)
            XCTAssertEqual(word.duration, 0.5)
        }
        XCTAssertEqual(transcript.confidence, 0.5)
    }

    func testRejectsInvalidUTF8BlankOutputAndInvalidLanguage() {
        XCTAssertNil(GGWhisperText.assemble([GGWhisperPiece(bytes: Data([0xc3]), start: 0, end: 1, probability: 1)], language: "en"))
        XCTAssertNil(GGWhisperText.assemble([self.piece(" \n\t")], language: "en"))
        XCTAssertNil(GGWhisperText.assemble([], language: "en"))
        for language in ["", "EN", "en_US", "en1", "українська", String(repeating: "a", count: 33)] {
            XCTAssertNil(GGWhisperText.assemble([self.piece("hello")], language: language))
        }
    }

    func testBoundsBytesAndTokenCount() {
        let maximum = GGWhisperPiece(bytes: Data(repeating: 97, count: 256 * 1024), start: 0, end: 1, probability: 1)
        XCTAssertNotNil(GGWhisperText.assemble([maximum], language: "en"))
        XCTAssertNil(GGWhisperText.assemble([maximum, self.piece("a")], language: "en"))
        let empty = self.piece("")
        XCTAssertNotNil(GGWhisperText.assemble([self.piece("hello")] + Array(repeating: empty, count: 32767), language: "en"))
        XCTAssertNil(GGWhisperText.assemble([self.piece("hello")] + Array(repeating: empty, count: 32768), language: "en"))
    }

    func testInvalidTimingsDoNotBecomeSeekRanges() throws {
        for (start, end) in [(Double.nan, 1.0), (0.0, Double.infinity), (-1.0, 0.0), (2.0, 1.0), (0.0, 300.01)] {
            let transcript = try XCTUnwrap(GGWhisperText.assemble([self.piece("hello", start: start, end: end)], language: "en"))
            XCTAssertEqual(transcript.text, "hello")
            XCTAssertTrue(transcript.words.isEmpty)
        }
        let transcript = try XCTUnwrap(GGWhisperText.assemble([self.piece("hello", start: 299.5, end: 300)], language: "en"))
        XCTAssertEqual(transcript.words.first?.duration, 0.5)
    }

    func testConfidenceIsFiniteAndBounded() throws {
        for (probability, expected) in [(Float.nan, Float(0)), (.infinity, 0), (-1, 0), (2, 1)] {
            let transcript = try XCTUnwrap(GGWhisperText.assemble([self.piece("hello", probability: probability)], language: "en"))
            XCTAssertEqual(transcript.confidence, expected)
        }
    }
}
