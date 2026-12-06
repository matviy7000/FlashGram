import CoreMedia
import Foundation
import XCTest
import UniversalMediaPlayer

/// Uses the app's FFmpeg bindings, demuxer, decoder and resampler (not AVFoundation/CLI).
final class SoftwareAudioSourceOfflineTests: XCTestCase {
    private struct Manifest: Decodable {
        struct Fixture: Decodable {
            let name: String
            let samples16k: Int
        }
        let sourceSampleRate: Int
        let sourceSamples: Int
        let fixtures: [Fixture]
    }

    private func resource(_ name: String) throws -> URL {
        let bundle = Bundle(for: SoftwareAudioSourceOfflineTests.self)
        return try XCTUnwrap(bundle.url(forResource: name, withExtension: nil)
            ?? bundle.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"), "Missing bundled fixture: \(name)")
    }

    private func manifest() throws -> Manifest {
        return try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: self.resource("offline-fixtures.json")))
    }

    private func pcm(_ source: SoftwareAudioSource, sampleRate: Int = 16000) throws -> Data {
        XCTAssertTrue(source.hasStream)
        var result = Data()
        // Hard bounds turn a repeated-output/never-EOF regression into a failure, not a hung test.
        for _ in 0 ..< 4096 {
            guard let frame = try source.readOfflineFrame() else {
                XCTAssertNil(try source.readOfflineFrame(), "EOF must remain terminal")
                return result
            }
            XCTAssertFalse(frame.isEmpty, "Resampler buffering must not escape as an empty frame")
            XCTAssertEqual(frame.count % 2, 0)
            result.append(frame)
            if result.count > sampleRate * 2 * 3 { throw TestFailure.unboundedOutput }
        }
        throw TestFailure.unboundedOutput
    }

    private enum TestFailure: Error { case unboundedOutput }

    private func samples(_ data: Data) -> [Double] {
        let bytes = Array(data)
        return stride(from: 0, to: bytes.count - 1, by: 2).map { index in
            Double(Int16(bitPattern: UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8))) / 32768.0
        }
    }

    // Independent source markers, matching the synthetic waveform specification, not codec output.
    private func signal(_ t: Double) -> Double {
        let phase: Double
        if t < 0.20 {
            phase = 433 * t + 300 * t * t
        } else if t < 0.89 {
            phase = 997 * (t - 0.20)
        } else {
            let u = t - 0.89
            phase = 1543 * u + 250 * u * u
        }
        let fade = max(0.0, min(1.0, min(t / 0.008, (1.237 - t) / 0.008)))
        return sin(2 * Double.pi * phase) * fade
    }

    private func markerCorrelation(_ samples: [Double], start: Double, end: Double, rate: Int) -> Double {
        let first = Int(start * Double(rate))
        let last = Int(end * Double(rate))
        // Allow <= 2 ms of codec/resampler rounding, never a missing 20 ms packet.
        let allowance = rate / 500
        guard first > allowance, last + allowance < samples.count else { return 0 }
        let reference = (first ..< last).map { self.signal(Double($0) / Double(rate)) }
        let referenceEnergy = reference.reduce(0.0) { $0 + $1 * $1 }
        var best = 0.0
        for offset in -allowance ... allowance {
            var cross = 0.0
            var energy = 0.0
            for (index, expected) in reference.enumerated() {
                let actual = samples[first + index + offset]
                cross += actual * expected
                energy += actual * actual
            }
            if energy > 0 { best = max(best, cross / sqrt(energy * referenceEnergy)) }
        }
        return best
    }

    func testWAVOpusAACAndRoundVideoPreserveStartLengthAndResamplerTailAt16k() throws {
        for fixture in try self.manifest().fixtures {
            let source = SoftwareAudioSource(path: try self.resource(fixture.name).path, outputSampleRate: 16000)
            let decoded = self.samples(try self.pcm(source))
            XCTAssertLessThanOrEqual(abs(decoded.count - fixture.samples16k), 32, "Wrong decoded length: \(fixture.name)")
            XCTAssertGreaterThan(self.markerCorrelation(decoded, start: 0.012, end: 0.18, rate: 16000), 0.94, "Missing/shifted start: \(fixture.name)")
            XCTAssertGreaterThan(self.markerCorrelation(decoded, start: 0.95, end: 1.22, rate: 16000), 0.94, "Missing/shifted tail: \(fixture.name)")
        }
    }

    func testStereoWAVDownmixAt48kPreservesEverySourceSample() throws {
        let manifest = try self.manifest()
        let source = SoftwareAudioSource(path: try self.resource("offline-stereo.wav").path, outputSampleRate: 48000)
        let decoded = self.samples(try self.pcm(source, sampleRate: 48000))
        XCTAssertEqual(decoded.count, manifest.sourceSamples)
        XCTAssertGreaterThan(self.markerCorrelation(decoded, start: 0.012, end: 0.18, rate: manifest.sourceSampleRate), 0.999)
        XCTAssertGreaterThan(self.markerCorrelation(decoded, start: 0.95, end: 1.22, rate: manifest.sourceSampleRate), 0.999)
    }

    func testFreshReadersRewindAfterProbeAndProduceIdenticalCompletePCM() throws {
        for fixture in try self.manifest().fixtures {
            let path = try self.resource(fixture.name).path
            let first = try self.pcm(SoftwareAudioSource(path: path, outputSampleRate: 16000))
            let second = try self.pcm(SoftwareAudioSource(path: path, outputSampleRate: 16000))
            XCTAssertEqual(first, second, fixture.name)
        }
    }

    private func assertCancelled(_ source: SoftwareAudioSource, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try source.readOfflineFrame(), file: file, line: line) { error in
            guard case SoftwareAudioSource.OfflineError.cancelled = error else {
                return XCTFail("Expected cancellation, got \(error)", file: file, line: line)
            }
        }
    }

    func testCancellationBeforeAndDuringInitializationIsNotReportedAsEOF() throws {
        let path = try self.resource("offline-voice.ogg").path
        let cancelled = SoftwareAudioSource(path: path, outputSampleRate: 16000, shouldCancel: { true })
        XCTAssertFalse(cancelled.hasStream)
        self.assertCancelled(cancelled)
        var checks = 0
        let probing = SoftwareAudioSource(path: path, outputSampleRate: 16000, shouldCancel: {
            checks += 1
            return checks >= 3
        })
        XCTAssertFalse(probing.hasStream)
        self.assertCancelled(probing)
    }

    func testCancellationInsideDecoderPumpAndAfterFirstFrameIsNotEOF() throws {
        let path = try self.resource("offline-round.mp4").path
        var armed = false
        var checks = 0
        let source = SoftwareAudioSource(path: path, outputSampleRate: 16000, shouldCancel: {
            if !armed { return false }
            checks += 1
            return checks >= 4
        })
        armed = true
        self.assertCancelled(source)
        XCTAssertGreaterThanOrEqual(checks, 4)
        var cancelled = false
        let afterFrame = SoftwareAudioSource(path: path, outputSampleRate: 16000, shouldCancel: { cancelled })
        XCTAssertFalse(try XCTUnwrap(afterFrame.readOfflineFrame()).isEmpty)
        cancelled = true
        self.assertCancelled(afterFrame)
    }

    func testCorruptEmptyMissingAndTruncatedContainersFailInsteadOfEndingSuccessfully() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("OfflineAudioTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let round = try Data(contentsOf: self.resource("offline-round.mp4"))
        for (name, data) in [("corrupt", Data(repeating: 0xFF, count: 4096)), ("empty", Data()), ("truncated.mp4", Data(round.prefix(24)))] {
            let path = directory.appendingPathComponent(name)
            try data.write(to: path)
            let source = SoftwareAudioSource(path: path.path, outputSampleRate: 16000)
            XCTAssertFalse(source.hasStream, name)
            XCTAssertThrowsError(try source.readOfflineFrame()) { error in
                guard case SoftwareAudioSource.OfflineError.decoding = error else { return XCTFail("Wrong failure: \(error)") }
            }
        }
        let missing = SoftwareAudioSource(path: directory.appendingPathComponent("missing").path, outputSampleRate: 16000)
        XCTAssertThrowsError(try missing.readOfflineFrame())
    }

    func testLegacyRawAndSampleBufferPlaybackEntryPointsStillDecodeAt48kMono() throws {
        for fixture in try self.manifest().fixtures {
            let path = try self.resource(fixture.name).path
            let raw = SoftwareAudioSource(path: path)
            XCTAssertTrue(raw.hasStream, fixture.name)
            XCTAssertThrowsError(try raw.readOfflineFrame(), "Playback must not use the strict pump")
            var firstRawFrame: Data?
            for _ in 0 ..< 128 {
                if let frame = raw.readFrame(), !frame.isEmpty { firstRawFrame = frame; break }
            }
            let data = try XCTUnwrap(firstRawFrame, fixture.name)
            XCTAssertFalse(data.isEmpty, fixture.name)
            XCTAssertEqual(data.count % 2, 0)
            let playback = SoftwareAudioSource(path: path)
            let buffer = try XCTUnwrap(playback.readSampleBuffer(), fixture.name)
            XCTAssertGreaterThan(CMSampleBufferGetNumSamples(buffer), 0, fixture.name)
            let format = try XCTUnwrap(CMSampleBufferGetFormatDescription(buffer))
            let description = try XCTUnwrap(CMAudioFormatDescriptionGetStreamBasicDescription(format))
            XCTAssertEqual(description.pointee.mSampleRate, 48000)
            XCTAssertEqual(description.pointee.mChannelsPerFrame, 1)
        }
    }
}
