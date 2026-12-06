import Foundation
import SwiftSignalKit
import Postbox
import TelegramCore
import GGFeaturesShared

/// Postbox storage adapter. Server transcriptions without timings never get invented words.
extension GGTranscriptionWords {
    public static var derivedDataKey: String { return GGVoiceDerivedDataKeys.words }

    /// The raw stored entry (cheap: no decoding), for caching by the bubble node.
    public static func storedEntry(in message: Message) -> Data? {
        for attribute in message.attributes {
            if let attribute = attribute as? DerivedDataMessageAttribute {
                return attribute.data[GGTranscriptionWords.derivedDataKey]?.data
            }
        }
        return nil
    }

    /// The words of a stored entry that belong to `text`, or nil.
    public static func decode(_ entry: Data, text: String) -> [GGTranscriptionWord]? {
        guard entry.count <= 4 * 1024 * 1024, text.utf8.count <= 256 * 1024,
            let value = CodableEntry(data: entry).get(GGTranscriptionWords.self) else {
            return nil
        }
        return value.validatedWords(for: text)
    }

    /// The words that belong to `text` of this message, or nil.
    public static func stored(in message: Message, text: String) -> [GGTranscriptionWord]? {
        guard let entry = GGTranscriptionWords.storedEntry(in: message) else {
            return nil
        }
        return GGTranscriptionWords.decode(entry, text: text)
    }
}
