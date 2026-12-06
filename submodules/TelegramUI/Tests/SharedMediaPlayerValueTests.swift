import Foundation
import SwiftSignalKit
import XCTest

/// Uses the shipped Promise/Subscriber/MetaDisposable, not a synchronous-signal mock.
/// Audio, AccountContext and the iOS MediaManager are deliberately not instantiated.
final class SharedMediaPlayerValueTests: XCTestCase {
    func testNestedPublicationSkipsOldValueForRemainingObservers() {
        let value = SharedMediaPlayerValue<Int>()
        var first: [Int] = []
        var second: [Int] = []
        let a = value.signal.start(next: { next in
            first.append(next)
            if next == 1 { XCTAssertTrue(value.set(2)) }
        })
        let b = value.signal.start(next: { second.append($0) })
        defer { a.dispose(); b.dispose() }

        XCTAssertFalse(value.set(1))
        XCTAssertTrue(value.set(3))
        XCTAssertEqual(first, [1, 2, 3])
        XCTAssertEqual(second, [2, 3])
    }

    func testNestedPublicationLeavesNewestCachedValueForLateObserver() {
        let value = SharedMediaPlayerValue<Int>()
        let late = MetaDisposable()
        var received: [Int] = []
        let trigger = value.signal.start(next: { next in
            if next == 1 {
                value.set(2)
                late.set(value.signal.start(next: { received.append($0) }))
            }
        })
        defer { trigger.dispose(); late.dispose() }

        XCTAssertFalse(value.set(1))
        value.set(3)
        XCTAssertEqual(received, [2, 3])
    }

    func testNilIsAValueAndRepeatedStatusesAreNotDeduplicated() {
        let value = SharedMediaPlayerValue<Int?>(nil)
        var received: [Int?] = []
        let observer = value.signal.start(next: { received.append($0) })
        defer { observer.dispose() }

        XCTAssertTrue(value.set(1))
        XCTAssertTrue(value.set(1))
        XCTAssertTrue(value.set(nil))
        XCTAssertEqual(received, [nil, 1, 1, nil])
    }

    func testInvalidateDuringDeliveryRejectsRemainingAndCachedValue() {
        let value = SharedMediaPlayerValue<Int>()
        var second: [Int] = []
        let a = value.signal.start(next: { _ in value.invalidate() })
        let b = value.signal.start(next: { second.append($0) })
        defer { a.dispose(); b.dispose() }

        XCTAssertFalse(value.set(1))
        let late = value.signal.start(next: { second.append($0) })
        defer { late.dispose() }
        XCTAssertEqual(second, [])
    }

    func testFreshPublicationAfterInvalidationCanBeObserved() {
        let value = SharedMediaPlayerValue<Int>(1)
        value.invalidate()
        var received: [Int] = []
        let observer = value.signal.start(next: { received.append($0) })
        defer { observer.dispose() }

        XCTAssertTrue(value.set(2))
        XCTAssertEqual(received, [2])
    }

    func testRetainedSignalCannotReplayStateAfterOwnerDeinitializes() {
        var value: SharedMediaPlayerValue<Int>? = SharedMediaPlayerValue(1)
        weak var weakValue = value
        let signal = value!.signal
        value = nil
        XCTAssertNil(weakValue)
        var received: [Int] = []
        let observer = signal.start(next: { received.append($0) })
        defer { observer.dispose() }
        XCTAssertEqual(received, [])
    }

    func testStateAndAudioSourceSnapshotCannotBeTornByReplacement() {
        let value = SharedMediaPlayerValue<(Int, String)>()
        var sources: [String] = []
        let state = (value.signal |> map { $0.0 }).start(next: { next in
            if next == 1 { value.set((2, "new audio")) }
        })
        let audio = (value.signal |> map { $0.1 }).start(next: { sources.append($0) })
        defer { state.dispose(); audio.dispose() }

        XCTAssertFalse(value.set((1, "obsolete audio")))
        XCTAssertEqual(sources, ["new audio"])
    }

    func testDisposalDuringPublicationSuppressesCopiedObserver() {
        let value = SharedMediaPlayerValue<Int>()
        let removed = MetaDisposable()
        var received: [Int] = []
        let trigger = value.signal.start(next: { _ in removed.dispose() })
        removed.set(value.signal.start(next: { received.append($0) }))
        defer { trigger.dispose(); removed.dispose() }

        XCTAssertTrue(value.set(1))
        XCTAssertEqual(received, [])
    }

    func testSynchronousSourceHandoverKeepsNewLiveSubscription() {
        let value = SharedMediaPlayerValue<Int>()
        let sourceSlot = MetaDisposable()
        let oldLifetime = SharedMediaPlayerGuard()
        let newLifetime = SharedMediaPlayerGuard()
        let newSource = ValuePipe<Int>()
        var oldDisposed = false
        var received: [Int] = []
        let trigger = value.signal.start(next: { next in
            if next == 1 {
                oldLifetime.invalidate()
                value.invalidate()
                let replacement = MetaDisposable()
                sourceSlot.set(replacement)
                replacement.set(newSource.signal().start(next: { next in
                    guard newLifetime.isValid else { return }
                    value.set(next)
                }))
                value.set(2)
            }
        })
        let observer = value.signal.start(next: { received.append($0) })
        defer { oldLifetime.invalidate(); newLifetime.invalidate(); sourceSlot.dispose(); trigger.dispose(); observer.dispose() }

        let oldSource = Signal<Int, NoError> { subscriber in
            subscriber.putNext(1)
            // start() has not returned its disposable yet. Lifetime, not disposal,
            // must reject this emission after the observer installed a replacement.
            subscriber.putNext(99)
            return ActionDisposable { oldDisposed = true }
        }
        let placeholder = MetaDisposable()
        sourceSlot.set(placeholder)
        placeholder.set(oldSource.start(next: { next in
            guard oldLifetime.isValid else { return }
            value.set(next)
        }))

        XCTAssertTrue(oldDisposed)
        newSource.putNext(3)
        XCTAssertEqual(received, [2, 3])
    }

    func testReplacementFromDisposalDoesNotStartObsoleteSource() {
        let value = SharedMediaPlayerValue<Int>()
        let slot = MetaDisposable()
        let middleLifetime = SharedMediaPlayerGuard()
        let latestSource = ValuePipe<Int>()
        var middleSubscriptions = 0
        var received: [Int] = []
        let observer = value.signal.start(next: { received.append($0) })
        defer { slot.dispose(); observer.dispose() }

        slot.set(ActionDisposable {
            middleLifetime.invalidate()
            value.invalidate()
            let latest = MetaDisposable()
            slot.set(latest)
            latest.set(latestSource.signal().start(next: { value.set($0) }))
            value.set(3)
        })
        let middle = MetaDisposable()
        slot.set(middle)
        if middleLifetime.isValid {
            middle.set(Signal<Int, NoError> { subscriber in
                middleSubscriptions += 1
                subscriber.putNext(2)
                return EmptyDisposable
            }.start(next: { value.set($0) }))
        }

        latestSource.putNext(4)
        XCTAssertEqual(middleSubscriptions, 0)
        XCTAssertEqual(received, [3, 4])
    }
}
