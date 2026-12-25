import Foundation
import Display
import AccountContext
import GGCore
import GGHooks

/// Shortcut links (Swiftgram's `tg://sg/…` routes, the ones a user has a use for):
/// `flashgram://contacts` opens the contacts, and `flashgram://ios_settings` opens the
/// app's page in iOS Settings. Handy for Shortcuts and widgets. A bare `flashgram://` only brings FlashGram to the
/// front, as LocalDevVPN does after it has connected. `flashgram://settings` (the menu)
/// is GGSettingsUI's own.
enum GGExtrasRoutes {
    static func register() {
        GGLifecycleHooks.openURL.register({ url, context, _ in
            guard GGCore.isFlashGramURL(url) else {
                return false
            }
            switch url.host?.lowercased() ?? "" {
            case "":
                return true
            case "contacts":
                guard let rootController = context.sharedContext.mainWindow?.viewController as? TelegramRootControllerInterface else {
                    return false
                }
                rootController.openContacts()
                return true
            case "ios_settings", "iossettings":
                context.sharedContext.applicationBindings.openSettings()
                return true
            default:
                return false
            }
        }, order: 900)
    }
}
