import Foundation

/// A token may contain only part of a UTF-8 scalar. Never decode tokens individually.
struct GGWhisperPiece {
    let bytes: Data
    let start: Double
    let end: Double
    let probability: Float
}

enum GGWhisperText {
    static func assemble(_ pieces: [GGWhisperPiece], language: String) -> GGSpeechTranscript? {
        guard pieces.count <= 32768, !language.isEmpty, language.utf8.count <= 32,
            language.utf8.allSatisfy({ (97 ... 122).contains($0) || $0 == 45 }) else { return nil }
        var bytes = Data()
        for piece in pieces {
            guard piece.bytes.count <= 256 * 1024 - bytes.count else { return nil }
            bytes.append(piece.bytes)
        }
        guard let original = String(data: bytes, encoding: .utf8) else { return nil }
        let text = original.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let removedPrefix = original.prefix(while: { $0.isWhitespace }).utf16.count

        // UTF-8 byte boundaries -> enclosing scalar's UTF-16 boundaries (surrogate pairs included).
        var starts = [Int](repeating: 0, count: bytes.count + 1)
        var ends = starts
        var byteOffset = 0
        var utf16Offset = 0
        for scalar in original.unicodeScalars {
            let width = scalar.utf8.count
            let utf16Width = scalar.value > 0xffff ? 2 : 1
            for index in byteOffset ..< byteOffset + width {
                starts[index] = utf16Offset
                ends[index + 1] = utf16Offset + utf16Width
            }
            byteOffset += width
            utf16Offset += utf16Width
        }
        starts[bytes.count] = utf16Offset
        var spans: [(NSRange, GGWhisperPiece)] = []
        byteOffset = 0
        for piece in pieces {
            let end = byteOffset + piece.bytes.count
            if end > byteOffset {
                spans.append((NSRange(location: starts[byteOffset], length: ends[end] - starts[byteOffset]), piece))
            }
            byteOffset = end
        }

        var words: [GGTranscriptionWord] = []
        var firstSpan = 0
        (text as NSString).enumerateSubstrings(in: NSRange(location: 0, length: (text as NSString).length), options: .byWords) { _, range, _, _ in
            let originalStart = range.location + removedPrefix
            let originalEnd = originalStart + range.length
            while firstSpan < spans.count && NSMaxRange(spans[firstSpan].0) <= originalStart { firstSpan += 1 }
            var index = firstSpan
            var start: Double?
            var end: Double?
            while index < spans.count && spans[index].0.location < originalEnd {
                let piece = spans[index].1
                if piece.start.isFinite, piece.end.isFinite, piece.start >= 0, piece.end >= piece.start, piece.end <= 300 {
                    start = min(start ?? piece.start, piece.start)
                    end = max(end ?? piece.end, piece.end)
                }
                index += 1
            }
            if let start, let end {
                words.append(GGTranscriptionWord(location: range.location, length: range.length, start: start, duration: end - start))
            }
        }
        let probabilities = pieces.map { $0.probability.isFinite ? min(1, max(0, $0.probability)) : 0 }
        let confidence = probabilities.isEmpty ? 0 : probabilities.reduce(0, +) / Float(probabilities.count)
        return GGSpeechTranscript(text: text, words: words, confidence: confidence, localeIdentifier: language)
    }
}
