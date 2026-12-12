import Foundation
import SwiftSignalKit
import UniversalMediaPlayer
import GGWhisperBridge

/// Local multilingual Whisper. A serial worker keeps at most one model context in memory.
/// Disposing a request sets the bridge's atomic abort flag immediately, not behind inference.
enum GGSpeechRecognition {
    static let maximumSamples = 16000 * 300
    private static let queue = DispatchQueue(label: "org.ghostgram.whisper", qos: .userInitiated)

    static func recognize(path: String, modelPath: String) -> Signal<GGSpeechTranscript, GGSpeechError> {
        return Signal { subscriber in
            let cancellation = GGWhisperCancellation()
            let timeout = DispatchWorkItem { cancellation.cancel() }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15.0 * 60.0, execute: timeout)
            self.queue.async {
                defer { timeout.cancel() }
                guard !cancellation.isCancelled() else { subscriber.putError(.failed); return }
                autoreleasepool {
                    do {
                        let pcm = try self.decode(path: path, cancellation: cancellation)
                        guard !cancellation.isCancelled(),
                            let result = GGWhisperRun(modelPath, pcm, cancellation),
                            let transcript = GGWhisperText.assemble(result.tokens.map {
                                GGWhisperPiece(bytes: $0.bytes, start: $0.start, end: $0.end, probability: $0.probability)
                            }, language: result.language) else {
                            subscriber.putError(.failed)
                            return
                        }
                        guard !cancellation.isCancelled() else { subscriber.putError(.failed); return }
                        subscriber.putNext(transcript)
                        subscriber.putCompletion()
                    } catch let error as GGSpeechError {
                        subscriber.putError(error)
                    } catch {
                        subscriber.putError(.failed)
                    }
                }
            }
            return ActionDisposable {
                cancellation.cancel()
                timeout.cancel()
            }
        }
    }

    private static func decode(path: String, cancellation: GGWhisperCancellation) throws -> Data {
        // SoftwareAudioSource stores file size in Int32. Reject oversized media before constructing it.
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
            let size = attributes[.size] as? NSNumber, size.int64Value > 0,
            size.int64Value <= 256 * 1024 * 1024 else { throw GGSpeechError.failed }
        let source = SoftwareAudioSource(path: path, outputSampleRate: 16000, shouldCancel: { cancellation.isCancelled() })
        guard source.hasStream else { throw GGSpeechError.noSpeech }
        var pcm = Data()
        while let frame = try source.readOfflineFrame() {
            guard !cancellation.isCancelled() else { throw GGSpeechError.failed }
            guard frame.count % 2 == 0,
                frame.count / 2 <= self.maximumSamples - pcm.count / MemoryLayout<Float>.size else {
                throw GGSpeechError.tooLong
            }
            // FFmpeg outputs mono signed little-endian Int16. Avoid alignment assumptions on Data.
            let floats: [Float] = frame.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                return stride(from: 0, to: bytes.count, by: 2).map { index in
                    Float(Int16(bitPattern: UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8)) / 32768.0
                }
            }
            floats.withUnsafeBytes { pcm.append(contentsOf: $0) }
        }
        guard !cancellation.isCancelled() else { throw GGSpeechError.failed }
        guard !pcm.isEmpty else { throw GGSpeechError.noSpeech }
        return pcm
    }
}
