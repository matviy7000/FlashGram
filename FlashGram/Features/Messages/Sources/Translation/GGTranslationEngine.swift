import Foundation
import NaturalLanguage
import SwiftSignalKit
import TelegramCore
import GGCore
import GGFeaturesShared

/// Translation by a service other than Telegram's server: Google's JSON endpoint (`gtx`, the one
/// upstream's TranslateUI already uses, never an HTML page) or Apple's on-device translation.
///
/// Formatting survives: the text is cut at protected entities (custom emoji, code, links,
/// mentions, commands…), only the plain segments are translated — all of them in one request —
/// and the protected parts and the entities that cover whole segments are put back around the
/// translation. Nothing about the user goes into a request; `GGNetwork` follows the user's proxy.
enum GGTranslationEngine {
    /// One text of a request, split for translation.
    struct Prepared {
        enum Piece {
            case fixed(String)
            case translatable(String)
        }

        struct Segment {
            let piece: Piece
            /// Where the segment stands in the source text, in UTF-16 offsets.
            let sourceRange: Range<Int>
        }

        let segments: [Segment]
        /// The entities of the source text with the bounds they had there: `assemble` moves them
        /// onto the translation. Kept as they are, not pre-mapped to segments, because an entity
        /// (bold, a spoiler) usually covers part of a translated segment rather than a whole one.
        let entities: [MessageTextEntity]
    }

    static func isFixed(_ type: MessageTextEntityType) -> Bool {
        switch type {
        case .Mention, .Hashtag, .BotCommand, .Url, .Email, .Code, .Pre, .TextUrl, .TextMention, .PhoneNumber, .BankCard, .TonAddress, .CustomEmoji, .FormattedDate:
            return true
        case .Unknown, .Bold, .Italic, .Strikethrough, .BlockQuote, .Underline, .Spoiler, .Custom:
            return false
        }
    }

    static func prepare(text: String, entities: [MessageTextEntity]) -> Prepared {
        let units = Array(text.utf16)
        let length = units.count
        var fixedRanges: [Range<Int>] = []
        // Every entity boundary: a fixed region is cut there, so each entity in it keeps its own
        // bounds (custom emoji side by side, an emoji inside a link, a bold run ending in a link).
        var cutSet = Set<Int>()
        for entity in entities {
            let lower = max(0, min(length, entity.range.lowerBound))
            let upper = max(lower, min(length, entity.range.upperBound))
            cutSet.insert(lower)
            cutSet.insert(upper)
            if upper > lower && GGTranslationEngine.isFixed(entity.type) {
                fixedRanges.append(lower ..< upper)
            }
        }
        let cuts = cutSet.sorted()
        fixedRanges.sort(by: { $0.lowerBound < $1.lowerBound })
        var merged: [Range<Int>] = []
        for range in fixedRanges {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound ..< max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        var segments: [Prepared.Segment] = []
        func substring(_ range: Range<Int>) -> String {
            return String(decoding: units[range], as: UTF16.self)
        }
        func append(_ piece: Prepared.Piece, _ range: Range<Int>) {
            // An empty segment carries no text and would only add a fragment to every request.
            if range.isEmpty {
                return
            }
            segments.append(Prepared.Segment(piece: piece, sourceRange: range))
        }
        var cursor = 0
        for range in merged {
            if range.lowerBound > cursor {
                append(.translatable(substring(cursor ..< range.lowerBound)), cursor ..< range.lowerBound)
            }
            var start = range.lowerBound
            for cut in cuts where cut > range.lowerBound && cut < range.upperBound {
                append(.fixed(substring(start ..< cut)), start ..< cut)
                start = cut
            }
            append(.fixed(substring(start ..< range.upperBound)), start ..< range.upperBound)
            cursor = range.upperBound
        }
        if cursor < length {
            append(.translatable(substring(cursor ..< length)), cursor ..< length)
        }
        // Entities are clamped to the text: a range from a hand-edited message must not index past
        // its end.
        var clamped: [MessageTextEntity] = []
        for entity in entities {
            let lower = max(0, min(length, entity.range.lowerBound))
            let upper = max(lower, min(length, entity.range.upperBound))
            if upper > lower {
                clamped.append(MessageTextEntity(range: lower ..< upper, type: entity.type))
            }
        }
        return Prepared(segments: segments, entities: clamped)
    }

    static func assemble(_ prepared: Prepared, translations: [String]) -> (String, [MessageTextEntity]) {
        var result = ""
        var placed: [(source: Range<Int>, output: Range<Int>)] = []
        var outputLength = 0
        var translationIndex = 0
        for segment in prepared.segments {
            let outputStart = outputLength
            let appended: String
            switch segment.piece {
            case let .fixed(text):
                appended = text
            case let .translatable(text):
                if translationIndex < translations.count {
                    appended = GGTranslationEngine.keepingOuterSpaces(of: text, translation: translations[translationIndex])
                } else {
                    appended = text
                }
                translationIndex += 1
            }
            result += appended
            outputLength += (appended as NSString).length
            placed.append((segment.sourceRange, outputStart ..< outputLength))
        }

        // A proportional position may land inside a surrogate pair (a translated emoji is not the
        // same length as the source one): move it off the pair, so the result never carries half a
        // character.
        func clampUTF16(_ offset: Int, isEnd: Bool) -> Int {
            guard outputLength > 0 else {
                return 0
            }
            var value = max(0, min(outputLength, offset))
            let text = result as NSString
            while value > 0 && value < outputLength {
                let unit = text.character(at: value)
                if unit < 0xDC00 || unit > 0xDFFF {
                    break
                }
                value += isEnd ? 1 : -1
            }
            return max(0, min(outputLength, value))
        }

        /// Where an offset of the source text lands in the assembled one. Inside a translated
        /// segment the position is proportional: the translation has different lengths for the same
        /// words, and a bold run that covered the first half of a sentence still covers its first
        /// half.
        func mapOffset(_ sourceOffset: Int, isEnd: Bool) -> Int {
            guard let last = placed.last else {
                return 0
            }
            var chosen = last
            for entry in placed where sourceOffset < entry.source.upperBound {
                chosen = entry
                break
            }
            let sourceLength = chosen.source.upperBound - chosen.source.lowerBound
            let targetLength = chosen.output.upperBound - chosen.output.lowerBound
            let position = max(0, min(sourceLength, sourceOffset - chosen.source.lowerBound))
            if sourceLength == 0 || targetLength == sourceLength {
                return clampUTF16(chosen.output.lowerBound + position, isEnd: isEnd)
            }
            let scaled = Double(position) * Double(targetLength) / Double(sourceLength)
            return clampUTF16(chosen.output.lowerBound + Int(scaled.rounded()), isEnd: isEnd)
        }

        var entities: [MessageTextEntity] = []
        for entity in prepared.entities {
            let lower = mapOffset(entity.range.lowerBound, isEnd: false)
            let upper = mapOffset(entity.range.upperBound, isEnd: true)
            if upper > lower {
                entities.append(MessageTextEntity(range: lower ..< upper, type: entity.type))
            }
        }
        return (result, entities)
    }

    /// Services trim the spaces around a fragment; the text around fixed parts needs them back.
    static func keepingOuterSpaces(of source: String, translation: String) -> String {
        let trimmed = translation.trimmingCharacters(in: .whitespacesAndNewlines)
        let leading = String(source.prefix(while: { $0.isWhitespace || $0.isNewline }))
        let trailing = String(String(source.reversed()).prefix(while: { $0.isWhitespace || $0.isNewline }).reversed())
        if trimmed.isEmpty {
            return source
        }
        return leading + trimmed + trailing
    }

    static func needsTranslation(_ text: String) -> Bool {
        return text.contains(where: { $0.isLetter })
    }

    // MARK: Requests

    /// Translates texts with entities to `toLang` by the given service (not Telegram).
    static func translate(_ texts: [(String, [MessageTextEntity])], toLang: String, service: GGTranslationServiceKind) -> Signal<[(String, [MessageTextEntity])], TranslationError> {
        let prepared = texts.map { GGTranslationEngine.prepare(text: $0.0, entities: $0.1) }
        var fragments: [String] = []
        for item in prepared {
            for segment in item.segments {
                if case let .translatable(text) = segment.piece {
                    fragments.append(text)
                }
            }
        }
        let fragmentsSignal: Signal<[String], TranslationError>
        switch service {
        case .google:
            fragmentsSignal = GGGoogleTranslate.translate(fragments, toLang: toLang)
        case .system:
            fragmentsSignal = GGSystemTranslate.translate(fragments, toLang: toLang)
        case .telegram:
            fragmentsSignal = .fail(.generic)
        }
        return fragmentsSignal
        |> map { translated -> [(String, [MessageTextEntity])] in
            var cursor = 0
            var result: [(String, [MessageTextEntity])] = []
            for item in prepared {
                var own: [String] = []
                for segment in item.segments {
                    if case .translatable = segment.piece {
                        own.append(cursor < translated.count ? translated[cursor] : "")
                        cursor += 1
                    }
                }
                result.append(GGTranslationEngine.assemble(item, translations: own))
            }
            return result
        }
    }
}

// MARK: - Google (gtx JSON)

enum GGGoogleTranslate {
    /// URL length stays well below what proxies and the endpoint accept.
    static let maximumQueryLength = 6000

    static func translate(_ fragments: [String], toLang: String) -> Signal<[String], TranslationError> {
        if fragments.isEmpty {
            return .single([])
        }
        // Fragments without letters are not sent at all. A fragment longer than one request may be
        // (the text travels in the URL; the endpoint answers 400 to a long one) is sent in parts.
        var parts: [String] = []
        var owners: [(fragment: Int, parts: Range<Int>)] = []
        var requestIndexes: [Int] = []
        for (index, fragment) in fragments.enumerated() where GGTranslationEngine.needsTranslation(fragment) {
            let fragmentParts = GGGoogleTranslate.split(fragment, maximumLength: GGGoogleTranslate.maximumQueryLength, length: { GGGoogleTranslate.encoded($0).count })
            owners.append((index, parts.count ..< parts.count + fragmentParts.count))
            for part in fragmentParts {
                if GGTranslationEngine.needsTranslation(part) {
                    requestIndexes.append(parts.count)
                }
                parts.append(part)
            }
        }
        var batches: [[Int]] = []
        var current: [Int] = []
        var currentLength = 0
        for index in requestIndexes {
            let length = GGGoogleTranslate.encoded(parts[index]).count
            if !current.isEmpty && currentLength + length > GGGoogleTranslate.maximumQueryLength {
                batches.append(current)
                current = []
                currentLength = 0
            }
            current.append(index)
            currentLength += length
        }
        if !current.isEmpty {
            batches.append(current)
        }
        let signals = batches.map { batch -> Signal<[(Int, String)], TranslationError> in
            return GGGoogleTranslate.request(batch.map { parts[$0] }, toLang: toLang)
            |> map { translated -> [(Int, String)] in
                return zip(batch, translated).map { ($0, $1) }
            }
        }
        return combineLatest(signals)
        |> map { results -> [String] in
            var translatedParts = parts
            for batch in results {
                for (index, text) in batch {
                    translatedParts[index] = text
                }
            }
            var output = fragments
            for owner in owners {
                if owner.parts.count == 1 {
                    output[owner.fragment] = translatedParts[owner.parts.lowerBound]
                } else {
                    output[owner.fragment] = owner.parts.map { index in
                        return GGTranslationEngine.keepingOuterSpaces(of: parts[index], translation: translatedParts[index])
                    }.joined()
                }
            }
            return output
        }
    }

    /// Cuts a text into parts no longer than `maximumLength` (as `length` counts) whose
    /// concatenation is the text: at line ends first, then at sentence ends, then at spaces; a word
    /// longer than a part is cut between characters.
    static func split(_ text: String, maximumLength: Int, length: (String) -> Int) -> [String] {
        return GGGoogleTranslate.split(text, level: 0, maximumLength: max(1, maximumLength), length: length)
    }

    private static func split(_ text: String, level: Int, maximumLength: Int, length: (String) -> Int) -> [String] {
        if length(text) <= maximumLength {
            return [text]
        }
        let tokens: [String]
        switch level {
        case 0:
            tokens = GGGoogleTranslate.tokens(text, cutAfter: { character, _ in
                return character.isNewline
            })
        case 1:
            tokens = GGGoogleTranslate.tokens(text, cutAfter: { character, next in
                guard let next, next.isWhitespace else {
                    return false
                }
                return [".", "!", "?", "…", "。", "！", "？"].contains(character)
            })
        case 2:
            tokens = GGGoogleTranslate.tokens(text, cutAfter: { character, next in
                guard let next else {
                    return false
                }
                return character.isWhitespace && !next.isWhitespace
            })
        default:
            tokens = text.map { String($0) }
        }
        if tokens.count <= 1 && level < 3 {
            return GGGoogleTranslate.split(text, level: level + 1, maximumLength: maximumLength, length: length)
        }
        var result: [String] = []
        var current = ""
        var currentLength = 0
        for token in tokens {
            let tokenLength = length(token)
            if tokenLength > maximumLength {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                    currentLength = 0
                }
                if level < 3 {
                    result.append(contentsOf: GGGoogleTranslate.split(token, level: level + 1, maximumLength: maximumLength, length: length))
                } else {
                    // One character longer than a part: nothing to cut any more.
                    result.append(token)
                }
                continue
            }
            if !current.isEmpty && currentLength + tokenLength > maximumLength {
                result.append(current)
                current = ""
                currentLength = 0
            }
            current += token
            currentLength += tokenLength
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }

    /// The text in pieces, cut after every character `cutAfter` accepts (given the next one).
    private static func tokens(_ text: String, cutAfter: (Character, Character?) -> Bool) -> [String] {
        var result: [String] = []
        var current = ""
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            current.append(character)
            let next: Character? = index + 1 < characters.count ? characters[index + 1] : nil
            if cutAfter(character, next) {
                result.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }

    private static func encoded(_ text: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    private static func request(_ texts: [String], toLang: String) -> Signal<[String], TranslationError> {
        var query = "client=gtx&sl=auto&tl=" + GGGoogleTranslate.encoded(toLang) 
        for text in texts {
            query += "&q=" + GGGoogleTranslate.encoded(text)
        }
        guard let url = URL(string: "https://translate.googleapis.com/translate_a/t?" + query) else {
            return .fail(.generic)
        }
        return GGNetwork.shared.fetch(GGNetworkRequest(url: url, maxBytes: 2 * 1024 * 1024))
        |> mapError { error -> TranslationError in
            if case .http(429) = error {
                return .limitExceeded
            }
            return .generic
        }
        |> mapToSignal { response -> Signal<[String], TranslationError> in
            guard let data = response.data, let parsed = GGGoogleTranslate.parse(data, count: texts.count) else {
                return .fail(.generic)
            }
            return .single(parsed)
        }
    }

    /// `translate_a/t` answers a JSON array aligned with the `q` parameters; with `sl=auto` each
    /// element is `[translation, detectedLanguage]`. A single text may come back as a bare value
    /// or as one `[translation, detectedLanguage]` pair.
    static func parse(_ data: Data, count: Int) -> [String]? {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        func text(_ value: Any) -> String? {
            if let string = value as? String {
                return string
            }
            if let array = value as? [Any], let string = array.first as? String {
                return string
            }
            return nil
        }
        if let array = object as? [Any] {
            let values = array.compactMap(text)
            if values.count == count {
                return values
            }
        }
        if count == 1, let single = text(object) {
            return [single]
        }
        return nil
    }
}

// MARK: - System (Apple Translation, iOS 18+)

enum GGSystemTranslate {
    private static let recognizer = NLLanguageRecognizer()
    private static let recognizerLock = NSLock()

    static func detectLanguage(_ text: String) -> String? {
        GGSystemTranslate.recognizerLock.lock()
        defer {
            GGSystemTranslate.recognizerLock.unlock()
        }
        GGSystemTranslate.recognizer.reset()
        GGSystemTranslate.recognizer.processString(String(text.prefix(512)))
        return GGSystemTranslate.recognizer.dominantLanguage?.rawValue
    }

    /// Upstream's own system translation service (`engineExperimentalInternalTranslationService`,
    /// installed by the chat screen). Without it the request falls back to an error, and the
    /// caller shows the usual failure.
    static func translate(_ fragments: [String], toLang: String) -> Signal<[String], TranslationError> {
        guard let service = engineExperimentalInternalTranslationService else {
            return .fail(.generic)
        }
        let joined = fragments.joined(separator: "\n")
        guard let fromLang = GGSystemTranslate.detectLanguage(joined), fromLang != toLang else {
            return .single(fragments)
        }
        var texts: [AnyHashable: String] = [:]
        for (index, fragment) in fragments.enumerated() where GGTranslationEngine.needsTranslation(fragment) {
            texts[AnyHashable(index)] = fragment
        }
        if texts.isEmpty {
            return .single(fragments)
        }
        return service.translate(texts: texts, fromLang: fromLang, toLang: toLang)
        |> castError(TranslationError.self)
        |> mapToSignal { result -> Signal<[String], TranslationError> in
            guard let result else {
                return .fail(.generic)
            }
            var output = fragments
            for (index, _) in fragments.enumerated() {
                if let value = result[AnyHashable(index)] {
                    output[index] = value
                }
            }
            return .single(output)
        }
    }
}
