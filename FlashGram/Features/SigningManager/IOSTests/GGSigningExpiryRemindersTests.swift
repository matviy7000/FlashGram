import Foundation
import UserNotifications
import XCTest
@testable import GGSigningManager

final class GGSigningExpiryRemindersTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @MainActor
    func testDefaultOffNeverPromptsAndOnlyRemovesOwnedNotifications() async {
        let fixture = self.fixture()
        defer { fixture.cleanup() }
        fixture.client.pending = ["telegram-message", self.source().notificationPrefix + "3"]
        fixture.client.delivered = ["telegram-delivered", self.source().notificationPrefix + "0"]
        fixture.model.materialsChanged(.snapshot([self.source()]))
        await fixture.model.waitForUpdates()
        XCTAssertFalse(fixture.model.enabled)
        XCTAssertEqual(fixture.model.state, .off)
        XCTAssertEqual(fixture.client.permissionCalls, 0)
        XCTAssertEqual(fixture.client.pending, ["telegram-message"])
        XCTAssertEqual(fixture.client.delivered, ["telegram-delivered"])
        XCTAssertTrue(fixture.client.added.isEmpty)
        self.assertScopedRemovals(fixture.client)
    }

    @MainActor
    func testExplicitOptInSchedulesFourMilestonesPerMaterialAndPersistsOnlyTheBoolean() async throws {
        let fixture = self.fixture(authorization: .notDetermined)
        defer { fixture.cleanup() }
        fixture.model.materialsChanged(.snapshot([self.source(), self.source(kind: .profile)]))
        await fixture.model.waitForUpdates()
        XCTAssertEqual(fixture.client.permissionCalls, 0)
        fixture.model.setEnabled(true)
        await fixture.model.waitForUpdates()
        XCTAssertTrue(fixture.model.enabled)
        XCTAssertEqual(fixture.client.permissionCalls, 1)
        XCTAssertEqual(fixture.model.state, .scheduled)
        XCTAssertEqual(fixture.model.scheduledCount, 8)
        XCTAssertEqual(fixture.model.deferredCount, 0)
        XCTAssertTrue(fixture.preferences.bool(forKey: GGSigningExpiryReminders.preferenceKey))
        XCTAssertEqual(Set(fixture.preferences.persistentDomain(forName: fixture.suite)?.keys.map { $0 } ?? []), [GGSigningExpiryReminders.preferenceKey])
        XCTAssertEqual(Set(fixture.client.added.map { $0.daysBeforeExpiry }), [3, 2, 1, 0])
        for reminder in fixture.client.added {
            let request = try GGSigningSystemReminderClient.request(for: reminder)
            let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
            XCTAssertFalse(trigger.repeats)
            XCTAssertEqual(trigger.dateComponents.timeZone?.secondsFromGMT(), 0)
            XCTAssertEqual(trigger.dateComponents.calendar?.date(from: trigger.dateComponents), reminder.fireDate)
            XCTAssertFalse(request.content.title.isEmpty)
            XCTAssertFalse(request.content.body.isEmpty)
            XCTAssertFalse(request.content.body.contains(self.source().id))
            XCTAssertTrue(request.content.userInfo.isEmpty)
            XCTAssertNil(request.content.badge)
            XCTAssertTrue(request.content.categoryIdentifier.isEmpty)
            XCTAssertTrue(request.content.threadIdentifier.isEmpty)
        }
    }

    @MainActor
    func testDeniedOptInDoesNotPersistAndExistingRevokedOptInNeverReprompts() async {
        let fixture = self.fixture(authorization: .notDetermined)
        defer { fixture.cleanup() }
        fixture.client.permissionResult = false
        fixture.model.materialsChanged(.snapshot([self.source()]))
        fixture.model.setEnabled(true)
        await fixture.model.waitForUpdates()
        XCTAssertFalse(fixture.model.enabled)
        XCTAssertEqual(fixture.model.state, .denied)
        XCTAssertFalse(fixture.preferences.bool(forKey: GGSigningExpiryReminders.preferenceKey))
        XCTAssertEqual(fixture.client.permissionCalls, 1)
        XCTAssertTrue(fixture.client.added.isEmpty)

        let existing = self.fixture(enabled: true, authorization: .denied)
        defer { existing.cleanup() }
        existing.client.pending = [self.source().notificationPrefix + "3", "telegram"]
        existing.model.materialsChanged(.snapshot([self.source()]))
        await existing.model.waitForUpdates()
        XCTAssertTrue(existing.model.enabled) // Saved opt-in is distinct from current OS permission.
        XCTAssertEqual(existing.model.state, .denied)
        XCTAssertEqual(existing.client.permissionCalls, 0)
        XCTAssertEqual(existing.client.pending, ["telegram"])
    }

    @MainActor
    func testOptOutDuringPermissionCallbackCannotBeUndoneByALateGrant() async {
        let fixture = self.fixture(authorization: .notDetermined)
        defer { fixture.cleanup() }
        let entered = self.expectation(description: "permission requested")
        let gate = ReminderGate()
        fixture.client.beforePermission = { entered.fulfill(); await gate.wait() }
        fixture.model.materialsChanged(.snapshot([self.source()]))
        fixture.model.setEnabled(true)
        await self.fulfillment(of: [entered], timeout: 5)
        XCTAssertFalse(fixture.preferences.bool(forKey: GGSigningExpiryReminders.preferenceKey))
        fixture.model.setEnabled(false)
        gate.release()
        await fixture.model.waitForUpdates()
        XCTAssertFalse(fixture.model.enabled)
        XCTAssertEqual(fixture.model.state, .off)
        XCTAssertFalse(fixture.preferences.bool(forKey: GGSigningExpiryReminders.preferenceKey))
        XCTAssertTrue(fixture.client.added.isEmpty)
    }

    @MainActor
    func testNewSnapshotDuringInitialAuthorizationReadDoesNotLoseExplicitPromptIntent() async {
        let fixture = self.fixture(authorization: .notDetermined)
        defer { fixture.cleanup() }
        let entered = self.expectation(description: "authorization read")
        let gate = ReminderGate()
        fixture.client.beforeAuthorizationOnce = { entered.fulfill(); await gate.wait() }
        fixture.model.setEnabled(true)
        await self.fulfillment(of: [entered], timeout: 5)
        fixture.model.materialsChanged(.snapshot([self.source()]))
        gate.release()
        await fixture.model.waitForUpdates()
        XCTAssertEqual(fixture.client.permissionCalls, 1)
        XCTAssertEqual(fixture.model.state, .scheduled)
        XCTAssertEqual(fixture.model.scheduledCount, 4)
    }

    @MainActor
    func testSnapshotDuringPermissionGrantUsesLatestMaterialsWithoutReprompting() async throws {
        let fixture = self.fixture(authorization: .notDetermined)
        defer { fixture.cleanup() }
        let entered = self.expectation(description: "permission entered")
        let gate = ReminderGate()
        fixture.client.beforePermission = { entered.fulfill(); await gate.wait() }
        fixture.model.materialsChanged(.snapshot([self.source()]))
        fixture.model.setEnabled(true)
        await self.fulfillment(of: [entered], timeout: 5)
        let latest = self.source(kind: .profile, expiry: self.now.addingTimeInterval(7 * 86_400))
        fixture.model.materialsChanged(.snapshot([latest]))
        gate.release()
        await fixture.model.waitForUpdates()
        let plan = try GGSigningExpiryPlan.make(sources: [latest], now: self.now, foreignRequestCount: 0)
        XCTAssertEqual(fixture.client.permissionCalls, 1)
        XCTAssertEqual(fixture.client.added, plan.reminders)
        XCTAssertEqual(fixture.model.state, .scheduled)
        XCTAssertTrue(fixture.preferences.bool(forKey: GGSigningExpiryReminders.preferenceKey))
    }

    @MainActor
    func testSnapshotDuringPermissionDenialOrErrorConsumesSameOptInIntent() async {
        for throwsError in [false, true] {
            let fixture = self.fixture(authorization: .notDetermined)
            defer { fixture.cleanup() }
            fixture.client.permissionResult = false
            fixture.client.failPermission = throwsError
            fixture.client.pending = [self.source().notificationPrefix + "3", "telegram"]
            let entered = self.expectation(description: "permission entered")
            let gate = ReminderGate()
            fixture.client.beforePermission = { entered.fulfill(); await gate.wait() }
            fixture.model.setEnabled(true)
            await self.fulfillment(of: [entered], timeout: 5)
            fixture.model.materialsChanged(.snapshot([self.source()]))
            gate.release()
            await fixture.model.waitForUpdates()
            XCTAssertFalse(fixture.model.enabled)
            XCTAssertFalse(fixture.preferences.bool(forKey: GGSigningExpiryReminders.preferenceKey))
            XCTAssertEqual(fixture.model.state, throwsError ? .failed : .denied)
            XCTAssertEqual(fixture.client.permissionCalls, 1)
            XCTAssertEqual(fixture.client.pending, ["telegram"])
            fixture.model.refresh()
            await fixture.model.waitForUpdates()
            XCTAssertEqual(fixture.client.permissionCalls, 1)
            XCTAssertTrue(fixture.client.added.isEmpty)
            self.assertScopedRemovals(fixture.client)
        }
    }

    @MainActor
    func testNewOptInAfterOffDuringOldPermissionErrorCanExplicitlyRetry() async {
        let fixture = self.fixture(authorization: .notDetermined)
        defer { fixture.cleanup() }
        let entered = self.expectation(description: "old permission entered")
        let gate = ReminderGate()
        fixture.client.beforePermission = {
            fixture.client.beforePermission = nil
            entered.fulfill()
            await gate.wait()
            throw GGSigningExpiryPlanError.invalidInput
        }
        fixture.model.materialsChanged(.snapshot([self.source()]))
        fixture.model.setEnabled(true)
        await self.fulfillment(of: [entered], timeout: 5)
        fixture.model.setEnabled(false)
        fixture.model.setEnabled(true)
        gate.release()
        await fixture.model.waitForUpdates()
        XCTAssertEqual(fixture.client.permissionCalls, 2)
        XCTAssertTrue(fixture.model.enabled)
        XCTAssertTrue(fixture.preferences.bool(forKey: GGSigningExpiryReminders.preferenceKey))
        XCTAssertEqual(fixture.model.state, .scheduled)
        XCTAssertEqual(fixture.model.scheduledCount, 4)
    }

    @MainActor
    func testSystemRequestRejectsMalformedInputWithoutConstructingARequest() throws {
        let reminder = try XCTUnwrap(GGSigningExpiryPlan.make(sources: [self.source()], now: self.now, foreignRequestCount: 0).reminders.first)
        for invalid in [GGSigningExpiryReminder(identifier: "telegram", kind: reminder.kind, daysBeforeExpiry: 3, fireDate: reminder.fireDate),
                        GGSigningExpiryReminder(identifier: reminder.identifier, kind: .profile, daysBeforeExpiry: 3, fireDate: reminder.fireDate),
                        GGSigningExpiryReminder(identifier: reminder.identifier, kind: reminder.kind, daysBeforeExpiry: 3, fireDate: self.now.addingTimeInterval(0.25))] {
            XCTAssertThrowsError(try GGSigningSystemReminderClient.request(for: invalid)) {
                XCTAssertEqual($0 as? GGSigningExpiryPlanError, .invalidInput)
            }
        }
    }

    @MainActor
    func testOptOutDuringUninterruptibleAddDrainsThenRemovesLateRequest() async {
        let fixture = self.fixture(enabled: true)
        defer { fixture.cleanup() }
        fixture.client.pending = ["telegram"]
        let entered = self.expectation(description: "first add entered")
        let gate = ReminderGate()
        fixture.client.beforeAddOnce = { _ in entered.fulfill(); await gate.wait() }
        fixture.model.materialsChanged(.snapshot([self.source()]))
        await self.fulfillment(of: [entered], timeout: 5)
        fixture.model.setEnabled(false)
        XCTAssertFalse(fixture.preferences.bool(forKey: GGSigningExpiryReminders.preferenceKey))
        gate.release()
        await fixture.model.waitForUpdates()
        XCTAssertEqual(fixture.client.added.count, 1) // System call could not be cancelled.
        XCTAssertEqual(fixture.client.pending, ["telegram"])
        XCTAssertEqual(fixture.client.maximumConcurrentAdds, 1)
        XCTAssertFalse(fixture.model.isUpdating)
        XCTAssertEqual(fixture.model.state, .off)
        self.assertScopedRemovals(fixture.client)
    }

    @MainActor
    func testCommittedRemovalDuringAddCannotResurrectItsScheduleOrDeliveredAlerts() async {
        let fixture = self.fixture(enabled: true)
        defer { fixture.cleanup() }
        let certificate = self.source()
        let profile = self.source(kind: .profile)
        fixture.client.delivered = [certificate.notificationPrefix + "0", "telegram-delivered"]
        let entered = self.expectation(description: "old add entered")
        let gate = ReminderGate()
        fixture.client.beforeAddOnce = { _ in entered.fulfill(); await gate.wait() }
        fixture.model.materialsChanged(.snapshot([certificate, profile]))
        await self.fulfillment(of: [entered], timeout: 5)
        fixture.model.materialsChanged(.remove(.certificate, certificate.id))
        gate.release()
        await fixture.model.waitForUpdates()
        XCTAssertEqual(fixture.model.scheduledCount, 4)
        XCTAssertTrue(fixture.client.pending.allSatisfy { $0.hasPrefix(profile.notificationPrefix) })
        XCTAssertEqual(fixture.client.delivered, ["telegram-delivered"])
        XCTAssertEqual(fixture.client.maximumConcurrentAdds, 1)
        self.assertScopedRemovals(fixture.client)
    }

    @MainActor
    func testUnknownSnapshotPreservesExistingScheduleButKnownRemovalStillCancels() async {
        let fixture = self.fixture(enabled: true)
        defer { fixture.cleanup() }
        let source = self.source()
        fixture.client.pending = [source.notificationPrefix + "3", "telegram"]
        fixture.model.refresh()
        await fixture.model.waitForUpdates()
        XCTAssertEqual(fixture.model.state, .waitingForMaterials)
        XCTAssertEqual(fixture.model.scheduledCount, 1)
        XCTAssertEqual(fixture.client.pending.count, 2)
        XCTAssertTrue(fixture.client.added.isEmpty)
        fixture.model.materialsChanged(.remove(source.kind, source.id))
        await fixture.model.waitForUpdates()
        XCTAssertEqual(fixture.model.state, .waitingForMaterials)
        XCTAssertEqual(fixture.model.scheduledCount, 0)
        XCTAssertEqual(fixture.client.pending, ["telegram"])
        fixture.model.materialsChanged(.snapshot([]))
        await fixture.model.waitForUpdates()
        XCTAssertEqual(fixture.model.state, .scheduled)
        XCTAssertEqual(fixture.model.scheduledCount, 0)
    }

    @MainActor
    func testFailedAddClearsPartialOwnedPlanWithoutTouchingTelegramAndCanRetry() async {
        let fixture = self.fixture(enabled: true)
        defer { fixture.cleanup() }
        fixture.client.pending = ["telegram"]
        fixture.client.failAtAdd = 2
        fixture.model.materialsChanged(.snapshot([self.source()]))
        await fixture.model.waitForUpdates()
        XCTAssertEqual(fixture.model.state, .failed)
        XCTAssertEqual(fixture.model.scheduledCount, 0)
        XCTAssertEqual(fixture.client.pending, ["telegram"])
        XCTAssertTrue(fixture.model.enabled)
        fixture.client.failAtAdd = nil
        fixture.model.refresh()
        await fixture.model.waitForUpdates()
        XCTAssertEqual(fixture.model.state, .scheduled)
        XCTAssertEqual(fixture.model.scheduledCount, 4)
        self.assertScopedRemovals(fixture.client)
    }

    @MainActor
    func testSharedCapacityAndDroppedRequestsAreNotReportedAsFullyScheduled() async {
        let fixture = self.fixture(enabled: true)
        defer { fixture.cleanup() }
        fixture.client.pending = Set((0..<40).map { "telegram-\($0)" })
        let sources = (0..<10).map { self.source(id: String(format: "%064x", $0)) }
        fixture.model.materialsChanged(.snapshot(sources))
        await fixture.model.waitForUpdates()
        XCTAssertEqual(fixture.model.state, .limited)
        XCTAssertEqual(fixture.model.scheduledCount, 24)
        XCTAssertEqual(fixture.model.deferredCount, 16)
        XCTAssertEqual(fixture.client.pending.count, 64)
        self.assertScopedRemovals(fixture.client)

        fixture.client.dropAdds = true
        fixture.model.materialsChanged(.snapshot([self.source()]))
        await fixture.model.waitForUpdates()
        XCTAssertEqual(fixture.model.state, .limited)
        XCTAssertEqual(fixture.model.scheduledCount, 0)
        XCTAssertEqual(fixture.model.deferredCount, 4)
        XCTAssertEqual(fixture.client.pending, Set((0..<40).map { "telegram-\($0)" }))
    }

    @MainActor
    func testSnapshotReplacementAndUpsertRebuildOnlyTheLatestDates() async {
        let fixture = self.fixture(enabled: true)
        defer { fixture.cleanup() }
        fixture.model.materialsChanged(.snapshot([self.source()]))
        await fixture.model.waitForUpdates()
        let changed = self.source(expiry: self.now.addingTimeInterval(7 * 86_400))
        fixture.model.materialsChanged(.upsert(changed))
        fixture.model.refresh()
        await fixture.model.waitForUpdates()
        let expected = try? GGSigningExpiryPlan.make(sources: [changed], now: self.now, foreignRequestCount: 0)
        XCTAssertEqual(fixture.client.added.suffix(4).map { $0.fireDate }, expected?.reminders.map { $0.fireDate })
        XCTAssertEqual(fixture.model.scheduledCount, 4)
        fixture.model.materialsChanged(.snapshot([]))
        await fixture.model.waitForUpdates()
        XCTAssertTrue(fixture.client.pending.isEmpty)
        XCTAssertEqual(fixture.model.scheduledCount, 0)
    }

    @MainActor
    func testFailedOptOutCleanupReportsRemainingRequestsAndRetriesOnlyOwnedIdentifiers() async {
        for deliveredFailure in [false, true] {
            let fixture = self.fixture(enabled: true)
            defer { fixture.cleanup() }
            let id = self.source().notificationPrefix + "3"
            fixture.client.pending = [id, "telegram"]
            fixture.client.delivered = [id, "telegram-delivered"]
            fixture.client.ignorePendingRemovals = !deliveredFailure
            fixture.client.ignoreDeliveredRemovals = deliveredFailure
            fixture.model.setEnabled(false)
            await fixture.model.waitForUpdates()
            XCTAssertEqual(fixture.model.state, .failed)
            XCTAssertEqual(fixture.model.scheduledCount, deliveredFailure ? 0 : 1)
            XCTAssertFalse(fixture.preferences.bool(forKey: GGSigningExpiryReminders.preferenceKey))
            fixture.client.ignorePendingRemovals = false
            fixture.client.ignoreDeliveredRemovals = false
            fixture.model.refresh()
            await fixture.model.waitForUpdates()
            XCTAssertEqual(fixture.model.state, .off)
            XCTAssertEqual(fixture.model.scheduledCount, 0)
            XCTAssertEqual(fixture.client.pending, ["telegram"])
            XCTAssertEqual(fixture.client.delivered, ["telegram-delivered"])
            self.assertScopedRemovals(fixture.client)
        }
    }

    @MainActor
    func testFailedScopedRemovalWithUnknownSnapshotRetainsTombstoneWithoutClearingSurvivor() async {
        for deliveredFailure in [false, true] {
            let fixture = self.fixture(enabled: true)
            defer { fixture.cleanup() }
            let removed = self.source()
            let survivor = self.source(kind: .profile)
            fixture.client.pending = [removed.notificationPrefix + "3", survivor.notificationPrefix + "3", "telegram"]
            fixture.client.delivered = [removed.notificationPrefix + "0", survivor.notificationPrefix + "0", "telegram-delivered"]
            fixture.client.ignorePendingRemovals = !deliveredFailure
            fixture.client.ignoreDeliveredRemovals = deliveredFailure
            fixture.model.materialsChanged(.remove(removed.kind, removed.id))
            await fixture.model.waitForUpdates()
            XCTAssertEqual(fixture.model.state, .failed)
            XCTAssertTrue(fixture.client.pending.contains(survivor.notificationPrefix + "3"))
            XCTAssertTrue(fixture.client.delivered.contains(survivor.notificationPrefix + "0"))
            fixture.client.ignorePendingRemovals = false
            fixture.client.ignoreDeliveredRemovals = false
            fixture.model.refresh()
            await fixture.model.waitForUpdates()
            XCTAssertEqual(fixture.model.state, .waitingForMaterials)
            XCTAssertEqual(fixture.model.scheduledCount, 1)
            XCTAssertEqual(fixture.client.pending, [survivor.notificationPrefix + "3", "telegram"])
            XCTAssertEqual(fixture.client.delivered, [survivor.notificationPrefix + "0", "telegram-delivered"])
            XCTAssertTrue(fixture.client.added.isEmpty)
            self.assertScopedRemovals(fixture.client)
        }
    }

    @MainActor
    func testFailedReplanCleanupNeverAddsOverStalePendingOrOrphanedDeliveredRequests() async {
        for deliveredFailure in [false, true] {
            let fixture = self.fixture(enabled: true)
            defer { fixture.cleanup() }
            let stale = self.source(kind: .profile)
            fixture.client.pending = [stale.notificationPrefix + "3", "telegram"]
            fixture.client.delivered = [stale.notificationPrefix + "0", "telegram-delivered"]
            fixture.client.ignorePendingRemovals = !deliveredFailure
            fixture.client.ignoreDeliveredRemovals = deliveredFailure
            fixture.model.materialsChanged(.snapshot([self.source()]))
            await fixture.model.waitForUpdates()
            XCTAssertEqual(fixture.model.state, .failed)
            XCTAssertEqual(fixture.model.scheduledCount, deliveredFailure ? 0 : 1)
            XCTAssertTrue(fixture.client.added.isEmpty)
            fixture.client.ignorePendingRemovals = false
            fixture.client.ignoreDeliveredRemovals = false
            fixture.model.refresh()
            await fixture.model.waitForUpdates()
            XCTAssertEqual(fixture.model.state, .scheduled)
            XCTAssertEqual(fixture.model.scheduledCount, 4)
            XCTAssertEqual(fixture.client.delivered, ["telegram-delivered"])
            self.assertScopedRemovals(fixture.client)
        }
    }

    @MainActor
    func testFailedPartialPlanCleanupReportsActualRemainingCountInsteadOfZero() async {
        let fixture = self.fixture(enabled: true)
        defer { fixture.cleanup() }
        fixture.client.pending = ["telegram"]
        fixture.client.failAtAdd = 2
        fixture.client.ignorePendingRemovals = true
        fixture.model.materialsChanged(.snapshot([self.source()]))
        await fixture.model.waitForUpdates()
        XCTAssertEqual(fixture.model.state, .failed)
        XCTAssertEqual(fixture.model.scheduledCount, 1)
        XCTAssertEqual(fixture.client.pending.count, 2)
        fixture.client.ignorePendingRemovals = false
        fixture.client.failAtAdd = nil
        fixture.model.refresh()
        await fixture.model.waitForUpdates()
        XCTAssertEqual(fixture.model.state, .scheduled)
        XCTAssertEqual(fixture.model.scheduledCount, 4)
        self.assertScopedRemovals(fixture.client)
    }

    @MainActor
    func testForeignQueueGrowthDuringAddStopsFurtherAddsWithoutRemovingOtherFeatures() async {
        let fixture = self.fixture(enabled: true)
        defer { fixture.cleanup() }
        let foreign = Set((0..<63).map { "telegram-\($0)" })
        fixture.client.beforeAddOnce = { _ in fixture.client.pending.formUnion(foreign) }
        fixture.model.materialsChanged(.snapshot([self.source()]))
        await fixture.model.waitForUpdates()
        XCTAssertEqual(fixture.model.state, .limited)
        XCTAssertEqual(fixture.model.scheduledCount, 1)
        XCTAssertEqual(fixture.model.deferredCount, 3)
        XCTAssertEqual(fixture.client.added.count, 1)
        XCTAssertEqual(fixture.client.pending.count, 64)
        XCTAssertTrue(foreign.isSubset(of: fixture.client.pending))
        self.assertScopedRemovals(fixture.client)
    }

    @MainActor
    private func fixture(enabled: Bool = false, authorization: GGSigningReminderAuthorization = .allowed) -> ReminderFixture {
        let suite = "GGSigningExpiryRemindersTests." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        preferences.set(enabled, forKey: GGSigningExpiryReminders.preferenceKey)
        let client = ReminderClient()
        client.status = authorization
        return ReminderFixture(model: GGSigningExpiryReminders(client: client, preferences: preferences, now: { self.now }),
            client: client, preferences: preferences, suite: suite)
    }

    private func source(kind: GGSigningExpiryMaterialKind = .certificate, id: String = String(repeating: "a", count: 64), expiry: Date? = nil) -> GGSigningExpirySource {
        GGSigningExpirySource(kind: kind, id: id, expiry: expiry ?? self.now.addingTimeInterval(4 * 86_400))
    }

    @MainActor
    private func assertScopedRemovals(_ client: ReminderClient, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue((client.removedPending + client.removedDelivered).flatMap { $0 }.allSatisfy { $0.hasPrefix(GGSigningExpiryPlan.identifierPrefix) }, file: file, line: line)
    }
}

@MainActor
private struct ReminderFixture {
    let model: GGSigningExpiryReminders
    let client: ReminderClient
    let preferences: UserDefaults
    let suite: String
    func cleanup() { self.preferences.removePersistentDomain(forName: self.suite) }
}

@MainActor
private final class ReminderGate {
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async { await withCheckedContinuation { self.continuation = $0 } }
    func release() { self.continuation?.resume(); self.continuation = nil }
}

@MainActor
private final class ReminderClient: GGSigningReminderClient {
    var status: GGSigningReminderAuthorization = .allowed
    var permissionResult = true
    var permissionCalls = 0
    var pending = Set<String>()
    var delivered = Set<String>()
    var added: [GGSigningExpiryReminder] = []
    var removedPending: [[String]] = []
    var removedDelivered: [[String]] = []
    var beforeAuthorizationOnce: (() async -> Void)?
    var beforePermission: (() async throws -> Void)?
    var beforeAddOnce: ((GGSigningExpiryReminder) async -> Void)?
    var failAtAdd: Int?
    var dropAdds = false
    var failPermission = false
    var ignorePendingRemovals = false
    var ignoreDeliveredRemovals = false
    var maximumConcurrentAdds = 0
    private var activeAdds = 0
    private var addCalls = 0

    func authorization() async -> GGSigningReminderAuthorization {
        if let hook = self.beforeAuthorizationOnce { self.beforeAuthorizationOnce = nil; await hook() }
        return self.status
    }
    func requestAuthorization() async throws -> Bool {
        self.permissionCalls += 1
        try await self.beforePermission?()
        if self.failPermission { throw GGSigningExpiryPlanError.invalidInput }
        self.status = self.permissionResult ? .allowed : .denied
        return self.permissionResult
    }
    func pendingIdentifiers() async -> [String] { self.pending.sorted() }
    func deliveredIdentifiers() async -> [String] { self.delivered.sorted() }
    func removePending(_ identifiers: [String]) {
        self.removedPending.append(identifiers)
        if !self.ignorePendingRemovals { self.pending.subtract(identifiers) }
    }
    func removeDelivered(_ identifiers: [String]) {
        self.removedDelivered.append(identifiers)
        if !self.ignoreDeliveredRemovals { self.delivered.subtract(identifiers) }
    }
    func add(_ reminder: GGSigningExpiryReminder) async throws {
        self.activeAdds += 1
        self.maximumConcurrentAdds = max(self.maximumConcurrentAdds, self.activeAdds)
        defer { self.activeAdds -= 1 }
        self.addCalls += 1
        if let hook = self.beforeAddOnce { self.beforeAddOnce = nil; await hook(reminder) }
        if self.failAtAdd == self.addCalls { throw GGSigningExpiryPlanError.invalidInput }
        self.added.append(reminder)
        if !self.dropAdds { self.pending.insert(reminder.identifier) }
    }
}
