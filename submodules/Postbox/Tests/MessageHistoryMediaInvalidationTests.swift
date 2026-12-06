import Foundation
import XCTest
@testable import Postbox

final class MessageHistoryMediaInvalidationTests: XCTestCase {
    private let sourceId = MediaId(namespace: 0, id: 901)
    private let destinationId = MediaId(namespace: 0, id: 902)

    private func id(_ value: Int32, peer: Int64 = 100) -> MessageId {
        return MessageHistoryTableFixture.messageId(peer: peer, id: value)
    }

    private func media(_ id: MediaId, _ label: String = "voice-old") -> FixtureMedia {
        return FixtureMedia(id: id, label: label)
    }

    /// Replay the structural operations against the old index set. This catches
    /// insert-before-remove and lost/reordered same-peer side operations.
    private func assertOperations(_ ops: MessageHistoryTableFixture.Operations, initial: Set<MessageIndex>, final: Set<MessageIndex>, file: StaticString = #file, line: UInt = #line) {
        var indices = initial
        for (_, operations) in ops.operationsByPeerId {
            for operation in operations {
                switch operation {
                case let .Remove(removed):
                    for (index, _, _) in removed {
                        XCTAssertNotNil(indices.remove(index), "removed an index absent from the view", file: file, line: line)
                    }
                case let .InsertMessage(message):
                    XCTAssertTrue(indices.insert(message.index).inserted, "inserted at an existing index", file: file, line: line)
                default:
                    break
                }
            }
        }
        XCTAssertEqual(indices, final, file: file, line: line)
    }

    func testEmbeddedReplacementAndRemovalClearPreservedAttributes() throws {
        for remove in [false, true] {
            let policy = MediaAttributeInvalidationFixture()
            let fixture = MessageHistoryTableFixture(name: "EmbeddedInvalidation", seedConfiguration: policy.makeSeedConfiguration())
            defer { fixture.close() }
            let sideId = MediaId(namespace: 0, id: 903)
            fixture.addMessages([MediaAttributeInvalidationFixture.message(self.id(1), media: [self.media(sideId, "unrelated"), self.media(self.sourceId), self.media(self.sourceId)])])
            let before = try XCTUnwrap(MediaAttributeInvalidationFixture.snapshot(fixture, id: self.id(1)))
            let ops = fixture.updateMedia(self.sourceId, media: remove ? nil : self.media(self.sourceId, "voice-new"))
            let after = try XCTUnwrap(MediaAttributeInvalidationFixture.snapshot(fixture, id: self.id(1)))
            XCTAssertNil(after.marker)
            XCTAssertEqual(after.stableId, before.stableId)
            XCTAssertEqual(after.version, before.version + 1)
            XCTAssertEqual(after.media.filter { $0.id == sideId }.map { $0.label }, ["unrelated"])
            XCTAssertEqual(after.media.filter { $0.id == self.sourceId }.map { $0.label }, remove ? [] : ["voice-new", "voice-new"])
            XCTAssertEqual(policy.contexts.count, 1)
            XCTAssertTrue(ops.updatedMedia.keys.contains(self.sourceId))
            XCTAssertEqual(ops.updatedMessageIndices, [MessageIndex(id: self.id(1), timestamp: 1001)])
            if remove {
                XCTAssertNil(ops.updatedMedia[self.sourceId]!)
                XCTAssertNil(fixture.mediaEntry(self.sourceId))
            }
            let indices: Set<MessageIndex> = [MessageIndex(id: self.id(1), timestamp: 1001)]
            self.assertOperations(ops, initial: indices, final: indices)
        }
    }

    func testSharedMetadataRefreshDoesNotPrepareAttributesOrRewriteHistory() throws {
        let policy = MediaAttributeInvalidationFixture()
        let fixture = MessageHistoryTableFixture(name: "MetadataFastPath", seedConfiguration: policy.makeSeedConfiguration())
        defer { fixture.close() }
        fixture.addMessages((1 ... 2).map { MediaAttributeInvalidationFixture.message(self.id(Int32($0)), media: [self.media(self.sourceId, "voice-old|old-name")]) })
        let before = try XCTUnwrap(MediaAttributeInvalidationFixture.snapshot(fixture, id: self.id(1)))
        let ops = fixture.updateMedia(self.sourceId, media: self.media(self.sourceId, "voice-old|new-name"))
        let after = try XCTUnwrap(MediaAttributeInvalidationFixture.snapshot(fixture, id: self.id(1)))
        XCTAssertTrue(policy.contexts.isEmpty)
        XCTAssertTrue(ops.operationsByPeerId.isEmpty)
        XCTAssertTrue(ops.updatedMessageIndices.isEmpty)
        XCTAssertEqual(after.version, before.version)
        XCTAssertEqual(after.marker, before.marker)
        XCTAssertEqual(after.media.map { $0.label }, ["voice-old|new-name"])
        XCTAssertEqual(fixture.referenceCount(self.sourceId), 2)
    }

    func testSharedReplacementAndRemovalVisitEveryOwnerAcrossPageBoundaries() {
        for remove in [false, true] {
            let policy = MediaAttributeInvalidationFixture()
            let fixture = MessageHistoryTableFixture(name: "PagedInvalidation", seedConfiguration: policy.makeSeedConfiguration())
            defer { fixture.close() }
            let owners = (Int32(1) ... Int32(513)).map { self.id($0) }
            let unrelated = self.id(1, peer: 101)
            fixture.addMessages(owners.map { MediaAttributeInvalidationFixture.message($0, media: [self.media(self.sourceId)]) } + [MediaAttributeInvalidationFixture.message(unrelated, media: [self.media(self.destinationId)])])
            let ops = fixture.updateMedia(self.sourceId, media: remove ? nil : self.media(self.sourceId, "voice-new"))
            XCTAssertEqual(policy.contexts.count, owners.count, "each page boundary must be visited once")
            XCTAssertEqual(Set(policy.contexts.map { $0.updatedText }).count, owners.count)
            XCTAssertEqual(ops.updatedMessageIndices.count, owners.count)
            fixture.transaction { table, _ in
                for id in owners {
                    guard let message = table.getMessage(MessageIndex(id: id, timestamp: 1000 + id.id)) else { XCTFail("owner missing"); continue }
                    let snapshot = MediaAttributeInvalidationFixture.Snapshot(message, table: table)
                    XCTAssertNil(snapshot.marker)
                    XCTAssertEqual(snapshot.media.map { $0.label }, remove ? [] : ["voice-new"])
                    XCTAssertEqual(snapshot.references, remove ? [] : [self.sourceId])
                }
            }
            XCTAssertEqual(MediaAttributeInvalidationFixture.snapshot(fixture, id: unrelated)?.marker, "transcript-1")
            if remove {
                XCTAssertNil(fixture.mediaEntry(self.sourceId))
                XCTAssertTrue(ops.updatedMedia.keys.contains(self.sourceId))
                XCTAssertNil(ops.updatedMedia[self.sourceId]!)
            } else {
                XCTAssertEqual(fixture.referenceCount(self.sourceId), owners.count)
            }
            let indices = Set((owners + [unrelated]).map { MessageIndex(id: $0, timestamp: 1000 + $0.id) })
            self.assertOperations(ops, initial: indices, final: indices)
        }
    }

    func testEditAndHistoryRefreshPrepareCurrentAndOtherPeersExactlyOnce() throws {
        for historyRefresh in [false, true] {
            for movesTimestamp in [false, true] {
                let policy = MediaAttributeInvalidationFixture()
                let fixture = MessageHistoryTableFixture(name: "RewriteSideOwners", seedConfiguration: policy.makeSeedConfiguration())
                defer { fixture.close() }
                let owners = [self.id(1), self.id(2), self.id(3, peer: 101)]
                fixture.addMessages(owners.map { MediaAttributeInvalidationFixture.message($0, media: [self.media(self.sourceId)]) })
                let before = owners.map { MediaAttributeInvalidationFixture.snapshot(fixture, id: $0) }
                let timestamp: Int32 = movesTimestamp ? 2001 : 1001
                let incoming = MediaAttributeInvalidationFixture.message(owners[0], media: [self.media(self.sourceId, "voice-new")], timestamp: timestamp, text: "edited", marked: false)
                let ops = historyRefresh ? fixture.addMessages([incoming]) : fixture.updateMessage(owners[0], message: incoming)
                XCTAssertEqual(policy.contexts.count, 3)
                XCTAssertEqual(policy.contexts.filter { $0.updatedText == "edited" }.count, 1, "the current rewrite must be excluded from the shared scan")
                XCTAssertTrue(policy.contexts.allSatisfy { ($0.previousMedia.first as? FixtureMedia)?.label == "voice-old" })
                for (offset, id) in owners.enumerated() {
                    let after = try XCTUnwrap(MediaAttributeInvalidationFixture.snapshot(fixture, id: id, timestamp: offset == 0 ? timestamp : nil))
                    XCTAssertNil(after.marker)
                    XCTAssertEqual(after.media.map { $0.label }, ["voice-new"])
                    XCTAssertEqual(after.version, try XCTUnwrap(before[offset]).version + 1)
                }
                XCTAssertEqual(fixture.referenceCount(self.sourceId), 3)
                let initial = Set(owners.map { MessageIndex(id: $0, timestamp: 1000 + $0.id) })
                var final = initial
                final.remove(MessageIndex(id: owners[0], timestamp: 1001))
                final.insert(MessageIndex(id: owners[0], timestamp: timestamp))
                self.assertOperations(ops, initial: initial, final: final)
            }
        }
    }

    private func checkMigration(sharedSource: Bool, destinationOwners: Int, overlap: Bool = false) throws {
        let policy = MediaAttributeInvalidationFixture()
        let fixture = MessageHistoryTableFixture(name: "MediaIdMigration", seedConfiguration: policy.makeSeedConfiguration())
        defer { fixture.close() }
        let sideIds = (Int64(910) ... Int64(912)).map { MediaId(namespace: 0, id: $0) }
        var owners: [(MessageId, [Media])] = [(self.id(1), [self.media(sideIds[0], "before"), self.media(self.sourceId), self.media(sideIds[1], "between"), self.media(self.sourceId), self.media(self.sourceId), self.media(sideIds[2], "after")])]
        if sharedSource { owners.append((self.id(2), [self.media(self.sourceId), self.media(self.sourceId)])) }
        if destinationOwners >= 1 { owners.append((self.id(3, peer: 101), [self.media(self.destinationId, "voice-destination"), self.media(self.destinationId, "voice-destination")])) }
        if destinationOwners >= 2 { owners.append((self.id(4, peer: 101), [self.media(self.destinationId, "voice-destination")])) }
        if overlap { owners.append((self.id(5), [self.media(self.sourceId), self.media(self.destinationId, "voice-destination"), self.media(self.sourceId)])) }
        fixture.addMessages(owners.map { MediaAttributeInvalidationFixture.message($0.0, media: $0.1) })
        let oldCount = owners.reduce(0) { $0 + $1.1.filter { $0.id == self.sourceId || $0.id == self.destinationId }.count }
        let ops = fixture.updateMedia(self.sourceId, media: self.media(self.destinationId, "voice-new"))
        XCTAssertNil(fixture.mediaEntry(self.sourceId))
        XCTAssertEqual(fixture.referenceCount(self.destinationId), oldCount)
        for (id, previousMedia) in owners {
            let after = try XCTUnwrap(MediaAttributeInvalidationFixture.snapshot(fixture, id: id))
            XCTAssertNil(after.marker)
            XCTAssertFalse(after.references.contains(self.sourceId))
            XCTAssertEqual(after.media.filter { $0.id == self.destinationId }.map { $0.label }, Array(repeating: "voice-new", count: previousMedia.filter { $0.id == self.sourceId || $0.id == self.destinationId }.count))
        }
        let source = try XCTUnwrap(MediaAttributeInvalidationFixture.snapshot(fixture, id: self.id(1)))
        XCTAssertEqual(source.media.filter { sideIds.contains($0.id!) }.map { $0.label }, ["before", "between", "after"], "promotion must copy full unrelated payloads in order")
        XCTAssertTrue(ops.updatedMedia.keys.contains(self.sourceId))
        XCTAssertTrue(ops.updatedMedia.keys.contains(self.destinationId))
        let indices = Set(owners.map { MessageIndex(id: $0.0, timestamp: 1000 + $0.0.id) })
        self.assertOperations(ops, initial: indices, final: indices)
        var remaining = oldCount
        for (id, previousMedia) in owners {
            fixture.removeMessages([id])
            remaining -= previousMedia.filter { $0.id == self.sourceId || $0.id == self.destinationId }.count
            if remaining == 0 {
                XCTAssertNil(fixture.mediaEntry(self.destinationId), "last owner must free the migrated row")
            } else {
                XCTAssertEqual(fixture.referenceCount(self.destinationId), remaining)
            }
        }
        for id in sideIds { XCTAssertNil(fixture.mediaEntry(id)) }
    }

    func testEmbeddedSourceMigratesToFreeEmbeddedAndSharedDestinations() throws {
        for destinationOwners in 0 ... 2 { try self.checkMigration(sharedSource: false, destinationOwners: destinationOwners) }
    }

    func testSharedSourceMigratesToFreeEmbeddedAndSharedDestinations() throws {
        for destinationOwners in 0 ... 2 { try self.checkMigration(sharedSource: true, destinationOwners: destinationOwners) }
    }

    func testMigrationMergesDuplicateSourceAndDestinationOccurrencesInOneOwner() throws {
        try self.checkMigration(sharedSource: true, destinationOwners: 2, overlap: true)
    }

    func testSeveralReplacementsAndRemovalInOneTransactionKeepOperationsOrdered() throws {
        let policy = MediaAttributeInvalidationFixture()
        let fixture = MessageHistoryTableFixture(name: "SeveralMediaUpdates", seedConfiguration: policy.makeSeedConfiguration())
        defer { fixture.close() }
        let unrelatedId = MediaId(namespace: 0, id: 903)
        let owners = [self.id(1), self.id(2), self.id(3, peer: 101)]
        fixture.addMessages([
            MediaAttributeInvalidationFixture.message(owners[0], media: [self.media(self.sourceId), self.media(self.destinationId, "voice-embedded"), self.media(self.sourceId)]),
            MediaAttributeInvalidationFixture.message(owners[1], media: [self.media(self.sourceId)]),
            MediaAttributeInvalidationFixture.message(owners[2], media: [self.media(unrelatedId, "unrelated")])
        ])
        let before = try owners.map { try XCTUnwrap(MediaAttributeInvalidationFixture.snapshot(fixture, id: $0)) }
        let ops = fixture.transaction { table, ops in
            table.updateMedia(self.destinationId, media: self.media(self.destinationId, "voice-embedded-new"), operationsByPeerId: &ops.operationsByPeerId, updatedMedia: &ops.updatedMedia, updatedMessageIndices: &ops.updatedMessageIndices)
            table.updateMedia(self.sourceId, media: self.media(self.sourceId, "voice-shared-new"), operationsByPeerId: &ops.operationsByPeerId, updatedMedia: &ops.updatedMedia, updatedMessageIndices: &ops.updatedMessageIndices)
            table.updateMedia(self.sourceId, media: nil, operationsByPeerId: &ops.operationsByPeerId, updatedMedia: &ops.updatedMedia, updatedMessageIndices: &ops.updatedMessageIndices)
            return ops
        }
        let after = try owners.map { try XCTUnwrap(MediaAttributeInvalidationFixture.snapshot(fixture, id: $0)) }
        XCTAssertEqual(after[0].media.map { $0.label }, ["voice-embedded-new"])
        XCTAssertTrue(after[1].media.isEmpty)
        XCTAssertNil(after[0].marker)
        XCTAssertNil(after[1].marker)
        XCTAssertEqual(after[2].marker, before[2].marker)
        XCTAssertEqual(after.map { $0.stableId }, before.map { $0.stableId })
        XCTAssertEqual(after.map { $0.version }, [before[0].version + 2, before[1].version + 2, before[2].version])
        XCTAssertEqual(policy.contexts.count, 5)
        XCTAssertEqual(policy.contexts.suffix(2).flatMap { $0.previousMedia }.compactMap { $0 as? FixtureMedia }.filter { $0.id == self.sourceId }.map { $0.label }, Array(repeating: "voice-shared-new", count: 3))
        XCTAssertNil(fixture.mediaEntry(self.sourceId))
        XCTAssertTrue(ops.updatedMedia.keys.contains(self.sourceId))
        XCTAssertNil(ops.updatedMedia[self.sourceId]!)
        let indices = Set(owners.map { MessageIndex(id: $0, timestamp: 1000 + $0.id) })
        self.assertOperations(ops, initial: indices, final: indices)
    }

    func testChainedMigrationsMergeCollisionsAndCanReuseTheVacatedSourceId() throws {
        for sharedLastDestination in [false, true] {
            let policy = MediaAttributeInvalidationFixture()
            let fixture = MessageHistoryTableFixture(name: "ChainedMediaMigration", seedConfiguration: policy.makeSeedConfiguration())
            defer { fixture.close() }
            let lastId = MediaId(namespace: 0, id: 903)
            var owners: [(MessageId, [Media])] = [
                (self.id(1), [self.media(self.sourceId), self.media(self.destinationId, "voice-destination"), self.media(self.sourceId)]),
                (self.id(2), [self.media(self.sourceId)]),
                (self.id(3, peer: 101), [self.media(self.destinationId, "voice-destination")]),
                (self.id(4, peer: 101), [self.media(lastId, "voice-last"), self.media(lastId, "voice-last")])
            ]
            if sharedLastDestination { owners.append((self.id(5), [self.media(lastId, "voice-last")])) }
            fixture.addMessages(owners.map { MediaAttributeInvalidationFixture.message($0.0, media: $0.1) })
            let totalCount = owners.reduce(0) { $0 + $1.1.count }
            let ops = fixture.transaction { table, ops in
                for (oldId, newId, label) in [(self.sourceId, self.destinationId, "voice-step-one"), (self.destinationId, lastId, "voice-step-two"), (lastId, self.sourceId, "voice-final")] {
                    table.updateMedia(oldId, media: self.media(newId, label), operationsByPeerId: &ops.operationsByPeerId, updatedMedia: &ops.updatedMedia, updatedMessageIndices: &ops.updatedMessageIndices)
                    XCTAssertNil(table.getMedia(oldId))
                    XCTAssertEqual((table.getMedia(newId) as? FixtureMedia)?.label, label)
                }
                return ops
            }
            XCTAssertEqual(fixture.referenceCount(self.sourceId), totalCount)
            XCTAssertNil(fixture.mediaEntry(self.destinationId))
            XCTAssertNil(fixture.mediaEntry(lastId))
            for (id, originalMedia) in owners {
                let snapshot = try XCTUnwrap(MediaAttributeInvalidationFixture.snapshot(fixture, id: id))
                XCTAssertNil(snapshot.marker)
                XCTAssertEqual(snapshot.references, Array(repeating: self.sourceId, count: originalMedia.count))
                XCTAssertEqual(snapshot.media.map { $0.label }, Array(repeating: "voice-final", count: originalMedia.count))
            }
            let indices = Set(owners.map { MessageIndex(id: $0.0, timestamp: 1000 + $0.0.id) })
            self.assertOperations(ops, initial: indices, final: indices)
            var remaining = totalCount
            for (id, originalMedia) in owners {
                fixture.removeMessages([id])
                remaining -= originalMedia.count
                if remaining == 0 {
                    XCTAssertNil(fixture.mediaEntry(self.sourceId))
                } else {
                    XCTAssertEqual(fixture.referenceCount(self.sourceId), remaining)
                }
            }
        }
    }

    func testOrdinaryPromotionPreservesEveryDuplicateAndUnrelatedPayload() throws {
        let fixture = MessageHistoryTableFixture(name: "DuplicatePromotion")
        defer { fixture.close() }
        let sideId = MediaId(namespace: 0, id: 903)
        fixture.addMessages([MediaAttributeInvalidationFixture.message(self.id(1), media: [self.media(self.sourceId), self.media(sideId, "payload"), self.media(self.sourceId)])])
        let before = try XCTUnwrap(MediaAttributeInvalidationFixture.snapshot(fixture, id: self.id(1)))
        fixture.addMessages([MediaAttributeInvalidationFixture.message(self.id(2), media: [self.media(self.sourceId)])])
        let after = try XCTUnwrap(MediaAttributeInvalidationFixture.snapshot(fixture, id: self.id(1)))
        XCTAssertEqual(after.version, before.version, "storage-only promotion does not edit the message")
        XCTAssertEqual(after.marker, before.marker)
        XCTAssertEqual(after.references, [self.sourceId, self.sourceId])
        XCTAssertEqual(after.media.filter { $0.id == sideId }.map { $0.label }, ["payload"])
        XCTAssertEqual(fixture.referenceCount(self.sourceId), 3)
        fixture.removeMessages([self.id(1)])
        XCTAssertEqual(fixture.referenceCount(self.sourceId), 1)
        fixture.removeMessages([self.id(2)])
        XCTAssertNil(fixture.mediaEntry(self.sourceId))
    }
}
