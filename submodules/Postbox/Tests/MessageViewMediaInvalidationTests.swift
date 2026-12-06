import Foundation
import XCTest
@testable import Postbox

/// Unlike a table snapshot, these assertions exercise transaction replay in every
/// live message view. Media and locally preserved attributes must change together.
final class MessageViewMediaInvalidationTests: XCTestCase {
    private struct Expected {
        let labels: [String]
        let marker: String?
        let stableId: UInt32
        let version: UInt32
    }

    private func assertMessages(_ messages: [Message], expected: [MessageId: Expected], file: StaticString = #file, line: UInt = #line) {
        XCTAssertEqual(messages.count, expected.count, file: file, line: line)
        XCTAssertEqual(Set(messages.map { $0.id }), Set(expected.keys), file: file, line: line)
        for message in messages {
            guard let state = expected[message.id] else { continue }
            XCTAssertEqual(message.media.compactMap { ($0 as? FixtureMedia)?.label }, state.labels, file: file, line: line)
            XCTAssertEqual(MediaAttributeInvalidationFixture.marker(message), state.marker, file: file, line: line)
            XCTAssertEqual(message.stableId, state.stableId, file: file, line: line)
            XCTAssertEqual(message.stableVersion, state.version, file: file, line: line)
        }
    }

    private func checkMetadataReplacementAndRemoval(shared: Bool) throws {
        let policy = MediaAttributeInvalidationFixture()
        let fixture = PostboxFixture(name: "LiveMediaInvalidation", seedConfiguration: policy.makeSeedConfiguration())
        defer { fixture.close() }
        let mediaId = MediaId(namespace: 0, id: 950)
        let otherId = MediaId(namespace: 0, id: 951)
        let first = MessageHistoryTableFixture.messageId(peer: 100, id: 1)
        let second = MessageHistoryTableFixture.messageId(peer: 100, id: 2)
        let crossPeer = MessageHistoryTableFixture.messageId(peer: 101, id: 3)
        let ids = shared ? [first, second, crossPeer] : [first, second]
        fixture.transaction { transaction in
            let messages = ids.map { id in
                MediaAttributeInvalidationFixture.message(id, media: [FixtureMedia(id: shared || id == first ? mediaId : otherId, label: shared || id == first ? "voice-old|before" : "unrelated")], groupingKey: id.peerId == first.peerId ? 77 : nil)
            }
            let _ = transaction.addMessages(messages, location: .Random)
        }
        let single = fixture.observeMessage(first)
        let multiple = fixture.observe(.messages(Set(ids)), as: MessagesView.self)
        let history = fixture.observeHistory(peerId: first.peerId, additionalData: [])
        let group = fixture.observe(.messageGroup(id: first), as: MessageGroupView.self)
        let crossHistory = shared ? fixture.observeHistory(peerId: crossPeer.peerId, additionalData: []) : nil
        let initial = try XCTUnwrap(multiple.waitForValues(count: 1).last).messages
        single.waitForValues(count: 1)
        history.waitForValues(count: 1)
        group.waitForValues(count: 1)
        crossHistory?.waitForValues(count: 1)

        for step in 0 ... 2 {
            let updated: Media? = step == 2 ? nil : FixtureMedia(id: mediaId, label: step == 0 ? "voice-old|metadata" : "voice-new")
            fixture.transaction { transaction in
                let _ = transaction.updateMedia(mediaId, update: updated)
            }
            var expected: [MessageId: Expected] = [:]
            for id in ids {
                let old = try XCTUnwrap(initial[id])
                let affected = shared || id == first
                let labels = affected ? (step == 2 ? [] : [step == 0 ? "voice-old|metadata" : "voice-new"]) : ["unrelated"]
                let delta: UInt32 = affected ? UInt32(shared ? step : step + 1) : 0
                expected[id] = Expected(labels: labels, marker: affected && step > 0 ? nil : "transcript-\(id.id)", stableId: old.stableId, version: old.stableVersion + delta)
            }
            let valueCount = step + 2
            self.assertMessages([try XCTUnwrap(single.waitForValues(count: valueCount).last?.message)], expected: [first: try XCTUnwrap(expected[first])])
            self.assertMessages(Array(try XCTUnwrap(multiple.waitForValues(count: valueCount).last).messages.values), expected: expected)
            let samePeer = expected.filter { $0.key.peerId == first.peerId }
            self.assertMessages(try XCTUnwrap(history.waitForValues(count: valueCount).last).entries.map { $0.message }, expected: samePeer)
            self.assertMessages(try XCTUnwrap(group.waitForValues(count: valueCount).last).messages, expected: samePeer)
            if let crossHistory {
                self.assertMessages(try XCTUnwrap(crossHistory.waitForValues(count: valueCount).last).entries.map { $0.message }, expected: expected.filter { $0.key.peerId == crossPeer.peerId })
            }
        }
    }

    func testEveryLiveViewPreservesMetadataThenClearsEmbeddedTranscriptionOnReplacementAndRemoval() throws {
        try self.checkMetadataReplacementAndRemoval(shared: false)
    }

    func testEveryLiveViewClearsSharedTranscriptionIncludingAnotherPeer() throws {
        try self.checkMetadataReplacementAndRemoval(shared: true)
    }

    func testEveryLiveViewSeesOnlyTheFinalStateOfChainedMigrations() throws {
        let policy = MediaAttributeInvalidationFixture()
        let fixture = PostboxFixture(name: "LiveChainedMigration", seedConfiguration: policy.makeSeedConfiguration())
        defer { fixture.close() }
        let sourceId = MediaId(namespace: 0, id: 960)
        let destinationId = MediaId(namespace: 0, id: 961)
        let finalId = MediaId(namespace: 0, id: 962)
        let ids = (Int32(1) ... Int32(3)).map { MessageHistoryTableFixture.messageId(peer: 100, id: $0) }
        fixture.transaction { transaction in
            let _ = transaction.addMessages([
                MediaAttributeInvalidationFixture.message(ids[0], media: [FixtureMedia(id: sourceId, label: "voice-source"), FixtureMedia(id: destinationId, label: "voice-destination"), FixtureMedia(id: sourceId, label: "voice-source")], groupingKey: 77),
                MediaAttributeInvalidationFixture.message(ids[1], media: [FixtureMedia(id: destinationId, label: "voice-destination")], groupingKey: 77),
                MediaAttributeInvalidationFixture.message(ids[2], media: [FixtureMedia(id: finalId, label: "voice-last")])
            ], location: .Random)
        }
        let single = fixture.observeMessage(ids[0])
        let multiple = fixture.observe(.messages(Set(ids)), as: MessagesView.self)
        let history = fixture.observeHistory(peerId: ids[0].peerId, additionalData: [])
        let group = fixture.observe(.messageGroup(id: ids[0]), as: MessageGroupView.self)
        single.waitForValues(count: 1)
        multiple.waitForValues(count: 1)
        history.waitForValues(count: 1)
        group.waitForValues(count: 1)
        fixture.transaction { transaction in
            let _ = transaction.updateMedia(sourceId, update: FixtureMedia(id: destinationId, label: "voice-intermediate"))
            let _ = transaction.updateMedia(destinationId, update: FixtureMedia(id: finalId, label: "voice-final"))
        }
        // Compare each replayed view with the committed database, including its version.
        let stored = try XCTUnwrap(fixture.transaction { transaction in ids.compactMap { transaction.getMessage($0) } })
        let expected = Dictionary(uniqueKeysWithValues: stored.map { message in
            (message.id, Expected(labels: Array(repeating: "voice-final", count: message.id == ids[0] ? 3 : 1), marker: nil, stableId: message.stableId, version: message.stableVersion))
        })
        self.assertMessages([try XCTUnwrap(single.waitForValues(count: 2).last?.message)], expected: [ids[0]: try XCTUnwrap(expected[ids[0]])])
        self.assertMessages(Array(try XCTUnwrap(multiple.waitForValues(count: 2).last).messages.values), expected: expected)
        self.assertMessages(try XCTUnwrap(history.waitForValues(count: 2).last).entries.map { $0.message }, expected: expected)
        self.assertMessages(try XCTUnwrap(group.waitForValues(count: 2).last).messages, expected: expected.filter { $0.key != ids[2] })
        for recorderCount in [single.values.count, multiple.values.count, history.values.count, group.values.count] {
            XCTAssertEqual(recorderCount, 2, "intermediate states must not be delivered outside the transaction")
        }
    }
}
