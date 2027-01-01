import XCTest

final class GGGhostSeenMentionsTests: XCTestCase {
    private typealias Note = GGGhostReadNote

    func testOnlyMentionsTheServerCountsAreListed() {
        var seen = GGGhostSeenMentions()
        seen.add("a", id: 30, threadId: 7, date: 1)
        seen.add("a", id: 10, threadId: nil, date: 2)
        seen.add("a", id: 20, threadId: 7, date: 3)
        seen.add("a", id: 20, threadId: 7, date: 4)
        seen.add("b", id: 5, threadId: nil, date: 5)
        XCTAssertEqual(seen.ids("a", threadId: nil), [10, 20, 30])
        XCTAssertEqual(seen.ids("a", threadId: 7), [20, 30])
        XCTAssertEqual(seen.ids("c", threadId: nil), [])
        seen.forget("a", ids: [20, 99], date: 6)
        XCTAssertEqual(seen.ids("a", threadId: nil), [10, 30])
        XCTAssertFalse(seen.contains("a", id: 20))
        XCTAssertTrue(seen.isKnown("a", id: 20))
        XCTAssertFalse(seen.isKnown("a", id: 99))
        // Unseen again and looked at once more.
        seen.add("a", id: 20, threadId: 7, date: 7)
        XCTAssertEqual(seen.ids("a", threadId: nil), [10, 20, 30])
    }

    func testTheListStaysSmallAndKeepsTheNewest() {
        var seen = GGGhostSeenMentions()
        for id in 1 ... 4000 as ClosedRange<Int32> { seen.add("\(id % 7)", id: id, threadId: nil, date: 1_790_000_000 + id) }
        XCTAssertLessThanOrEqual(seen.chats.values.reduce(0) { $0 + $1.count }, GGGhostSeenMentions.maxEntries)
        for id in 3000 ... 4000 as ClosedRange<Int32> { XCTAssertTrue(seen.contains("\(id % 7)", id: id)) }
        XCTAssertEqual(seen.ids("3", threadId: nil), seen.ids("3", threadId: nil).sorted())
    }

    func testMentionsTravelInTheNoteWithoutPushingTheMarksOut() {
        let marks = (0 ..< 500 as Range<Int64>).map { Note.Mark(peer: -1_000_000_000_000 - $0 * 7919, threadId: nil, maxId: 1_900_000, unread: 3, topId: 1_900_005, date: 1_790_000_000 + Int32($0)) }
        let mentions = (0 ..< 200 as Range<Int32>).map { Note.Mention(peer: -1_002_233_445_566, threadId: $0 % 2 == 0 ? 17 : nil, id: 1_000_000 + $0, date: 1_790_000_000 + $0) }
        let phone = Note(marks, mentions: mentions), text = "Заголовок\n\(Note.tag)\n\(phone.payload)"
        XCTAssertEqual(Note(text: text), phone)
        XCTAssertGreaterThan(phone.marks.count, 80)
        XCTAssertGreaterThan(phone.mentions.count, 25)
        XCTAssertEqual(phone.mentions.first?.id, 1_000_199)
        XCTAssertLessThanOrEqual(phone.payload.count, 3420)
        // The other device sees the same one later, and has one of its own.
        let mac = Note([], mentions: [Note.Mention(peer: -1_002_233_445_566, threadId: 17, id: 1_000_198, date: 1_799_000_000), Note.Mention(peer: 5, threadId: nil, id: 9, date: 1_799_000_000)])
        let merged = phone.merged(with: mac)
        XCTAssertEqual(merged, mac.merged(with: phone))
        XCTAssertTrue(merged.isAhead(of: phone))
        XCTAssertFalse(merged.merged(with: phone).isAhead(of: merged))
        XCTAssertFalse(merged.merged(with: mac).isAhead(of: merged))
        // A version of the app from before the mentions finds its marks; a broken word is no note.
        XCTAssertTrue(phone.payload.split(separator: "\n").last?.hasPrefix("FGR1.") == true)
        XCTAssertNil(Note(text: "\(Note.tag)\nFGM1.gICA\n\(Note(marks).payload)"))
    }

    /// The server counts what it was not told about; the button must show what is unseen here.
    private struct Server {
        var unread = Set<Int32>()
    }

    func testTheButtonGoesAndComesBackOnlyForANewMention() {
        var server = Server(), seen = GGGhostSeenMentions(), members = Set<Int32>()
        func count() -> Int {
            let ids = seen.ids("a", threadId: nil)
            let counted = ggSeenMentionsStillCounted(count: server.unread.count, seen: ids.count, members: members.count)
            seen.forget("a", ids: Array(ids.prefix(ids.count - counted)), date: 0)
            return server.unread.count - counted
        }
        func arrive(_ id: Int32) { server.unread.insert(id); members.insert(id) }
        func see(_ id: Int32) { members.remove(id); seen.add("a", id: id, threadId: nil, date: 0) }
        arrive(1)
        XCTAssertEqual(count(), 1)
        see(1)
        XCTAssertEqual(count(), 0)
        XCTAssertEqual(count(), 0)
        arrive(2); arrive(3)
        XCTAssertEqual(count(), 2)
        see(3)
        XCTAssertEqual(count(), 1)
        see(2)
        XCTAssertEqual(count(), 0)
        // The first one was read on the server from another app, and a new one came.
        server.unread.remove(1)
        arrive(4)
        XCTAssertEqual(count(), 1)
        see(4)
        XCTAssertEqual(count(), 0)
        XCTAssertEqual(seen.ids("a", threadId: nil), [2, 3, 4])
        // Everything was read there.
        server.unread = []
        XCTAssertEqual(count(), 0)
        XCTAssertEqual(seen.ids("a", threadId: nil), [])
        arrive(5)
        XCTAssertEqual(count(), 1)
        // A fresh start knows no members.
        XCTAssertEqual(ggSeenMentionsStillCounted(count: 3, seen: 2, members: nil), 2)
        XCTAssertEqual(ggSeenMentionsStillCounted(count: 1, seen: 2, members: nil), 1)
    }
}
