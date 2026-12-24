#if os(iOS) && canImport(ActivityKit)
import ActivityKit

/// FlashGram's card beside the map of CarPlay. The Dashboard there takes no widgets, but it shows the Live Activities of
/// the phone.
///
/// iOS refuses the updates of an app that is kept awake only by its music, so nothing here grows old without one: the car
/// turns by itself, and the song is on the system's own player next to it.
@available(iOS 16.2, *)
public struct GGCarActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        /// The id of an `F1TeamCar`.
        public var team: String

        public init(team: String) {
            self.team = team
        }
    }

    public init() {}
}
#endif
