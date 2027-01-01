import UIKit

/// Time in the background that always ends. iOS terminates an app whose background task is still open when the time is up,
/// and the music goes with it. Main thread only.
final class GGMusicBackgroundTask {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init(_ name: String) {
        assert(Thread.isMainThread)
        self.id = UIApplication.shared.beginBackgroundTask(withName: "FlashGram.Music." + name, expirationHandler: { [self] in
            self.end()
        })
    }

    func end() {
        let id = self.id
        self.id = .invalid
        if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
    }
}
