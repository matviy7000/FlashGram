import Foundation
import XCTest
import Postbox
import TelegramCore
import GGFeaturesShared
import GGVoiceTranscription

final class GGVoiceTranscriptCodecTests: XCTestCase {
    func testRealPostboxRoundTripPreservesOriginalLanguageAndUTF16Timings() throws {
        let text = "🌍 Привіт"
        let original = GGVoiceOriginalTranscript(text: text, localeIdentifier: "uk")
        let entry = try XCTUnwrap(CodableEntry(original))
        XCTAssertEqual(entry.get(GGVoiceOriginalTranscript.self), original)
        XCTAssertTrue(try XCTUnwrap(entry.get(GGVoiceOriginalTranscript.self)).isValid)

        let word = GGTranscriptionWord(location: 3, length: 6, start: 0.25, duration: 0.75)
        let words = GGTranscriptionWords(textLength: text.utf16.count, words: [word], originalText: text)
        let encoded = try XCTUnwrap(CodableEntry(words))
        XCTAssertEqual(encoded.get(GGTranscriptionWords.self), words)
        XCTAssertEqual(GGTranscriptionWords.decode(encoded.data, text: text), [word])
        XCTAssertNil(GGTranscriptionWords.decode(encoded.data, text: "🌍 hello!"))
    }

    func testLegacyCodecWithoutOriginalTextRemainsReadable() throws {
        struct LegacyWords: Codable {
            let textLength: Int
            let words: [GGTranscriptionWord]
        }
        let word = GGTranscriptionWord(location: 0, length: 5, start: 0, duration: 1)
        let encoded = try XCTUnwrap(CodableEntry(LegacyWords(textLength: 5, words: [word])))
        let decoded = try XCTUnwrap(encoded.get(GGTranscriptionWords.self))
        XCTAssertNil(decoded.originalText)
        XCTAssertEqual(GGTranscriptionWords.decode(encoded.data, text: "hello"), [word])
        XCTAssertNil(GGTranscriptionWords.decode(encoded.data, text: "hi"))
    }

    func testMalformedModelIsRejectedAfterRealCodecRoundTrip() throws {
        let word = GGTranscriptionWord(location: Int.max, length: Int.max, start: 0, duration: 1)
        let encoded = try XCTUnwrap(CodableEntry(GGTranscriptionWords(textLength: 5, words: [word], originalText: "hello")))
        XCTAssertNil(GGTranscriptionWords.decode(encoded.data, text: "hello"))
        XCTAssertNil(GGTranscriptionWords.decode(Data(repeating: 0, count: 4 * 1024 * 1024 + 1), text: "hello"))
    }

    func testCaptionMarkRequestIdentityAndLegacyCodec() throws {
        struct LegacyMark: Codable { let text: String }
        let legacy = try XCTUnwrap(CodableEntry(LegacyMark(text: "hello")))
        XCTAssertEqual(legacy.get(GGVoiceAutoCaptionMark.self), GGVoiceAutoCaptionMark(text: "hello"))
        let mark = GGVoiceAutoCaptionMark(text: "hello", requestId: UUID().uuidString)
        XCTAssertEqual(try XCTUnwrap(CodableEntry(mark)).get(GGVoiceAutoCaptionMark.self), mark)
        XCTAssertNotEqual(CodableEntry(mark), CodableEntry(GGVoiceAutoCaptionMark(text: "hello", requestId: UUID().uuidString)))
    }

    func testFailedRecognitionClearsLastOriginalAndTimingsThroughRealPostboxMerge() throws {
        let original = try XCTUnwrap(CodableEntry(GGVoiceOriginalTranscript(text: "Привіт", localeIdentifier: "uk")))
        let timings = try XCTUnwrap(CodableEntry(GGTranscriptionWords(textLength: 6, words: [], originalText: "Привіт")))
        let previous: [MessageAttribute] = [
            DerivedDataMessageAttribute(data: [GGVoiceDerivedDataKeys.originalTranscript: original, GGVoiceDerivedDataKeys.words: timings]),
            AudioTranscriptionMessageAttribute(id: 0, text: "Привіт", isPending: false, didRate: false, error: nil)
        ]
        var updated = GGVoiceTranscriptionAttributes.updated(previous, transcript: nil)
        telegramPostboxSeedConfiguration.mergeMessageAttributes(previous, &updated)
        let derived = try XCTUnwrap(updated.first(where: { $0 is DerivedDataMessageAttribute }) as? DerivedDataMessageAttribute)
        XCTAssertTrue(derived.data.isEmpty)
        XCTAssertEqual(updated.filter { $0 is DerivedDataMessageAttribute }.count, 1)
        let transcription = try XCTUnwrap(updated.first(where: { $0 is AudioTranscriptionMessageAttribute }) as? AudioTranscriptionMessageAttribute)
        XCTAssertEqual(transcription.text, "")
        XCTAssertNotNil(transcription.error)
    }

    func testFailedRecognitionPreservesCaptionMarkAndUnrelatedDerivedData() throws {
        let original = try XCTUnwrap(CodableEntry(GGVoiceOriginalTranscript(text: "Привіт", localeIdentifier: "uk")))
        let mark = try XCTUnwrap(CodableEntry(GGVoiceAutoCaptionMark(text: "hello", requestId: "job")))
        let other = try XCTUnwrap(CodableEntry("unrelated"))
        let retained = [GGVoiceDerivedDataKeys.autoCaption: mark, "other": other]
        var data = retained
        data[GGVoiceDerivedDataKeys.originalTranscript] = original
        let previous: [MessageAttribute] = [DerivedDataMessageAttribute(data: data)]
        var updated = GGVoiceTranscriptionAttributes.updated(previous, transcript: nil)
        telegramPostboxSeedConfiguration.mergeMessageAttributes(previous, &updated)
        XCTAssertEqual((updated.first(where: { $0 is DerivedDataMessageAttribute }) as? DerivedDataMessageAttribute)?.data, retained)
    }

    func testRemovingLastCaptionMarkSurvivesRealPostboxAttributeMerge() throws {
        let mark = try XCTUnwrap(CodableEntry(GGVoiceAutoCaptionMark(text: "hello", requestId: "job")))
        let previous: [MessageAttribute] = [DerivedDataMessageAttribute(data: [GGVoiceDerivedDataKeys.autoCaption: mark])]
        var updated = try XCTUnwrap(GGVoiceCaptionMarkAttributes.updated(previous, mark: mark, install: false))
        telegramPostboxSeedConfiguration.mergeMessageAttributes(previous, &updated)
        let derived = try XCTUnwrap(updated.first(where: { $0 is DerivedDataMessageAttribute }) as? DerivedDataMessageAttribute)
        XCTAssertTrue(derived.data.isEmpty)
        XCTAssertEqual(updated.filter { $0 is DerivedDataMessageAttribute }.count, 1)
        // Pin why an explicit empty attribute is required by the real storage merge.
        var omitted: [MessageAttribute] = []
        telegramPostboxSeedConfiguration.mergeMessageAttributes(previous, &omitted)
        XCTAssertEqual((omitted.first as? DerivedDataMessageAttribute)?.data[GGVoiceDerivedDataKeys.autoCaption], mark)
    }

    func testCaptionCleanupPreservesOriginalTimingsAndOtherDerivedData() throws {
        let mark = try XCTUnwrap(CodableEntry(GGVoiceAutoCaptionMark(text: "hello", requestId: "job")))
        let original = try XCTUnwrap(CodableEntry(GGVoiceOriginalTranscript(text: "Привіт", localeIdentifier: "uk")))
        let word = GGTranscriptionWord(location: 0, length: 6, start: 0, duration: 1)
        let timings = try XCTUnwrap(CodableEntry(GGTranscriptionWords(textLength: 6, words: [word], originalText: "Привіт")))
        let other = try XCTUnwrap(CodableEntry("unrelated"))
        let retained = [GGVoiceDerivedDataKeys.originalTranscript: original, GGVoiceDerivedDataKeys.words: timings, "other": other]
        var data = retained
        data[GGVoiceDerivedDataKeys.autoCaption] = mark
        let previous: [MessageAttribute] = [DerivedDataMessageAttribute(data: data), EditedMessageAttribute(date: 1, isHidden: true)]
        var updated = try XCTUnwrap(GGVoiceCaptionMarkAttributes.updated(previous, mark: mark, install: false))
        telegramPostboxSeedConfiguration.mergeMessageAttributes(previous, &updated)
        XCTAssertEqual((updated.first(where: { $0 is DerivedDataMessageAttribute }) as? DerivedDataMessageAttribute)?.data, retained)
        XCTAssertEqual((updated.first(where: { $0 is EditedMessageAttribute }) as? EditedMessageAttribute)?.isHidden, true)
        let otherJob = try XCTUnwrap(CodableEntry(GGVoiceAutoCaptionMark(text: "hello", requestId: "other-job")))
        XCTAssertNil(GGVoiceCaptionMarkAttributes.updated(previous, mark: otherJob, install: false))
        XCTAssertNil(GGVoiceCaptionMarkAttributes.updated(updated, mark: mark, install: false))
    }
}
