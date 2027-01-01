import XCTest

final class GGGhostReadNoteTests: XCTestCase {
    private typealias Note = GGGhostReadNote

    private func mark(_ peer: Int64, _ maxId: Int32, thread: Int64? = nil, unread: Int32 = 0, top: Int32 = 0, date: Int32 = 1_790_000_000) -> Note.Mark {
        return Note.Mark(peer: peer, threadId: thread, maxId: maxId, unread: unread, topId: top, date: date)
    }

    private func text(_ note: Note) -> String {
        return "FlashGram: прочитане на моїх пристроях\nСлужбова нотатка.\n\(Note.tag)\n\(note.payload)"
    }

    func testNoteSurvivesTheTrip() {
        let note = Note([
            self.mark(777_000, 5), self.mark(-1_002_233_445_566, 1_234_567, unread: 14, top: 1_234_590), self.mark(8_589_934_592 + 42, 900, thread: 17, unread: 3, top: 905),
            self.mark(Int64.min, Int32.max, thread: Int64.min, unread: 0, top: Int32.max, date: Int32.max), self.mark(Int64.max, 1, thread: -5)
        ])
        XCTAssertEqual(note.marks.count, 5)
        XCTAssertEqual(Note(text: self.text(note)), note)
        XCTAssertEqual(Note(text: self.text(Note())), Note())
    }

    func testOtherTextsAreNotNotes() {
        XCTAssertNil(Note(text: "Привіт"))
        XCTAssertNil(Note(text: "\(Note.tag) сам написав"))
        XCTAssertNil(Note(text: Note([self.mark(1, 2)]).payload))
        // Cut by hand.
        XCTAssertNil(Note(text: "\(Note.tag)\n" + String(Note([self.mark(1, 2_000_000)]).payload.dropLast(5))))
    }

    /// Two devices that write at once must agree, whoever was first.
    func testDevicesAgreeInAnyOrder() {
        let phone = Note([self.mark(1, 10, date: 100), self.mark(2, 50, unread: 5, top: 55, date: 200)])
        let mac = Note([self.mark(1, 12, date: 150), self.mark(3, 7, thread: 4, date: 90), self.mark(2, 50, unread: 4, top: 56, date: 190)])
        let merged = phone.merged(with: mac)
        XCTAssertEqual(merged, mac.merged(with: phone))
        XCTAssertEqual(merged.merged(with: phone), merged)
        XCTAssertEqual(merged.marks.first(where: { $0.peer == 1 })?.maxId, 12)
        XCTAssertEqual(merged.marks.first(where: { $0.peer == 2 })?.unread, 4)
        XCTAssertTrue(merged.isAhead(of: phone))
        XCTAssertFalse(phone.isAhead(of: merged))
        XCTAssertFalse(merged.isAhead(of: merged))
    }

    func testFullNoteFitsAMessageAndStopsChanging() {
        func many(_ range: Range<Int64>) -> Note {
            return Note(range.map { self.mark(-1_000_000_000_000 - $0 * 7919, 1_900_000 + Int32($0), thread: $0 % 3 == 0 ? $0 : nil, unread: Int32($0 % 90), top: 1_900_200 + Int32($0), date: 1_790_000_000 + Int32($0)) })
        }
        let phone = many(0 ..< 400), mac = many(300 ..< 900)
        XCTAssertGreaterThan(phone.marks.count, 100)
        XCTAssertLessThanOrEqual(phone.payload.count, 3420)
        XCTAssertEqual(Note(text: self.text(phone)), phone)
        // The newest stay, and neither device goes on rewriting the note.
        XCTAssertEqual(phone.marks.first?.maxId, 1_900_399)
        let merged = phone.merged(with: mac)
        XCTAssertFalse(phone.merged(with: merged).isAhead(of: merged))
        XCTAssertFalse(mac.merged(with: merged).isAhead(of: merged))
    }

    func testCounterFollowsTheOtherDevice() {
        func unread(now: Int32, _ mark: Note.Mark, top: Int32, newer: Int32 = 0, above: Int32) -> Int32 {
            return GGGhostReadCounter.unread(now: now, mark: mark, localTopId: top, newer: newer, above: above)
        }
        // All 14 were read on the phone; then 5 of 12.
        XCTAssertEqual(unread(now: 14, self.mark(1, 114, unread: 0, top: 114), top: 114, above: 0), 0)
        XCTAssertEqual(unread(now: 12, self.mark(1, 105, unread: 7, top: 112), top: 112, above: 7), 7)
        // Two more came since.
        XCTAssertEqual(unread(now: 14, self.mark(1, 105, unread: 7, top: 112), top: 114, newer: 2, above: 9), 9)
        // This device has not received the newest ones yet.
        XCTAssertEqual(unread(now: 3, self.mark(1, 105, unread: 7, top: 112), top: 107, above: 2), 2)
        // It never grows.
        XCTAssertEqual(unread(now: 1, self.mark(1, 105, unread: 7, top: 112), top: 112, above: 7), 1)
    }

    /// A device in ghost mode: the server knows nothing of what it reads.
    private struct Device {
        var kept: [Int64: Note.Mark] = [:]
        var readUpTo: [Int64: Int32] = [:]
        var unread: [Int64: Int32] = [:]
        var top: [Int64: Int32] = [:]

        mutating func receive(_ peer: Int64, messages: Int32) {
            self.top[peer, default: 0] += messages
            self.unread[peer, default: 0] += messages
        }

        mutating func read(_ peer: Int64, _ count: Int32, date: Int32) {
            self.unread[peer]! -= count
            self.readUpTo[peer] = self.top[peer]! - self.unread[peer]!
            self.kept[peer] = Note.Mark(peer: peer, threadId: nil, maxId: self.readUpTo[peer]!, unread: self.unread[peer]!, topId: self.top[peer]!, date: date)
        }

        mutating func apply(_ note: Note) {
            for mark in note.marks where mark.maxId > (self.readUpTo[mark.peer] ?? 0) {
                let top = self.top[mark.peer] ?? 0
                self.readUpTo[mark.peer] = mark.maxId
                self.unread[mark.peer] = GGGhostReadCounter.unread(now: self.unread[mark.peer] ?? 0, mark: mark, localTopId: top, newer: max(0, top - mark.topId), above: max(0, top - mark.maxId))
            }
        }

        /// What this device writes over the note it sees, nil when it has nothing to add.
        func write(over note: Note) -> Note? {
            let merged = note.merged(with: Note(Array(self.kept.values)))
            return merged.isAhead(of: note) ? merged : nil
        }
    }

    func testBothDevicesInGhostModeShowTheSame() {
        var phone = Device(), mac = Device(), note = Note()
        func arrive(_ peer: Int64, _ count: Int32) {
            phone.receive(peer, messages: count)
            mac.receive(peer, messages: count)
        }
        func settle(file: StaticString = #filePath, line: UInt = #line) {
            for _ in 0 ..< 10 {
                phone.apply(note)
                mac.apply(note)
                if let next = phone.write(over: note) { note = next } else if let next = mac.write(over: note) { note = next } else { break }
            }
            XCTAssertNil(phone.write(over: note), file: file, line: line)
            XCTAssertNil(mac.write(over: note), file: file, line: line)
            XCTAssertEqual(phone.unread, mac.unread, file: file, line: line)
            XCTAssertEqual(phone.readUpTo, mac.readUpTo, file: file, line: line)
        }
        arrive(1, 12); arrive(2, 14); arrive(3, 15)
        // Five of twelve on the phone.
        phone.read(1, 5, date: 1)
        settle()
        XCTAssertEqual(mac.unread, [1: 7, 2: 14, 3: 15])
        // The rest of them on the Mac.
        mac.read(1, 7, date: 2)
        mac.read(2, 14, date: 3)
        settle()
        XCTAssertEqual(phone.unread, [1: 0, 2: 0, 3: 15])
        // Both read at once, and the Mac's note replaces the phone's.
        arrive(1, 3); arrive(2, 4)
        phone.read(1, 3, date: 4)
        mac.read(2, 2, date: 5)
        let seen = note
        note = phone.write(over: seen)!
        note = mac.write(over: seen)!
        settle()
        XCTAssertEqual(phone.unread, [1: 0, 2: 2, 3: 15])
        // New messages are unread on both again.
        arrive(1, 1)
        settle()
        XCTAssertEqual(mac.unread, [1: 1, 2: 2, 3: 15])
    }
}
