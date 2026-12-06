import Foundation

/// Original-language recognition. Whisper timings/confidence are estimates, not exact alignment.
public struct GGSpeechTranscript {
    public let text: String
    public let words: [GGTranscriptionWord]
    public let confidence: Float
    public let localeIdentifier: String
}

public enum GGSpeechError: Error {
    case modelRequired
    case noSpeech
    case tooLong
    case failed
}

/// One recognized word: its place in the ORIGINAL text (UTF-16) and audio (seconds).
public struct GGTranscriptionWord: Codable, Equatable {
    public var location: Int
    public var length: Int
    public var start: Double
    public var duration: Double

    public init(location: Int, length: Int, start: Double, duration: Double) {
        self.location = location
        self.length = length
        self.start = start
        self.duration = duration
    }

    public var range: NSRange { return NSRange(location: self.location, length: self.length) }
}
