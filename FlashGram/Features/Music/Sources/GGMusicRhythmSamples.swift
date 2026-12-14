import Foundation
import AudioFeatureExtraction

struct GGMusicRhythmSamples {
    private static let maximumFrames = 512
    private static let referenceDB = 20 * log10(Double(AudioFeatureExtractor.frameLength))
    private static let bassWeights: [CGFloat] = [0.88, 0.64, 0.78, 0.42, 0.53, 0.27, 0.12]
    private static let onsetWeights: [CGFloat] = [0.12, 0.22, 0.10, 0.28, 0.14, 0.31, 0.20]
    static let barCount = bassWeights.count

    private var frames: [AudioFeatureFrame] = []

    mutating func append(_ batch: [AudioFeatureFrame]) {
        guard let first = batch.first else { return }
        if let latest = self.frames.last, first.time <= latest.time || first.time - latest.time > 0.25 {
            self.reset()
        }
        self.frames.append(contentsOf: batch.suffix(Self.maximumFrames))
        if self.frames.count > Self.maximumFrames {
            self.frames.removeFirst(self.frames.count - Self.maximumFrames)
        }
    }

    mutating func reset() {
        self.frames.removeAll(keepingCapacity: true)
    }

    func sample(at position: Double) -> AudioFeatureFrame? {
        guard let first = self.frames.first, let last = self.frames.last,
              position >= first.time - 0.06, position <= last.time + 0.12 else { return nil }
        var lower = 0
        var upper = self.frames.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if self.frames[middle].time <= position {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return self.frames[max(0, lower - 1)]
    }

    static func level(for index: Int, frame: AudioFeatureFrame?) -> CGFloat {
        guard let frame, frame.bassDB.isFinite, frame.levelDB.isFinite, frame.flux.isFinite else { return 0 }
        // The extractor reports power from an unnormalized FFT. Use its window size as the reference.
        let bass = CGFloat(min(1, pow(10, (Double(frame.bassDB) - self.referenceDB) / 40)))
        let overall = CGFloat(min(1, pow(10, (Double(frame.levelDB) - self.referenceDB) / 40)))
        let bassMix = self.bassWeights[index]
        let flux = CGFloat(max(0, frame.flux))
        let onset = flux / (flux + 12)
        return min(1, 1.15 * (bassMix * bass + (1 - bassMix) * overall) + self.onsetWeights[index] * onset * sqrt(overall))
    }
}
