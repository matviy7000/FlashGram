import Foundation
import XCTest
@testable import Postbox

private final class MergeContextAttribute: MessageAttribute {
    static let register: Void = {
        declareEncodable(MergeContextAttribute.self, f: { MergeContextAttribute(decoder: $0) })
    }()

    let value: String
    var associatedPeerIds: [PeerId] { return [] }

    init(_ value: String) { self.value = value }
    init(decoder: PostboxDecoder) { self.value = decoder.decodeStringForKey("v", orElse: "") }
    func encode(_ encoder: PostboxEncoder) { encoder.encodeString(self.value, forKey: "v") }
}

/// Pins the table plumbing, independently of any TelegramCore media or feature policy.
final class MessageAttributeMergeContextTests: XCTestCase {
    private func checkRewrite(shared: Bool, historyRefresh: Bool, movesTimestamp: Bool = false) throws {
        let _ = MergeContextAttribute.register
        let mediaId = MediaId(namespace: 0, id: 555)
        let id = MessageHistoryTableFixture.messageId(peer: 100, id: 1)
        var contexts: [MessageAttributeMergeContext] = []
        var merges = 0
        let seed = MessageHistoryTableFixture.makeSeedConfiguration(mergeMessageAttributes: { previous, updated in
            merges += 1
            XCTAssertTrue(previous.isEmpty, "preparation must run before preservation can resurrect the old attribute")
            XCTAssertEqual((updated.first as? MergeContextAttribute)?.value, "prepared")
        }, prepareMessageAttributeMerge: { context, previous, updated in
            contexts.append(context)
            XCTAssertEqual((previous.first as? MergeContextAttribute)?.value, "stored")
            XCTAssertEqual((updated.first as? MergeContextAttribute)?.value, "incoming")
            previous.removeAll()
            updated = [MergeContextAttribute("prepared")]
        })
        let fixture = MessageHistoryTableFixture(name: "MessageAttributeMergeContextTests", seedConfiguration: seed)
        defer { fixture.close() }
        let previous = MessageHistoryTableFixture.storeMessage(id: id, timestamp: 1001, media: [FixtureMedia(id: mediaId, label: "old-resource")]).withUpdatedAttributes([MergeContextAttribute("stored")])
        fixture.addMessages([previous])
        if shared {
            fixture.addMessages([MessageHistoryTableFixture.storeMessage(id: MessageHistoryTableFixture.messageId(peer: 100, id: 2), timestamp: 1002, media: [FixtureMedia(id: mediaId, label: "old-resource")])])
            XCTAssertEqual(fixture.referenceCount(mediaId), 2)
        }
        XCTAssertTrue(contexts.isEmpty, "a new message has no previous attributes to prepare")
        let incoming = MessageHistoryTableFixture.storeMessage(id: id, timestamp: movesTimestamp ? 2001 : 1001, text: "new caption", media: [FixtureMedia(id: mediaId, label: "new-resource")]).withUpdatedAttributes([MergeContextAttribute("incoming")])
        if historyRefresh {
            fixture.addMessages([incoming])
        } else {
            fixture.updateMessage(id, message: incoming)
        }
        XCTAssertEqual(merges, 1)
        let context = try XCTUnwrap(contexts.first)
        XCTAssertEqual(contexts.count, 1)
        XCTAssertEqual(context.updatedText, "new caption")
        XCTAssertEqual((context.previousMedia.first as? FixtureMedia)?.label, "old-resource", "capture shared media before its row is updated")
        XCTAssertEqual((context.updatedMedia.first as? FixtureMedia)?.label, "new-resource")
        fixture.transaction { table, _ in
            guard let stored = table.getMessage(MessageIndex(id: id, timestamp: movesTimestamp ? 2001 : 1001)) else { return XCTFail("rewritten message missing") }
            XCTAssertEqual((MessageHistoryTable.renderMessageAttributes(stored).first as? MergeContextAttribute)?.value, "prepared")
            XCTAssertEqual((table.renderMessageMedia(referencedMedia: stored.referencedMedia, embeddedMediaData: stored.embeddedMediaData).first as? FixtureMedia)?.label, "new-resource")
        }
        if shared { XCTAssertEqual(fixture.referenceCount(mediaId), 2) }
    }

    func testEmbeddedMediaEditPreparesAttributesBeforePreservation() throws {
        try self.checkRewrite(shared: false, historyRefresh: false)
    }

    func testSharedMediaEditCapturesOldResourceBeforeUpdatingTheRow() throws {
        try self.checkRewrite(shared: true, historyRefresh: false)
    }

    func testHistoryRefreshUsesTheSamePreparationForEmbeddedAndSharedMedia() throws {
        try self.checkRewrite(shared: false, historyRefresh: true)
        try self.checkRewrite(shared: true, historyRefresh: true)
    }

    func testMovingMessageIndexStillPreparesMediaBoundAttributes() throws {
        try self.checkRewrite(shared: true, historyRefresh: false, movesTimestamp: true)
    }
}
