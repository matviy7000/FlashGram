import Foundation
import UIKit
import GGCore
import GGMusicCarCore
#if canImport(ActivityKit)
import ActivityKit
#endif

/// Keeps FlashGram's card beside the map while the phone is connected to a car (`GGCarActivityAttributes`).
@MainActor
final class GGMusicCarActivity {
    /// The card came once in this drive. If it is gone since, somebody has put it away.
    private var hasStarted = false
    private var ending: Task<Void, Never>?

    /// Somebody has just asked for it in the settings.
    func allowAgain() {
        self.hasStarted = false
    }

    /// iOS lets an app begin a Live Activity only on the screen or inside of an intent (`LiveActivityIntent`: a button of the
    /// widget, Shortcuts, Siri). In between this fails without a trace, and the next chance is taken.
    func update(isConnected: Bool) {
        #if canImport(ActivityKit)
        // The first iOS whose CarPlay shows Live Activities.
        guard #available(iOS 26.0, *) else { return }
        let running = Activity<GGCarActivityAttributes>.activities.filter { $0.activityState == .active || $0.activityState == .stale }
        guard isConnected, GGMusicAppearance.showsInCar.value else {
            // A call or a tunnel may interrupt the connection for a moment, and in the background the card could not come back.
            if self.hasStarted || !running.isEmpty { self.end(after: isConnected ? 0.0 : 8.0) }
            return
        }
        self.ending?.cancel()
        self.ending = nil
        let state = GGCarActivityAttributes.ContentState(team: GGMusicAppearance.carTeam.value)
        let content = ActivityContent(state: state, staleDate: nil)
        if let activity = running.first {
            self.hasStarted = true
            let extra = running.dropFirst()
            guard !extra.isEmpty || activity.content.state != state else { return }
            Task {
                for other in extra { await other.end(nil, dismissalPolicy: .immediate) }
                if activity.content.state != state { await activity.update(content) }
            }
        } else if !self.hasStarted, ActivityAuthorizationInfo().areActivitiesEnabled {
            self.hasStarted = (try? Activity.request(attributes: GGCarActivityAttributes(), content: content, pushType: nil)) != nil
        }
        #endif
    }

    #if canImport(ActivityKit)
    @available(iOS 26.0, *)
    private func end(after delay: TimeInterval) {
        guard self.ending == nil else { return }
        let task = UIApplication.shared.beginBackgroundTask(withName: "FlashGram.Music.CarActivity", expirationHandler: nil)
        self.ending = Task {
            // The first request may still come while iOS takes the app for one that plays in the background.
            for pause in [delay, 3.0, 6.0] {
                try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
                guard !Task.isCancelled else { break }
                let running = Activity<GGCarActivityAttributes>.activities.filter { $0.activityState == .active || $0.activityState == .stale }
                if running.isEmpty { break }
                self.hasStarted = false
                for activity in running { await activity.end(nil, dismissalPolicy: .immediate) }
            }
            if !Task.isCancelled {
                self.hasStarted = false
                self.ending = nil
            }
            if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        }
    }
    #endif
}
