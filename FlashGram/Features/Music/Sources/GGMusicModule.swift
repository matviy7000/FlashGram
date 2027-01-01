import Foundation
import GGCore
import GGHooks
import GGSettingsUI
import TelegramCore

public enum GGMusicModule {
    public static func register() {
        assert(Thread.isMainThread)
        let _ = GGMusicLibrary.playlists
        let _ = GGMusicAppearance.style
        let _ = GGMusicAppearance.followsFlash
        let _ = GGMusicAppearance.layoutMode
        let _ = GGMusicAppearance.playsInCar
        let _ = GGMusicAppearance.showsInCar
        let _ = GGMusicAppearance.carTeam
        self.registerAppearanceSettings()
        GGMusicStream.register()
        MainActor.assumeIsolated { GGMusicCarRemote.shared.start() }
        GGAccountHooks.accountWillBeRemoved.register { id in
            DispatchQueue.main.async { GGMusicCarPlayBridge.accountRemoved(id: id.int64) }
        }
        GGRootHooks.additionalTabs.register { context in
            return [GGMusicController(context: context)]
        }
        GGAssistantHooks.music.register { command, context, completion in
            return MainActor.assumeIsolated { GGMusicAssistant.perform(command, context: context, completion: completion) }
        }
    }

    private static func registerAppearanceSettings() {
        let section = GGMenuSectionID.main(of: .mediaMusic)
        let follow = "followFlash"
        let style = GGMenuBinding<String>.custom(
            key: GGMusicAppearance.style.key,
            read: { _ in GGMusicAppearance.followsFlash.value ? follow : GGMusicAppearance.style.value.rawValue },
            write: { value, _ in
                if value == follow {
                    GGMusicAppearance.followsFlash.set(true)
                } else if let style = GGMusicThemeStyle(rawValue: value) {
                    GGMusicAppearance.selectStyle(style)
                }
            },
            isDefault: { _ in GGMusicAppearance.style.isDefault && GGMusicAppearance.followsFlash.isDefault },
            reset: { _ in
                GGSettingsStore.shared.performBatchChanges {
                    GGMusicAppearance.style.reset()
                    GGMusicAppearance.followsFlash.reset()
                }
            }
        )
        let styles = [GGMenuChoiceOption(value: follow, title: { GGStrings.Music.followFlashTheme })]
            + GGMusicThemeStyle.allCases.map { style in GGMenuChoiceOption(value: style.rawValue, title: { style.title }) }
        GGMenuRegistry.register(GGMenuRow(
            id: "music.themeStyle", section: section, order: 100,
            title: { GGStrings.Music.styleHeading },
            kind: .choice(style, options: styles)
        ))

        let layout = GGMenuBinding<String>.custom(
            key: GGMusicAppearance.layoutMode.key,
            read: { _ in GGMusicAppearance.layoutMode.value.rawValue },
            write: { value, _ in
                if let layout = GGMusicPlaylistLayout(rawValue: value) { GGMusicAppearance.layoutMode.set(layout) }
            },
            isDefault: { _ in GGMusicAppearance.layoutMode.isDefault },
            reset: { _ in GGMusicAppearance.layoutMode.reset() }
        )
        GGMenuRegistry.register(GGMenuRow(
            id: "music.playlistLayoutMode", section: section, order: 200,
            title: { GGStrings.Music.playlistLayout },
            kind: .discreteChoice(layout, options: [
                GGMenuChoiceOption(value: GGMusicPlaylistLayout.grid.rawValue, title: { GGStrings.Music.layoutGrid }),
                GGMenuChoiceOption(value: GGMusicPlaylistLayout.list.rawValue, title: { GGStrings.Music.layoutList })
            ])
        ))
    }
}
