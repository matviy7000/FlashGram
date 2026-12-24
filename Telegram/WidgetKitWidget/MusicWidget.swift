#if arch(arm64) || arch(x86_64)
import AppIntents
import SwiftUI
import UIKit
import WidgetKit
import GGCore
import GGFormula1Artwork
import GGFormula1WidgetIntents
import GGMusicCarCore

/// The song and its player: also FlashGram's place on the CarPlay screen, which shows small
/// widgets from iOS 26 and needs no permission from Apple for them.
@available(iOS 17.0, *)
struct GGMusicWidget: Widget {
    var body: some WidgetConfiguration {
        F1WidgetText.adopt(nil)
        return AppIntentConfiguration(kind: GGMusicWidgetState.kind, intent: GGMusicWidgetConfigurationIntent.self, provider: GGMusicWidgetProvider()) { entry in
            GGMusicWidgetView(entry: entry)
        }
        .configurationDisplayName("FlashGram · " + GGStrings.Music.title)
        .description(GGStrings.Music.widgetInfo)
        .supportedFamilies([.systemSmall, .systemMedium])
        // The storm fills all of it.
        .contentMarginsDisabled()
    }
}

@available(iOS 17.0, *)
struct GGMusicWidgetEntry: TimelineEntry {
    let date: Date
    /// `nil` until the app has written the first one.
    let state: GGMusicWidgetState?
    /// The one from "Edit Widget".
    let playlist: GGMusicCarPlaylist?
    let cover: UIImage?
    var look = GGFlashThemeVariant.flash
}

@available(iOS 17.0, *)
struct GGMusicWidgetProvider: AppIntentTimelineProvider {
    private func entry(_ configuration: GGMusicWidgetConfigurationIntent, date: Date) -> GGMusicWidgetEntry {
        let state = GGMusicWidgetState.read(directory: GGMusicWidgetState.directory)
        let playlist = configuration.playlist.map { chosen in
            state?.playlists.first { $0.id == chosen.id } ?? GGMusicCarPlaylist(id: chosen.id, title: chosen.title, detail: chosen.detail)
        }
        let cover = state?.cover.flatMap { _ in
            GGMusicWidgetState.directory.flatMap { UIImage(contentsOfFile: $0.appendingPathComponent(GGMusicWidgetState.coverName).path) }
        }
        return GGMusicWidgetEntry(date: date, state: state, playlist: playlist, cover: cover, look: Self.look(configuration.theme, state: state))
    }

    private static func look(_ theme: GGMusicWidgetTheme, state: GGMusicWidgetState?) -> GGFlashThemeVariant {
        switch theme {
        case .app: return state.map { GGFlashThemeVariant(rawValue: $0.look) ?? .off } ?? .flash
        case .flash: return .flash
        case .reverseFlash: return .reverseFlash
        case .cover: return .off
        }
    }

    func placeholder(in context: Context) -> GGMusicWidgetEntry {
        let state = GGMusicWidgetState.read(directory: GGMusicWidgetState.directory)
        return GGMusicWidgetEntry(date: Date(), state: nil, playlist: nil, cover: nil, look: Self.look(.app, state: state))
    }

    func snapshot(for configuration: GGMusicWidgetConfigurationIntent, in context: Context) async -> GGMusicWidgetEntry {
        await self.refresh()
        return self.entry(configuration, date: Date())
    }

    /// Only for a sideload without the App Group.
    private func refresh() async {
        guard let link = GGMusicWidgetState.link, let directory = GGMusicWidgetState.directory else { return }
        await link.refresh(directory: directory)
    }

    func timeline(for configuration: GGMusicWidgetConfigurationIntent, in context: Context) async -> Timeline<GGMusicWidgetEntry> {
        await self.refresh()
        let entry = self.entry(configuration, date: Date())
        var entries = [entry]
        // The app reloads the widget with every change. This is for an app that iOS has closed in the middle of a song.
        if let end = entry.state?.playingUntil, end > entry.date {
            entries.append(GGMusicWidgetEntry(date: end, state: entry.state, playlist: entry.playlist, cover: entry.cover, look: entry.look))
        }
        return Timeline(entries: entries, policy: .never)
    }
}

@available(iOS 17.0, *)
struct GGMusicWidgetView: View {
    let entry: GGMusicWidgetEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.widgetContentMargins) private var margins
    @Environment(\.showsWidgetContainerBackground) private var hasGround
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @Environment(\.isLuminanceReduced) private var isDimmed

    var body: some View {
        GGMusicWidgetContent(entry: self.entry, isMedium: self.family == .systemMedium, isPlain: self.mode != .fullColor,
                             isStill: self.reducesMotion || self.isDimmed, isBare: !self.hasGround, margins: self.margins)
            .containerBackground(for: .widget) { Color.black }
    }
}

/// FlashGram's theme, on a widget.
struct GGMusicWidgetLook {
    /// The living storm of the theme, on film.
    let storm: String?
    let logo: String
    let accent: Color
    /// The light in the clouds.
    let glow: Color

    init(_ variant: GGFlashThemeVariant) {
        switch variant {
        case .flash:
            self.storm = "storm_flash"
            self.logo = "Widget/FlashGramLogo"
            self.accent = Color(red: 1, green: 0.55, blue: 0.16)
            self.glow = Color(red: 0.62, green: 0.1, blue: 0.02)
        case .reverseFlash:
            self.storm = "storm_reverse"
            self.logo = "Widget/ReverseFlashLogo"
            self.accent = Color(red: 1, green: 0.2, blue: 0.24)
            self.glow = Color(red: 0.5, green: 0.27, blue: 0.02)
        case .off:
            self.storm = nil
            self.logo = "Widget/FlashGramLogo"
            self.accent = .clear
            self.glow = .clear
        }
    }
}

/// A player like the one of Apple Music, in the storm of the Flash themes.
@available(iOS 17.0, *)
struct GGMusicWidgetContent: View {
    let entry: GGMusicWidgetEntry
    let isMedium: Bool
    /// A tinted or clear Home Screen keeps only the shapes.
    let isPlain: Bool
    let isStill: Bool
    /// CarPlay and StandBy take the ground of a widget away. There the storm is a card of its own, and bright enough for a
    /// screen in daylight.
    let isBare: Bool
    let margins: EdgeInsets

    private let look: GGMusicWidgetLook

    init(entry: GGMusicWidgetEntry, isMedium: Bool, isPlain: Bool, isStill: Bool, isBare: Bool = false, margins: EdgeInsets) {
        self.entry = entry
        self.isMedium = isMedium
        self.isPlain = isPlain
        self.isStill = isStill
        self.isBare = isBare
        let edge: CGFloat = isBare ? 14 : 0
        self.margins = EdgeInsets(top: max(edge, margins.top), leading: max(edge, margins.leading), bottom: max(edge, margins.bottom), trailing: max(edge, margins.trailing))
        self.look = GGMusicWidgetLook(entry.look)
        GGLocalization.shared.setTelegramLanguageCode(entry.state?.language ?? Locale.preferredLanguages.first ?? "en")
    }

    private var isPlaying: Bool { return self.entry.state?.isPlaying(at: self.entry.date) ?? false }

    /// The last song, unless the button would start another playlist.
    private var song: (title: String, performer: String)? {
        guard let state = self.entry.state, let title = state.title,
              self.isPlaying || self.entry.playlist == nil || self.entry.playlist?.id == state.playlistID else { return nil }
        return (title, state.performer ?? "")
    }

    private var title: String { return self.song?.title ?? self.entry.playlist?.title ?? GGStrings.Music.title }
    private var detail: String { return self.song.map(\.performer) ?? self.entry.playlist?.detail ?? GGStrings.Music.widgetIdle }
    private var cover: UIImage? { return self.song == nil ? nil : self.entry.cover }
    /// Another song slides in instead of the last one.
    private var songID: String { return self.song == nil ? "playlist " + (self.entry.playlist?.id ?? "") : self.entry.state?.trackID ?? "" }

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height - self.margins.top - self.margins.bottom
            // Sizes follow the widget: a car's screen gives it a size of its own.
            let unit = min(1.7, max(0.8, height / 126))
            Group {
                if self.isMedium { self.medium(height, unit) } else { self.small(unit) }
            }
            .padding(self.margins)
            .frame(width: geometry.size.width, height: geometry.size.height)
            .background { self.background(geometry.size) }
        }
        .foregroundColor(self.isPlain ? .primary : .white)
        .environment(\.layoutDirection, GGLocalization.shared.languageCode == "ar" ? .rightToLeft : .leftToRight)
    }

    private func small(_ unit: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                self.artwork(46 * unit)
                Spacer(minLength: 4)
                if self.cover != nil { self.logo(24 * unit) }
            }
            Spacer(minLength: 3)
            self.words(15 * unit, lines: self.detail.isEmpty ? 2 : 1)
            Spacer(minLength: 0)
            self.buttons(42 * unit, unit: unit)
        }
    }

    private func medium(_ height: CGFloat, _ unit: CGFloat) -> some View {
        HStack(spacing: 15 * unit) {
            self.artwork(height)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 6) {
                    self.words(16 * unit, lines: 1)
                    Spacer(minLength: 0)
                    if self.cover != nil { self.logo(26 * unit) }
                }
                Spacer(minLength: 2)
                self.progress(unit)
                Spacer(minLength: 0)
                self.buttons(46 * unit, unit: unit * 1.12)
            }
        }
    }

    // MARK: Background

    @ViewBuilder private func background(_ size: CGSize) -> some View {
        if !self.isPlain {
            ZStack {
                if let storm = self.look.storm {
                    let height = max(size.height, size.width / 2)
                    if self.isStill, let still = F1SpinningCar.still(storm, clear: false) {
                        Image(uiImage: still).resizable().aspectRatio(contentMode: .fill)
                    } else if !self.isStill {
                        F1SpinningCar(film: storm, height: height)
                    }
                } else if let cover = self.cover {
                    // The colours of the cover, as in Apple Music.
                    Image(uiImage: cover).resizable().aspectRatio(contentMode: .fill).blur(radius: 26, opaque: true).saturation(1.35)
                } else {
                    LinearGradient(colors: [Color(white: 0.24), Color(white: 0.1)], startPoint: .top, endPoint: .bottom)
                }
                if self.isBare, self.look.storm != nil {
                    LinearGradient(colors: [self.look.glow.opacity(0.62), self.look.glow.opacity(0.34), self.look.glow.opacity(0.7)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        .blendMode(.plusLighter)
                }
                // For the words, wherever the lightning strikes.
                LinearGradient(colors: [.black.opacity(self.isBare ? 0 : 0.12), .black.opacity(self.isBare ? 0.25 : 0.5)], startPoint: .top, endPoint: .bottom)
                // Without the app's word nobody knows that it is silent.
                if self.entry.state != nil, !self.isPlaying { Color.black.opacity(self.isBare ? 0.1 : 0.22) }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: self.isBare ? min(size.width, size.height) * 0.14 : 0, style: .continuous))
            .accessibilityHidden(true)
        }
    }

    // MARK: The song

    private func words(_ size: CGFloat, lines: Int) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(self.title).font(.system(size: size, weight: .semibold)).lineLimit(lines).minimumScaleFactor(0.85).widgetAccentable()
            if !self.detail.isEmpty {
                Text(self.detail).font(.system(size: size * 0.86)).opacity(0.72).lineLimit(1).minimumScaleFactor(0.85)
            }
        }
        .shadow(color: self.isPlain ? .clear : .black.opacity(0.55), radius: 3, y: 1)
        .id(self.songID)
        .transition(.push(from: .trailing))
        .invalidatableContent()
        .privacySensitive(self.song != nil)
    }

    private func artwork(_ side: CGFloat) -> some View {
        self.picture(self.cover.map { Image(uiImage: $0) } ?? Image(self.look.logo))
            .aspectRatio(contentMode: .fill)
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: max(7, side * 0.1), style: .continuous))
            .shadow(color: self.isPlain ? .clear : .black.opacity(0.45), radius: 7, y: 3)
            .id(self.songID)
            .transition(.scale(scale: 0.8).combined(with: .opacity))
            .accessibilityHidden(true)
    }

    private func logo(_ side: CGFloat) -> some View {
        self.picture(Image(self.look.logo))
            .aspectRatio(contentMode: .fit)
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: side * 0.24, style: .continuous))
            .accessibilityLabel("FlashGram")
    }

    /// A tinted Home Screen would fill an ordinary picture with one colour.
    @ViewBuilder private func picture(_ image: Image) -> some View {
        if #available(iOS 18.0, *), self.isPlain {
            image.resizable().interpolation(.high).widgetAccentedRenderingMode(.desaturated)
        } else {
            image.resizable().interpolation(.high)
        }
    }

    // MARK: Where it stands

    private func progress(_ unit: CGFloat) -> some View {
        let state = self.song == nil ? nil : self.entry.state
        let duration = state?.duration ?? 0, place = min(duration, state?.position ?? 0)
        return VStack(spacing: 2 * unit) {
            if self.isPlaying, let start = state?.startedAt, duration > 0 {
                // The system moves these by itself.
                let range = start ... start.addingTimeInterval(duration)
                ProgressView(timerInterval: range, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                HStack(spacing: 0) {
                    Text(timerInterval: range, countsDown: false).frame(maxWidth: .infinity, alignment: .leading)
                    Text(timerInterval: range, countsDown: true).multilineTextAlignment(.trailing).frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                ProgressView(value: duration > 0 ? place / duration : 0)
                HStack(spacing: 0) {
                    Text(duration > 0 ? Self.clock(place) : "--:--")
                    Spacer(minLength: 0)
                    Text(duration > 0 ? Self.clock(duration - place) : "--:--")
                }
            }
        }
        .progressViewStyle(.linear)
        .tint(self.isPlain ? .primary : .white)
        .font(.system(size: 10 * unit, weight: .medium).monospacedDigit())
        .foregroundColor((self.isPlain ? Color.primary : .white).opacity(0.7))
        .lineLimit(1)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }

    private static func clock(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded(.down))
        return whole >= 3600 ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60) : String(format: "%d:%02d", whole / 60, whole % 60)
    }

    // MARK: Buttons

    /// `nil` goes on with the song that is shown.
    private var playlistID: String? { return self.song == nil ? self.entry.playlist?.id : nil }

    /// The playlist that is shown may not have started yet: whatever is tapped starts it.
    private func command(_ command: GGMusicCarCommand) -> GGMusicControlIntent {
        guard self.entry.state != nil, let playlistID = self.playlistID else { return GGMusicControlIntent(command) }
        return GGMusicControlIntent(.play(playlistID: playlistID, shuffled: false))
    }

    private var playOrPause: GGMusicControlIntent {
        // Until the app has told whether music plays, it decides.
        guard self.entry.state != nil else { return GGMusicControlIntent(.toggle(playlistID: self.playlistID)) }
        return self.command(self.isPlaying ? .pause : .play(playlistID: nil, shuffled: false))
    }

    /// The bare white signs of Apple Music. What is tapped is larger than what is seen: this is for a car too.
    private func buttons(_ height: CGFloat, unit: CGFloat) -> some View {
        HStack(spacing: 0) {
            Button(intent: self.command(.previous)) { self.sign("backward.fill", 20 * unit, height) }
                .accessibilityLabel(GGStrings.Music.previous)
            // One button for both. A toggle changes its sign at once, before the player has answered.
            Toggle(isOn: self.isPlaying, intent: self.playOrPause) { EmptyView() }
                .toggleStyle(GGMusicPlayStyle { self.sign($0 ? "pause.fill" : "play.fill", 32 * unit, height) })
            .shadow(color: self.isPlain ? .clear : self.look.accent.opacity(0.85), radius: 7)
            .accessibilityLabel(self.isPlaying ? GGStrings.Music.pause : GGStrings.Music.play)
            Button(intent: self.command(.next)) { self.sign("forward.fill", 20 * unit, height) }
                .accessibilityLabel(GGStrings.Music.next)
        }
        .buttonStyle(.plain)
        .environment(\.layoutDirection, .leftToRight)
    }

    private func sign(_ name: String, _ size: CGFloat, _ height: CGFloat) -> some View {
        Image(systemName: name)
            .font(.system(size: size, weight: .medium))
            .contentTransition(.symbolEffect(.replace))
            .shadow(color: self.isPlain ? .clear : .black.opacity(0.4), radius: 2, y: 1)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .contentShape(Rectangle())
            .widgetAccentable()
    }
}

@available(iOS 17.0, *)
private struct GGMusicPlayStyle<Sign: View>: ToggleStyle {
    let sign: (Bool) -> Sign

    func makeBody(configuration: Configuration) -> some View { return self.sign(configuration.isOn) }
}
#endif
