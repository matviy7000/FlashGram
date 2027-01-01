import Accelerate
import AVFoundation
import Foundation

/// What a recording sounds like, in 32 bits for every 23 milliseconds: in which of 32 bands the energy grows against the band
/// above it (Haitsma and Kalker, 2002). Two copies of one recording agree in most of the bits, whatever their quality or
/// master is. Another performance of the song, its live version or a cover agree by chance only, in half of them.
struct GGMusicFingerprint: Equatable {
    let words: [UInt32]

    static let rate = 11_025.0
    private static let window = 4_096
    private static let hop = 256
    private static let bands = 33

    var seconds: Double { return Double(self.words.count * Self.hop) / Self.rate }

    // MARK: - Comparing

    /// How much of a clip is in a song.
    struct Match: Equatable {
        /// The share of the clip's parts of three seconds that were found where the others say they should be.
        let share: Double
        /// Where the clip begins, in seconds of the song.
        let start: Double
        /// The share of the bits that differ there, a part that was not found counting as unrelated.
        let difference: Double

        enum Verdict { case same, near, other }

        /// Copies of one record differ in 4 to 10 bits of a hundred, whatever they were encoded with. Another master of it
        /// differs in 12 to 20, the song as a duet or sung in another language, or another take of it, in up to 40, and music
        /// that has nothing to do with it in 50. A clip may have a fade or a jingle of its own, so not all of it has to be found.
        var verdict: Verdict { return self.share < 0.2 ? .other : self.share >= 0.5 && self.difference <= 0.115 ? .same : .near }
    }

    private static let part = 128
    /// Unrelated music differs in half of the bits, and hardly ever in fewer than two fifths of so many.
    private static let limit = 0.36

    /// Nil when one of them is too short to tell anything.
    func find(_ clip: GGMusicFingerprint) -> Match? {
        let part = Self.part
        let parts = clip.words.count / part
        guard parts >= 3, self.words.count >= part * 3 else { return nil }
        var found: [(index: Int, start: Int, difference: Int)] = []
        self.words.withUnsafeBufferPointer { song in
            clip.words.withUnsafeBufferPointer { clip in
                for index in 0 ..< parts {
                    let own = clip.baseAddress! + index * part
                    // Silence has no sound to compare.
                    var changes = 0
                    for offset in 1 ..< part where own[offset] != own[offset - 1] { changes += 1 }
                    guard changes > part / 4 else { continue }
                    var best = Int(Double(part * 32) * Self.limit), start = -1
                    for position in 0 ... song.count - part {
                        var difference = 0, offset = 0
                        let other = song.baseAddress! + position
                        while offset < part {
                            for step in 0 ..< 16 { difference += (own[offset + step] ^ other[offset + step]).nonzeroBitCount }
                            offset += 16
                            // Half of it says enough about a place that is not the one.
                            if difference >= best { break }
                        }
                        if difference < best { (best, start) = (difference, position) }
                    }
                    if start >= 0 { found.append((index, start, best)) }
                }
            }
        }
        // The parts have to follow one another as they do in the clip. Two copies may run a little faster or slower.
        var agreeing = 0, origin = 0, differing = 0
        for anchor in found {
            let expected = anchor.start - anchor.index * part
            let agreed = found.filter { abs(($0.start - $0.index * part) - expected) <= 4 + abs($0.index - anchor.index) * part / 50 }
            if agreed.count > agreeing { (agreeing, origin, differing) = (agreed.count, expected, agreed.reduce(0) { $0 + $1.difference }) }
        }
        let bits = Double(part * 32)
        return Match(share: Double(agreeing) / Double(parts), start: Double(origin * Self.hop) / Self.rate,
                     difference: (Double(differing) / bits + Double(parts - agreeing) * 0.5) / Double(parts))
    }

    // MARK: - Listening

    init(words: [UInt32]) { self.words = words }

    /// Of one channel with `rate` samples a second.
    init(samples: [Float]) {
        let window = Self.window, hop = Self.hop, bands = Self.bands
        guard samples.count >= window + hop, let setup = vDSP_create_fftsetup(vDSP_Length(12), FFTRadix(kFFTRadix2)) else {
            self.words = []
            return
        }
        defer { vDSP_destroy_fftsetup(setup) }
        var hann = [Float](repeating: 0, count: window)
        vDSP_hann_window(&hann, vDSP_Length(window), Int32(vDSP_HANN_NORM))
        // The bands are as wide as the ear hears them, between 300 and 2000 Hz: every encoding keeps this part of the sound.
        let edges = (0 ... bands).map { band -> Int in
            Int((300.0 * pow(2_000.0 / 300.0, Double(band) / Double(bands)) * Double(window) / Self.rate).rounded())
        }
        let count = (samples.count - window) / hop + 1
        var words: [UInt32] = []
        words.reserveCapacity(count)
        var frame = [Float](repeating: 0, count: window), real = [Float](repeating: 0, count: window / 2), imaginary = real, power = real
        var previous = [Float](repeating: 0, count: bands - 1), current = previous
        samples.withUnsafeBufferPointer { samples in
            for index in 0 ..< count {
                vDSP_vmul(samples.baseAddress! + index * hop, 1, hann, 1, &frame, 1, vDSP_Length(window))
                real.withUnsafeMutableBufferPointer { real in
                    imaginary.withUnsafeMutableBufferPointer { imaginary in
                        var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                        frame.withUnsafeBufferPointer { frame in
                            frame.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: window / 2) {
                                vDSP_ctoz($0, 2, &split, 1, vDSP_Length(window / 2))
                            }
                        }
                        vDSP_fft_zrip(setup, &split, 1, vDSP_Length(12), FFTDirection(FFT_FORWARD))
                        vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(window / 2))
                    }
                }
                var energy: Float = 0, below: Float = 0
                for band in 0 ..< bands {
                    vDSP_sve(Array(power[edges[band] ..< max(edges[band] + 1, edges[band + 1])]), 1, &energy, vDSP_Length(max(1, edges[band + 1] - edges[band])))
                    if band > 0 { current[band - 1] = below - energy }
                    below = energy
                }
                if index > 0 {
                    var word: UInt32 = 0
                    for bit in 0 ..< bands - 1 where current[bit] > previous[bit] { word |= 1 << UInt32(bit) }
                    words.append(word)
                }
                swap(&previous, &current)
            }
        }
        self.words = words
    }

    /// Of an audio file. Takes a fraction of a second for a song, so not on the main thread.
    init?(file: URL) {
        let asset = AVURLAsset(url: file, options: [AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)])
        guard let track = asset.tracks(withMediaType: .audio).first, let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Self.rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        // Nobody needs more than a quarter of an hour to know a song.
        let limit = Int(Self.rate * 900)
        var samples: [Float] = []
        while samples.count < limit, let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
            let start = samples.count
            samples.append(contentsOf: repeatElement(0, count: length))
            let status = samples.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length * MemoryLayout<Float>.size, destination: $0.baseAddress! + start * MemoryLayout<Float>.size)
            }
            guard status == kCMBlockBufferNoErr else { return nil }
        }
        if reader.status == .reading { reader.cancelReading() } else if reader.status == .failed { return nil }
        self.init(samples: samples)
        if self.words.isEmpty { return nil }
    }
}
