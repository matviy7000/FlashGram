import Foundation
import SwiftSignalKit
import Postbox
import TelegramCore
import AccountContext
import TelegramPresentationData
import GGCore
import GGFeaturesShared

/// New transcriptions always use device-local multilingual Whisper, with no Premium/server fallback.
/// Existing transcriptions remain readable. Translating text is a separate, explicit request.
public enum GGVoiceTranscription {
    /// The transcribe button is shown to everyone.
    public static func showsTranscribeButton() -> Bool {
        return true
    }

    public static var wordBubblesEnabled: Bool {
        return GGVoiceSettings.wordBubbles.value
    }

    public enum Outcome {
        /// Text (and words) stored in the message; the bubble redraws from the message update.
        case stored
        /// Nothing usable: an error is stored, the bubble shows upstream's «could not transcribe».
        case failed
        /// No verified model: nothing is stored; manual callers offer an explicit download confirmation.
        case modelRequired
    }

    /// Whisper for one message: fetches the audio, recognizes locally,
    /// atomically stores the original, its language and estimated word timings in the message's
    /// derived data. The result is written to the message, not to the bubble: whoever shows the message
    /// redraws from the update (the bubble, the auto-transcription).
    public static func transcribe(context: AccountContext, message: Message) -> Signal<Outcome, NoError> {
        return Signal { subscriber in
            let cancelled = Atomic<Bool>(value: false)
            let disposable = self.transcribe(context: context, message: message, isCancelled: { cancelled.with { $0 } })
                .start(next: { subscriber.putNext($0) }, completed: { subscriber.putCompletion() })
            return ActionDisposable {
                let _ = cancelled.swap(true)
                disposable.dispose()
            }
        }
    }

    private static func transcribe(context: AccountContext, message: Message, isCancelled: @escaping () -> Bool) -> Signal<Outcome, NoError> {
        return GGVoiceTranscription.recognize(context: context, message: message)
        |> map { transcript -> GGSpeechTranscript? in
            return transcript
        }
        |> `catch` { error -> Signal<GGSpeechTranscript?, GGSpeechError> in
            switch error {
            case .modelRequired:
                return .fail(.modelRequired)
            default:
                return .single(nil)
            }
        }
        |> mapToSignal { transcript -> Signal<Outcome, GGSpeechError> in
            return context.account.postbox.transaction { transaction -> Outcome in
                var stored = false
                transaction.updateMessage(message.id, update: { current in
                    // An edit may replace the audio while inference is running. Never attach its old text.
                    guard !isCancelled(), self.sameMedia(message, current) else { return .skip }
                    let attributes = GGVoiceTranscriptionAttributes.updated(current.attributes, transcript: transcript)
                    stored = true
                    return .update(StoreMessage(id: current.id, customStableId: nil, globallyUniqueId: current.globallyUniqueId, groupingKey: current.groupingKey, threadId: current.threadId, timestamp: current.timestamp, flags: StoreMessageFlags(current.flags), tags: current.tags, globalTags: current.globalTags, localTags: current.localTags, forwardInfo: current.forwardInfo.flatMap(StoreMessageForwardInfo.init), authorId: current.author?.id, text: current.text, attributes: attributes, media: current.media))
                })
                return stored && transcript != nil ? .stored : .failed
            }
            |> castError(GGSpeechError.self)
        }
        |> `catch` { _ -> Signal<Outcome, NoError> in
            return .single(.modelRequired)
        }
    }

    public static func originalTranscript(in message: Message) -> GGVoiceOriginalTranscript? {
        guard let derived = message.attributes.first(where: { $0 is DerivedDataMessageAttribute }) as? DerivedDataMessageAttribute,
            let entry = derived.data[GGVoiceDerivedDataKeys.originalTranscript], entry.data.count <= 2 * 1024 * 1024,
            let value = entry.get(GGVoiceOriginalTranscript.self), value.isValid else { return nil }
        return value
    }

    /// Recognition only (no storing): used by the auto-transcription of own messages.
    public static func recognize(context: AccountContext, message: Message) -> Signal<GGSpeechTranscript, GGSpeechError> {
        guard let file = GGVoiceTranscription.transcribableFile(in: message) else {
            return .fail(.noSpeech)
        }
        return GGWhisperModel.shared.readyPath()
        |> mapToSignal { modelPath -> Signal<GGSpeechTranscript, GGSpeechError> in
            return GGVoiceTranscription.downloadedPath(context: context, message: message, file: file)
            |> mapToSignal { path -> Signal<GGSpeechTranscript, GGSpeechError> in
                return GGSpeechRecognition.recognize(path: path, modelPath: modelPath)
            }
        }
    }

    /// Full identity within one account; callers also compare their account id on reuse.
    public static func sameMedia(_ lhs: Message, _ rhs: Message) -> Bool {
        return lhs.id == rhs.id && GGVoiceMediaIdentity.matches(lhs.media, rhs.media)
    }

    /// The voice message or round video of a message.
    public static func transcribableFile(in message: Message) -> TelegramMediaFile? {
        return GGVoiceMediaIdentity.file(in: message.media)
    }

    /// The local path of the complete file, fetching it if it is not downloaded yet.
    private static func downloadedPath(context: AccountContext, message: Message, file: TelegramMediaFile) -> Signal<String, GGSpeechError> {
        let mediaBox = context.account.postbox.mediaBox
        let reference = FileMediaReference.message(message: MessageReference(message), media: file).resourceReference(file.resource)
        let fetch = fetchedMediaResource(mediaBox: mediaBox, userLocation: .peer(message.id.peerId), userContentType: file.isInstantVideo ? .audioVideoMessage : .audio, reference: reference)
        return Signal { subscriber in
            let fetchDisposable = fetch.start(error: { _ in
                subscriber.putError(.failed)
            })
            let dataDisposable = (mediaBox.resourceData(file.resource)
            |> filter { $0.complete }
            |> take(1)).start(next: { data in
                subscriber.putNext(data.path)
                subscriber.putCompletion()
            })
            return ActionDisposable {
                fetchDisposable.dispose()
                dataDisposable.dispose()
            }
        }
    }
}

/// The same mutation is used by storage and real Postbox merge regressions.
public enum GGVoiceTranscriptionAttributes {
    public static func updated(_ attributes: [MessageAttribute], transcript: GGSpeechTranscript?) -> [MessageAttribute] {
        var data = (attributes.first(where: { $0 is DerivedDataMessageAttribute }) as? DerivedDataMessageAttribute)?.data ?? [:]
        data.removeValue(forKey: GGVoiceDerivedDataKeys.words)
        data.removeValue(forKey: GGVoiceDerivedDataKeys.originalTranscript)
        if let transcript {
            data[GGVoiceDerivedDataKeys.words] = CodableEntry(GGTranscriptionWords(textLength: transcript.text.utf16.count, words: transcript.words, originalText: transcript.text))
            data[GGVoiceDerivedDataKeys.originalTranscript] = CodableEntry(GGVoiceOriginalTranscript(text: transcript.text, localeIdentifier: transcript.localeIdentifier))
        }
        var result = attributes.filter { !($0 is AudioTranscriptionMessageAttribute) && !($0 is DerivedDataMessageAttribute) }
        // An omitted attribute asks Postbox to preserve the previous entries, including stale text.
        result.append(DerivedDataMessageAttribute(data: data))
        result.append(AudioTranscriptionMessageAttribute(id: 0, text: transcript?.text ?? "", isPending: false, didRate: false, error: transcript == nil ? .generic : nil))
        return result
    }
}
