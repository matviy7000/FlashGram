import Foundation

struct GGMusicRecordingMatch: Comparable {
    let sameISRC: Bool
    let durationDifference: Double

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.sameISRC != rhs.sameISRC { return lhs.sameISRC }
        return lhs.durationDifference < rhs.durationDifference
    }

    static func normalizeISRC(_ text: String?) -> String? {
        guard let text else { return nil }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "-", with: "").uppercased()
        let bytes = Array(value.utf8)
        func letter(_ byte: UInt8) -> Bool { return (65 ... 90).contains(byte) }
        func digit(_ byte: UInt8) -> Bool { return (48 ... 57).contains(byte) }
        guard bytes.count == 12, bytes.prefix(2).allSatisfy(letter),
              bytes[2 ..< 5].allSatisfy({ letter($0) || digit($0) }),
              bytes.suffix(7).allSatisfy(digit) else { return nil }
        return value
    }

    static func durationTolerance(_ duration: Double) -> Double {
        return min(3.0, max(1.0, duration * 0.1))
    }

    static func score(reference: GGMusicTrack, recording: GGMusicTrack.Recording?, duration: Double,
                      isrc: String? = nil) -> Self? {
        guard reference.duration > 0, duration.isFinite, duration > 0, duration <= 604_800 else { return nil }
        let difference = abs(Double(reference.duration) - duration)
        if let sourceCode = reference.isrc, let candidateCode = self.normalizeISRC(isrc) {
            guard sourceCode == candidateCode, difference <= 8 else { return nil }
            return Self(sameISRC: true, durationDifference: difference)
        }
        guard let recording, recording == reference.recording,
              difference <= self.durationTolerance(Double(reference.duration)) else { return nil }
        return Self(sameISRC: false, durationDifference: difference)
    }

    /// Two different entries within the duration metadata's rounding error need
    /// either the recording identifier or a manual choice.
    static func best<Value, Key: Equatable>(_ candidates: [(value: Value, key: Key, score: Self)]) -> Value? {
        guard let best = candidates.min(by: { $0.score < $1.score }) else { return nil }
        if !best.score.sameISRC, candidates.contains(where: {
            $0.key != best.key && $0.score.durationDifference - best.score.durationDifference < 1
        }) {
            return nil
        }
        return best.value
    }
}
