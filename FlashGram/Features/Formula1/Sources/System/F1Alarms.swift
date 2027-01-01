import Foundation
import SwiftUI
import GGCore
import GGFormula1Core
#if canImport(AlarmKit)
import AlarmKit

@available(iOS 26.1, *)
private struct F1AlarmMetadata: AlarmMetadata {
    let sessionID: String
}
#endif

@MainActor
enum F1Alarms {
    private struct Record: Codable {
        let id: UUID
        let sessionID: String
        let date: Date
    }

    private static func key(_ account: Int64) -> String { "flashgram.formula1.alarms.\(account)" }

    private static func load(_ account: Int64) -> [String: Record] {
        guard let data = UserDefaults.standard.data(forKey: key(account)) else { return [:] }
        return (try? JSONDecoder().decode([String: Record].self, from: data)) ?? [:]
    }

    private static func save(_ records: [String: Record], account: Int64) {
        if let data = try? JSONEncoder().encode(records) { UserDefaults.standard.set(data, forKey: key(account)) }
    }

    static func isScheduled(account: Int64, sessionID: String) -> Bool {
        #if canImport(AlarmKit)
        if #available(iOS 26.1, *), supported, let record = load(account)[sessionID], let alarms = try? AlarmManager.shared.alarms {
            return alarms.contains { $0.id == record.id }
        }
        #endif
        return false
    }

    static var supported: Bool {
        #if canImport(AlarmKit)
        // The Clock app, which rings them, is the iPhone's.
        if #available(iOS 26.1, *) { return !GGCore.isMac }
        #endif
        return false
    }

    static func toggle(account: Int64, event: F1Event, session: F1Session, minutes: Int) async -> Bool {
        #if canImport(AlarmKit)
        if #available(iOS 26.1, *), supported {
            var records = load(account)
            if let record = records[session.id], isScheduled(account: account, sessionID: session.id) {
                do { try AlarmManager.shared.cancel(id: record.id); records.removeValue(forKey: session.id); save(records, account: account); return true }
                catch { return false }
            }
            guard session.hasTime, !session.cancelled,
                  session.start.timeIntervalSinceNow > Double(minutes*60) else { return false }
            do {
                let authorization = try await AlarmManager.shared.requestAuthorization()
                guard authorization == .authorized else { return false }
                let date = session.start.addingTimeInterval(-Double(minutes*60))
                let record = Record(id: UUID(), sessionID: session.id, date: date)
                try await schedule(record: record, event: event, session: session)
                records[session.id] = record; save(records, account: account)
                return true
            } catch { return false }
        }
        #endif
        return false
    }

    static func reconcile(account: Int64, events: [F1Event], minutes: Int) async {
        #if canImport(AlarmKit)
        if #available(iOS 26.1, *), supported {
            var records = load(account)
            guard let alarms = try? AlarmManager.shared.alarms else { return }
            let ids = Set(alarms.map(\.id))
            for event in events {
                for session in event.sessions {
                    guard let record = records[session.id] else { continue }
                    let date = session.start.addingTimeInterval(-Double(minutes*60))
                    if session.cancelled || date <= Date() || !ids.contains(record.id) {
                        if ids.contains(record.id) { try? AlarmManager.shared.cancel(id: record.id) }
                        records.removeValue(forKey: session.id)
                    } else if record.date != date {
                        let updated = Record(id: UUID(), sessionID: session.id, date: date)
                        do {
                            try await schedule(record: updated, event: event, session: session)
                            try? AlarmManager.shared.cancel(id: record.id)
                            records[session.id] = updated
                        } catch {}
                    }
                }
            }
            save(records, account: account)
        }
        #endif
    }

    static func remove(account: Int64) {
        #if canImport(AlarmKit)
        if #available(iOS 26.1, *), supported {
            for record in load(account).values { try? AlarmManager.shared.cancel(id: record.id) }
        }
        #endif
        UserDefaults.standard.removeObject(forKey: key(account))
    }

    #if canImport(AlarmKit)
    @available(iOS 26.1, *)
    private static func schedule(record: Record, event: F1Event, session: F1Session) async throws {
        let title: LocalizedStringResource = "\(event.name) · \(session.title)"
        let presentation = AlarmPresentation(alert: AlarmPresentation.Alert(title: title))
        let attributes = AlarmAttributes(presentation: presentation, metadata: F1AlarmMetadata(sessionID: session.id), tintColor: .red)
        let configuration = AlarmManager.AlarmConfiguration<F1AlarmMetadata>.alarm(schedule: .fixed(record.date), attributes: attributes)
        _ = try await AlarmManager.shared.schedule(id: record.id, configuration: configuration)
    }
    #endif
}
