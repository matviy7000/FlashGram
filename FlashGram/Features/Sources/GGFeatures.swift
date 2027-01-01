import Foundation
import GGCore
import GGSettingsUI
import GGFormula1
import GGFeaturesShared
import GGGhostMode
import GGAntiDelete
import GGMessages
import GGAppearance
import GGInterface
import GGVoice
import GGMusic
import GGSigningManager
import GGCameraMasks
import GGCallsMedia
import GGSecurity
import GGNetworkSpoof
import GGVless
import GGProfileExport
import GGExtras
import GGRegDate
import GGShare

/// Aggregator of the feature modules, called from `AppDelegate` (see FOUNDATION_SPEC §2):
/// `GGCore.bootstrap` → `GGFeatures.registerAll()` → `GGCore.runGlobalMigrations()` →
/// `GGHookRegistry.freeze()`. Only `register()` calls live here; nobody edits it after wave 1.
public enum GGFeatures {
    public static func registerAll() {
        assert(Thread.isMainThread)
        // The menu skeleton first: features add rows to its sections.
        GGSettingsUI.register()
        GGFormula1Module.register()
        GGFeaturesShared.registerForApp()
        GGGhostModeModule.register()
        GGAntiDeleteModule.register()
        GGMessagesModule.register()
        GGAppearanceModule.register()
        GGInterfaceModule.register()
        GGVoiceModule.register()
        GGMusicModule.register()
        // It installs apps on the iPhone it runs on.
        if !GGCore.isMac { GGSigningManagerModule.register() }
        GGCameraMasksModule.register()
        GGCallsMediaModule.register()
        GGSecurityModule.register()
        GGNetworkSpoofModule.register()
        GGVlessModule.register()
        GGProfileExportModule.register()
        // W5-SG: Swiftgram-parity features.
        GGExtrasModule.register()
        // W7-RD2: «Дата регистрации».
        GGRegDateModule.register()
        // «Share → FlashGram» in other apps.
        GGShareModule.register()
    }
}
