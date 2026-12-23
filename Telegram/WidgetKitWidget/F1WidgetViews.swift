#if arch(arm64) || arch(x86_64)
import AppIntents
import Foundation
import GGCore
import GGFormula1Artwork
import GGFormula1Core
import GGFormula1WidgetIntents
import SwiftUI
import WidgetKit

/// The app's translations in the widget. The extension does not hear from Telegram which language it uses.
enum F1WidgetText {
    static func adopt(_ state: F1WidgetState?) {
        GGLocalization.shared.setTelegramLanguageCode(state?.language ?? Locale.preferredLanguages.first ?? "en")
    }

    static var locale: Locale {
        return Locale(identifier: GGLocalization.shared.languageCode + (Locale.current.regionCode.map { "_" + $0 } ?? ""))
    }

    static func session(_ kind: F1SessionKind) -> String {
        switch kind {
        case .practice1: return GGStrings.Formula1.practice1
        case .practice2: return GGStrings.Formula1.practice2
        case .practice3: return GGStrings.Formula1.practice3
        case .sprintShootout: return GGStrings.Formula1.sprintShootout
        case .sprintQualifying: return GGStrings.Formula1.sprintQualifying
        case .sprint: return GGStrings.Formula1.sprint
        case .qualifying: return GGStrings.Formula1.qualifying
        case .race: return GGStrings.Formula1.race
        case .other: return GGStrings.Formula1.session
        }
    }

    static func words() -> F1WidgetWords {
        var words = F1WidgetWords()
        words.days = GGStrings.Formula1.days
        words.drivers = GGStrings.Formula1.drivers
        words.teams = GGStrings.Formula1.teams
        words.stale = GGStrings.Formula1.cached
        words.hidden = GGStrings.Formula1.hidden
        words.seasonBreak = GGStrings.Formula1.offseason
        words.pending = GGStrings.Formula1.noEvents
        words.session = { F1WidgetText.session($0) }
        return words
    }

    /// "Bahrain GP": the whole name leaves no room for anything else.
    static func short(_ event: String) -> String {
        return event.replacingOccurrences(of: "Grand Prix", with: "GP")
    }

    static func moment(_ date: Date, hasTime: Bool) -> String {
        return self.format(date, "MMMd" + (hasTime ? self.clock : ""))
    }

    static func weekday(_ date: Date) -> String { return self.format(date, "EEE" + self.clock) }

    /// The device's own choice between 12 and 24 hours, which a locale made from a language does not know.
    private static var clock: String {
        let sample = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current) ?? "HH"
        return sample.contains("a") ? "hmma" : "HHmm"
    }

    private static func format(_ date: Date, _ template: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = self.locale
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: date)
    }

    /// Midnights until a day: "1" is tomorrow, whatever the hour.
    static func days(_ now: Date, _ date: Date) -> Int {
        let calendar = Calendar.current
        return max(0, calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0)
    }

    /// The words of the countdown without its number, which is drawn larger.
    static func daysToGo(_ count: Int) -> String { return self.words(GGStrings.Formula1.daysToGo(count: count), count) }
    static func days(_ count: Int) -> String { return self.words(GGStrings.Formula1.daysCount(count: count), count) }

    private static func words(_ text: String, _ count: Int) -> String {
        return text.replacingOccurrences(of: String(count), with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum F1WidgetSection: String {
    case garage, next, weekend, timing, standings, teams, favorites, news, quiz

    var title: String {
        switch self {
        case .garage: return GGStrings.Formula1.garage
        case .next: return GGStrings.Formula1.next
        case .weekend: return GGStrings.Formula1.weekend
        case .timing: return GGStrings.Formula1.live
        case .standings: return GGStrings.Formula1.standings
        case .teams: return GGStrings.Formula1.teams
        case .favorites: return GGStrings.Formula1.favorites
        case .news: return GGStrings.Formula1.news
        case .quiz: return GGStrings.Formula1.quiz
        }
    }

    var route: String {
        switch self {
        case .garage, .teams: return "teams"
        case .next, .weekend: return "session"
        case .timing: return "live"
        case .standings: return "standings"
        case .favorites: return "drivers"
        case .news: return "news"
        case .quiz: return "quiz"
        }
    }

    var families: [WidgetFamily] {
        guard #available(iOS 16.0, *) else { return [.systemSmall, .systemMedium, .systemLarge] }
        switch self {
        case .garage: return [.systemSmall, .systemMedium, .systemLarge]
        case .next: return [.systemSmall, .systemMedium, .systemLarge, .accessoryInline, .accessoryRectangular, .accessoryCircular]
        case .teams: return [.systemSmall, .accessoryRectangular]
        default: return [.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular]
        }
    }
}

struct F1WidgetEntry: TimelineEntry {
    let date: Date
    let state: F1WidgetState?
    /// The app's own data: it knows the favourites. Without it the garage shows every team in turn.
    let isShared: Bool
    /// The Garage: the chosen team, and whether the widget's arrows change it.
    var car: F1TeamCar? = nil
    var hasArrows = false
}

private func f1Color(_ rgb: UInt32) -> Color {
    return Color(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
}

/// The colour that the pictures of the turning car end in.
private let f1Ground = Color(red: 11.0 / 255, green: 13.0 / 255, blue: 18.0 / 255)

private extension Text {
    func racing(_ size: CGFloat) -> Text { return self.font(.system(size: size, weight: .black)).italic() }
}

struct F1WidgetView: View {
    let entry: F1WidgetEntry
    let section: F1WidgetSection
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if #available(iOS 16.0, *) {
            F1WidgetTinted(entry: self.entry, section: self.section, family: self.family)
        } else {
            F1WidgetContent(entry: self.entry, section: self.section, family: self.family, isPlain: false)
        }
    }
}

/// Tinted and clear Home Screens keep only the shapes: opaque pictures would become blocks.
@available(iOS 16.0, *)
private struct F1WidgetTinted: View {
    let entry: F1WidgetEntry
    let section: F1WidgetSection
    let family: WidgetFamily
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        F1WidgetContent(entry: self.entry, section: self.section, family: self.family, isPlain: self.mode != .fullColor)
    }
}

struct F1WidgetContent: View {
    let entry: F1WidgetEntry
    let section: F1WidgetSection
    let family: WidgetFamily
    let isPlain: Bool

    init(entry: F1WidgetEntry, section: F1WidgetSection, family: WidgetFamily, isPlain: Bool) {
        self.entry = entry
        self.section = section
        self.family = family
        self.isPlain = isPlain
        F1WidgetText.adopt(entry.state)
    }

    private var state: F1WidgetState? { return self.entry.state }

    private var tint: Color {
        if self.section == .garage { return f1Color(F1RacingPalette.teamRGB(self.car.id) ?? 0xff6a3c) }
        return self.state?.circuitTintRGB.map(f1Color) ?? f1Color(0xff6a3c)
    }

    private var isAccessory: Bool {
        guard #available(iOS 16.0, *) else { return false }
        return [.accessoryCircular, .accessoryRectangular, .accessoryInline].contains(self.family)
    }

    var body: some View {
        if #available(iOS 17.0, *) {
            self.content.containerBackground(for: .widget) { if !self.isAccessory { self.background } }
        } else if self.isAccessory {
            self.content
        } else {
            self.content.background { self.background }
        }
    }

    @ViewBuilder private var background: some View {
        ZStack {
            f1Ground
            if self.section != .garage {
                RadialGradient(colors: [self.tint.opacity(0.42), self.tint.opacity(0.1), .clear], center: UnitPoint(x: 0.92, y: 0.02), startRadius: 0, endRadius: 260)
                F1SpeedLines().fill(LinearGradient(colors: [.white.opacity(0.07), .clear], startPoint: .topTrailing, endPoint: .bottomLeading))
            }
        }
    }

    @ViewBuilder private var content: some View {
        if self.isAccessory {
            if #available(iOS 16.0, *) { self.accessory.widgetURL(self.link) }
        } else {
            Group {
                if self.section == .garage {
                    self.garage
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        self.header(self.heading)
                        if let state = self.state { self.main(state) } else { self.empty }
                    }.padding(15).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }.foregroundColor(.white).widgetURL(self.link)
        }
    }

    // MARK: Pieces

    private var heading: String {
        if self.section == .timing, let title = self.state?.timingTitle ?? self.state?.resultTitle { return F1WidgetText.short(title) }
        return self.section.title
    }

    private func header(_ title: String) -> some View {
        HStack(spacing: 6) {
            F1KerbMark().fill(self.tint).frame(width: 13, height: 12)
            Text(title.uppercased()).font(.system(size: 10.5, weight: .heavy)).foregroundColor(.white.opacity(0.75)).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            if let state = self.state, state.isStale(now: self.entry.date), self.family != .systemSmall {
                Image(systemName: "clock").font(.system(size: 10, weight: .bold)).foregroundColor(.white.opacity(0.4)).accessibilityLabel(Text(state.staleLabel))
            }
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 8) {
            Spacer(minLength: 0)
            Image(systemName: "flag.checkered").font(.system(size: 30, weight: .bold)).foregroundColor(self.tint)
            Text(GGStrings.Formula1.openApp).font(.system(size: 14, weight: .bold)).lineLimit(2).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
    }

    private func hidden(_ state: F1WidgetState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Spacer(minLength: 0)
            Image(systemName: "eye.slash.fill").font(.system(size: 26, weight: .bold)).foregroundColor(self.tint)
            Text(state.hiddenLabel).font(.system(size: 14, weight: .bold)).lineLimit(3).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private func main(_ state: F1WidgetState) -> some View {
        switch self.section {
        case .garage: EmptyView()
        case .next: self.next(state)
        case .weekend: self.weekend(state)
        case .quiz: self.quiz(state)
        case .timing, .standings, .teams, .favorites, .news:
            if state.hidden {
                self.hidden(state)
            } else if self.section == .standings, self.family != .systemSmall {
                let limit = self.family == .systemLarge ? 11 : 5
                HStack(alignment: .top, spacing: 18) {
                    self.table(Array(state.standings.prefix(limit)), title: self.family == .systemLarge ? GGStrings.Formula1.drivers : nil)
                    self.table(Array(state.teams.prefix(limit)), title: self.family == .systemLarge ? GGStrings.Formula1.teams : nil)
                }
            } else if self.section == .news {
                self.news(state)
            } else {
                let rows = self.rows(state), limit = self.family == .systemLarge ? 11 : 5
                if rows.isEmpty { self.empty } else { self.table(Array(rows.prefix(limit)), title: nil) }
            }
        }
    }

    private func circuit(_ state: F1WidgetState, flat: Bool = false) -> F1CircuitGeometry? {
        return state.circuitGeometryID.flatMap { F1CircuitGeometry.geometry(id: $0) }
    }

    // MARK: The next session

    @ViewBuilder private func next(_ state: F1WidgetState) -> some View {
        let isSmall = self.family == .systemSmall, geometry = self.circuit(state)
        if self.family == .systemLarge, let geometry {
            F1CircuitArt(geometry: geometry, tint: self.tint).frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal, 24)
        }
        VStack(alignment: .leading, spacing: 2) {
            Text(F1WidgetText.short(state.title)).racing(isSmall ? 18 : 24).lineLimit(isSmall ? 1 : 2).minimumScaleFactor(0.6)
            Text(state.subtitle + (state.date.map { " · " + F1WidgetText.moment($0, hasTime: true) } ?? "")).font(.system(size: isSmall ? 11 : 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.7)).lineLimit(isSmall ? 2 : 1).minimumScaleFactor(0.75)
        }
        if self.family != .systemLarge { Spacer(minLength: 0) }
        HStack(alignment: .bottom, spacing: 8) {
            if let date = state.date, date > self.entry.date {
                self.countdown(date, small: isSmall)
            } else {
                Text(GGStrings.Formula1.pending).font(.system(size: 12, weight: .semibold)).foregroundColor(.white.opacity(0.6)).opacity(state.date == nil ? 1 : 0)
            }
            Spacer(minLength: 0)
            if self.family != .systemLarge, let geometry {
                F1CircuitArt(geometry: geometry, tint: self.tint).frame(width: isSmall ? 58 : 122, height: isSmall ? 50 : 86)
                    .padding(.top, isSmall ? 0 : -34)
            }
        }
    }

    private func countdown(_ date: Date, small: Bool) -> some View {
        let days = Int(date.timeIntervalSince(self.entry.date)) / 86_400
        return HStack(alignment: .firstTextBaseline, spacing: small ? 4 : 10) {
            if days > 0 {
                VStack(alignment: .leading, spacing: -2) {
                    Text(String(days)).racing(small ? 32 : 40).foregroundColor(self.tint).lineLimit(1).minimumScaleFactor(0.6)
                    Text(F1WidgetText.days(days)).font(.system(size: 10, weight: .bold)).foregroundColor(.white.opacity(0.55))
                }
            }
            if !small || days == 0 {
                Text(date.addingTimeInterval(-Double(days) * 86_400), style: .timer).font(.system(size: small ? 21 : 24, weight: .bold).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.5).frame(maxWidth: 118, alignment: .leading)
            }
        }
    }

    // MARK: The weekend

    @ViewBuilder private func weekend(_ state: F1WidgetState) -> some View {
        let geometry = self.circuit(state), upcoming = state.schedule.filter { ($0.date ?? .distantFuture) > self.entry.date }
        let rows = upcoming.isEmpty ? state.schedule : upcoming
        switch self.family {
        case .systemSmall:
            Text(F1WidgetText.short(state.title)).racing(17).lineLimit(1).minimumScaleFactor(0.6)
            self.sessions(Array(rows.prefix(4)))
        case .systemMedium:
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(F1WidgetText.short(state.title)).racing(19).lineLimit(2).minimumScaleFactor(0.6)
                    Spacer(minLength: 0)
                    if let geometry { F1CircuitArt(geometry: geometry, tint: self.tint).frame(maxWidth: .infinity, maxHeight: 68) }
                }.frame(width: 118)
                self.sessions(Array(rows.prefix(5)))
            }
        default:
            Text(F1WidgetText.short(state.title)).racing(25).lineLimit(1).minimumScaleFactor(0.6)
            if let geometry { F1CircuitArt(geometry: geometry, tint: self.tint).frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal, 30) }
            self.sessions(Array(rows.prefix(6))).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sessions(_ rows: [F1WidgetRow]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                HStack(spacing: 6) {
                    Capsule().fill(index == 0 ? self.tint : .white.opacity(0.2)).frame(width: 3, height: 14)
                    Text(row.title).font(.system(size: 12, weight: index == 0 ? .heavy : .semibold)).lineLimit(1).minimumScaleFactor(0.55)
                    Spacer(minLength: 3)
                    Text(row.date.map(F1WidgetText.weekday) ?? row.detail)
                        .font(.system(size: self.family == .systemSmall ? 10.5 : 11.5, weight: .semibold).monospacedDigit()).foregroundColor(index == 0 ? self.tint : .white.opacity(0.65)).lineLimit(1).minimumScaleFactor(0.7)
                }.frame(maxHeight: 25)
            }
        }
    }

    // MARK: Tables

    private func rows(_ state: F1WidgetState) -> [F1WidgetRow] {
        switch self.section {
        case .garage, .next: return []
        case .weekend: return state.schedule
        case .timing: return state.timing.isEmpty ? state.result : state.timing
        case .standings: return state.standings
        case .teams: return state.teams
        case .favorites: return state.favorites
        case .news: return state.news
        case .quiz: return state.quiz
        }
    }

    /// "Haas" rather than "Haas F1 Team".
    private func name(_ row: F1WidgetRow) -> String {
        return row.familyName ?? (row.teamID == "rb" ? "Racing Bulls" : row.title.replacingOccurrences(of: " F1 Team", with: ""))
    }

    private func table(_ rows: [F1WidgetRow], title: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title { Text(title).font(.system(size: 13, weight: .heavy)).foregroundColor(.white.opacity(0.6)).frame(height: 24) }
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                let color = row.accentRGB.map(f1Color) ?? self.tint
                HStack(spacing: 6) {
                    if self.section != .favorites {
                        Text(String(index + 1)).racing(12).foregroundColor(index == 0 ? .white : .white.opacity(0.5)).frame(width: 17, alignment: .trailing).minimumScaleFactor(0.7)
                    }
                    Capsule().fill(color).frame(width: 3, height: 15)
                    Text(self.name(row)).font(.system(size: 13, weight: index == 0 ? .heavy : .semibold)).lineLimit(1).minimumScaleFactor(0.65)
                    Spacer(minLength: 2)
                    Text(row.detail).font(.system(size: 12.5, weight: .bold).monospacedDigit()).foregroundColor(index == 0 ? color : .white.opacity(0.75)).lineLimit(1).minimumScaleFactor(0.7).layoutPriority(1)
                }.frame(maxHeight: 26)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder private func news(_ state: F1WidgetState) -> some View {
        if state.news.isEmpty {
            self.empty
        } else {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(state.news.prefix(self.family == .systemLarge ? 5 : self.family == .systemMedium ? 2 : 1).enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title).font(.system(size: 13.5, weight: .bold)).lineLimit(self.family == .systemSmall ? 5 : 2)
                        Text(row.detail).font(.system(size: 10.5, weight: .semibold)).foregroundColor(self.tint).lineLimit(1)
                    }
                }
            }
        }
    }

    private func quiz(_ state: F1WidgetState) -> some View {
        let score = state.quiz.first?.detail ?? "0/5", done = Double(score.split(separator: "/").first ?? "0") ?? 0
        return HStack(spacing: 14) {
            ZStack {
                Circle().stroke(.white.opacity(0.12), lineWidth: 9)
                Circle().trim(from: 0, to: min(1, done / 5)).stroke(self.tint, style: StrokeStyle(lineWidth: 9, lineCap: .round)).rotationEffect(.degrees(-90))
                Text(score).racing(24)
            }.frame(maxWidth: 104, maxHeight: 104).padding(5)
            if self.family != .systemSmall { Text(GGStrings.Formula1.quiz).racing(22).lineLimit(3).minimumScaleFactor(0.7) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: The garage

    private var car: F1TeamCar {
        if let car = self.entry.car { return car }
        if let car = F1TeamCar.car(self.state?.favoriteTeamID) { return car }
        if self.entry.isShared, let leader = F1TeamCar.car(self.state?.teams.first?.teamID) { return leader }
        return F1TeamCar.ofTheDay(self.entry.date)
    }

    @ViewBuilder private func turning(_ car: F1TeamCar, height: CGFloat) -> some View {
        let size = F1SpinningCar.size(height)
        if self.isPlain {
            if let still = F1SpinningCar.still(car.id, clear: true) {
                if #available(iOS 18.0, *) {
                    Image(uiImage: still).resizable().widgetAccentedRenderingMode(.fullColor).frame(width: size.width, height: size.height)
                } else {
                    Image(uiImage: still).resizable().frame(width: size.width, height: size.height)
                }
            }
        } else {
            F1SpinningCar(team: car.id, height: height, now: self.entry.date)
        }
    }

    /// The next and the previous team, on the widget itself.
    @ViewBuilder private func arrows(_ car: F1TeamCar, size: CGFloat, spacing: CGFloat?) -> some View {
        if self.entry.hasArrows, #available(iOS 17.0, *) {
            HStack(spacing: spacing ?? 0) {
                self.arrow(car, step: -1, size: size)
                if spacing == nil { Spacer(minLength: 0) }
                self.arrow(car, step: 1, size: size)
            }
        }
    }

    @available(iOS 17.0, *)
    private func arrow(_ car: F1TeamCar, step: Int, size: CGFloat) -> some View {
        Button(intent: F1GarageTurnIntent(shown: car.id, step: step)) {
            Image(systemName: step < 0 ? "chevron.left" : "chevron.right").font(.system(size: size * 0.42, weight: .black)).foregroundColor(.white)
                .frame(width: size, height: size)
                .background(Circle().fill(self.tint.opacity(0.30))).overlay(Circle().strokeBorder(self.tint.opacity(0.75), lineWidth: 1))
                .padding(5).contentShape(Rectangle())
        }.buttonStyle(.plain).padding(-5).accessibilityLabel(Text(step < 0 ? GGStrings.Formula1.garagePrevious : GGStrings.Formula1.garageNext))
    }

    private var garage: some View {
        let car = self.car
        let place = (self.state?.teams ?? []).firstIndex { F1TeamCar.car($0.teamID) == car }
        let points = place.flatMap { self.state?.teams[$0].detail }
        let drivers = (self.state?.standings ?? []).filter { F1TeamCar.car($0.teamID) == car }.prefix(2)
        return GeometryReader { geometry in
            let w = geometry.size.width, h = geometry.size.height
            // The film ends in this colour. The container's own background is not enough: the system may put its glass there.
            if !self.isPlain { f1Ground }
            switch self.family {
            case .systemSmall:
                ZStack {
                    self.turning(car, height: w * 0.56).position(x: w / 2, y: h * 0.56)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(car.team).racing(17).lineLimit(1).minimumScaleFactor(0.6)
                        Text(car.chassis).font(.system(size: 10.5, weight: .bold)).foregroundColor(self.tint)
                        Spacer(minLength: 0)
                        HStack(spacing: 4) {
                            self.score(place, points, size: 19, isShort: self.entry.hasArrows).minimumScaleFactor(0.7)
                            Spacer(minLength: 0)
                            self.arrows(car, size: 27, spacing: 7)
                        }
                    }.padding(14).frame(width: w, height: h, alignment: .leading)
                }
            case .systemMedium:
                ZStack {
                    self.turning(car, height: h * 0.86).position(x: w - h * 0.86, y: h * 0.52)
                    VStack(alignment: .leading, spacing: 1) {
                        self.header(GGStrings.Formula1.garage).padding(.bottom, 5)
                        Text(car.team).racing(20).lineLimit(2).minimumScaleFactor(0.7).frame(maxWidth: 104, alignment: .leading)
                        Text(car.chassis).font(.system(size: 11.5, weight: .bold)).foregroundColor(self.tint)
                        Spacer(minLength: 0)
                        self.score(place, points, size: 24)
                    }.padding(15).frame(width: w, height: h, alignment: .leading)
                    self.arrows(car, size: 30, spacing: 9).padding(13).frame(width: w, height: h, alignment: .bottomTrailing)
                }
            default:
                VStack(alignment: .leading, spacing: 0) {
                    ZStack(alignment: .topLeading) {
                        self.turning(car, height: w * 0.5).padding(.top, 48)
                            .overlay(alignment: .bottom) { self.arrows(car, size: 34, spacing: nil).padding(.horizontal, 14).offset(y: 6) }
                        VStack(alignment: .leading, spacing: 1) {
                            self.header(GGStrings.Formula1.garage).padding(.bottom, 5)
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(car.team).racing(25).lineLimit(1).minimumScaleFactor(0.6)
                                Text(car.chassis).font(.system(size: 13, weight: .bold)).foregroundColor(self.tint)
                                Spacer(minLength: 4)
                                self.score(place, points, size: 25)
                            }
                        }.padding(.horizontal, 16).padding(.top, 15)
                    }
                    Spacer(minLength: 4)
                    HStack(spacing: 9) {
                        ForEach(Array(drivers.enumerated()), id: \.offset) { _, row in
                            HStack(spacing: 6) {
                                Capsule().fill(self.tint).frame(width: 3, height: 18)
                                Text(self.name(row)).font(.system(size: 13.5, weight: .bold)).lineLimit(1).minimumScaleFactor(0.65)
                                Spacer(minLength: 0)
                                Text(row.detail).font(.system(size: 13.5, weight: .heavy).monospacedDigit()).foregroundColor(self.tint)
                            }.padding(.horizontal, 10).frame(height: 38).background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(.white.opacity(0.07)))
                        }
                    }.padding(.horizontal, 14)
                    if let state = self.state, let race = state.raceDate ?? state.date {
                        HStack(spacing: 10) {
                            if let circuit = self.circuit(state) { F1CircuitArt(geometry: circuit, tint: state.circuitTintRGB.map(f1Color) ?? self.tint).frame(width: 52, height: 42) }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(F1WidgetText.short(state.title)).font(.system(size: 14, weight: .heavy)).lineLimit(1).minimumScaleFactor(0.7)
                                Text(F1WidgetText.moment(race, hasTime: state.raceHasTime ?? true)).font(.system(size: 11.5, weight: .semibold)).foregroundColor(.white.opacity(0.6))
                            }
                            Spacer(minLength: 0)
                            let days = F1WidgetText.days(self.entry.date, race)
                            if days > 0 {
                                VStack(alignment: .trailing, spacing: -1) {
                                    Text(String(days)).racing(23)
                                    Text(F1WidgetText.daysToGo(days)).font(.system(size: 9.5, weight: .bold)).foregroundColor(.white.opacity(0.55)).lineLimit(1)
                                }
                            }
                        }.padding(.horizontal, 16).padding(.top, 9).padding(.bottom, 13)
                    } else {
                        Spacer(minLength: 0)
                    }
                }.frame(width: w, height: h)
            }
        }
    }

    @ViewBuilder private func score(_ place: Int?, _ points: String?, size: CGFloat, isShort: Bool = false) -> some View {
        if let place, let points, self.state?.hidden != true {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("P\(place + 1)").racing(size).foregroundColor(self.tint)
                Text(points).font(.system(size: size * 0.62, weight: .bold).monospacedDigit())
                if !isShort { Text(GGStrings.Formula1.pointsShort).font(.system(size: max(9.5, size * 0.42), weight: .semibold)).foregroundColor(.white.opacity(0.55)) }
            }.lineLimit(1)
        }
    }

    // MARK: The Lock Screen

    @available(iOS 16.0, *)
    @ViewBuilder private var accessory: some View {
        let race = self.state?.raceDate ?? self.state?.date, days = race.map { F1WidgetText.days(self.entry.date, $0) }
        switch self.family {
        case .accessoryInline:
            Text(([self.state.map { F1WidgetText.short($0.title) } ?? "Formula 1"] + (days.map { [$0 > 0 ? GGStrings.Formula1.daysToGo(count: $0) : GGStrings.Formula1.raceToday] } ?? [])).joined(separator: " · "))
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                if let days, days > 0 {
                    VStack(spacing: -1) {
                        Text(String(days)).font(.system(size: 23, weight: .bold)).minimumScaleFactor(0.6)
                        Text(F1WidgetText.daysToGo(days)).font(.system(size: 9, weight: .semibold)).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.7).padding(.horizontal, 5)
                    }
                } else {
                    VStack(spacing: 1) {
                        Image(systemName: "flag.checkered").font(.system(size: 18, weight: .bold))
                        if race != nil { Text(GGStrings.Formula1.raceToday).font(.system(size: 9, weight: .semibold)).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.7).padding(.horizontal, 5) }
                    }
                }
            }
        default:
            self.rectangle(race)
        }
    }

    @available(iOS 16.0, *)
    @ViewBuilder private func rectangle(_ race: Date?) -> some View {
        if let state = self.state {
            if self.section == .next {
                HStack(spacing: 9) {
                    if let geometry = self.circuit(state) { F1CircuitArt(geometry: geometry, tint: .white, dimensional: false).frame(width: 52, height: 52) }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(F1WidgetText.short(state.title)).font(.system(size: 15, weight: .bold)).lineLimit(2).minimumScaleFactor(0.7)
                        Text(race.map { F1WidgetText.moment($0, hasTime: state.raceHasTime ?? true) } ?? state.subtitle).font(.system(size: 12.5, weight: .medium)).lineLimit(2).minimumScaleFactor(0.75).opacity(0.85)
                    }
                    Spacer(minLength: 0)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else if state.hidden && self.section != .weekend && self.section != .quiz {
                Text(state.hiddenLabel).font(.system(size: 13, weight: .semibold)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else {
                let rows = self.section == .weekend ? state.schedule.filter { ($0.date ?? .distantFuture) > self.entry.date } : self.rows(state)
                VStack(spacing: 1) {
                    if rows.isEmpty { Text(GGStrings.Formula1.openApp).font(.system(size: 13, weight: .semibold)) }
                    ForEach(Array(rows.prefix(3).enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 4) {
                            Text(self.name(row)).font(.system(size: 14, weight: .medium)).lineLimit(1).minimumScaleFactor(0.75)
                            Spacer(minLength: 2)
                            Text(self.section == .weekend ? row.date.map(F1WidgetText.weekday) ?? row.detail : row.detail)
                                .font(.system(size: 14, weight: .bold).monospacedDigit()).lineLimit(1).layoutPriority(1)
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            Label(GGStrings.Formula1.openApp, systemImage: "flag.checkered").font(.system(size: 13, weight: .semibold)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    private var link: URL? {
        if self.section == .timing, let state = self.state {
            if !state.timing.isEmpty, let id = state.timingSessionID { return F1DeepLink(route: "live", sessionID: id).url }
            if !state.result.isEmpty, let id = state.resultSessionID { return F1DeepLink(route: "session", sessionID: id).url }
            return F1DeepLink(route: "live").url
        }
        let id = [.next, .weekend].contains(self.section) ? self.state?.sessionID : nil
        return F1DeepLink(route: self.section.route, sessionID: id).url
    }
}

/// Two leaning strokes, as on a kerb: the mark of the Formula 1 pages.
private struct F1KerbMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let stroke = rect.width * 0.32, lean = rect.width * 0.3
        for x in [rect.minX, rect.minX + rect.width * 0.4] {
            path.addLines([CGPoint(x: x + lean, y: rect.minY), CGPoint(x: x + lean + stroke, y: rect.minY), CGPoint(x: x + stroke, y: rect.maxY), CGPoint(x: x, y: rect.maxY)])
            path.closeSubpath()
        }
        return path
    }
}

private struct F1SpeedLines: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for (start, width) in [(0.52, 0.035), (0.6, 0.012), (0.72, 0.09), (0.86, 0.02)] {
            let x = rect.width * start, w = rect.width * width, lean = rect.height * 0.42
            path.addLines([CGPoint(x: x + lean, y: 0), CGPoint(x: x + lean + w, y: 0), CGPoint(x: x + w, y: rect.height), CGPoint(x: x, y: rect.height)])
            path.closeSubpath()
        }
        return path
    }
}
#endif
