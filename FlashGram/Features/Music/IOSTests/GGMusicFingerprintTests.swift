import AVFoundation
import XCTest
@testable import GGMusic

/// Recordings are told apart by their sound. The music here is made up: notes that change four times a second.
final class GGMusicFingerprintTests: XCTestCase {
    private struct Chance: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            self.state = self.state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return self.state ^ (self.state >> 33)
        }
    }

    /// `melody` is the song, `performance` how it is played: by other instruments, in another time, tuning and accompaniment.
    private func music(melody: UInt64, performance: UInt64 = 0, seconds: Double) -> [Float] {
        let rate = GGMusicFingerprint.rate, isOther = performance != 0
        var notes = Chance(state: melody), manner = Chance(state: performance &+ 99)
        var samples = [Float](repeating: 0, count: Int(seconds * rate))
        var start = 0.0
        while start < seconds {
            let length = isOther ? Double.random(in: 0.19 ... 0.34, using: &manner) : 0.25
            let from = Int(start * rate), to = min(samples.count, Int((start + length) * rate))
            for voice in 0 ..< 3 {
                let note = Int.random(in: 0 ..< 36, using: &notes), other = Int.random(in: 0 ..< 36, using: &manner)
                let pitch = isOther && voice > 0 ? Double(other) : Double(note) + (isOther ? 0.4 : 0.0)
                for order in 1 ... 3 {
                    let step = 2 * .pi * 220.0 * pow(2.0, pitch / 12.0) * Double(order) / rate
                    let strength = (isOther ? Double.random(in: 0.1 ... 1.0, using: &manner) : 0.5) / Double(order) * 0.1
                    // A turning vector instead of a sine for every sample.
                    let turn = (x: cos(step), y: sin(step))
                    var point = (x: 1.0, y: 0.0)
                    for index in from ..< max(from, to) {
                        samples[index] += Float(point.y * strength)
                        point = (point.x * turn.x - point.y * turn.y, point.x * turn.y + point.y * turn.x)
                    }
                }
            }
            start += length
        }
        return samples
    }

    private func print(_ samples: [Float]) -> GGMusicFingerprint { return GGMusicFingerprint(samples: samples) }

    func testClipIsFoundInItsRecording() throws {
        let song = self.music(melody: 5, seconds: 100), rate = GGMusicFingerprint.rate
        var noise = Chance(state: 3)
        // Quieter, with noise, and a little duller, as another quality of it is.
        var previous: Float = 0
        let clip = song[Int(41.3 * rate) ..< Int(71.3 * rate)].map { sample -> Float in
            previous = previous * 0.35 + sample * 0.65
            return previous * 0.4 + Float.random(in: -0.004 ... 0.004, using: &noise)
        }
        let match = try XCTUnwrap(self.print(song).find(self.print(clip)))
        XCTAssertEqual(match.verdict, .same)
        XCTAssertEqual(match.start, 41.3, accuracy: 0.2)
        XCTAssertLessThan(match.difference, 0.1)
    }

    func testAnotherPerformanceIsAnotherRecording() throws {
        let clip = Array(self.music(melody: 5, seconds: 60)[..<Int(30 * GGMusicFingerprint.rate)])
        XCTAssertEqual(try XCTUnwrap(self.print(self.music(melody: 5, performance: 8, seconds: 100)).find(self.print(clip))).verdict, .other)
        XCTAssertEqual(try XCTUnwrap(self.print(self.music(melody: 6, seconds: 100)).find(self.print(clip))).verdict, .other)
    }

    /// A radio edit has a part of the clip only. It is the song, but a whole copy of it is nearer.
    func testHalfOfTheClipIsNear() throws {
        let song = self.music(melody: 5, seconds: 60), rate = GGMusicFingerprint.rate
        let clip = Array(song[Int(20 * rate) ..< Int(40 * rate)]) + self.music(melody: 9, seconds: 10)
        let match = try XCTUnwrap(self.print(song).find(self.print(clip)))
        XCTAssertEqual(match.verdict, .near)
        XCTAssertGreaterThan(match.difference, 0.115)
        XCTAssertLessThan(match.difference, 0.3)
    }

    /// The same music with another voice over it: a duet, or the song in another language.
    func testAnotherVoiceIsNotThisCopy() throws {
        let rate = GGMusicFingerprint.rate, music = self.music(melody: 5, seconds: 60)
        func sung(_ voice: UInt64) -> [Float] { return zip(music, self.music(melody: voice, seconds: 60)).map { $0 + $1 * 0.8 } }
        let clip = self.print(Array(sung(21)[Int(10 * rate) ..< Int(40 * rate)]))
        let own = try XCTUnwrap(self.print(sung(21)).find(clip)), other = try XCTUnwrap(self.print(sung(22)).find(clip))
        XCTAssertEqual(own.verdict, .same)
        XCTAssertNotEqual(other.verdict, .same)
        XCTAssertLessThan(own.difference, other.difference)
    }

    func testTooLittleSaysNothing() {
        XCTAssertNil(self.print(self.music(melody: 5, seconds: 30)).find(self.print(self.music(melody: 5, seconds: 4))))
        XCTAssertNil(GGMusicFingerprint(samples: []).find(GGMusicFingerprint(samples: [])))
        // Silence is in every recording.
        let silence = self.print([Float](repeating: 0, count: Int(30 * GGMusicFingerprint.rate)))
        XCTAssertNotEqual(self.print(self.music(melody: 5, seconds: 60)).find(silence)?.verdict, .same)
    }

    /// Downloads lie under a name that the system does not take for a sound.
    func testDownloadIsReadWhateverItsName() throws {
        let rate = GGMusicFingerprint.rate, song = self.music(melody: 5, seconds: 50), times = Int((44_100 / rate).rounded())
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sound = folder.appendingPathComponent("song.m4a"), download = folder.appendingPathComponent("song.audio")
        try {
            let file = try AVAudioFile(forWriting: sound, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1])
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(song.count * times)))
            buffer.frameLength = buffer.frameCapacity
            let samples = try XCTUnwrap(buffer.floatChannelData)[0]
            for index in 0 ..< song.count * times { samples[index] = song[index / times] * 0.5 }
            try file.write(from: buffer)
        }()
        try FileManager.default.moveItem(at: sound, to: download)
        XCTAssertNil(GGMusicFingerprint(file: download))
        let clip = self.print(Array(song[Int(10 * rate) ..< Int(40 * rate)]))
        XCTAssertEqual(try XCTUnwrap(GGMusicEar.fingerprint(ofDownload: download)?.find(clip)).verdict, .same)
        let other = self.print(self.music(melody: 6, seconds: 30))
        XCTAssertEqual(try XCTUnwrap(GGMusicEar.fingerprint(ofDownload: download)?.find(other)).verdict, .other)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["song.audio"])
    }
}
