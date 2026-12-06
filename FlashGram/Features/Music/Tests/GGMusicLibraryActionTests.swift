import Foundation
import SwiftSignalKit
import XCTest

final class GGMusicLibraryActionTests: XCTestCase {
    private struct Snapshot: Equatable {
        let value: [Int]
        let revision: Int
    }

    func testRestoredSnapshotRevokesWithoutIntermediateValueDelivery() {
        let shown = Snapshot(value: [1], revision: 1)
        let restored = Snapshot(value: [1], revision: 3)
        let values = ValuePromise(shown)
        let action = GGMusicLibraryAction(expected: shown, changes: values.get())
        values.set(restored)
        XCTAssertFalse(action.consume(if: restored))
        XCTAssertFalse(action.consume(if: shown))
    }

    func testRetryRejectsEqualContentWithChangedRevisionBeforeUIDelivery() throws {
        let shown = Snapshot(value: [1], revision: 1)
        let restored = Snapshot(value: [1], revision: 3)
        let action = GGMusicLibraryAction(expected: shown, changes: .never())
        XCTAssertTrue(action.consume(if: shown))
        let retry = try XCTUnwrap(action.retryAfterRejectedMutation(if: shown))
        XCTAssertFalse(retry.consume(if: restored))
        XCTAssertNil(retry.retryAfterRejectedMutation(if: shown))
    }

    func testUnchangedConfirmationCanBeConsumedOnlyOnce() {
        let values = ValuePromise([1])
        let action = GGMusicLibraryAction(expected: [1], changes: values.get())
        XCTAssertTrue(action.consume(if: [1]))
        XCTAssertFalse(action.consume(if: [1]))
    }

    func testEffectRecheckDoesNotConsumeOrRenewPermission() {
        let values = ValuePromise([1])
        let action = GGMusicLibraryAction(expected: [1], changes: values.get())
        XCTAssertTrue(action.isCurrent(if: [1]))
        XCTAssertTrue(action.consume(if: [1]))
        XCTAssertTrue(action.isCurrent(if: [1]))
        XCTAssertFalse(action.consume(if: [1]))
        values.set([2])
        values.set([1])
        XCTAssertFalse(action.isCurrent(if: [1]))
    }

    func testEffectRecheckRevokesEqualRestorationBeforeSignalDelivery() {
        let shown = Snapshot(value: [1], revision: 1)
        let restored = Snapshot(value: [1], revision: 3)
        let action = GGMusicLibraryAction(expected: shown, changes: .never())
        XCTAssertTrue(action.consume(if: shown))
        XCTAssertFalse(action.isCurrent(if: restored))
        XCTAssertFalse(action.isCurrent(if: shown))
        XCTAssertNil(action.retryAfterRejectedMutation(if: shown))
    }

    func testNavigationIssuesOneContinuationSharingOriginalPermission() throws {
        let values = ValuePromise([1])
        let action = GGMusicLibraryAction(expected: [1], changes: values.get())
        XCTAssertNil(action.continuationAfterNavigation(if: [1]))
        XCTAssertTrue(action.consume(if: [1]))
        let continuation = try XCTUnwrap(action.continuationAfterNavigation(if: [1]))
        XCTAssertNil(action.continuationAfterNavigation(if: [1]))
        XCTAssertNil(action.retryAfterRejectedMutation(if: [1]))
        XCTAssertTrue(continuation.consume(if: [1]))
        let retry = try XCTUnwrap(continuation.retryAfterRejectedMutation(if: [1]))
        values.set([])
        values.set([1])
        XCTAssertFalse(action.isCurrent(if: [1]))
        XCTAssertFalse(continuation.isCurrent(if: [1]))
        XCTAssertFalse(retry.consume(if: [1]))
    }

    func testDismissalRestorationCannotIssueNavigationContinuation() {
        let shown = Snapshot(value: [1], revision: 1)
        let restored = Snapshot(value: [1], revision: 3)
        let action = GGMusicLibraryAction(expected: shown, changes: .never())
        XCTAssertTrue(action.consume(if: shown))
        XCTAssertNil(action.continuationAfterNavigation(if: restored))
        XCTAssertNil(action.continuationAfterNavigation(if: shown))
    }

    func testNavigationContinuationKeepsObservationAfterPickerActionRelease() throws {
        let values = ValuePromise([1])
        var action: GGMusicLibraryAction<[Int]>? = GGMusicLibraryAction(expected: [1], changes: values.get())
        XCTAssertTrue(action!.consume(if: [1]))
        let continuation = try XCTUnwrap(action!.continuationAfterNavigation(if: [1]))
        weak var weakAction = action
        action = nil
        XCTAssertNil(weakAction)
        values.set([])
        values.set([1])
        XCTAssertFalse(continuation.consume(if: [1]))
    }

    func testChangedInitialValueRejectsConfirmation() {
        let values = ValuePromise([2])
        let action = GGMusicLibraryAction(expected: [1], changes: values.get())
        XCTAssertFalse(action.consume(if: [1]))
    }

    func testRemovalAndIdenticalRecreationNeverRevivesConfirmation() {
        let values = ValuePromise([1])
        let action = GGMusicLibraryAction(expected: [1], changes: values.get())
        values.set([])
        values.set([1])
        XCTAssertFalse(action.consume(if: [1]))
    }

    func testReplacementAndRestorationNeverRevivesConfirmation() {
        let values = ValuePromise([1])
        let action = GGMusicLibraryAction(expected: [1], changes: values.get())
        values.set([2])
        values.set([1])
        XCTAssertFalse(action.consume(if: [1]))
    }

    func testWriterThreadRevokesTransientChangeWithoutUIDelivery() {
        let values = ValuePromise([1])
        let action = GGMusicLibraryAction(expected: [1], changes: values.get())
        DispatchQueue(label: "GGMusicLibraryActionTests.writer").sync {
            values.set([])
            values.set([1])
        }
        XCTAssertFalse(action.consume(if: [1]))
    }

    func testCurrentStoreMismatchRevokesEvenWithoutSignalDelivery() {
        let action = GGMusicLibraryAction(expected: [1], changes: .never())
        XCTAssertFalse(action.consume(if: [2]))
        XCTAssertFalse(action.consume(if: [1]))
    }

    func testRepeatedIdenticalPublicationDoesNotRevokeConfirmation() {
        let values = ValuePromise([1])
        let action = GGMusicLibraryAction(expected: [1], changes: values.get())
        values.set([1])
        XCTAssertTrue(action.consume(if: [1]))
    }

    func testRejectedMutationIssuesOnlyOneFreshAttempt() throws {
        let values = ValuePromise([1])
        let action = GGMusicLibraryAction(expected: [1], changes: values.get())
        XCTAssertNil(action.retryAfterRejectedMutation(if: [1]), "An unconsumed action cannot be cloned")
        XCTAssertTrue(action.consume(if: [1]))
        let retry = try XCTUnwrap(action.retryAfterRejectedMutation(if: [1]))
        XCTAssertNil(action.retryAfterRejectedMutation(if: [1]))
        XCTAssertFalse(action.consume(if: [1]))
        XCTAssertTrue(retry.consume(if: [1]))
        XCTAssertFalse(retry.consume(if: [1]))
    }

    func testRejectedMutationCannotRetryAfterTransientLibraryChange() {
        let values = ValuePromise([1])
        let action = GGMusicLibraryAction(expected: [1], changes: values.get())
        XCTAssertTrue(action.consume(if: [1]))
        values.set([])
        values.set([1])
        XCTAssertNil(action.retryAfterRejectedMutation(if: [1]))
    }

    func testRetryInheritsObservationAfterOriginalActionIsReleased() throws {
        let values = ValuePromise([1])
        var original: GGMusicLibraryAction<[Int]>? = GGMusicLibraryAction(expected: [1], changes: values.get())
        XCTAssertTrue(original!.consume(if: [1]))
        let retry = try XCTUnwrap(original!.retryAfterRejectedMutation(if: [1]))
        weak var weakOriginal = original
        original = nil
        XCTAssertNil(weakOriginal)
        values.set([])
        values.set([1])
        XCTAssertFalse(retry.consume(if: [1]))
    }

    func testRetryStoreMismatchRevokesAllAttemptsWithoutSignalDelivery() throws {
        let action = GGMusicLibraryAction(expected: [1], changes: .never())
        XCTAssertTrue(action.consume(if: [1]))
        let retry = try XCTUnwrap(action.retryAfterRejectedMutation(if: [1]))
        XCTAssertNil(retry.retryAfterRejectedMutation(if: [2]))
        XCTAssertFalse(retry.consume(if: [1]))
    }

    func testRetryKeepsSingleSubscriptionUntilLastAttemptIsReleased() {
        var subscriptions = 0
        var disposals = 0
        let changes = Signal<[Int], NoError> { subscriber in
            subscriptions += 1
            subscriber.putNext([1])
            return ActionDisposable { disposals += 1 }
        }
        var action: GGMusicLibraryAction<[Int]>? = GGMusicLibraryAction(expected: [1], changes: changes)
        XCTAssertTrue(action!.consume(if: [1]))
        var retry = action!.retryAfterRejectedMutation(if: [1])
        action = nil
        XCTAssertEqual(subscriptions, 1)
        XCTAssertEqual(disposals, 0)
        XCTAssertTrue(retry!.consume(if: [1]))
        retry = nil
        XCTAssertEqual(disposals, 1)
    }

    func testSubscriptionDoesNotRetainOwnerAndIsDisposedWithIt() {
        var disposed = 0
        let changes = Signal<[Int], NoError> { _ in
            ActionDisposable { disposed += 1 }
        }
        var action: GGMusicLibraryAction<[Int]>? = GGMusicLibraryAction(expected: [1], changes: changes)
        weak var weakAction = action
        action = nil
        XCTAssertNil(weakAction)
        XCTAssertEqual(disposed, 1)
    }
}
