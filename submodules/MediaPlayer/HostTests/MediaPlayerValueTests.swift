import SwiftSignalKit
import XCTest

/// The shipped Promise, Subscriber and MetaDisposable, without an iOS player.
final class MediaPlayerValueTests: XCTestCase {
    func testNestedPublicationRevokesOldValueForRemainingObservers() {
        let value = MediaPlayerValue<Int>()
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

    func testNestedPublicationKeepsLatestCache() {
        let value = MediaPlayerValue<Int>()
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

    func testInvalidationDuringDeliveryRevokesRemainingObserversAndCache() {
        let value = MediaPlayerValue<Int>()
        var received: [Int] = []
        let trigger = value.signal.start(next: { _ in value.invalidate() })
        let observer = value.signal.start(next: { received.append($0) })
        defer { trigger.dispose(); observer.dispose() }

        XCTAssertFalse(value.set(1))
        let late = value.signal.start(next: { received.append($0) })
        defer { late.dispose() }
        XCTAssertTrue(received.isEmpty)
    }

    func testNewPublicationAfterInvalidationIsObservable() {
        let value = MediaPlayerValue<Int>()
        value.set(1)
        value.invalidate()
        var received: [Int] = []
        let observer = value.signal.start(next: { received.append($0) })
        defer { observer.dispose() }

        XCTAssertTrue(value.set(2))
        XCTAssertEqual(received, [2])
    }

    func testRetainedSignalCannotReplayAfterPublisherDeinit() {
        var value: MediaPlayerValue<Int>? = MediaPlayerValue()
        value!.set(1)
        let signal = value!.signal
        weak let weakValue = value
        value = nil
        XCTAssertNil(weakValue)

        var received: [Int] = []
        let observer = signal.start(next: { received.append($0) })
        defer { observer.dispose() }
        XCTAssertTrue(received.isEmpty)
    }

    func testRepeatedValuesAreNotDeduplicated() {
        let value = MediaPlayerValue<Int>()
        var received: [Int] = []
        let observer = value.signal.start(next: { received.append($0) })
        defer { observer.dispose() }

        XCTAssertTrue(value.set(1))
        XCTAssertTrue(value.set(1))
        XCTAssertEqual(received, [1, 1])
    }
}
