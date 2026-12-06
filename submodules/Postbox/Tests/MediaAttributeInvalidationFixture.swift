import Foundation
import XCTest
@testable import Postbox

/// A stand-in for locally preserved transcription metadata. The real voice policy
/// is tested in GGVoiceTranscriptionTests; these tests pin Postbox's plumbing alone.
final class MediaBoundFixtureAttribute: MessageAttribute {
    static let register: Void = {
        declareEncodable(MediaBoundFixtureAttribute.self, f: { MediaBoundFixtureAttribute(decoder: $0) })
    }()

    let value: String
    var associatedPeerIds: [PeerId] { return [] }

    init(_ value: String) { self.value = value }
    init(decoder: PostboxDecoder) { self.value = decoder.decodeStringForKey("v", orElse: "") }
    func encode(_ encoder: PostboxEncoder) { encoder.encodeString(self.value, forKey: "v") }
}

final class MediaAttributeInvalidationFixture {
    // Accessed only on the fixture queue and after a synchronous transaction joins it.
    var contexts: [MessageAttributeMergeContext] = []

    static func matches(_ previous: Media, _ updated: Media?) -> Bool {
        guard let previous = previous as? FixtureMedia, let updated = updated as? FixtureMedia else { return false }
        // The part after | is mutable metadata, not the audio resource's identity.
        return previous.id == updated.id && previous.label.split(separator: "|").first == updated.label.split(separator: "|").first
    }

    func makeSeedConfiguration() -> SeedConfiguration {
        let _ = MediaBoundFixtureAttribute.register
        return MessageHistoryTableFixture.makeSeedConfiguration(mergeMessageAttributes: { previous, updated in
            if !updated.contains(where: { $0 is MediaBoundFixtureAttribute }), let carried = previous.first(where: { $0 is MediaBoundFixtureAttribute }) {
                updated.append(carried)
            }
        }, prepareMessageAttributeMerge: { context, previous, updated in
            self.contexts.append(context)
            let replaced = context.previousMedia.contains { media in
                guard let media = media as? FixtureMedia, media.label.hasPrefix("voice-") else { return false }
                return !context.updatedMedia.contains(where: { Self.matches(media, $0) })
            }
            if replaced {
                previous.removeAll(where: { $0 is MediaBoundFixtureAttribute })
                updated.removeAll(where: { $0 is MediaBoundFixtureAttribute })
            }
        }, mediaUpdateRequiresAttributeMerge: { previous, updated in
            guard let previous = previous as? FixtureMedia, previous.label.hasPrefix("voice-") else { return false }
            return !Self.matches(previous, updated)
        })
    }

    static func message(_ id: MessageId, media: [Media], timestamp: Int32? = nil, text: String? = nil, groupingKey: Int64? = nil, marked: Bool = true) -> StoreMessage {
        let _ = MediaBoundFixtureAttribute.register
        return StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: groupingKey, threadId: nil, timestamp: timestamp ?? (1000 + id.id), flags: [], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: nil, text: text ?? "m\(id.id)", attributes: marked ? [MediaBoundFixtureAttribute("transcript-\(id.id)")] : [], media: media)
    }

    static func marker(_ message: Message?) -> String? {
        return (message?.attributes.first(where: { $0 is MediaBoundFixtureAttribute }) as? MediaBoundFixtureAttribute)?.value
    }

    struct Snapshot {
        let stableId: UInt32
        let version: UInt32
        let marker: String?
        let media: [FixtureMedia]
        let references: [MediaId]

        init(_ message: IntermediateMessage, table: MessageHistoryTable) {
            self.stableId = message.stableId
            self.version = message.stableVersion
            self.marker = (MessageHistoryTable.renderMessageAttributes(message).first(where: { $0 is MediaBoundFixtureAttribute }) as? MediaBoundFixtureAttribute)?.value
            self.media = table.renderMessageMedia(referencedMedia: message.referencedMedia, embeddedMediaData: message.embeddedMediaData).compactMap { $0 as? FixtureMedia }
            self.references = message.referencedMedia
        }
    }

    static func snapshot(_ fixture: MessageHistoryTableFixture, id: MessageId, timestamp: Int32? = nil) -> Snapshot? {
        return fixture.transaction { table, _ in
            return table.getMessage(MessageIndex(id: id, timestamp: timestamp ?? (1000 + id.id))).map { Snapshot($0, table: table) }
        }
    }
}
