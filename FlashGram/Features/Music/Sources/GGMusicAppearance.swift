import UIKit
import GGCore
import Display

enum GGMusicThemeStyle: String, Codable, CaseIterable, GGSettingValue {
    case flashGram, reverseFlash, appleMusic, spotify, deezer, youtubeMusic, soundCloud

    var title: String {
        switch self {
        case .flashGram: return "FlashGram"
        case .reverseFlash: return "Reverse Flash"
        case .appleMusic: return "Apple Music"
        case .spotify: return "Spotify"
        case .deezer: return "Deezer"
        case .youtubeMusic: return "YouTube Music"
        case .soundCloud: return "SoundCloud"
        }
    }

    var flashVariant: GGFlashThemeVariant {
        switch self {
        case .flashGram: return .flash
        case .reverseFlash: return .reverseFlash
        default: return .off
        }
    }

    var symbol: String {
        switch self {
        case .flashGram, .reverseFlash: return "bolt.fill"
        case .appleMusic: return "music.note"
        case .spotify: return "dot.radiowaves.left.and.right"
        case .deezer: return "waveform.path.ecg"
        case .youtubeMusic: return "play.circle.fill"
        case .soundCloud: return "waveform"
        }
    }

    var artworkRadius: CGFloat {
        switch self {
        case .flashGram, .reverseFlash: return 24
        case .appleMusic: return 20
        case .spotify: return 8
        case .deezer: return 20
        case .youtubeMusic: return 12
        case .soundCloud: return 5
        }
    }

    var playerCornerRadius: CGFloat {
        switch self {
        case .flashGram, .reverseFlash: return 22
        case .appleMusic, .deezer: return 18
        case .spotify, .youtubeMusic: return 12
        case .soundCloud: return 8
        }
    }

    func playerBackground(dark: Bool) -> UIColor {
        if dark, let palette = self.flashVariant.palette {
            return UIColor(rgb: palette.raised)
        }
        let weight: CGFloat = dark ? 0.13 : 0.07
        return (dark ? UIColor(white: 0.08, alpha: 1) : .white).mixedWith(self.accent(dark: dark), alpha: weight)
    }

    func accent(dark: Bool) -> UIColor {
        if dark, let palette = self.flashVariant.palette {
            return UIColor(rgb: palette.accent)
        }
        let value: UInt32
        switch self {
        case .flashGram: value = 0xb51b3d
        case .reverseFlash: value = 0x865416
        case .appleMusic: value = dark ? 0xff5d7c : 0xb51f4a
        case .spotify: value = dark ? 0x1ed760 : 0x16723d
        case .deezer: value = dark ? 0xc183fc : 0x7432aa
        case .youtubeMusic: value = dark ? 0xff665f : 0xb22626
        case .soundCloud: value = dark ? 0xff8a54 : 0xa5421c
        }
        return UIColor(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                       blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}

enum GGMusicPlaylistLayout: String, Codable, GGSettingValue { case grid, list }

enum GGMusicAppearance {
    static let style = GGSetting<GGMusicThemeStyle>("music.themeStyle", default: .appleMusic)
    static let followsFlash = GGSetting<Bool>("music.themeFollowsFlash", default: true)
    static let layoutMode = GGSetting<GGMusicPlaylistLayout>("music.playlistLayoutMode", default: .grid)

    static var current: GGMusicThemeStyle {
        if self.followsFlash.value {
            switch GGFlashState.shared.variant {
            case .flash: return .flashGram
            case .reverseFlash: return .reverseFlash
            case .off: break
            }
        }
        return self.style.value
    }
}
