import Foundation

/// The pinned multilingual Whisper model downloaded after the user confirms.
public enum GGWhisperModelManifest {
    public static let fileName = "ggml-small-q5_1.bin"
    public static let expectedBytes: Int64 = 190_085_487
    public static let sha256 = "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb"
    public static let downloadURL = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-small-q5_1.bin")!
    public static let requiredFreeBytes = UInt64(expectedBytes) + 64 * 1024 * 1024
}
