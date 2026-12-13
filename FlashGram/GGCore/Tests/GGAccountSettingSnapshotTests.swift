import Foundation
import SwiftSignalKit
import XCTest

final class GGAccountSettingSnapshotTests: XCTestCase {
    private let account = GGAccountID(rawValue: 1)

    func testUnchangedWritesKeepSnapshotIdentity() {
        let cell = GGAccountValueCell<[Int]>(defaultValue: [])
        let initial = cell.snapshot(for: self.account)
        XCTAssertFalse(cell.update([], for: self.account))
        XCTAssertFalse(cell.update(nil, for: self.account))
        XCTAssertEqual(cell.snapshot(for: self.account), initial)
    }

    func testEqualRestorationHasNewIdentity() {
        let cell = GGAccountValueCell<[Int]>(defaultValue: [])
        cell.update([1], for: self.account)
        let shown = cell.snapshot(for: self.account)
        cell.update([2], for: self.account)
        cell.update([1], for: self.account)
        let restored = cell.snapshot(for: self.account)
        XCTAssertEqual(restored.value, shown.value)
        XCTAssertNotEqual(restored, shown)
    }

    func testConditionalWriteReturnsOwnRevisionAcrossReentrantRestoration() {
        let cell = GGAccountValueCell<[Int]>(defaultValue: [1])
        let shown = cell.snapshot(for: self.account)
        var restored = false
        let reentrantWriter = cell.signal(for: self.account).start(next: { value in
            if value == [2], !restored {
                restored = true
                cell.update([1], for: self.account)
                cell.update([2], for: self.account)
            }
        })
        defer { reentrantWriter.dispose() }

        let committed = cell.updateSnapshot([2], for: self.account, matching: shown)
        let current = cell.snapshot(for: self.account)
        XCTAssertEqual(committed?.value, current.value)
        XCTAssertNotEqual(committed, current)
        XCTAssertNil(cell.updateSnapshot([3], for: self.account, matching: shown))
        XCTAssertEqual(cell.updateSnapshot([2], for: self.account, matching: current), current)
        XCTAssertEqual(cell.snapshot(for: self.account), current)
    }

    func testNestedRestorationIsVisibleEvenWhenValueSignalSkipsIntermediateChange() {
        let cell = GGAccountValueCell<[Int]>(defaultValue: [1])
        let writer = cell.signal(for: self.account).start(next: { value in
            if value == [2] { cell.update([1], for: self.account) }
        })
        defer { writer.dispose() }
        let values = GGSignalRecorder(cell.signal(for: self.account))
        let snapshots = GGSignalRecorder(cell.snapshots(for: self.account))
        defer { values.dispose(); snapshots.dispose() }
        let shown = cell.snapshot(for: self.account)
        cell.update([2], for: self.account)
        XCTAssertEqual(values.values, [[1]], "The intermediate value was superseded before delivery")
        XCTAssertEqual(snapshots.values.count, 2)
        XCTAssertEqual(snapshots.values.last, cell.snapshot(for: self.account))
        XCTAssertEqual(snapshots.values.last?.value, shown.value)
        XCTAssertNotEqual(snapshots.values.last, shown)
    }

    func testAnotherAccountCannotInvalidateSnapshot() {
        let cell = GGAccountValueCell<[Int]>(defaultValue: [])
        let shown = cell.snapshot(for: self.account)
        let snapshots = GGSignalRecorder(cell.snapshots(for: self.account))
        defer { snapshots.dispose() }
        cell.update([2], for: GGAccountID(rawValue: 2))
        XCTAssertEqual(cell.snapshot(for: self.account), shown)
        XCTAssertEqual(snapshots.values, [shown])
        XCTAssertNotEqual(cell.snapshot(for: GGAccountID(rawValue: 2)), shown)
    }

    func testSameValueInAnotherSettingHasDifferentIdentity() {
        let first = GGAccountValueCell<[Int]>(defaultValue: [])
        let second = GGAccountValueCell<[Int]>(defaultValue: [])
        XCTAssertNotEqual(first.snapshot(for: self.account), second.snapshot(for: self.account))
    }

    func testDefaultAccountRemovalInvalidatesSnapshotWithoutLegacyValueDelivery() {
        let cell = GGAccountValueCell<[Int]>(defaultValue: [])
        let shown = cell.snapshot(for: self.account)
        let values = GGSignalRecorder(cell.signal(for: self.account))
        let snapshots = GGSignalRecorder(cell.snapshots(for: self.account))
        defer { values.dispose(); snapshots.dispose() }
        XCTAssertFalse(cell.update(nil, for: self.account, invalidatingSnapshot: true))
        let removed = cell.snapshot(for: self.account)
        XCTAssertEqual(removed.value, shown.value)
        XCTAssertNotEqual(removed, shown)
        XCTAssertEqual(values.values, [[]])
        XCTAssertEqual(snapshots.values, [shown, removed])
        cell.update([], for: self.account)
        XCTAssertEqual(cell.snapshot(for: self.account), removed)
    }

    func testConcurrentWriterRestorationChangesAtomicSnapshot() {
        let cell = GGAccountValueCell<[Int]>(defaultValue: [1])
        let shown = cell.snapshot(for: self.account)
        DispatchQueue(label: "GGAccountSettingSnapshotTests.writer").sync {
            cell.update([2], for: self.account)
            cell.update([1], for: self.account)
        }
        XCTAssertEqual(cell.snapshot(for: self.account).value, shown.value)
        XCTAssertNotEqual(cell.snapshot(for: self.account), shown)
    }

    func testAtomicRestorationRevokesBlockedOlderPublication() {
        let cell = GGAccountValueCell<[Int]>(defaultValue: [1])
        let blocked = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchGroup()
        let account = self.account
        let writer = cell.signal(for: account).start(next: { value in
            if value == [2] {
                blocked.signal()
                // Bounded even if a test assertion/early return prevents the release.
                let _ = release.wait(timeout: .now() + 5.0)
            }
        })
        let snapshots = GGSignalRecorder(cell.snapshots(for: account))
        defer {
            release.signal()
            XCTAssertEqual(finished.wait(timeout: .now() + 5.0), .success)
            writer.dispose()
            snapshots.dispose()
        }
        let initial = cell.snapshot(for: account)
        finished.enter()
        DispatchQueue(label: "GGAccountSettingSnapshotTests.blockedWriter").async {
            cell.update([2], for: account)
            finished.leave()
        }
        guard blocked.wait(timeout: .now() + 2.0) == .success else {
            XCTFail("Writer did not reach publication")
            release.signal()
            XCTAssertEqual(finished.wait(timeout: .now() + 5.0), .success)
            return
        }
        let temporary = cell.snapshot(for: account)
        XCTAssertEqual(temporary.value, [2])
        cell.update([1], for: account)
        let restored = cell.snapshot(for: account)
        XCTAssertEqual(restored.value, initial.value)
        XCTAssertNotEqual(restored, initial)
        XCTAssertNotEqual(restored, temporary)
        release.signal()
        XCTAssertEqual(finished.wait(timeout: .now() + 5.0), .success)
        XCTAssertEqual(snapshots.values, [initial, restored], "The old copied callback must not overwrite the newer revision")
    }

    func testSnapshotSubscriptionDoesNotRetainCell() {
        var cell: GGAccountValueCell<[Int]>? = GGAccountValueCell(defaultValue: [])
        weak var weakCell = cell
        let disposable = cell!.snapshots(for: self.account).start()
        cell = nil
        XCTAssertNil(weakCell)
        disposable.dispose()
    }

    func testNestedSnapshotCallbacksAreSerializedAndCoalesceSupersededPendingValue() {
        let cell = GGAccountValueCell<[Int]>(defaultValue: [1])
        let probe = GGAccountSnapshotProbe()
        let observer = cell.snapshots(for: self.account).start(next: { snapshot in
            probe.begin()
            if snapshot.value == [2] {
                cell.update([3], for: self.account)
                cell.update([4], for: self.account)
            }
            probe.finish(snapshot)
        })
        defer { observer.dispose() }
        cell.update([2], for: self.account)
        XCTAssertEqual(probe.values.map(\.value), [[1], [2], [4]])
        XCTAssertEqual(probe.maximumActive, 1, "Nested writes must not recursively enter the same subscriber")
        XCTAssertEqual(probe.values.last, cell.snapshot(for: self.account))
    }

    func testConcurrentWritersDoNotOvertakeBlockedSnapshotCallback() {
        let cell = GGAccountValueCell<[Int]>(defaultValue: [1])
        let account = self.account
        let probe = GGAccountSnapshotProbe()
        let blocked = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchGroup()
        let observer = cell.snapshots(for: account).start(next: { snapshot in
            probe.begin()
            if snapshot.value == [2] {
                blocked.signal()
                let _ = release.wait(timeout: .now() + 5.0)
            }
            probe.finish(snapshot)
        })
        defer {
            release.signal()
            XCTAssertEqual(finished.wait(timeout: .now() + 5.0), .success)
            observer.dispose()
        }
        finished.enter()
        DispatchQueue(label: "GGAccountSettingSnapshotTests.blockedSnapshot").async {
            cell.update([2], for: account)
            finished.leave()
        }
        guard blocked.wait(timeout: .now() + 2.0) == .success else {
            XCTFail("Snapshot callback did not start")
            return
        }
        cell.update([3], for: account)
        cell.update([4], for: account)
        let latest = cell.snapshot(for: account)
        XCTAssertEqual(latest.value, [4], "Writers must not wait for subscriber code")
        XCTAssertEqual(probe.values.map(\.value), [[1]])
        XCTAssertEqual(probe.maximumActive, 1)
        release.signal()
        guard finished.wait(timeout: .now() + 5.0) == .success else {
            XCTFail("Snapshot drainer did not finish")
            return
        }
        XCTAssertEqual(probe.values.map(\.value), [[1], [2], [4]])
        XCTAssertEqual(probe.values.last, latest)
        XCTAssertEqual(probe.maximumActive, 1)
    }

    func testDisposalDropsQueuedSnapshotWhileCallbackIsRunning() {
        let cell = GGAccountValueCell<[Int]>(defaultValue: [1])
        let account = self.account
        let probe = GGAccountSnapshotProbe()
        let blocked = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchGroup()
        let observer = cell.snapshots(for: account).start(next: { snapshot in
            probe.begin()
            if snapshot.value == [2] {
                blocked.signal()
                let _ = release.wait(timeout: .now() + 5.0)
            }
            probe.finish(snapshot)
        })
        defer {
            release.signal()
            XCTAssertEqual(finished.wait(timeout: .now() + 5.0), .success)
            observer.dispose()
        }
        finished.enter()
        DispatchQueue(label: "GGAccountSettingSnapshotTests.disposeSnapshot").async {
            cell.update([2], for: account)
            finished.leave()
        }
        guard blocked.wait(timeout: .now() + 2.0) == .success else {
            XCTFail("Snapshot callback did not start")
            return
        }
        cell.update([3], for: account)
        observer.dispose()
        cell.update([4], for: account)
        release.signal()
        guard finished.wait(timeout: .now() + 5.0) == .success else {
            XCTFail("Disposed snapshot drainer did not finish")
            return
        }
        XCTAssertEqual(probe.values.map(\.value), [[1], [2]], "Only the already-running callback may finish after disposal")
        XCTAssertEqual(probe.maximumActive, 1)
    }

    func testLateInitialAdmissionCannotFollowNewerSnapshot() {
        let cell = GGAccountValueCell<[Int]>(defaultValue: [1])
        let initial = cell.snapshot(for: self.account)
        cell.update([2], for: self.account)
        let current = cell.snapshot(for: self.account)
        let delivery = GGAccountSnapshotDelivery<[Int]>()
        var values: [GGAccountSettingSnapshot<[Int]>] = []
        delivery.put(current, deliver: { values.append($0) })
        delivery.put(initial, deliver: { values.append($0) })
        delivery.put(current, deliver: { values.append($0) })
        XCTAssertEqual(values, [current])
    }

    func testReplacingPendingSnapshotReleasesValueOutsideDeliveryLock() {
        self.checkPendingRelease(replacing: true)
    }

    func testDisposingPendingSnapshotReleasesValueOutsideDeliveryLock() {
        self.checkPendingRelease(replacing: false)
    }

    private func checkPendingRelease(replacing: Bool) {
        let delivery = GGAccountSnapshotDelivery<GGAccountSnapshotReleaseProbe>()
        let identity = UUID()
        var released = false
        var received: [Int] = []
        func snapshot(_ value: GGAccountSnapshotReleaseProbe, revision: UInt64) -> GGAccountSettingSnapshot<GGAccountSnapshotReleaseProbe> {
            return GGAccountSettingSnapshot(value: value, account: self.account, identity: identity, revision: revision)
        }
        func deliver(_ value: GGAccountSettingSnapshot<GGAccountSnapshotReleaseProbe>) {
            received.append(value.value.id)
            guard value.value.id == 1 else { return }
            var pending: GGAccountSnapshotReleaseProbe? = GGAccountSnapshotReleaseProbe(id: 2, onRelease: {
                released = true
                // A pending value may own settings subscriptions. Releasing it
                // under the unfair lock would recursively acquire that lock here.
                delivery.dispose()
            })
            weak var weakPending = pending
            delivery.put(snapshot(pending!, revision: 2), deliver: deliver)
            pending = nil
            XCTAssertNotNil(weakPending, "The drainer must own the queued snapshot")
            if replacing {
                delivery.put(snapshot(GGAccountSnapshotReleaseProbe(id: 3), revision: 3), deliver: deliver)
            } else {
                delivery.dispose()
            }
            XCTAssertNil(weakPending, "Replacing/disposal must release the pending value promptly")
        }
        delivery.put(snapshot(GGAccountSnapshotReleaseProbe(id: 1), revision: 1), deliver: deliver)
        XCTAssertTrue(released)
        XCTAssertEqual(received, [1], "Reentrant disposal must discard the replacement too")
        delivery.put(snapshot(GGAccountSnapshotReleaseProbe(id: 4), revision: 4), deliver: deliver)
        XCTAssertEqual(received, [1], "Disposal is terminal")
    }
}

private final class GGAccountSnapshotReleaseProbe: Equatable {
    let id: Int
    private let onRelease: () -> Void

    init(id: Int, onRelease: @escaping () -> Void = {}) {
        self.id = id
        self.onRelease = onRelease
    }

    static func == (lhs: GGAccountSnapshotReleaseProbe, rhs: GGAccountSnapshotReleaseProbe) -> Bool {
        return lhs.id == rhs.id
    }

    deinit { self.onRelease() }
}

private final class GGAccountSnapshotProbe {
    private let state = Atomic<(values: [GGAccountSettingSnapshot<[Int]>], active: Int, maximum: Int)>(value: ([], 0, 0))

    func begin() {
        let _ = self.state.modify { state in
            return (state.values, state.active + 1, max(state.maximum, state.active + 1))
        }
    }

    func finish(_ snapshot: GGAccountSettingSnapshot<[Int]>) {
        let _ = self.state.modify { state in
            return (state.values + [snapshot], state.active - 1, state.maximum)
        }
    }

    var values: [GGAccountSettingSnapshot<[Int]>] { return self.state.with { $0.values } }
    var maximumActive: Int { return self.state.with { $0.maximum } }
}
