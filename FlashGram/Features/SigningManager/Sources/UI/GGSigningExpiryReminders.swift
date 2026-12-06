import Foundation
import GGCore
import SwiftUI
import UserNotifications

enum GGSigningReminderAuthorization: Equatable { case notDetermined, denied, allowed }
enum GGSigningReminderState: Equatable { case off, waitingForMaterials, scheduled, limited, denied, failed }

@MainActor
protocol GGSigningReminderClient {
    func authorization() async -> GGSigningReminderAuthorization
    func requestAuthorization() async throws -> Bool
    func pendingIdentifiers() async -> [String]
    func deliveredIdentifiers() async -> [String]
    func add(_ reminder: GGSigningExpiryReminder) async throws
    func removePending(_ identifiers: [String])
    func removeDelivered(_ identifiers: [String])
}

@MainActor
struct GGSigningSystemReminderClient: GGSigningReminderClient {
    private var center: UNUserNotificationCenter { .current() }

    func authorization() async -> GGSigningReminderAuthorization {
        let settings = await self.center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return .allowed
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        @unknown default: return .denied
        }
    }

    func requestAuthorization() async throws -> Bool {
        // Only the explicit opt-in calls this. Do not replace Telegram's delegate,
        // categories, foreground presentation policy, badge or notification settings.
        return try await self.center.requestAuthorization(options: [.alert, .sound])
    }

    func pendingIdentifiers() async -> [String] { (await self.center.pendingNotificationRequests()).map { $0.identifier } }
    func deliveredIdentifiers() async -> [String] { (await self.center.deliveredNotifications()).map { $0.request.identifier } }
    func removePending(_ identifiers: [String]) { if !identifiers.isEmpty { self.center.removePendingNotificationRequests(withIdentifiers: identifiers) } }
    func removeDelivered(_ identifiers: [String]) { if !identifiers.isEmpty { self.center.removeDeliveredNotifications(withIdentifiers: identifiers) } }

    func add(_ reminder: GGSigningExpiryReminder) async throws {
        try await self.center.add(Self.request(for: reminder))
    }

    static func request(for reminder: GGSigningExpiryReminder) throws -> UNNotificationRequest {
        guard reminder.isValid else {
            throw GGSigningExpiryPlanError.invalidInput
        }
        let content = UNMutableNotificationContent()
        content.title = GGStrings.SigningManager.expiryReminderTitle
        switch (reminder.kind, reminder.daysBeforeExpiry) {
        case (.certificate, 3): content.body = GGStrings.SigningManager.certificateReminderThree
        case (.certificate, 2): content.body = GGStrings.SigningManager.certificateReminderTwo
        case (.certificate, 1): content.body = GGStrings.SigningManager.certificateReminderOne
        case (.certificate, 0): content.body = GGStrings.SigningManager.certificateReminderToday
        case (.profile, 3): content.body = GGStrings.SigningManager.profileReminderThree
        case (.profile, 2): content.body = GGStrings.SigningManager.profileReminderTwo
        case (.profile, 1): content.body = GGStrings.SigningManager.profileReminderOne
        case (.profile, 0): content.body = GGStrings.SigningManager.profileReminderToday
        default: throw GGSigningExpiryPlanError.invalidInput
        }
        content.sound = .default
        // Generic lock-screen copy; no userInfo, badge, account or material names.
        let trigger = UNCalendarNotificationTrigger(dateMatching: reminder.dateComponents, repeats: false)
        return UNNotificationRequest(identifier: reminder.identifier, content: content, trigger: trigger)
    }
}

/// App-owned, independent of Telegram accounts and the manager's presentation lifetime.
/// One reconciler drains uninterruptible system callbacks before applying newer intent.
@MainActor
final class GGSigningExpiryReminders: ObservableObject {
    static let preferenceKey = "com.local.telegram.gg.signing.expiry-reminders-enabled.v1"
    static let shared = GGSigningExpiryReminders(client: GGSigningSystemReminderClient())
    @Published private(set) var enabled: Bool
    @Published private(set) var isUpdating = false
    @Published private(set) var state: GGSigningReminderState = .off
    @Published private(set) var scheduledCount = 0
    @Published private(set) var deferredCount = 0
    private let client: GGSigningReminderClient
    private let preferences: UserDefaults
    private let now: () -> Date
    // nil means no complete snapshot has been loaded, not an empty material store.
    private var sources: [GGSigningExpirySource]?
    private var removedPrefixes = Set<String>()
    private var revision: UInt64 = 0
    // Material reloads may invalidate a schedule, but not the user's permission
    // decision. Only a newer toggle invalidates an in-flight opt-in result.
    private var enableRevision: UInt64 = 0
    private var dirty = false
    private var wantsAuthorization = false
    private var optInFailure: GGSigningReminderState?
    private var task: Task<Void, Never>?

    init(client: GGSigningReminderClient, preferences: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.client = client
        self.preferences = preferences
        self.now = now
        self.enabled = preferences.bool(forKey: Self.preferenceKey)
    }

    func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else { return }
        self.enableRevision &+= 1
        self.enabled = enabled
        self.wantsAuthorization = enabled
        self.optInFailure = nil
        // Opt-out commits immediately; late authorization/add callbacks cannot undo it.
        // Opt-in persists only after an allowed authorization result for this intent.
        if !enabled { self.preferences.set(false, forKey: Self.preferenceKey) }
        self.refresh()
    }

    func materialsChanged(_ change: GGSigningMaterialExpiryChange) {
        switch change {
        case let .snapshot(sources): self.sources = sources
        case let .upsert(source):
            if self.sources != nil {
                self.sources?.removeAll { $0.kind == source.kind && $0.id == source.id }
                self.sources?.append(source)
            }
        case let .remove(kind, id):
            guard GGSigningExpiryPlan.validID(id) else { return }
            self.sources?.removeAll { $0.kind == kind && $0.id == id }
            self.removedPrefixes.insert(GGSigningExpirySource(kind: kind, id: id, expiry: nil).notificationPrefix)
        }
        self.refresh()
    }

    func refresh() {
        self.revision &+= 1
        self.dirty = true
        guard self.task == nil else { return }
        self.isUpdating = true
        self.task = Task { await self.run() }
    }

    // Also gives injected-client tests a deterministic queue-drain, without sleeps.
    func waitForUpdates() async { while let task = self.task { await task.value } }

    private func run() async {
        defer { self.task = nil; self.isUpdating = false }
        while self.dirty {
            self.dirty = false
            let revision = self.revision
            do { try await self.reconcile(revision: revision) }
            catch {
                guard revision == self.revision else { continue }
                // No partial plan is represented as fully scheduled. Failure never
                // changes keys/materials, signing history or installation facts.
                let pending = await self.client.pendingIdentifiers()
                guard revision == self.revision else { continue }
                self.client.removePending(pending.filter(self.owns))
                let remaining = await self.client.pendingIdentifiers()
                guard revision == self.revision else { continue }
                self.scheduledCount = remaining.filter(self.owns).count
                self.deferredCount = 0
                self.state = .failed
            }
        }
    }

    private func reconcile(revision: UInt64) async throws {
        var authorization = await self.client.authorization()
        guard revision == self.revision else { return }
        if self.enabled && self.wantsAuthorization {
            let intent = self.enableRevision
            var failure: GGSigningReminderState = .denied
            if authorization == .notDetermined {
                do {
                    let allowed = try await self.client.requestAuthorization()
                    guard intent == self.enableRevision, self.enabled else { return }
                    if allowed { authorization = await self.client.authorization() } else { authorization = .denied }
                } catch {
                    authorization = .denied
                    failure = .failed
                }
            }
            guard intent == self.enableRevision, self.enabled else { return }
            self.wantsAuthorization = false
            if authorization != .allowed {
                self.enabled = false
                self.optInFailure = failure
                self.preferences.set(false, forKey: Self.preferenceKey)
            }
            // Consume a same-intent decision even when the material list changed.
            // The next revision handles cleanup/scheduling with the latest list.
            guard revision == self.revision else { return }
        }
        let pending = await self.client.pendingIdentifiers()
        guard revision == self.revision else { return }
        let delivered = await self.client.deliveredIdentifiers()
        guard revision == self.revision else { return }
        if !self.enabled || authorization != .allowed {
            self.client.removePending(pending.filter(self.owns))
            self.client.removeDelivered(delivered.filter(self.owns))
            let remaining = await self.client.pendingIdentifiers()
            guard revision == self.revision else { return }
            let remainingDelivered = await self.client.deliveredIdentifiers()
            guard revision == self.revision else { return }
            self.scheduledCount = remaining.filter(self.owns).count
            self.deferredCount = 0
            guard self.scheduledCount == 0, !remainingDelivered.contains(where: self.owns) else {
                self.state = .failed
                return
            }
            self.removedPrefixes.removeAll()
            self.state = self.enabled ? .denied : (self.optInFailure ?? .off)
            return
        }
        self.preferences.set(true, forKey: Self.preferenceKey)
        let removed = self.removedPrefixes
        self.client.removePending(pending.filter { id in removed.contains(where: { id.hasPrefix($0) }) })
        self.client.removeDelivered(delivered.filter { id in removed.contains(where: { id.hasPrefix($0) }) })
        let remaining = await self.client.pendingIdentifiers()
        guard revision == self.revision else { return }
        let remainingDelivered = await self.client.deliveredIdentifiers()
        guard revision == self.revision else { return }
        guard !(remaining + remainingDelivered).contains(where: { id in removed.contains(where: { id.hasPrefix($0) }) }) else {
            // Retain the tombstone for an explicit retry. An incomplete list must
            // never let a failed scoped removal clear other materials' reminders.
            self.scheduledCount = remaining.filter(self.owns).count
            self.deferredCount = 0
            self.state = .failed
            return
        }
        self.removedPrefixes.subtract(removed)
        guard let sources = self.sources else {
            self.scheduledCount = remaining.filter(self.owns).count
            self.deferredCount = 0
            self.state = .waitingForMaterials
            return
        }
        let foreignCount = remaining.filter { !self.owns($0) }.count
        let plan = try GGSigningExpiryPlan.make(sources: sources, now: self.now(), foreignRequestCount: foreignCount)
        self.client.removePending(remaining.filter(self.owns))
        let sourcePrefixes = Set(sources.map { $0.notificationPrefix })
        self.client.removeDelivered(remainingDelivered.filter { id in self.owns(id) && !sourcePrefixes.contains(where: { id.hasPrefix($0) }) })
        let cleared = await self.client.pendingIdentifiers()
        guard revision == self.revision else { return }
        guard !cleared.contains(where: self.owns) else { throw GGSigningExpiryPlanError.invalidInput }
        let clearedDelivered = await self.client.deliveredIdentifiers()
        guard revision == self.revision else { return }
        guard !clearedDelivered.contains(where: { id in self.owns(id) && !sourcePrefixes.contains(where: { id.hasPrefix($0) }) }) else {
            throw GGSigningExpiryPlanError.invalidInput
        }
        var added = Set<String>()
        for reminder in plan.reminders {
            // Recheck shared capacity and time after each asynchronous operation. Other
            // features can still race this snapshot; iOS provides no atomic reservation.
            let current = await self.client.pendingIdentifiers()
            guard revision == self.revision else { return }
            guard current.count < GGSigningExpiryPlan.systemRequestLimit else { break }
            guard reminder.fireDate > self.now() else { continue }
            try await self.client.add(reminder)
            guard revision == self.revision else { return }
            added.insert(reminder.identifier)
        }
        let final = Set(await self.client.pendingIdentifiers())
        guard revision == self.revision else { return }
        self.scheduledCount = final.intersection(added).count
        self.deferredCount = plan.deferredCount + plan.reminders.count - self.scheduledCount
        self.state = self.deferredCount == 0 ? .scheduled : .limited
    }

    private func owns(_ identifier: String) -> Bool { identifier.hasPrefix(GGSigningExpiryPlan.identifierPrefix) }
}
