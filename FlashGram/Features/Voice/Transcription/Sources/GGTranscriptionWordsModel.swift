import Foundation

/// Estimated UTF-16 word ranges, bound to their original text. Nil originalText is legacy-only.
/// The model is Foundation-only so validation is exercised without a database or Whisper model.
public struct GGTranscriptionWords: Codable, Equatable {
    public var textLength: Int
    public var originalText: String?
    public var words: [GGTranscriptionWord]

    public init(textLength: Int, words: [GGTranscriptionWord], originalText: String? = nil) {
        self.textLength = textLength
        self.originalText = originalText
        self.words = words
    }

    public func validatedWords(for text: String) -> [GGTranscriptionWord]? {
        guard text.utf8.count <= 256 * 1024, self.textLength == text.utf16.count,
            self.originalText.map({ $0.utf8.elementsEqual(text.utf8) }) ?? true,
            !self.words.isEmpty, self.words.count <= 32768 else { return nil }
        let codeUnits = Array(text.utf16)
        func isScalarBoundary(_ offset: Int) -> Bool {
            return offset == codeUnits.count || !((0xdc00 ... 0xdfff).contains(codeUnits[offset]))
        }
        var end = 0
        for word in self.words {
            guard word.location >= end, word.length > 0, word.location <= self.textLength,
                word.length <= self.textLength - word.location else { return nil }
            let nextEnd = word.location + word.length
            // Some Foundation versions accept String.Index values inside a surrogate pair.
            guard isScalarBoundary(word.location), isScalarBoundary(nextEnd), Range(word.range, in: text) != nil,
                word.start.isFinite, word.duration.isFinite, word.start >= 0, word.duration >= 0,
                word.start + word.duration <= 300 else { return nil }
            end = nextEnd
        }
        return self.words
    }
}
