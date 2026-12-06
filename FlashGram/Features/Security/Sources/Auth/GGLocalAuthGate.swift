import Foundation
import UIKit
import LocalAuthentication
import Display
import TelegramCore
import AccountContext
import PresentationDataUtils
import AlertComponent
import PasscodeCore
import PasscodeUI
import GGCore

/// One check for everything in «Безопасность» (protected chats, the secret folder, switching
/// accounts, the «Безопасность» menu itself, export / import / reset of the settings):
///
/// 1. a Telegram passcode is set → Face ID / Touch ID if Telegram itself unlocks with them and the
///    enrollment did not change since Telegram last saw it, then — on any refusal, cancel or a new
///    finger / face — Telegram's own passcode keypad (never a dead end);
/// 2. no Telegram passcode → the device's owner check (Face ID / Touch ID with the device passcode);
/// 3. neither → nothing can be checked: the request is refused (fail closed) and the user is told
///    what to set: a protection that can not check anything must not open what it protects.
///
/// `LAContext` probes run on a background queue; only the prompts themselves are started from main.
final class GGLocalAuthGate {
    static let shared = GGLocalAuthGate()

    private var isRunning = false

    /// Main thread. `completion(true)` once access is granted, `false` when it was refused or
    /// cancelled; always on the main thread, exactly once. A second request while one is on screen
    /// is refused.
    func authenticate(context: AccountContext, reason: String, completion: @escaping (Bool) -> Void) {
        assert(Thread.isMainThread)
        if self.isRunning {
            completion(false)
            return
        }
        self.isRunning = true
        var completed = false
        var expectedEnvironment: GGAuthEnvironment.State?
        let finish: (Bool) -> Void = { [weak self] granted in
            guard !completed else {
                return
            }
            completed = true
            self?.isRunning = false
            let current = GGAuthEnvironment.shared.state
            // A check started under a different passcode/biometric policy cannot authorize access.
            let unchanged = expectedEnvironment.map { expected in
                return current.hasLoadedTelegramState
                    && current.telegramPolicyRevision == expected.telegramPolicyRevision
                    && current.hasTelegramPasscode == expected.hasTelegramPasscode
                    && current.telegramBiometrics == expected.telegramBiometrics
                    && current.telegramDomainState == expected.telegramDomainState
            } ?? false
            completion(granted && unchanged)
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let probe = GGAuthEnvironment.probeDevice()
            DispatchQueue.main.async {
                // Read after the background probe, not before it. Uninitialized state is not proof
                // that Telegram has no passcode (the account-manager signal may still be arriving).
                let environment = GGAuthEnvironment.shared.state
                guard environment.hasLoadedTelegramState else {
                    finish(false)
                    return
                }
                expectedEnvironment = environment
                if environment.hasTelegramPasscode {
                    var useBiometrics = probe.canUseBiometrics && environment.telegramBiometrics
                    if let saved = environment.telegramDomainState, let current = probe.domainState {
                        useBiometrics = useBiometrics && saved == current
                    } else {
                        // Missing enrollment evidence cannot prove that it did not change.
                        useBiometrics = false
                    }
                    if useBiometrics {
                        GGLocalAuthGate.evaluate(policy: .deviceOwnerAuthenticationWithBiometrics, reason: reason, completion: { granted in
                            if granted {
                                finish(true)
                            } else {
                                GGLocalAuthGate.askTelegramPasscode(context: context, completion: finish)
                            }
                        })
                    } else {
                        GGLocalAuthGate.askTelegramPasscode(context: context, completion: finish)
                    }
                } else if probe.hasDevicePasscode {
                    GGLocalAuthGate.evaluate(policy: .deviceOwnerAuthentication, reason: reason, completion: finish)
                } else {
                    // Nothing can be checked: the device has no passcode and Telegram has none
                    // either. Fail closed — the request is refused, never waved through, and the
                    // user is told once what to set and why.
                    GGLocalAuthGate.presentNoPasscodeNotice(context: context, completion: {
                        finish(false)
                    })
                }
            }
        }
    }

    /// The biometric / device-owner prompt; the reply comes back on main.
    private static func evaluate(policy: LAPolicy, reason: String, completion: @escaping (Bool) -> Void) {
        let context = LAContext()
        context.localizedFallbackTitle = GGStrings.Security.Auth.enterPasscode
        context.evaluatePolicy(policy, localizedReason: reason, reply: { success, _ in
            DispatchQueue.main.async {
                completion(success)
            }
        })
    }

    /// Telegram's passcode keypad; the session it issues authorizes nothing here and is dropped at once.
    private static func askTelegramPasscode(context: AccountContext, completion: @escaping (Bool) -> Void) {
        var completed = false
        let controller = passcodeAuthenticationController(context: context, scope: .resource(namespace: "ghostgram.security"), completion: { result in
            if completed {
                if case let .success(session) = result {
                    session.invalidate()
                }
                return
            }
            completed = true
            switch result {
            case let .success(session):
                session.invalidate()
                completion(true)
            case .failure:
                completion(false)
            }
        })
        guard let controller else {
            // Telegram has a passcode but its keypad could not be built: refuse rather than leave
            // the request hanging with `isRunning` stuck (which would refuse everything after it).
            if !completed {
                completed = true
                completion(false)
            }
            return
        }
        context.sharedContext.presentGlobalController(controller, nil)
    }

    private static func presentNoPasscodeNotice(context: AccountContext, completion: @escaping () -> Void) {
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        let alert = AlertScreen(context: context, configuration: AlertScreen.Configuration(dismissOnOutsideTap: false), title: GGStrings.Security.Auth.noPasscodeTitle, text: GGStrings.Security.Auth.noPasscodeText, actions: [
            AlertScreen.Action(title: presentationData.strings.Common_OK, type: .default, action: {
                completion()
            })
        ])
        alert.dismissed = { _ in completion() }
        context.sharedContext.presentGlobalController(alert, nil)
    }
}
