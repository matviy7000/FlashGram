import Foundation
import SwiftSignalKit
import Postbox
import TelegramCore
import AccountContext
import ChatMessageLocalTranscription
import GGCore
import GGFeaturesShared

/// Uses Telegram's built-in transcription. Existing local transcripts remain readable.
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
        /// Stopped before it said anything; nothing is stored.
        case cancelled
    }

    /// Telegram's own two ways, chosen as its settings say (Data and Storage ▸ Transcription): on the device, which has
    /// no Premium and no weekly allowance and is the default without Premium, or on the server. The bubble offers its
    /// button to everyone because of the first one, so it has to be asked first: the server refuses an account without
    /// Premium after a couple of messages a week, and the text never came.
    public static func transcribe(context: AccountContext, message: Message) -> Signal<Outcome, NoError> {
        if LocalMessageTranscription.isEnabled(context: context, peerId: message.id.peerId) {
            return LocalMessageTranscription.shared.transcribe(context: context, message: EngineMessage(message))
            |> map { outcome in
                switch outcome {
                case .local: return .stored
                case .failed: return .failed
                case .cancelled: return .cancelled
                }
            }
        }
        // The server knows only cloud messages; a secret chat's never go there.
        guard message.id.namespace == Namespaces.Message.Cloud, message.id.peerId.namespace != Namespaces.Peer.SecretChat else {
            return .single(.cancelled)
        }
        LocalMessageTranscription.forgetOnDevice(context: context, messageId: message.id)
        return context.engine.messages.transcribeAudio(messageId: message.id)
        |> map { result in
            switch result {
            case .success: return .stored
            case .error: return .failed
            }
        }
    }

    public static func originalTranscript(in message: Message) -> GGVoiceOriginalTranscript? {
        guard let derived = message.attributes.first(where: { $0 is DerivedDataMessageAttribute }) as? DerivedDataMessageAttribute,
            let entry = derived.data[GGVoiceDerivedDataKeys.originalTranscript], entry.data.count <= 2 * 1024 * 1024,
            let value = entry.get(GGVoiceOriginalTranscript.self), value.isValid else { return nil }
        return value
    }

    /// Full identity within one account; callers also compare their account id on reuse.
    public static func sameMedia(_ lhs: Message, _ rhs: Message) -> Bool {
        return lhs.id == rhs.id && GGVoiceMediaIdentity.matches(lhs.media, rhs.media)
    }

    /// The voice message or round video of a message.
    public static func transcribableFile(in message: Message) -> TelegramMediaFile? {
        return GGVoiceMediaIdentity.file(in: message.media)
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
