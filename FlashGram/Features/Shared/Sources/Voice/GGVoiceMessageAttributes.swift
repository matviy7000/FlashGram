import Foundation
import Postbox
import TelegramCore
import GGCore

/// Keys of the voice zone in a message's locally derived data (`DerivedDataMessageAttribute`).
public enum GGVoiceDerivedDataKeys {
    /// Estimated timings in the original transcription, never in its translation.
    public static let words = "gg.voiceWords"
    /// Original-language text and Whisper's detected language, kept even if a caption is translated.
    public static let originalTranscript = "gg.voiceOriginalTranscript"
    /// The caption the auto-transcription wrote (`GGVoiceAutoCaptionMark`).
    public static let autoCaption = "gg.autoTranscribed"
}

/// Written before the auto-transcription edits the caption of an own voice message, with that caption.
public struct GGVoiceAutoCaptionMark: Codable, Equatable {
    public var text: String
    /// Nil in legacy marks. New jobs use this to remove only their own mark on failure.
    public var requestId: String?

    public init(text: String, requestId: String? = nil) {
        self.text = text
        self.requestId = requestId
    }
}

/// Local mark mutations must explicitly replace derived data, even when the last entry is removed.
/// Omitting the attribute asks Postbox's merge to preserve the previous one instead.
public enum GGVoiceCaptionMarkAttributes {
    public static func updated(_ attributes: [MessageAttribute], mark: CodableEntry, install: Bool) -> [MessageAttribute]? {
        var data = (attributes.first(where: { $0 is DerivedDataMessageAttribute }) as? DerivedDataMessageAttribute)?.data ?? [:]
        if install {
            data[GGVoiceDerivedDataKeys.autoCaption] = mark
        } else {
            guard data[GGVoiceDerivedDataKeys.autoCaption] == mark else { return nil }
            data.removeValue(forKey: GGVoiceDerivedDataKeys.autoCaption)
        }
        var result = attributes.filter { !($0 is DerivedDataMessageAttribute) }
        result.append(DerivedDataMessageAttribute(data: data))
        return result
    }
}

/// One audio identity shared by inference, caption edits and the storage merge.
public enum GGVoiceMediaIdentity {
    public static func file(in media: [Media]) -> TelegramMediaFile? {
        return media.compactMap { $0 as? TelegramMediaFile }.first { $0.isVoice || $0.isInstantVideo }
    }

    public static func matches(_ lhs: [Media], _ rhs: [Media]) -> Bool {
        guard let lhs = self.file(in: lhs), let rhs = self.file(in: rhs) else { return false }
        return lhs.fileId == rhs.fileId && lhs.resource.id == rhs.resource.id
            && lhs.isVoice == rhs.isVoice && lhs.isInstantVideo == rhs.isInstantVideo
    }
}

/// Storage preparation also used by real Postbox merge regressions. Runs before the
/// general preservation merge, so that merge cannot resurrect media-bound old entries.
public enum GGVoiceMediaAttributeMerge {
    public static func requiresPreparation(previous: Media, updated: Media?) -> Bool {
        guard GGVoiceMediaIdentity.file(in: [previous]) != nil else { return false }
        return !GGVoiceMediaIdentity.matches([previous], updated.map { [$0] } ?? [])
    }

    public static func prepare(_ context: MessageAttributeMergeContext, previous: inout [MessageAttribute], updated: inout [MessageAttribute]) {
        guard GGVoiceMediaIdentity.file(in: context.previousMedia) != nil else { return }
        if GGVoiceMediaIdentity.matches(context.previousMedia, context.updatedMedia) {
            self.hideAutomaticEdit(previous: previous, updatedText: context.updatedText, updated: &updated)
            return
        }

        let oldTranscription = previous.first(where: { $0 is AudioTranscriptionMessageAttribute }) as? AudioTranscriptionMessageAttribute
        // A local media edit often copies the old attribute list. Keep only an explicitly
        // different incoming transcription; never merge the old didRate into new audio.
        updated.removeAll { attribute in
            guard let transcription = attribute as? AudioTranscriptionMessageAttribute, let oldTranscription else { return false }
            return transcription == oldTranscription
        }
        previous.removeAll { $0 is AudioTranscriptionMessageAttribute }
        self.clearZone(&previous)
        // If stripping copied voice keys creates an empty incoming derived attribute,
        // that placeholder must not accidentally erase other zones' stored metadata.
        let retained = (previous.first(where: { $0 is DerivedDataMessageAttribute }) as? DerivedDataMessageAttribute)?.data ?? [:]
        self.clearZone(&updated, retainingUnrelated: retained)
    }

    private static func clearZone(_ attributes: inout [MessageAttribute], retainingUnrelated retained: [String: CodableEntry] = [:]) {
        for index in attributes.indices {
            if let derived = attributes[index] as? DerivedDataMessageAttribute {
                var data = derived.data
                for key in [GGVoiceDerivedDataKeys.words, GGVoiceDerivedDataKeys.originalTranscript, GGVoiceDerivedDataKeys.autoCaption] {
                    data.removeValue(forKey: key)
                }
                if data.count != derived.data.count {
                    for (key, entry) in retained where data[key] == nil { data[key] = entry }
                }
                // Explicitly empty is intentional: omission preserves the old attribute.
                attributes[index] = DerivedDataMessageAttribute(data: data)
            }
        }
    }

    static func hideAutomaticEdit(previous: [MessageAttribute], updatedText: String, updated: inout [MessageAttribute]) {
        guard let derived = previous.first(where: { $0 is DerivedDataMessageAttribute }) as? DerivedDataMessageAttribute,
            let entry = derived.data[GGVoiceDerivedDataKeys.autoCaption], entry.data.count <= 2 * 1024 * 1024,
            let mark = entry.get(GGVoiceAutoCaptionMark.self), mark.text.utf8.elementsEqual(updatedText.utf8),
            let index = updated.firstIndex(where: { $0 is EditedMessageAttribute }),
            let edited = updated[index] as? EditedMessageAttribute, !edited.isHidden else { return }
        updated[index] = EditedMessageAttribute(date: edited.date, isHidden: true)
    }
}

/// Keeps the transcription of a voice message / round video across edits of its caption, and hides the
/// «edited» mark that the auto-transcription's own edit would add.
///
/// - Upstream drops local attributes when the server sends an edit. For a caption edit the audio is the
///   same, so the transcription text and this zone's derived entries (word timings, the caption mark) are
///   carried over — only when the media is unchanged.
/// - The auto-transcription's edit arrives with exactly the caption in the mark: its `EditedMessageAttribute`
///   is stored hidden (the same `isHidden` upstream uses for edits the server marks as hidden). A later edit
///   by the user has another text, so its mark shows as usual.
/// - When the server stores the message again (`mergeAttributes`), a hidden edit mark of the same edit date
///   stays hidden.
///
/// Runs inside Postbox transactions: reads attributes only, no I/O. Registered in every process (the
/// notification service applies edits too).
enum GGVoiceMessageAttributes {
    static func register() {
        GGUpdateHooks.messageWillBeEdited.register({ request, attributes in
            return GGVoiceMessageAttributes.edited(request: request, attributes: attributes)
        }, order: 900)
        GGMessageAttributeHooks.mergeAttributes.register({ previous, updated in
            GGVoiceMessageAttributes.merge(previous: previous, updated: &updated)
        }, order: 900)
        GGMessageAttributeHooks.prepareMerge.register({ context, previous, updated in
            GGVoiceMediaAttributeMerge.prepare(context, previous: &previous, updated: &updated)
        }, order: 900)
        GGMessageAttributeHooks.mediaUpdateRequiresMerge.register({ previous, updated in
            GGVoiceMediaAttributeMerge.requiresPreparation(previous: previous, updated: updated)
        }, order: 900)
    }

    private static func zoneEntries(_ attributes: [MessageAttribute]) -> [String: CodableEntry] {
        guard let derived = attributes.first(where: { $0 is DerivedDataMessageAttribute }) as? DerivedDataMessageAttribute else {
            return [:]
        }
        var result: [String: CodableEntry] = [:]
        for key in [GGVoiceDerivedDataKeys.words, GGVoiceDerivedDataKeys.originalTranscript, GGVoiceDerivedDataKeys.autoCaption] {
            if let entry = derived.data[key] {
                result[key] = entry
            }
        }
        return result
    }

    private static func edited(request: GGMessageEditRequest, attributes: [MessageAttribute]) -> [MessageAttribute] {
        guard GGVoiceMediaIdentity.matches(request.previous.media, request.updatedMedia) else {
            return attributes
        }
        var result = attributes
        if !result.contains(where: { $0 is AudioTranscriptionMessageAttribute }), let transcription = request.previous.attributes.first(where: { $0 is AudioTranscriptionMessageAttribute }) {
            result.append(transcription)
        }
        let carried = GGVoiceMessageAttributes.zoneEntries(request.previous.attributes)
        if !carried.isEmpty {
            var data: [String: CodableEntry] = [:]
            if let index = result.firstIndex(where: { $0 is DerivedDataMessageAttribute }) {
                data = (result[index] as? DerivedDataMessageAttribute)?.data ?? [:]
                result.remove(at: index)
            }
            for (key, entry) in carried where data[key] == nil {
                data[key] = entry
            }
            result.append(DerivedDataMessageAttribute(data: data))
        }
        GGVoiceMediaAttributeMerge.hideAutomaticEdit(previous: request.previous.attributes, updatedText: request.updatedText, updated: &result)
        return result
    }

    private static func merge(previous: [MessageAttribute], updated: inout [MessageAttribute]) {
        guard let previousEdited = previous.first(where: { $0 is EditedMessageAttribute }) as? EditedMessageAttribute, previousEdited.isHidden else {
            return
        }
        guard !GGVoiceMessageAttributes.zoneEntries(previous).isEmpty || !GGVoiceMessageAttributes.zoneEntries(updated).isEmpty else {
            return
        }
        guard let index = updated.firstIndex(where: { $0 is EditedMessageAttribute }), let edited = updated[index] as? EditedMessageAttribute, !edited.isHidden, edited.date == previousEdited.date else {
            return
        }
        updated[index] = EditedMessageAttribute(date: edited.date, isHidden: true)
    }
}
