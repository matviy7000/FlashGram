import Foundation
import UserNotifications
import EventKit
import GGFormula1Core
import GGCore
import UIKit

enum F1Reminders {
    static func identifier(account: Int64, sessionID: String) -> String {
        "flashgram.formula1.\(account).\(sessionID)"
    }

    static func remove(account: Int64) async {
        let center = UNUserNotificationCenter.current()
        let prefix = "flashgram.formula1.\(account)."
        let ids = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix(prefix) }.map(\.identifier)
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    static func authorize() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .denied { return false }
        if settings.authorizationStatus == .notDetermined {
            return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        }
        return true
    }

    static func reconcile(account: Int64, events: [F1Event], preferences: F1Preferences) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus != .denied, settings.authorizationStatus != .notDetermined else { return }
        let existing = await center.pendingNotificationRequests()
        let prefix = "flashgram.formula1.\(account)."
        let knownIDs = Set(events.flatMap(\.sessions).map(\.id))
        let replacements = existing.filter { request in
            guard request.identifier.hasPrefix(prefix) else { return false }
            let sessionID = String(request.identifier.dropFirst(prefix.count))
            return knownIDs.contains(sessionID) || !preferences.reminderIDs.contains(sessionID)
        }
        let untouched = existing.count - replacements.count
        let candidates = events.flatMap { event in event.sessions.map { (event, $0) } }
            .filter { _, session in
                session.hasTime && !session.cancelled && preferences.reminderIDs.contains(session.id)
                    && session.start.addingTimeInterval(-Double(preferences.reminderMinutes * 60)) > Date()
            }.sorted { $0.1.start < $1.1.start }
        // Only replace this account's F1 reminders; never change Telegram's notifications.
        center.removePendingNotificationRequests(withIdentifiers: replacements.map(\.identifier))
        for (event, session) in candidates.prefix(max(0, min(32, 64 - untouched))) {
            let content = UNMutableNotificationContent()
            content.title = "Formula 1"
            content.body = event.name + " · " + session.title
            content.sound = .default
            if let url = F1DeepLink(route: "session", sessionID: session.id).url {
                content.userInfo = ["flashgramFormula1URL": url.absoluteString, "flashgramFormula1Account": String(account)]
            }
            let date = session.start.addingTimeInterval(-Double(preferences.reminderMinutes * 60))
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
            try? await center.add(UNNotificationRequest(identifier: identifier(account: account, sessionID: session.id), content: content, trigger: trigger))
        }
    }
}

@MainActor
enum F1Calendar {
    private static let store = EKEventStore()

    static func add(event: F1Event, session: F1Session, account: Int64) async -> Bool {
        guard session.hasTime, !session.cancelled else { return false }
        do {
            let granted: Bool
            if #available(iOS 17.0, *) {
                granted = try await store.requestWriteOnlyAccessToEvents()
            } else {
                granted = try await store.requestAccess(to: .event)
            }
            guard granted, let calendar = store.defaultCalendarForNewEvents else { return false }
            let key = "flashgram.formula1.calendar.\(account).\(session.id)"
            let defaults = UserDefaults.standard
            let existing = defaults.string(forKey: key).flatMap { store.event(withIdentifier: $0) }
            // With write-only permission EventKit may not return the existing item; preserve its
            // identifier so repeated taps cannot create duplicates.
            if #available(iOS 17.0, *), existing == nil, defaults.string(forKey: key) != nil,
               EKEventStore.authorizationStatus(for: .event) == .writeOnly { return true }
            let item = existing ?? EKEvent(eventStore: store)
            item.calendar = calendar; item.title = event.name + " · " + session.title
            item.location = event.circuit.name + ", " + event.circuit.country
            item.startDate = session.start
            item.endDate = session.end ?? session.start.addingTimeInterval(session.kind == .race ? 7200 : 3600)
            item.timeZone = session.timezone ?? TimeZone(secondsFromGMT: 0)
            item.url = F1DeepLink(route: "session", sessionID: session.id).url
            try store.save(item, span: .thisEvent)
            defaults.set(item.eventIdentifier, forKey: key)
            return true
        } catch { return false }
    }
}

#if canImport(ActivityKit)
import ActivityKit
@MainActor
enum F1Activities {
    /// A Mac has no lock screen of the app's to show one on.
    static var isSupported: Bool { return !GGCore.isMac }

    static func start(event: F1Event, session: F1Session) async -> Bool {
        if #available(iOS 16.2, *), isSupported {
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return false }
            for activity in Activity<F1ActivityAttributes>.activities {
                if activity.attributes.sessionID == session.id { return true }
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            let attributes = F1ActivityAttributes(title: event.name, sessionID: session.id)
            let state = F1ActivityAttributes.ContentState(status: session.title, detail: GGStrings.Formula1.next, date: session.start)
            do {
                _ = try Activity.request(attributes: attributes, content: ActivityContent(state: state, staleDate: session.start.addingTimeInterval(60)), pushType: nil)
                return true
            } catch { return false }
        }
        return false
    }
    static func update(session: F1Session, status: String, detail: String) async {
        if #available(iOS 16.2, *), isSupported {
            for activity in Activity<F1ActivityAttributes>.activities where activity.attributes.sessionID == session.id {
                let value = F1ActivityAttributes.ContentState(status: status, detail: detail, date: nil)
                await activity.update(ActivityContent(state: value, staleDate: Date().addingTimeInterval(90)))
            }
        }
    }
    static func end() async {
        if #available(iOS 16.2, *), isSupported {
            for activity in Activity<F1ActivityAttributes>.activities { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }
}
#endif
