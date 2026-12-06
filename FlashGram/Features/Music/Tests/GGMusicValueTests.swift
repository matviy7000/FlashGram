import Foundation
import SwiftSignalKit
import XCTest

/// Uses the shipped synchronous Promise; no network, UIKit or AccountContext.
final class GGMusicValueTests: XCTestCase {
    func testNestedPublicationSkipsOuterValueForRemainingObservers() {
        let value = GGMusicValue<Int>()
        var first: [Int] = []
        var second: [Int] = []
        let trigger = value.signal.start(next: { next in
            first.append(next)
            if next == 1 { XCTAssertTrue(value.set(2)) }
        })
        let observer = value.signal.start(next: { second.append($0) })
        defer { trigger.dispose(); observer.dispose() }

        XCTAssertFalse(value.set(1))
        XCTAssertTrue(value.set(3))
        XCTAssertEqual(first, [1, 2, 3])
        XCTAssertEqual(second, [2, 3])
    }

    func testLateObserverReplaysNewestNestedPublication() {
        let value = GGMusicValue<Int>()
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

    func testInvalidationRevokesRemainingObserversAndCache() {
        let value = GGMusicValue<Int>()
        var received: [Int] = []
        let trigger = value.signal.start(next: { _ in value.invalidate() })
        let observer = value.signal.start(next: { received.append($0) })
        defer { trigger.dispose(); observer.dispose() }

        XCTAssertFalse(value.set(1))
        let late = value.signal.start(next: { received.append($0) })
        defer { late.dispose() }
        XCTAssertEqual(received, [])
    }

    func testFreshValueAfterRevocationStillPublishes() {
        let value = GGMusicValue(1)
        value.invalidate()
        var received: [Int] = []
        let observer = value.signal.start(next: { received.append($0) })
        defer { observer.dispose() }

        XCTAssertTrue(value.set(2))
        XCTAssertEqual(received, [2])
    }

    func testNilAndRepeatedValuesAreValidSnapshots() {
        let value = GGMusicValue<Int?>(nil)
        var received: [Int?] = []
        let observer = value.signal.start(next: { received.append($0) })
        defer { observer.dispose() }

        value.set(1)
        value.set(1)
        value.set(nil)
        XCTAssertEqual(received, [nil, 1, 1, nil])
    }

    func testRetainedSignalDoesNotRetainOwnerOrReplayAfterDeinit() {
        var value: GGMusicValue<Int>? = GGMusicValue(1)
        weak var weakValue = value
        let signal = value!.signal
        value = nil
        XCTAssertNil(weakValue)
        var received: [Int] = []
        let observer = signal.start(next: { received.append($0) })
        defer { observer.dispose() }
        XCTAssertEqual(received, [])
    }

    func testDisposedObserverIsNotCalledFromCopiedSubscriberList() {
        let value = GGMusicValue<Int>()
        let removed = MetaDisposable()
        var received: [Int] = []
        let trigger = value.signal.start(next: { _ in removed.dispose() })
        removed.set(value.signal.start(next: { received.append($0) }))
        defer { trigger.dispose(); removed.dispose() }

        XCTAssertTrue(value.set(1))
        XCTAssertEqual(received, [])
    }
}
