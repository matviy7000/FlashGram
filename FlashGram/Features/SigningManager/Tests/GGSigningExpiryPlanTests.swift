import Foundation
import XCTest

final class GGSigningExpiryPlanTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let sourceID = String(repeating: "a", count: 64)

    func testMilestonesUseAbsoluteExpiryAndUTCWithNoNamesOrAccountData() throws {
        let expiry = self.now.addingTimeInterval(4 * 86_400 + 0.25)
        let source = GGSigningExpirySource(kind: .profile, id: self.sourceID, expiry: expiry)
        let plan = try GGSigningExpiryPlan.make(sources: [source], now: self.now, foreignRequestCount: 0)
        XCTAssertEqual(plan.reminders.map { $0.daysBeforeExpiry }, [3, 2, 1, 0])
        XCTAssertEqual(plan.deferredCount, 0)
        for reminder in plan.reminders {
            XCTAssertTrue(reminder.isValid)
            XCTAssertEqual(reminder.fireDate.timeIntervalSince1970, ceil(expiry.timeIntervalSince1970 - Double(reminder.daysBeforeExpiry * 86_400)))
            XCTAssertEqual(reminder.dateComponents.timeZone?.secondsFromGMT(), 0)
            XCTAssertEqual(reminder.dateComponents.calendar?.identifier, .gregorian)
            XCTAssertEqual(reminder.dateComponents.calendar?.date(from: reminder.dateComponents), reminder.fireDate)
            XCTAssertEqual(reminder.identifier, source.notificationPrefix + String(reminder.daysBeforeExpiry))
        }
    }

    func testPastExactNowUnknownAndMissedMilestonesNeverBecomeImmediateAlerts() throws {
        for expiry in [nil, self.now.addingTimeInterval(-1), self.now] {
            let plan = try GGSigningExpiryPlan.make(sources: [.init(kind: .certificate, id: self.sourceID, expiry: expiry)], now: self.now, foreignRequestCount: 0)
            XCTAssertTrue(plan.reminders.isEmpty)
            XCTAssertEqual(plan.deferredCount, 0)
        }
        for (remaining, expected) in [(3 * 86_400.0, [2, 1, 0]), (2 * 86_400.0, [1, 0]), (86_400.0, [0]), (0.25, [0])] {
            let plan = try GGSigningExpiryPlan.make(sources: [.init(kind: .certificate, id: self.sourceID, expiry: self.now.addingTimeInterval(remaining))], now: self.now, foreignRequestCount: 0)
            XCTAssertEqual(plan.reminders.map { $0.daysBeforeExpiry }, expected)
            XCTAssertTrue(plan.reminders.allSatisfy { $0.fireDate > self.now })
        }
    }

    func testSharedQueueBoundAndEarliestDeadlinesAreDeterministicAcrossInputOrder() throws {
        let sources = (0..<20).map { GGSigningExpirySource(kind: .certificate, id: String(format: "%064x", $0), expiry: self.now.addingTimeInterval(Double(4 + $0) * 86_400)) }
        for (foreign, capacity) in [(0, 32), (31, 32), (40, 24), (63, 1), (64, 0), (Int.max, 0)] {
            let plan = try GGSigningExpiryPlan.make(sources: sources, now: self.now, foreignRequestCount: foreign)
            let reversed = try GGSigningExpiryPlan.make(sources: Array(sources.reversed()), now: self.now, foreignRequestCount: foreign)
            XCTAssertEqual(plan.reminders, reversed.reminders)
            XCTAssertEqual(plan.reminders.count, capacity)
            XCTAssertEqual(plan.deferredCount, 80 - capacity)
            XCTAssertEqual(plan.reminders.first?.identifier, capacity == 0 ? nil : sources[0].notificationPrefix + "3")
        }
    }

    func testSameHashInDifferentKindsIsDistinctButDuplicateSourcesFailClosed() throws {
        let certificate = GGSigningExpirySource(kind: .certificate, id: self.sourceID, expiry: self.now.addingTimeInterval(4 * 86_400))
        let profile = GGSigningExpirySource(kind: .profile, id: self.sourceID, expiry: certificate.expiry)
        let plan = try GGSigningExpiryPlan.make(sources: [certificate, profile], now: self.now, foreignRequestCount: 0)
        XCTAssertEqual(Set(plan.reminders.map { $0.identifier }).count, 8)
        for duplicate in [certificate, .init(kind: .certificate, id: self.sourceID, expiry: nil)] {
            XCTAssertThrowsError(try GGSigningExpiryPlan.make(sources: [certificate, duplicate], now: self.now, foreignRequestCount: 0)) {
                XCTAssertEqual($0 as? GGSigningExpiryPlanError, .invalidInput)
            }
        }
    }

    func testInvalidIDsDatesCountsAndBudgetAreRejectedBeforeCreatingRequests() throws {
        for id in ["", "../account", String(repeating: "a", count: 63), String(repeating: "A", count: 64), String(repeating: "é", count: 64)] {
            XCTAssertThrowsError(try GGSigningExpiryPlan.make(sources: [.init(kind: .profile, id: id, expiry: nil)], now: self.now, foreignRequestCount: 0))
        }
        for seconds in [Double.nan, .infinity, -.infinity, -1, 253_402_300_800] {
            XCTAssertThrowsError(try GGSigningExpiryPlan.make(sources: [.init(kind: .profile, id: self.sourceID, expiry: Date(timeIntervalSince1970: seconds))], now: self.now, foreignRequestCount: 0))
        }
        for seconds in [Double.nan, .infinity, -.infinity, -1, 253_402_300_800] {
            XCTAssertThrowsError(try GGSigningExpiryPlan.make(sources: [], now: Date(timeIntervalSince1970: seconds), foreignRequestCount: 0))
        }
        XCTAssertThrowsError(try GGSigningExpiryPlan.make(sources: [], now: self.now, foreignRequestCount: -1))
        let tooMany = (0...GGSigningExpiryPlan.sourceLimit).map { GGSigningExpirySource(kind: .certificate, id: String(format: "%064x", $0), expiry: nil) }
        XCTAssertThrowsError(try GGSigningExpiryPlan.make(sources: tooMany, now: self.now, foreignRequestCount: 0))
    }

    func testDSTDoesNotChangeTheThreeDayIntervals() throws {
        let expiry = Date(timeIntervalSince1970: 1_804_440_600) // Fixed instant near a DST boundary.
        let plan = try GGSigningExpiryPlan.make(sources: [.init(kind: .profile, id: self.sourceID, expiry: expiry)], now: expiry.addingTimeInterval(-4 * 86_400), foreignRequestCount: 0)
        for index in 1..<plan.reminders.count {
            XCTAssertEqual(plan.reminders[index].fireDate.timeIntervalSince(plan.reminders[index - 1].fireDate), 86_400)
        }
    }

    func testRequestValidationRejectsMalformedOrMismatchedIdentifiersAndFractionalDates() throws {
        let source = GGSigningExpirySource(kind: .certificate, id: self.sourceID, expiry: self.now.addingTimeInterval(4 * 86_400))
        let reminder = try XCTUnwrap(GGSigningExpiryPlan.make(sources: [source], now: self.now, foreignRequestCount: 0).reminders.first)
        XCTAssertTrue(reminder.isValid)
        for identifier in ["telegram", source.notificationPrefix + "03", source.notificationPrefix + "2",
                           source.notificationPrefix + "3.", source.notificationPrefix + "3.extra",
                           source.notificationPrefix.replacingOccurrences(of: self.sourceID, with: "../private") + "3",
                           source.notificationPrefix.replacingOccurrences(of: self.sourceID, with: self.sourceID.uppercased()) + "3"] {
            XCTAssertFalse(GGSigningExpiryReminder(identifier: identifier, kind: .certificate, daysBeforeExpiry: 3, fireDate: reminder.fireDate).isValid)
        }
        XCTAssertFalse(GGSigningExpiryReminder(identifier: reminder.identifier, kind: .profile, daysBeforeExpiry: 3, fireDate: reminder.fireDate).isValid)
        XCTAssertFalse(GGSigningExpiryReminder(identifier: reminder.identifier, kind: .certificate, daysBeforeExpiry: 4, fireDate: reminder.fireDate).isValid)
        for seconds in [Double.nan, .infinity, -.infinity, -1, 253_402_300_800, reminder.fireDate.timeIntervalSince1970 + 0.25] {
            XCTAssertFalse(GGSigningExpiryReminder(identifier: reminder.identifier, kind: .certificate, daysBeforeExpiry: 3,
                fireDate: Date(timeIntervalSince1970: seconds)).isValid)
        }
    }
}
