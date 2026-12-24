import UIKit
import GGCore
import Display
import GGAppearanceSettings

enum GGMusicThemeStyle: String, Codable, CaseIterable, GGSettingValue {
    case flashGram, reverseFlash, appleMusic, spotify, deezer, youtubeMusic, soundCloud

    struct PlayerLayout {
        enum PlayButton { case neutral, filled, outlined }

        let playlistCover: CGFloat
        let leadingTitles: Bool
        let controlSpacing: CGFloat
        let playButton: PlayButton
    }

    var playerLayout: PlayerLayout {
        switch self {
        case .flashGram, .reverseFlash:
            return PlayerLayout(playlistCover: 216, leadingTitles: false, controlSpacing: 24, playButton: .neutral)
        case .appleMusic:
            return PlayerLayout(playlistCover: 236, leadingTitles: false, controlSpacing: 16, playButton: .filled)
        case .spotify:
            return PlayerLayout(playlistCover: 208, leadingTitles: true, controlSpacing: 17, playButton: .filled)
        case .deezer:
            return PlayerLayout(playlistCover: 220, leadingTitles: true, controlSpacing: 13, playButton: .filled)
        case .youtubeMusic:
            return PlayerLayout(playlistCover: 224, leadingTitles: false, controlSpacing: 22, playButton: .outlined)
        case .soundCloud:
            return PlayerLayout(playlistCover: 190, leadingTitles: true, controlSpacing: 12, playButton: .outlined)
        }
    }

    func playButtonColors(dark: Bool) -> (fill: UIColor, foreground: UIColor, stroke: UIColor?) {
        let accent = self.accent(dark: dark)
        switch self.playerLayout.playButton {
        case .neutral:
            return (dark ? .white : UIColor(rgb: 0x171217), dark ? .black : .white, nil)
        case .filled:
            return (accent, dark ? .black : .white, nil)
        case .outlined:
            return (self.playerBackground(dark: dark), dark ? .white : accent, accent)
        }
    }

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
        if dark {
            switch self {
            case .appleMusic: return UIColor(rgb: 0x26171b)
            case .spotify: return UIColor(rgb: 0x13221b)
            case .deezer: return UIColor(rgb: 0x241933)
            case .youtubeMusic: return UIColor(rgb: 0x1b1515)
            case .soundCloud: return UIColor(rgb: 0x291e16)
            case .flashGram, .reverseFlash: break
            }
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
        case .flashGram: value = 0xb11d18
        case .reverseFlash: value = 0x865416
        case .appleMusic: value = dark ? 0xff4238 : 0xb3231b
        case .spotify: value = dark ? 0x1ed760 : 0x16723d
        case .deezer: value = dark ? 0xc183fc : 0x7432aa
        case .youtubeMusic: value = dark ? 0xfa3c34 : 0xb22626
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
    /// Continues the last playlist when the phone connects to CarPlay.
    static let playsInCar = GGSetting<Bool>("music.playsInCar", default: true)
    /// FlashGram beside the map of CarPlay: the turning car of `carTeam`, and the covers in the storm of the theme.
    static let showsInCar = GGSetting<Bool>("music.showsInCar", default: true)
    static let carTeam = GGSetting<String>("music.carTeam", default: "red_bull")

    static func selectStyle(_ style: GGMusicThemeStyle) {
        GGSettingsStore.shared.performBatchChanges {
            self.style.set(style)
            self.followsFlash.set(false)
        }
    }

    static var current: GGMusicThemeStyle {
        if self.followsFlash.value {
            switch GGAppearanceSnapshot.current.flashVariant {
            case .flash: return .flashGram
            case .reverseFlash: return .reverseFlash
            case .off: break
            }
        }
        // An explicit choice is applied exactly: picking FlashGram while the app
        // itself is in Reverse Flash must still give the Flash music theme.
        return self.style.value
    }

    /// The storm of the music widget: the player's own Flash theme, or else the app's.
    static var widgetVariant: GGFlashThemeVariant {
        let variant = self.current.flashVariant
        return variant == .off ? GGAppearanceSnapshot.current.flashVariant : variant
    }
}
