import Foundation
import GGCore
import GGHooks

public enum GGMusicModule {
    public static func register() {
        assert(Thread.isMainThread)
        let _ = GGMusicLibrary.playlists
        let _ = GGMusicAppearance.style
        let _ = GGMusicAppearance.followsFlash
        let _ = GGMusicAppearance.layoutMode
        GGRootHooks.additionalTabs.register { context in
            return [GGMusicController(context: context)]
        }
    }
}
