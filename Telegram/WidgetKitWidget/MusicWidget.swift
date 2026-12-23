#if arch(arm64) || arch(x86_64)
import AppIntents
import SwiftUI
import UIKit
import WidgetKit
import GGCore
import GGFormula1WidgetIntents
import GGMusicCarCore

/// The song and two large buttons: also FlashGram's place on the CarPlay screen, which shows small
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
    }
}

@available(iOS 17.0, *)
struct GGMusicWidgetEntry: TimelineEntry {
    let date: Date
    /// `nil` when the app has nothing to share it with: a sideload may come without the App Group.
    let state: GGMusicWidgetState?
    /// The one from "Edit Widget".
    let playlist: GGMusicCarPlaylist?
    let cover: UIImage?
}

@available(iOS 17.0, *)
struct GGMusicWidgetProvider: AppIntentTimelineProvider {
    private func entry(_ configuration: GGMusicWidgetConfigurationIntent, date: Date) -> GGMusicWidgetEntry {
        let state = GGMusicWidgetState.read(directory: GGMusicWidgetState.sharedDirectory)
        let playlist = configuration.playlist.map { chosen in
            state?.playlists.first { $0.id == chosen.id } ?? GGMusicCarPlaylist(id: chosen.id, title: chosen.title, detail: chosen.detail)
        }
        let cover = state?.cover.flatMap { _ in
            GGMusicWidgetState.sharedDirectory.flatMap { UIImage(contentsOfFile: $0.appendingPathComponent(GGMusicWidgetState.coverName).path) }
        }
        return GGMusicWidgetEntry(date: date, state: state, playlist: playlist, cover: cover)
    }

    func placeholder(in context: Context) -> GGMusicWidgetEntry {
        return GGMusicWidgetEntry(date: Date(), state: nil, playlist: nil, cover: nil)
    }

    func snapshot(for configuration: GGMusicWidgetConfigurationIntent, in context: Context) async -> GGMusicWidgetEntry {
        return self.entry(configuration, date: Date())
    }

    func timeline(for configuration: GGMusicWidgetConfigurationIntent, in context: Context) async -> Timeline<GGMusicWidgetEntry> {
        let entry = self.entry(configuration, date: Date())
        var entries = [entry]
        // The app reloads the widget with every change. This is for an app that iOS has closed in the middle of a song.
        if let end = entry.state?.playingUntil, end > entry.date {
            entries.append(GGMusicWidgetEntry(date: end, state: entry.state, playlist: entry.playlist, cover: entry.cover))
        }
        return Timeline(entries: entries, policy: .never)
    }
}

@available(iOS 17.0, *)
struct GGMusicWidgetView: View {
    let entry: GGMusicWidgetEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.showsWidgetContainerBackground) private var hasBackground

    var body: some View {
        GGMusicWidgetContent(entry: self.entry, isMedium: self.family == .systemMedium, isPlain: self.mode != .fullColor, hasBackground: self.hasBackground)
            .containerBackground(for: .widget) { GGMusicWidgetBackground(look: GGMusicWidgetLook(self.entry.state)) }
    }
}

struct GGMusicWidgetLook {
    let ground: Color
    let raised: Color
    let accent: Color
    /// On `accent`.
    let glyph: Color

    init(_ state: GGMusicWidgetState?) {
        func color(_ rgb: UInt32) -> Color {
            return Color(red: Double(rgb >> 16 & 0xff) / 255, green: Double(rgb >> 8 & 0xff) / 255, blue: Double(rgb & 0xff) / 255)
        }
        let variant = state.map { GGFlashThemeVariant(rawValue: $0.look) ?? .off } ?? .flash
        if let palette = variant.palette {
            self.ground = color(palette.surface)
            self.raised = color(palette.pressed)
            self.accent = color(palette.accent)
            self.glyph = variant == .reverseFlash ? color(palette.surface) : .white
        } else {
            self.ground = color(0x0b0f16)
            self.raised = color(0x1b2a40)
            self.accent = color(0x2f8cff)
            self.glyph = .white
        }
    }
}

struct GGMusicWidgetBackground: View {
    let look: GGMusicWidgetLook

    var body: some View {
        ZStack {
            LinearGradient(colors: [self.look.raised, self.look.ground], startPoint: .topTrailing, endPoint: UnitPoint(x: 0.35, y: 0.8))
            RadialGradient(colors: [self.look.accent.opacity(0.35), .clear], center: UnitPoint(x: 0.95, y: 0), startRadius: 0, endRadius: 170)
        }
    }
}

@available(iOS 17.0, *)
struct GGMusicWidgetContent: View {
    let entry: GGMusicWidgetEntry
    let isMedium: Bool
    /// A tinted or clear Home Screen keeps only the shapes.
    let isPlain: Bool
    /// CarPlay and StandBy put the widget on a ground of their own, light or dark.
    let hasBackground: Bool

    private let look: GGMusicWidgetLook

    init(entry: GGMusicWidgetEntry, isMedium: Bool, isPlain: Bool, hasBackground: Bool) {
        self.entry = entry
        self.isMedium = isMedium
        self.isPlain = isPlain
        self.hasBackground = hasBackground
        self.look = GGMusicWidgetLook(entry.state)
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

    private var primary: Color { return self.hasBackground ? .white : .primary }

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            // Sizes follow the widget: a car's screen gives it a size of its own.
            let unit = min(1.7, max(0.8, height / 126))
            if self.isMedium {
                HStack(spacing: 14) {
                    self.artwork(height)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 5) {
                            self.bolt(18 * unit)
                            Text("FlashGram").font(.system(size: 12 * unit, weight: .heavy)).italic()
                        }
                        Spacer(minLength: 2)
                        self.words(unit, lines: self.detail.isEmpty ? 2 : 1)
                        Spacer(minLength: 6)
                        self.buttons(42 * unit, unit: unit)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: 0) {
                        self.bolt(38 * unit)
                        Spacer(minLength: 4)
                        if self.song != nil && self.entry.cover != nil { self.artwork(36 * unit) }
                    }
                    Spacer(minLength: 2)
                    self.words(unit, lines: self.detail.isEmpty ? 2 : 1)
                    Spacer(minLength: 5)
                    self.buttons(42 * unit, unit: unit)
                }
            }
        }
        .foregroundColor(self.primary)
        .environment(\.layoutDirection, GGLocalization.shared.languageCode == "ar" ? .rightToLeft : .leftToRight)
    }

    private func words(_ unit: CGFloat, lines: Int) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(self.title).font(.system(size: 16 * unit, weight: .bold)).lineLimit(lines).minimumScaleFactor(0.8).widgetAccentable()
            if !self.detail.isEmpty {
                Text(self.detail).font(.system(size: 12.5 * unit, weight: .medium)).foregroundColor(self.primary.opacity(0.68)).lineLimit(1).minimumScaleFactor(0.85)
            }
        }
        .privacySensitive(self.song != nil)
    }

    @ViewBuilder private func artwork(_ side: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: side * 0.2, style: .continuous)
        if self.song != nil, let cover = self.entry.cover {
            self.picture(Image(uiImage: cover)).aspectRatio(contentMode: .fill).frame(width: side, height: side).clipShape(shape)
        } else {
            shape.fill(self.primary.opacity(0.09)).frame(width: side, height: side).overlay { self.bolt(side * 0.72) }
        }
    }

    private func bolt(_ side: CGFloat) -> some View {
        self.picture(Image("Widget/FlashGramBolt")).aspectRatio(contentMode: .fit).frame(width: side, height: side)
    }

    /// A tinted Home Screen would fill an ordinary picture with one colour.
    @ViewBuilder private func picture(_ image: Image) -> some View {
        if #available(iOS 18.0, *), self.isPlain {
            image.resizable().widgetAccentedRenderingMode(.desaturated)
        } else {
            image.resizable()
        }
    }

    private var playCommand: GGMusicCarCommand {
        if self.isPlaying { return .pause }
        // `nil` goes on with the song that is shown.
        let playlistID = self.song == nil ? self.entry.playlist?.id : nil
        return self.entry.state == nil ? .toggle(playlistID: playlistID) : .play(playlistID: playlistID, shuffled: false)
    }

    private var nextCommand: GGMusicCarCommand {
        // The playlist that is shown has not started yet: its first song is the next one.
        guard self.entry.state != nil, self.song == nil, let playlist = self.entry.playlist else { return .next }
        return .play(playlistID: playlist.id, shuffled: false)
    }

    private func buttons(_ side: CGFloat, unit: CGFloat) -> some View {
        HStack(spacing: 8 * unit) {
            Button(intent: GGMusicControlIntent(self.playCommand)) {
                Image(systemName: self.entry.state == nil ? "playpause.fill" : self.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 20 * unit, weight: .bold))
                    .foregroundColor(self.isPlain ? self.primary : self.look.glyph)
                    .frame(maxWidth: .infinity).frame(height: side)
                    .background { Capsule().fill(self.isPlain ? self.primary.opacity(0.25) : self.look.accent) }
                    .contentShape(Capsule())
            }
            .accessibilityLabel(self.isPlaying ? GGStrings.Music.pause : GGStrings.Music.play)
            Button(intent: GGMusicControlIntent(self.nextCommand)) {
                Image(systemName: "forward.fill")
                    .font(.system(size: 18 * unit, weight: .bold))
                    .frame(width: side * 1.22, height: side)
                    .background { Capsule().fill(self.primary.opacity(0.15)) }
                    .contentShape(Capsule())
            }
            .accessibilityLabel(GGStrings.Music.next)
        }
        .buttonStyle(.plain)
        .environment(\.layoutDirection, .leftToRight)
    }
}
#endif
