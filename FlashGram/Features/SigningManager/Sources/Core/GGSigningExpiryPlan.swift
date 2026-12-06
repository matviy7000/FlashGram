import Foundation

enum GGSigningExpiryPlanError: Error, Equatable { case invalidInput }

enum GGSigningExpiryMaterialKind: String, Equatable { case certificate, profile }

/// Dates only. No certificate subject, profile name, account, key or token reaches notifications.
struct GGSigningExpirySource: Equatable {
    let kind: GGSigningExpiryMaterialKind
    let id: String
    let expiry: Date?

    var notificationPrefix: String { GGSigningExpiryPlan.identifierPrefix + self.kind.rawValue + "." + self.id + "." }
}

enum GGSigningMaterialExpiryChange: Equatable {
    case snapshot([GGSigningExpirySource])
    case upsert(GGSigningExpirySource)
    case remove(GGSigningExpiryMaterialKind, String)
}

struct GGSigningExpiryReminder: Equatable {
    let identifier: String
    let kind: GGSigningExpiryMaterialKind
    let daysBeforeExpiry: Int
    let fireDate: Date

    var isValid: Bool {
        guard self.identifier.hasPrefix(GGSigningExpiryPlan.identifierPrefix),
              self.identifier.utf8.count == GGSigningExpiryPlan.identifierPrefix.utf8.count + self.kind.rawValue.utf8.count + 67,
              GGSigningExpiryPlan.daysBeforeExpiry.contains(self.daysBeforeExpiry),
              GGSigningExpiryPlan.validDate(self.fireDate),
              self.fireDate.timeIntervalSince1970.rounded(.up) == self.fireDate.timeIntervalSince1970 else { return false }
        let suffix = self.identifier.dropFirst(GGSigningExpiryPlan.identifierPrefix.count).split(separator: ".", omittingEmptySubsequences: false)
        return suffix.count == 3 && suffix[0] == self.kind.rawValue && GGSigningExpiryPlan.validID(String(suffix[1]))
            && suffix[2] == String(self.daysBeforeExpiry)
    }

    var dateComponents: DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var result = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: self.fireDate)
        result.calendar = calendar
        result.timeZone = calendar.timeZone
        return result
    }
}

struct GGSigningExpiryPlan {
    static let identifierPrefix = "com.local.telegram.gg.signing.expiry.v1."
    // iOS's queue is shared with Telegram. Reserve at least half for other features,
    // and never remove their requests. Capacity checks are snapshots, not a system-wide lock.
    static let requestLimit = 32
    static let systemRequestLimit = 64
    static let sourceLimit = 160 // 32 local identities + 128 imported profiles.
    static let daysBeforeExpiry = [3, 2, 1, 0]
    let reminders: [GGSigningExpiryReminder]
    let deferredCount: Int

    static func make(sources: [GGSigningExpirySource], now: Date, foreignRequestCount: Int) throws -> GGSigningExpiryPlan {
        guard self.validDate(now), sources.count <= self.sourceLimit, foreignRequestCount >= 0 else {
            throw GGSigningExpiryPlanError.invalidInput
        }
        var identities = Set<String>()
        var reminders: [GGSigningExpiryReminder] = []
        for source in sources {
            guard self.validID(source.id), identities.insert(source.notificationPrefix).inserted else {
                throw GGSigningExpiryPlanError.invalidInput
            }
            guard let expiry = source.expiry else { continue }
            let seconds = expiry.timeIntervalSince1970
            // UNCalendarNotificationTrigger has second precision. Round up, never notify
            // before a deadline. Unknown, past and missed milestones are not catch-up alerts.
            guard self.validDate(expiry) else {
                throw GGSigningExpiryPlanError.invalidInput
            }
            for days in self.daysBeforeExpiry {
                let deadline = seconds - Double(days * 86_400)
                guard deadline > now.timeIntervalSince1970 else { continue }
                reminders.append(GGSigningExpiryReminder(identifier: source.notificationPrefix + String(days), kind: source.kind,
                    daysBeforeExpiry: days, fireDate: Date(timeIntervalSince1970: ceil(deadline))))
            }
        }
        reminders.sort {
            if $0.fireDate != $1.fireDate { return $0.fireDate < $1.fireDate }
            return $0.identifier.utf8.lexicographicallyPrecedes($1.identifier.utf8)
        }
        let capacity = min(self.requestLimit, max(0, self.systemRequestLimit - min(foreignRequestCount, self.systemRequestLimit)))
        return GGSigningExpiryPlan(reminders: Array(reminders.prefix(capacity)), deferredCount: max(0, reminders.count - capacity))
    }

    static func validID(_ id: String) -> Bool {
        return id.utf8.count == 64 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func validDate(_ date: Date) -> Bool {
        let seconds = date.timeIntervalSince1970
        return seconds.isFinite && seconds >= 0 && seconds <= 253_402_300_799
    }
}
