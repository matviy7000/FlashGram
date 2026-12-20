import Foundation
import XCTest
import SwiftSignalKit
import Postbox
@testable import TelegramCore

/// `FinalStateReplayer.applyReplay` (state-sync seam 5), the one way a final state is replayed, driven directly over
/// the harness's Postbox without a state manager. An applied replay records the messages it deleted in the
/// `MessagesRemovedContext` it was given, inside its own transaction; a replay that `ReplayPolicy.verifiesTransaction`
/// refuses writes nothing and records nothing, and the channel reset's policy replays the same state unverified.
final class FinalStateReplayerTests: StateSyncTestCase {
    private func makeReplayer(_ messagesRemovedContext: MessagesRemovedContext) -> FinalStateReplayer {
        return FinalStateReplayer(accountManager: self.fixture.accountManager, postbox: self.fixture.postbox, accountPeerId: StateSyncFixture.accountPeerId, encryptionProvider: UnusedEncryptionProvider(), auxiliaryMethods: StateSyncFixture.makeAuxiliaryMethods(), messagesRemovedContext: messagesRemovedContext)
    }

    /// A final state built over a snapshot whose account state is `snapshot`: it deletes `id` and moves the account
    /// state to the next pts.
    private func finalState(snapshot: AuthorizedAccountState.State, deleting id: MessageId, globally: Bool = false) -> AccountFinalState {
        let initialState = AccountInitialState(state: snapshot, peerIds: Set(), peerIdsRequiringLocalChatState: Set(), channelStates: [:], peerChatInfos: [:], locallyGeneratedMessageTimestamps: [:], channelsToPollExplicitely: Set())
        var state = AccountMutableState(initialState: initialState, initialPeers: [:], initialReferencedReplyMessageIds: ReferencedReplyMessageIds(), initialReferencedGeneralMessageIds: Set(), initialStoredMessages: Set(), initialStoredStories: [:], initialReadInboxMaxIds: [:], storedMessagesByPeerIdAndTimestamp: [:], initialSentScheduledMessageIds: Set())
        if globally {
            state.deleteMessagesWithGlobalIds([id.id])
        } else {
            state.deleteMessages([id])
        }
        state.updateState(AuthorizedAccountState.State(pts: snapshot.pts + 1, qts: snapshot.qts, date: snapshot.date, seq: snapshot.seq))
        return AccountFinalState(state: state, shouldPoll: false, incomplete: false, discard: false)
    }

    func testAnAppliedReplayRecordsWhatItDeleted() {
        self.fixture.seedAccount(state: self.state(pts: 100))
        let channel = self.seedChannel(300, pts: 50, storedMessageId: 10)
        let deletedId = self.messageId(channel, 10)
        let removed = MessagesRemovedContext()
        let replayer = self.makeReplayer(removed)
        let finalState = self.finalState(snapshot: self.state(pts: 100), deleting: deletedId)

        let deletedIds = self.fixture.transaction { transaction -> [DeletedMessageId]? in
            return replayer.applyReplay(finalState, policy: .verified, removePossiblyDeliveredMessagesUniqueIds: [:], transaction: transaction)?.deletedMessageIds
        } ?? nil

        XCTAssertEqual(deletedIds, [DeletedMessageId.messageId(deletedId)])
        XCTAssertNil(self.fixture.message(deletedId))
        XCTAssertEqual(self.fixture.accountState()?.state?.pts, 101)
        XCTAssertEqual(removed.synchronouslyIsMessageDeletedRemotely(ids: [deletedId]), [deletedId])
        XCTAssertEqual(removed.synchronouslyIsMessageDeletedInteractively(ids: [deletedId]), [deletedId])
    }

    func testRetainedMessagesSurviveReplayAndServerConfirmation() {
        self.fixture.seedAccount(state: self.state(pts: 100))
        let channel = self.seedChannel(749_410_502, pts: 50, storedMessageId: 3401)
        let user = self.seedUserChat(749_410_503)
        let channelMessage = self.messageId(channel, 3401)
        let privateMessage = self.messageId(user, 739_410_503)
        self.fixture.storeMessage(peerId: user, id: privateMessage.id, timestamp: self.baseDate, authorId: user, text: "retained")
        let retainedIds: Set<MessageId> = [channelMessage, privateMessage]

        // Unique fixture ids: this optional hook can remain registered for the other state-sync tests.
        GGUpdateHooks.messagesWillBeDeleted.register { request in
            return retainedIds.intersection(request.ids)
        }

        let removed = MessagesRemovedContext()
        let replayer = self.makeReplayer(removed)
        let channelDeletion = self.finalState(snapshot: self.state(pts: 100), deleting: channelMessage)
        let globalDeletion = self.finalState(snapshot: self.state(pts: 101), deleting: privateMessage, globally: true)

        let removedChannelIds = self.fixture.transaction { transaction -> [DeletedMessageId]? in
            return replayer.applyReplay(channelDeletion, policy: .verified, removePossiblyDeliveredMessagesUniqueIds: [:], transaction: transaction)?.deletedMessageIds
        } ?? nil
        let removedGlobalIds = self.fixture.transaction { transaction -> [DeletedMessageId]? in
            return replayer.applyReplay(globalDeletion, policy: .verified, removePossiblyDeliveredMessagesUniqueIds: [:], transaction: transaction)?.deletedMessageIds
        } ?? nil

        XCTAssertEqual(removedChannelIds, [])
        XCTAssertEqual(removedGlobalIds, [])
        XCTAssertNotNil(self.fixture.message(channelMessage))
        XCTAssertNotNil(self.fixture.message(privateMessage))
        XCTAssertEqual(removed.synchronouslyIsMessageDeletedRemotely(ids: Array(retainedIds)), [])

        let confirmed = self.fixture.transaction { transaction in
            return deleteStoredMessagesAsReceivedDeletion(transaction: transaction, mediaBox: self.fixture.postbox.mediaBox, ids: Array(retainedIds))
        }
        XCTAssertEqual(confirmed, [])
        XCTAssertNotNil(self.fixture.message(channelMessage))
        XCTAssertNotNil(self.fixture.message(privateMessage))
    }

    func testAVerifiedReplayOfAStaleStateIsRefusedAndTheChannelResetPolicyReplaysIt() {
        self.fixture.seedAccount(state: self.state(pts: 105))
        let channel = self.seedChannel(300, pts: 50, storedMessageId: 10)
        let deletedId = self.messageId(channel, 10)
        let removed = MessagesRemovedContext()
        let replayer = self.makeReplayer(removed)
        // Built over pts 100; the stored account state has moved on to 105 since.
        let finalState = self.finalState(snapshot: self.state(pts: 100), deleting: deletedId)

        let refused = self.fixture.transaction { transaction -> Bool in
            return replayer.applyReplay(finalState, policy: .verified, removePossiblyDeliveredMessagesUniqueIds: [:], transaction: transaction) == nil
        }
        XCTAssertEqual(refused, true)
        XCTAssertNotNil(self.fixture.message(deletedId))
        XCTAssertEqual(self.fixture.accountState()?.state?.pts, 105)
        XCTAssertEqual(removed.synchronouslyIsMessageDeletedRemotely(ids: [deletedId]), [])
        XCTAssertEqual(removed.synchronouslyIsMessageDeletedInteractively(ids: [deletedId]), [])

        let deletedIds = self.fixture.transaction { transaction -> [DeletedMessageId]? in
            return replayer.applyReplay(finalState, policy: .unverifiedChannelReset, removePossiblyDeliveredMessagesUniqueIds: [:], transaction: transaction)?.deletedMessageIds
        } ?? nil
        XCTAssertEqual(deletedIds, [DeletedMessageId.messageId(deletedId)])
        XCTAssertNil(self.fixture.message(deletedId))
        XCTAssertEqual(removed.synchronouslyIsMessageDeletedRemotely(ids: [deletedId]), [deletedId])
    }
}
