import Foundation
import GGCore
import GGSettingsUI
import GGFeaturesShared

/// «Профиль настроек» in «Сообщения» › «Чаты»: one tap applies a ready set of the per-account
/// privacy settings instead of switching five screens by hand. The stored string only remembers
/// which profile was picked last; the settings themselves are the truth, so every value can still
/// be changed by hand afterwards without the profile undoing it on the next launch.
enum GGMessagesProfiles {
    /// What a profile switches. Values it does not list keep their current value (the send delay
    /// timer, for instance, is a number, not a policy).
    private struct Preset {
        let ghostMode: Bool
        let hideReadReceipts: Bool
        let hideStoryViews: Bool
        let hideOnline: Bool
        let hideTyping: Bool
        let readOnAction: Bool
        let sendDelay: Bool
        let hideBlockedMessages: Bool
        let protectSecretFolder: Bool
    }

    private static func preset(_ profile: GGMessagesProfile) -> Preset {
        switch profile {
        case .standard:
            // Stock Telegram: nothing hidden, nothing delayed.
            return Preset(
                ghostMode: false,
                hideReadReceipts: false,
                hideStoryViews: false,
                hideOnline: false,
                hideTyping: false,
                readOnAction: false,
                sendDelay: false,
                hideBlockedMessages: false,
                protectSecretFolder: false
            )
        case .privateMode:
            // Hide presence and viewing signals (except the account's explicit exceptions), delay
            // sending, and protect secret-folder chats outside the folder too.
            return Preset(
                ghostMode: true,
                hideReadReceipts: true,
                hideStoryViews: true,
                hideOnline: true,
                hideTyping: true,
                readOnAction: false,
                sendDelay: true,
                hideBlockedMessages: true,
                protectSecretFolder: true
            )
        case .work:
            // Colleagues see you online and see your reads; what you look at stays yours.
            return Preset(
                ghostMode: true,
                hideReadReceipts: false,
                hideStoryViews: true,
                hideOnline: false,
                hideTyping: true,
                readOnAction: false,
                sendDelay: false,
                hideBlockedMessages: false,
                protectSecretFolder: false
            )
        }
    }

    /// Writes the profile's settings as one change: one revision bump, one file write.
    static func apply(_ profile: GGMessagesProfile, account: GGAccountID) {
        let preset = GGMessagesProfiles.preset(profile)
        GGSettingsStore.shared.performBatchChanges {
            GGMessagesSettings.profile.set(profile.rawValue, for: account)
            GGGhostSettings.isEnabled.set(preset.ghostMode, for: account)
            GGGhostSettings.hideReadReceipts.set(preset.hideReadReceipts, for: account)
            GGGhostSettings.hideStoryViews.set(preset.hideStoryViews, for: account)
            GGGhostSettings.hideOnline.set(preset.hideOnline, for: account)
            GGGhostSettings.hideTyping.set(preset.hideTyping, for: account)
            GGGhostSettings.readOnAction.set(preset.readOnAction, for: account)
            GGGhostSettings.sendDelayEnabled.set(preset.sendDelay, for: account)
            GGGhostSettings.hideBlockedMessages.set(preset.hideBlockedMessages, for: account)
            GGSecuritySettings.secretFolderProtectChats.set(preset.protectSecretFolder, for: account)
        }
    }

    /// The row's binding: a tick applies the profile, it does not just store its name.
    static var binding: GGMenuBinding<String> {
        return .custom(key: GGMessagesSettings.profile.key, read: { account in
            return GGMessagesSettings.profile.value(for: account)
        }, write: { value, account in
            guard let profile = GGMessagesProfile(rawValue: value) else {
                return
            }
            GGMessagesProfiles.apply(profile, account: account)
        }, isDefault: { account in
            return GGMessagesSettings.profile.isDefault(for: account)
        }, reset: { account in
            // Reset only forgets the choice: the screen's own reset already brings every setting
            // of the section back to its default, and a profile must not overwrite that with values
            // the user did not ask for.
            GGMessagesSettings.profile.reset(for: account)
        })
    }

    static var options: [GGMenuChoiceOption] {
        return GGMessagesProfile.allCases.map { profile in
            return GGMenuChoiceOption(value: profile.rawValue, title: {
                return GGMessagesProfiles.title(profile)
            })
        }
    }

    static func title(_ profile: GGMessagesProfile) -> String {
        switch profile {
        case .standard:
            return GGStrings.Chats.Profile.standard
        case .privateMode:
            return GGStrings.Chats.Profile.privateMode
        case .work:
            return GGStrings.Chats.Profile.work
        }
    }
}
