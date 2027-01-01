import Foundation

/// The mentions of one chat seen here that the server still counts, because ghost mode told it nothing. Sorted by id.
///
/// A mention the server has read since stays in the list as `isGone`, so that an old note from another device does not
/// bring it back.
public struct GGGhostSeenMention: Codable, Equatable {
    public let id: Int32
    public let threadId: Int64?
    public var date: Int32
    public var isGone: Bool?

    public init(id: Int32, threadId: Int64?, date: Int32, isGone: Bool? = nil) {
        self.id = id
        self.threadId = threadId
        self.date = date
        self.isGone = isGone
    }

    private enum CodingKeys: String, CodingKey {
        case id = "i"
        case threadId = "t"
        case date = "d"
        case isGone = "g"
    }
}

/// Chat → its seen mentions; pure, for the host tests.
public struct GGGhostSeenMentions: Equatable {
    static let maxEntries = 1500
    static let maxAge: Int32 = 365 * 24 * 60 * 60

    public private(set) var chats: [String: [GGGhostSeenMention]]

    public init(_ chats: [String: [GGGhostSeenMention]] = [:]) {
        self.chats = chats
    }

    public func ids(_ chat: String, threadId: Int64?) -> [Int32] {
        return (self.chats[chat] ?? []).filter { $0.isGone != true && (threadId == nil || $0.threadId == threadId) }.map(\.id)
    }

    public func contains(_ chat: String, id: Int32) -> Bool {
        return self.chats[chat]?.contains(where: { $0.id == id && $0.isGone != true }) ?? false
    }

    public func isKnown(_ chat: String, id: Int32) -> Bool {
        return self.chats[chat]?.contains(where: { $0.id == id }) ?? false
    }

    public mutating func add(_ chat: String, id: Int32, threadId: Int64?, date: Int32) {
        var mentions = self.chats[chat] ?? []
        let mention = GGGhostSeenMention(id: id, threadId: threadId, date: date)
        if let index = mentions.firstIndex(where: { $0.id >= id }) {
            if mentions[index].id == id {
                guard mentions[index].isGone == true else { return }
                mentions[index] = mention
            } else {
                mentions.insert(mention, at: index)
            }
        } else {
            mentions.append(mention)
        }
        self.chats[chat] = mentions
        self.trim(now: date)
    }

    public mutating func forget(_ chat: String, ids: [Int32], date: Int32) {
        guard var mentions = self.chats[chat] else { return }
        for index in mentions.indices where mentions[index].isGone != true && ids.contains(mentions[index].id) {
            mentions[index].isGone = true
            mentions[index].date = date
        }
        self.chats[chat] = mentions
    }

    private mutating func trim(now: Int32) {
        guard self.chats.values.reduce(0, { $0 + $1.count }) > GGGhostSeenMentions.maxEntries else { return }
        // The ones the server has read go first, then the oldest.
        let all = self.chats.flatMap { chat, mentions in mentions.map { (chat: chat, mention: $0) } }.sorted { lhs, rhs in
            let lhsGone = lhs.mention.isGone == true, rhsGone = rhs.mention.isGone == true
            return lhsGone != rhsGone ? rhsGone : lhs.mention.date > rhs.mention.date
        }
        var left: [String: [GGGhostSeenMention]] = [:]
        for (chat, mention) in all.prefix(GGGhostSeenMentions.maxEntries * 4 / 5) where now - mention.date < GGGhostSeenMentions.maxAge {
            left[chat, default: []].append(mention)
        }
        self.chats = left.mapValues { $0.sorted { $0.id < $1.id } }
    }
}
