import Foundation
import UIKit
import GGCore

/// The FlashGram haptic signature (feature 13 of 2026-11-25): one place for the short bursts the
/// Flash design adds to actions that already have a visual answer — sending a message, sending a
/// voice message, switching the theme, reacting to a message.
///
/// It is deliberately not a general haptics helper: Telegram already vibrates where it wants to,
/// and this only speaks for the Flash layer. Every call is a no-op when the design is off or the
/// user turned animations off (`appearance.flash.animations`), and Reduce Motion silences the
/// patterns that are longer than a tap, so the phone never buzzes where the user asked for quiet.
public enum GGHaptics {
    /// What the burst answers. Kept as cases rather than free numbers so the set stays small and its
    /// character (how strong, how long) is chosen here, not at each call site.
    public enum Event {
        /// A message left the composer: the shortest charge, barely more than a tap.
        case messageSent
        /// A voice message or a round video was sent: two beats, the second one the stronger.
        case voiceSent
        /// The Flash / Reverse-Flash chip was tapped and the theme actually changed.
        case themeChanged
        /// A reaction landed on a message.
        case reaction
        /// The theme's own button answered (the FlashGram card, the menu's hero row).
        case control
    }

    private static let impactLight = UIImpactFeedbackGenerator(style: .light)
    private static let impactMedium = UIImpactFeedbackGenerator(style: .medium)
    private static let impactRigid = UIImpactFeedbackGenerator(style: .rigid)

    /// True when the Flash layer should be felt at all: the design is on, its animations are on, and
    /// the system's reduce-motion preference is off. Reading it here keeps every call site from
    /// spelling the same three conditions out.
    public static var isEnabled: Bool {
        guard GGFlashState.shared.isAnimationsEnabled, GGFlashState.actionHaptics.value else {
            return false
        }
        if UIAccessibility.isReduceMotionEnabled {
            return false
        }
        return true
    }

    /// Plays `event`, unless the Flash layer is off or muted. Cheap enough for the send path: the
    /// generators are made once and `prepare()` only warms the Taptic Engine for the next tap.
    public static func play(_ event: Event) {
        guard GGHaptics.isEnabled else {
            return
        }
        switch event {
        case .messageSent:
            GGHaptics.impactLight.impactOccurred(intensity: 0.55)
        case .control:
            GGHaptics.impactLight.impactOccurred(intensity: 0.7)
        case .themeChanged:
            GGHaptics.impactRigid.impactOccurred(intensity: 0.8)
        case .reaction:
            GGHaptics.impactLight.impactOccurred(intensity: 0.65)
        case .voiceSent:
            // Two beats 70 ms apart: the send, then the suit's answer. A single longer buzz reads as
            // an error, this reads as an effect.
            GGHaptics.impactMedium.impactOccurred(intensity: 0.85)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.07) {
                guard GGHaptics.isEnabled else {
                    return
                }
                GGHaptics.impactLight.impactOccurred(intensity: 0.6)
            }
        }
    }

    /// Warms the engine so the next `play` has no latency. Called when the composer gains focus, the
    /// moment before a send is plausible.
    public static func prepare() {
        guard GGHaptics.isEnabled else {
            return
        }
        GGHaptics.impactLight.prepare()
        GGHaptics.impactMedium.prepare()
        GGHaptics.impactRigid.prepare()
    }
}
