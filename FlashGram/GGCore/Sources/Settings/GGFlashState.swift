import Foundation
import Darwin
import os
import SwiftSignalKit

public enum GGFlashThemeVariant: String, Codable, Equatable, CaseIterable {
    case off
    case flash
    case reverseFlash

    public var emblemImageName: String {
        return self == .reverseFlash ? "ReverseFlashEmblem" : "FlashGramEmblem"
    }

    public var palette: GGFlashPalette? {
        switch self {
        case .off:
            return nil
        case .flash:
            return GGFlashPalette(surface: 0x1d0807, raised: 0x2b0d0a, pressed: 0x441311,
                                  incoming: 0x300100, outgoing: 0x390100, accent: 0xff483a,
                                  border: 0xf44934, action: 0xb9221b, check: 0xffbd54)
        case .reverseFlash:
            return GGFlashPalette(surface: 0x191207, raised: 0x2a1c0d, pressed: 0x49310f,
                                  incoming: 0x171103, outgoing: 0x1d1504, accent: 0xffcb54,
                                  border: 0xf0af35, action: 0x965909, check: 0xff536c)
        }
    }
}

public struct GGFlashPalette {
    public let surface: UInt32
    public let raised: UInt32
    public let pressed: UInt32
    public let incoming: UInt32
    public let outgoing: UInt32
    public let accent: UInt32
    public let border: UInt32
    public let action: UInt32
    public let check: UInt32
}

/// Fast-path shared state for the FlashGram Speed Force & Reverse-Flash design system and local animated emoji status.
/// Lives in `GGCore` so `Display`, `TelegramCore`, `TabBarComponent`, `ChatTextInputPanelNode`,
/// `PeerInfoScreen`, `EmojiStatusSelectionComponent`, `GGSettingsUI`, and `GGAppearance` all read
/// the exact same lock-protected state without extra module edges.
public final class GGFlashState {
    public static let shared = GGFlashState()

    public static let designSetting = GGSetting<Bool>("appearance.flash.design", default: true)
    public static let variantSetting = GGSetting<String>("appearance.flash.variant", default: GGFlashThemeVariant.flash.rawValue)
    public static let animationsSetting = GGSetting<Bool>("appearance.flash.animations", default: true)
    public static let voiceBolt = GGSetting<Bool>("appearance.flash.voiceBolt", default: true)
    public static let recordingRing = GGSetting<Bool>("appearance.flash.recordingRing", default: true)
    public static let roundVideoRing = GGSetting<Bool>("appearance.flash.roundVideoRing", default: true)
    public static let reactionSparks = GGSetting<Bool>("appearance.flash.reactionSparks", default: true)
    public static let actionHaptics = GGSetting<Bool>("appearance.flash.actionHaptics", default: true)

    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private var currentVariant: GGFlashThemeVariant = .flash
    private var animationsEnabled: Bool = true
    /// Storm density, 0…100 (feature 3 of 2026-11-25): 100 is the storm as it was designed,
    /// 0 keeps the clouds and the skyline but stops the lightning. Read by `GGFlashStormView`
    /// on every tick, so it stays a lock-protected number rather than a settings lookup.
    private var currentStormIntensity: Double = 100.0
    /// Whether the storm draws the Central City skyline silhouette (feature 3).
    private var currentShowsCity: Bool = true
    /// Whether the clouds pass and lightning lights them from inside. Off is the storm as it was before.
    private var currentIsLivingStorm: Bool = true

    private init() {
        self.lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        self.lock.initialize(to: os_unfair_lock())
    }

    public var variant: GGFlashThemeVariant {
        os_unfair_lock_lock(self.lock)
        let value = self.currentVariant
        os_unfair_lock_unlock(self.lock)
        return value
    }

    public static func select(_ variant: GGFlashThemeVariant) {
        GGSettingsStore.shared.performBatchChanges {
            if variant != .off {
                self.variantSetting.set(variant.rawValue)
            }
            self.designSetting.set(variant != .off)
        }
        self.shared.update(variant: variant, animationsEnabled: self.animationsSetting.value)
    }

    public var isDesignEnabled: Bool {
        return self.variant != .off
    }

    public var isReverseFlash: Bool {
        return self.variant == .reverseFlash
    }

    public var isAnimationsEnabled: Bool {
        os_unfair_lock_lock(self.lock)
        let value = self.currentVariant != .off && self.animationsEnabled
        os_unfair_lock_unlock(self.lock)
        return value
    }

    public func update(variant: GGFlashThemeVariant, animationsEnabled: Bool) {
        os_unfair_lock_lock(self.lock)
        self.currentVariant = variant
        self.animationsEnabled = animationsEnabled
        os_unfair_lock_unlock(self.lock)
    }

    public func update(designEnabled: Bool, animationsEnabled: Bool) {
        os_unfair_lock_lock(self.lock)
        if !designEnabled {
            self.currentVariant = .off
        } else if self.currentVariant == .off {
            self.currentVariant = .flash
        }
        self.animationsEnabled = animationsEnabled
        os_unfair_lock_unlock(self.lock)
    }

    // MARK: Storm (feature 3)

    /// 0…100, clamped on the way in. One read per storm tick, so no allocation.
    public var stormIntensity: Double {
        os_unfair_lock_lock(self.lock)
        let value = self.currentStormIntensity
        os_unfair_lock_unlock(self.lock)
        return value
    }

    public var showsCity: Bool {
        os_unfair_lock_lock(self.lock)
        let value = self.currentShowsCity
        os_unfair_lock_unlock(self.lock)
        return value
    }

    public var isLivingStorm: Bool {
        os_unfair_lock_lock(self.lock)
        let value = self.currentIsLivingStorm
        os_unfair_lock_unlock(self.lock)
        return value
    }

    public func update(stormIntensity: Double, showsCity: Bool, isLivingStorm: Bool = true) {
        os_unfair_lock_lock(self.lock)
        self.currentIsLivingStorm = isLivingStorm
        self.currentStormIntensity = min(100.0, max(0.0, stormIntensity))
        self.currentShowsCity = showsCity
        os_unfair_lock_unlock(self.lock)
    }

    /// 0…1, the density the storm needs. Above 0 the storm keeps animating; 0 means the clouds
    /// drift and lightning stops, which is what "no lightning" has to mean — an intensity of 0
    /// that still strikes would be a switch that does nothing.
    public var stormLightningFraction: Double {
        return self.stormIntensity / 100.0
    }
}

/// Persisted local-only animated emoji status attached next to the user's own name across
/// Profile, Settings, Account Switcher, Chat List, Chats, and Groups (requires zero Premium).
public final class GGLocalEmojiStatusStore {
    public static let shared = GGLocalEmojiStatusStore()

    /// Map of `String(peerId.toInt64())` -> Telegram animated custom emoji `fileId` (`Int64`).
    public static let setting = GGSetting<[String: Int64]>(
        "appearance.profile.localEmojiStatusMap",
        default: [:]
    )

    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private var cache: [Int64: Int64] = [:]
    private var loaded = false
    private var revisionCounter: Int64 = 0
    private let revisionPipe = ValuePipe<Int64>()

    private init() {
        self.lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        self.lock.initialize(to: os_unfair_lock())
    }

    public var changes: Signal<Int64, NoError> {
        os_unfair_lock_lock(self.lock)
        let current = self.revisionCounter
        os_unfair_lock_unlock(self.lock)
        return .single(current) |> then(self.revisionPipe.signal())
    }

    public func fileId(forPeerId peerId: Int64) -> Int64? {
        os_unfair_lock_lock(self.lock)
        if !self.loaded {
            self.loaded = true
            let stored = Self.setting.value
            var parsed: [Int64: Int64] = [:]
            for (k, v) in stored where v != 0 {
                if let id = Int64(k) {
                    parsed[id] = v
                }
            }
            self.cache = parsed
        }
        let result = self.cache[peerId]
        os_unfair_lock_unlock(self.lock)
        return result
    }

    public func set(fileId: Int64?, forPeerId peerId: Int64) {
        var map = Self.setting.value
        let key = String(peerId)
        if let fileId, fileId != 0 {
            map[key] = fileId
        } else {
            map.removeValue(forKey: key)
        }
        Self.setting.set(map)

        os_unfair_lock_lock(self.lock)
        self.loaded = true
        if let fileId, fileId != 0 {
            self.cache[peerId] = fileId
        } else {
            self.cache.removeValue(forKey: peerId)
        }
        self.revisionCounter &+= 1
        let rev = self.revisionCounter
        os_unfair_lock_unlock(self.lock)

        Queue.mainQueue().async {
            self.revisionPipe.putNext(rev)
        }
    }
}
