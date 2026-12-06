import Foundation

/// Device-local original, independent of translated captions and their display attributes.
public struct GGVoiceOriginalTranscript: Codable, Equatable {
    public let text: String
    public let localeIdentifier: String

    public init(text: String, localeIdentifier: String) {
        self.text = text
        self.localeIdentifier = localeIdentifier
    }

    public var isValid: Bool {
        return !self.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && self.text.utf8.count <= 256 * 1024
            && !self.localeIdentifier.isEmpty && self.localeIdentifier.utf8.count <= 32
            && self.localeIdentifier.utf8.allSatisfy { byte in
                (65 ... 90).contains(byte) || (97 ... 122).contains(byte) || byte == 45
            }
    }
}
