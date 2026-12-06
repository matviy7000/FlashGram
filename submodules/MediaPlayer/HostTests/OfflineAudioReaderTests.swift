import Foundation
import XCTest

final class OfflineAudioReaderTests: XCTestCase {
    private final class Fixture {
        var outputs: [OfflineAudioReader.Output]
        var inputs: [OfflineAudioReader.Input]
        var tails: [Data?]
        var cancelled = false
        var trace: [String] = []
        var onReceive: (() -> Void)?
        var onSend: (() -> Void)?
        var onDrain: (() -> Void)?

        init(outputs: [OfflineAudioReader.Output], inputs: [OfflineAudioReader.Input] = [], tails: [Data?] = [Data()]) {
            self.outputs = outputs
            self.inputs = inputs
            self.tails = tails
        }

        func reader() -> OfflineAudioReader {
            return OfflineAudioReader(receive: {
                self.trace.append("receive")
                self.onReceive?()
                guard !self.outputs.isEmpty else { XCTFail("unexpected receive"); return .failed }
                return self.outputs.removeFirst()
            }, readAndSend: {
                self.trace.append("send")
                self.onSend?()
                guard !self.inputs.isEmpty else { XCTFail("unexpected input"); return .failed }
                return self.inputs.removeFirst()
            }, drainResampler: {
                self.trace.append("drain")
                self.onDrain?()
                guard !self.tails.isEmpty else { XCTFail("unexpected drain"); return nil }
                return self.tails.removeFirst()
            }, isCancelled: { self.cancelled })
        }
    }

    private func assertDecodingError(_ reader: OfflineAudioReader, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try reader.read(), file: file, line: line) { error in
            guard case OfflineAudioReader.Failure.decoding = error else {
                XCTFail("wrong error: \(error)", file: file, line: line)
                return
            }
        }
    }

    func testDelayedCodecOutputAndResamplerTailAreNotEOF() throws {
        let first = Data([1, 2])
        let delayed = Data([3, 4])
        let tail = Data([5, 6])
        let fixture = Fixture(outputs: [.again, .frame(Data()), .again, .frame(first), .frame(delayed), .ended], inputs: [.sent, .ended], tails: [tail, Data()])
        let reader = fixture.reader()
        XCTAssertEqual(try reader.read(), first)
        XCTAssertEqual(try reader.read(), delayed)
        XCTAssertEqual(try reader.read(), tail)
        XCTAssertNil(try reader.read())
        let trace = fixture.trace
        XCTAssertNil(try reader.read())
        XCTAssertEqual(fixture.trace, trace) // EOF is terminal: do not feed or drain again.
        XCTAssertEqual(trace, ["receive", "send", "receive", "receive", "send", "receive", "receive", "receive", "drain", "drain"])
    }

    func testAllAvailableFramesAreReceivedBeforeNextPacket() throws {
        let fixture = Fixture(outputs: [.again, .frame(Data([1, 2])), .frame(Data([3, 4])), .again, .ended], inputs: [.sent, .ended])
        let reader = fixture.reader()
        XCTAssertNotNil(try reader.read())
        XCTAssertNotNil(try reader.read())
        XCTAssertEqual(fixture.trace, ["receive", "send", "receive", "receive"])
        XCTAssertNil(try reader.read())
    }

    func testRoundVideoPacketsAreSkippedWithoutReceivingBetweenThem() throws {
        let fixture = Fixture(outputs: [.again, .ended], inputs: [.skipped, .skipped, .ended])
        XCTAssertNil(try fixture.reader().read())
        XCTAssertEqual(fixture.trace, ["receive", "send", "send", "send", "receive", "drain"])
    }

    func testDemuxOrSendFailureDoesNotBecomeEOF() {
        let fixture = Fixture(outputs: [.again], inputs: [.failed])
        let reader = fixture.reader()
        self.assertDecodingError(reader)
        self.assertDecodingError(reader)
        XCTAssertEqual(fixture.trace, ["receive", "send"])
    }

    func testDecoderFailureDoesNotBecomeEOF() {
        let fixture = Fixture(outputs: [.failed])
        self.assertDecodingError(fixture.reader())
        XCTAssertEqual(fixture.trace, ["receive"])
    }

    func testDecoderEOFWithoutAcceptedEndPacketIsAnError() {
        let fixture = Fixture(outputs: [.ended])
        self.assertDecodingError(fixture.reader())
        XCTAssertEqual(fixture.trace, ["receive"])
    }

    func testDecoderEAGAINAfterAcceptedEndPacketIsAnError() {
        let fixture = Fixture(outputs: [.again, .again], inputs: [.ended])
        self.assertDecodingError(fixture.reader())
        XCTAssertEqual(fixture.trace, ["receive", "send", "receive"])
    }

    func testResamplerErrorDoesNotBecomeEOF() {
        let fixture = Fixture(outputs: [.again, .ended], inputs: [.ended], tails: [nil])
        self.assertDecodingError(fixture.reader())
    }

    func testCancellationBeforeReadDoesNotTouchDecoder() {
        let fixture = Fixture(outputs: [])
        fixture.cancelled = true
        XCTAssertThrowsError(try fixture.reader().read()) { error in
            guard case OfflineAudioReader.Failure.cancelled = error else { return XCTFail("wrong error") }
        }
        XCTAssertTrue(fixture.trace.isEmpty)
    }

    func testCancellationDuringReceiveSendOrDrainRejectsTheirOutput() {
        let fixtures = [
            Fixture(outputs: [.frame(Data([1, 2]))]),
            Fixture(outputs: [.again], inputs: [.sent]),
            Fixture(outputs: [.again, .ended], inputs: [.ended], tails: [Data([1, 2])])
        ]
        fixtures[0].onReceive = { fixtures[0].cancelled = true }
        fixtures[1].onSend = { fixtures[1].cancelled = true }
        fixtures[2].onDrain = { fixtures[2].cancelled = true }
        defer {
            for fixture in fixtures { fixture.onReceive = nil; fixture.onSend = nil; fixture.onDrain = nil }
        }
        for fixture in fixtures {
            XCTAssertThrowsError(try fixture.reader().read()) { error in
                guard case OfflineAudioReader.Failure.cancelled = error else { return XCTFail("wrong error") }
            }
        }
    }
}
