import Foundation

/// What one device of an account tells the others about the messages read in ghost mode. The server is not told, since it
/// would show the reading to the senders; so the marks travel in a note in Saved Messages, which only the account sees.
///
/// The marks only grow, and two notes merge into the same one in any order: devices that write at once end up with one note.
public struct GGGhostReadNote: Equatable {
    public struct Mark: Equatable {
        /// `PeerId.toInt64()`, the same on every device.
        public let peer: Int64
        public let threadId: Int64?
        public let maxId: Int32
        /// What was still unread after `maxId`, up to `topId`, the newest message of the chat at that moment.
        public let unread: Int32
        public let topId: Int32
        public let date: Int32

        public init(peer: Int64, threadId: Int64?, maxId: Int32, unread: Int32, topId: Int32, date: Int32) {
            self.peer = peer
            self.threadId = threadId
            self.maxId = maxId
            self.unread = max(0, unread)
            self.topId = max(topId, maxId)
            self.date = date
        }

        fileprivate var key: Key { return Key(peer: self.peer, threadId: self.threadId) }

        /// The same answer on every device, whichever mark it saw first.
        fileprivate func isAhead(of other: Mark) -> Bool {
            if self.maxId != other.maxId { return self.maxId > other.maxId }
            if self.topId != other.topId { return self.topId > other.topId }
            if self.unread != other.unread { return self.unread < other.unread }
            return self.date > other.date
        }
    }

    /// A mention seen in ghost mode: the server goes on counting it on every device.
    public struct Mention: Equatable {
        public let peer: Int64
        public let threadId: Int64?
        public let id: Int32
        public let date: Int32

        public init(peer: Int64, threadId: Int64?, id: Int32, date: Int32) {
            self.peer = peer
            self.threadId = threadId
            self.id = id
            self.date = date
        }

        fileprivate var key: MentionKey { return MentionKey(peer: self.peer, id: self.id) }
    }

    fileprivate struct MentionKey: Hashable {
        let peer: Int64
        let id: Int32
    }

    fileprivate struct Key: Hashable {
        let peer: Int64
        let threadId: Int64?
    }

    /// The note is found by it, in Telegram's own search too.
    public static let tag = "#flashgram_sync"
    private static let version = "FGR1."
    /// A word of its own: versions of the app that do not know it still read the marks.
    private static let mentionsVersion = "FGM1."
    /// A message holds 4096 characters, the explanation included.
    static let maxPayloadLength = 3400
    /// Of these, for the mentions.
    static let maxMentionsLength = 700

    /// The newest first.
    public private(set) var marks: [Mark]
    public private(set) var mentions: [Mention]

    public init(_ marks: [Mark] = [], mentions: [Mention] = []) {
        // Of two devices that saw it, the first one's date, on both.
        var seen: [MentionKey: Mention] = [:]
        for mention in mentions where mention.id > 0 {
            if let known = seen[mention.key], (known.date, known.threadId ?? .min) <= (mention.date, mention.threadId ?? .min) { continue }
            seen[mention.key] = mention
        }
        var keptMentions: [Mention] = [], mentionsSize = 0
        for mention in seen.values.sorted(by: { ($0.date, $0.peer, $0.id) > ($1.date, $1.peer, $1.id) }) {
            mentionsSize += GGGhostReadNote.encoded(mention).count
            if (mentionsSize + 2) / 3 * 4 > GGGhostReadNote.maxMentionsLength { break }
            keptMentions.append(mention)
        }
        self.mentions = keptMentions
        var newest: [Key: Mark] = [:]
        for mark in marks where mark.maxId > 0 {
            if let known = newest[mark.key], !mark.isAhead(of: known) { continue }
            newest[mark.key] = mark
        }
        let sorted = newest.values.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            if lhs.peer != rhs.peer { return lhs.peer < rhs.peer }
            return (lhs.threadId ?? .min) < (rhs.threadId ?? .min)
        }
        // The oldest marks go when there is no more room: they were delivered long ago.
        var kept: [Mark] = [], size = 0
        for mark in sorted {
            size += GGGhostReadNote.encoded(mark).count
            if (size + 2) / 3 * 4 > GGGhostReadNote.maxPayloadLength - GGGhostReadNote.maxMentionsLength { break }
            kept.append(mark)
        }
        self.marks = kept
    }

    public func merged(with other: GGGhostReadNote) -> GGGhostReadNote {
        return GGGhostReadNote(self.marks + other.marks, mentions: self.mentions + other.mentions)
    }

    /// Whether this note says of some chat more than `other` does.
    public func isAhead(of other: GGGhostReadNote) -> Bool {
        let known = Dictionary(other.marks.map { ($0.key, $0.maxId) }, uniquingKeysWith: max)
        let seen = Set(other.mentions.map(\.key))
        return self.marks.contains { $0.maxId > (known[$0.key] ?? 0) } || self.mentions.contains { !seen.contains($0.key) }
    }

    // MARK: Text

    public var payload: String {
        let marks = GGGhostReadNote.version + GGGhostReadNote.word(self.marks.flatMap(GGGhostReadNote.encoded))
        return self.mentions.isEmpty ? marks : GGGhostReadNote.mentionsVersion + GGGhostReadNote.word(self.mentions.flatMap(GGGhostReadNote.encoded)) + "\n" + marks
    }

    private static func word(_ bytes: [UInt8]) -> String {
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func bytes(_ version: String, in text: String) -> [UInt8]? {
        guard let word = text.split(whereSeparator: \.isWhitespace).last(where: { $0.hasPrefix(version) }) else { return nil }
        var base64 = word.dropFirst(version.count).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64).map(Array.init)
    }

    /// Nil when the text is not such a note, or was changed by hand.
    public init?(text: String) {
        guard text.contains(GGGhostReadNote.tag), let bytes = GGGhostReadNote.bytes(GGGhostReadNote.version, in: text) else { return nil }
        var reader = Reader(bytes: bytes), marks: [Mark] = []
        while !reader.isAtEnd {
            guard let mark = reader.mark() else { return nil }
            marks.append(mark)
        }
        var mentionReader = Reader(bytes: GGGhostReadNote.bytes(GGGhostReadNote.mentionsVersion, in: text) ?? []), mentions: [Mention] = []
        while !mentionReader.isAtEnd {
            guard let mention = mentionReader.mention() else { return nil }
            mentions.append(mention)
        }
        self.init(marks, mentions: mentions)
    }

    // MARK: Bytes

    private static func number(_ value: UInt64) -> [UInt8] {
        var bytes: [UInt8] = [], value = value
        while value >= 0x80 {
            bytes.append(UInt8(truncatingIfNeeded: value) | 0x80)
            value >>= 7
        }
        return bytes + [UInt8(value)]
    }

    /// A message of a chat; the lowest bit of its number says whether a topic follows.
    private static func place(peer: Int64, id: Int32, threadId: Int64?) -> [UInt8] {
        func fold(_ value: Int64) -> UInt64 { return UInt64(bitPattern: (value << 1) ^ (value >> 63)) }
        return self.number(fold(peer)) + self.number(UInt64(UInt32(bitPattern: id)) << 1 | (threadId == nil ? 0 : 1)) + (threadId.map { self.number(fold($0)) } ?? [])
    }

    private static func encoded(_ mention: Mention) -> [UInt8] {
        return self.place(peer: mention.peer, id: mention.id, threadId: mention.threadId) + self.number(UInt64(UInt32(bitPattern: mention.date)))
    }

    private static func encoded(_ mark: Mark) -> [UInt8] {
        var bytes = self.place(peer: mark.peer, id: mark.maxId, threadId: mark.threadId)
        func append(_ value: UInt64) { bytes += self.number(value) }
        append(UInt64(max(0, Int64(mark.topId) - Int64(mark.maxId))))
        append(UInt64(mark.unread))
        append(UInt64(UInt32(bitPattern: mark.date)))
        return bytes
    }

    private struct Reader {
        let bytes: [UInt8]
        var position = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        var isAtEnd: Bool { return self.position == self.bytes.count }

        mutating func number() -> UInt64? {
            var result: UInt64 = 0, shift: UInt64 = 0
            while self.position < self.bytes.count, shift < 64 {
                let byte = self.bytes[self.position]
                self.position += 1
                result |= UInt64(byte & 0x7f) << shift
                if byte & 0x80 == 0 { return result }
                shift += 7
            }
            return nil
        }

        mutating func signed() -> Int64? {
            return self.number().map { Int64(bitPattern: $0 >> 1) ^ -Int64(bitPattern: $0 & 1) }
        }

        private mutating func place() -> (peer: Int64, id: Int32, threadId: Int64?)? {
            guard let peer = self.signed(), let number = self.number(), let id = Int32(exactly: number >> 1) else { return nil }
            guard number & 1 == 1 else { return (peer, id, nil) }
            return self.signed().map { (peer, id, $0) }
        }

        mutating func mention() -> Mention? {
            guard let place = self.place(), let date = self.number().flatMap(Int32.init(exactly:)) else { return nil }
            return Mention(peer: place.peer, threadId: place.threadId, id: place.id, date: date)
        }

        mutating func mark() -> Mark? {
            guard let (peer, maxId, threadId) = self.place() else { return nil }
            guard let rest = self.number(), let unread = self.number().flatMap(Int32.init(exactly:)), let date = self.number().flatMap(Int32.init(exactly:)),
                  let ahead = Int32(exactly: rest), case let (topId, overflow) = maxId.addingReportingOverflow(ahead), !overflow else { return nil }
            return Mark(peer: peer, threadId: threadId, maxId: maxId, unread: unread, topId: topId, date: date)
        }
    }
}

/// The unread counter of a chat after a mark from another device.
public enum GGGhostReadCounter {
    /// `newer` are the messages this device has above the mark's `topId`; `above` those it has above the mark's `maxId`.
    /// The counter never grows: a mark only says that something was read.
    public static func unread(now: Int32, mark: GGGhostReadNote.Mark, localTopId: Int32, newer: Int32, above: Int32) -> Int32 {
        // Messages that have not come yet will be counted when they do.
        let left = localTopId >= mark.topId ? mark.unread + newer : min(mark.unread, above)
        return max(0, min(now, left))
    }
}
