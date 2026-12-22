#if arch(arm64) || arch(x86_64)
import Foundation
import SwiftUI
import WidgetKit
import GGFormula1Core
import GGFormula1Artwork
import ActivityKit

@available(iOS 15.0, *)
private func f1WidgetState() -> F1WidgetState? {
    guard let container = F1WidgetState.sharedContainer(isExtension: true) else { return nil }
    return F1WidgetState.read(container: container)
}

/// App Groups may be unavailable when iOS provisions a free-team sideload. Fetch
/// public data independently, and cache the last successful response in the extension.
@available(iOS 15.0, *)
private actor F1WidgetPublicLoader {
    static let shared = F1WidgetPublicLoader()
    private var inFlight: Task<F1WidgetState?, Never>?
    private let storage = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first

    func load() async -> F1WidgetState? {
        let cached = storage.flatMap { F1WidgetState.read(container: $0) }
        if let cached, !cached.isStale(now: Date()) { return cached }
        if let inFlight { return await inFlight.value ?? cached }
        let task = Task { await Self.fetch() }
        inFlight = task
        let result = await task.value
        inFlight = nil
        if let result, let storage {
            try? FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
            try? result.write(container: storage)
        }
        return result ?? cached
    }

    private static func fetch() async -> F1WidgetState? {
        let now = Date()
        let year = F1Date.currentYear(now)
        async let current = records("\(year)/races", path: ["RaceTable", "Races"])
        async let upcoming = records("\(year + 1)/races", path: ["RaceTable", "Races"])
        async let driverRows = records("\(year)/driverstandings", path: ["StandingsTable", "StandingsLists", "DriverStandings"])
        async let teamRows = records("\(year)/constructorstandings", path: ["StandingsTable", "StandingsLists", "ConstructorStandings"])
        let currentEvents = await current.compactMap(F1Event.init)
        let upcomingEvents = await upcoming.compactMap(F1Event.init)
        let events = (currentEvents.isEmpty ? F1PublishedCalendar.events(year: year) : currentEvents)
            + (upcomingEvents.isEmpty ? F1PublishedCalendar.events(year: year + 1) : upcomingEvents)
        var drivers = await driverRows.compactMap(F1Standing.init)
        var teams = await teamRows.compactMap(F1Standing.init)
        if drivers.isEmpty && teams.isEmpty {
            async let previousDrivers = records("\(year - 1)/driverstandings", path: ["StandingsTable", "StandingsLists", "DriverStandings"])
            async let previousTeams = records("\(year - 1)/constructorstandings", path: ["StandingsTable", "StandingsLists", "ConstructorStandings"])
            drivers = await previousDrivers.compactMap(F1Standing.init)
            teams = await previousTeams.compactMap(F1Standing.init)
        }
        return F1WidgetPublicData.snapshot(events: events, drivers: drivers, teams: teams, now: now)
    }

    private static func records(_ endpoint: String, path: [String]) async -> [F1JSON] {
        guard let url = URL(string: "https://api.jolpi.ca/ergast/f1/" + endpoint + ".json?limit=100") else { return [] }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("FlashGram/1.0 (Formula 1 widget)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= 512 * 1024,
              let page = try? F1Page(data: data, path: path), page.offset == 0, page.records.count >= page.total else { return [] }
        return page.records
    }
}

enum F1WidgetSection: String {
    case next, weekend, timing, standings, favorites, news, quiz
    var title: String {
        switch self {
        case .next: return "Formula 1 · Next"
        case .weekend: return "Formula 1 · Weekend"
        case .timing: return "Formula 1 · Timing"
        case .standings: return "Formula 1 · Standings"
        case .favorites: return "Formula 1 · Favorites"
        case .news: return "Formula 1 · News"
        case .quiz: return "Formula 1 · Quiz"
        }
    }
    var route: String {
        switch self {
        case .next, .weekend: return "session"
        case .timing: return "live"
        case .standings: return "standings"
        case .favorites: return "drivers"
        case .news: return "news"
        case .quiz: return "quiz"
        }
    }
}

@available(iOS 15.0, *)
struct F1PrimaryWidgetBundle: WidgetBundle {
    var body: some Widget {
        F1NextWidget()
        F1WeekendWidget()
        F1TimingWidget()
        F1StandingsWidget()
    }
}

@available(iOS 15.0, *)
struct F1SecondaryWidgetBundle: WidgetBundle {
    var body: some Widget {
        F1FavoritesWidget()
        F1NewsWidget()
        F1QuizWidget()
    }
}

@available(iOS 15.0, *)
struct F1WidgetEntry: TimelineEntry {
    let date: Date
    let state: F1WidgetState?
}
@available(iOS 15.0, *)
struct F1WidgetProvider: TimelineProvider {
    let section: F1WidgetSection

    private func resolve() async -> F1WidgetState? {
        let shared = f1WidgetState()
        guard [.next, .weekend, .standings].contains(section) else { return shared }
        if let shared {
            if section == .standings && shared.hidden { return shared }
            if !shared.isStale(now: Date()) && (section == .standings ? !shared.standings.isEmpty : shared.date != nil) { return shared }
        }
        guard let publicState = await F1WidgetPublicLoader.shared.load() else { return shared }
        if section == .standings { return publicState.standings.isEmpty ? shared ?? publicState : publicState }
        if let shared, let date = shared.date, date > Date(), publicState.date == nil { return shared }
        return publicState
    }

    func placeholder(in context: Context) -> F1WidgetEntry { F1WidgetEntry(date: Date(), state: nil) }
    func getSnapshot(in context: Context, completion: @escaping (F1WidgetEntry) -> Void) {
        Task {
            let state = await resolve()
            completion(F1WidgetEntry(date: Date(), state: state))
        }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<F1WidgetEntry>) -> Void) {
        Task {
            let state = await resolve()
            let now = Date()
            let refresh = now.addingTimeInterval(state == nil ? 5 * 60 : 15 * 60)
            var entries = [F1WidgetEntry(date: now, state: state)]
            if let start = state?.date, start > now {
                let days = Int(start.timeIntervalSince(now)) / 86_400
                if days > 0 {
                    let boundary = start.addingTimeInterval(-Double(days) * 86_400 + 1)
                    if boundary > now && boundary < refresh { entries.append(F1WidgetEntry(date: boundary, state: state)) }
                }
                if start < refresh { entries.append(F1WidgetEntry(date: start, state: state)) }
            }
            completion(Timeline(entries: entries.sorted { $0.date < $1.date }, policy: .after(refresh)))
        }
    }

}

@available(iOS 15.0, *)
private struct F1InfoConfiguration {
    let section: F1WidgetSection
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "FlashGram.Formula1." + section.rawValue, provider: F1WidgetProvider(section: section)) { entry in
            F1WidgetView(entry: entry, section: section)
        }
        .configurationDisplayName(section.title)
        .description("FlashGram")
        .supportedFamilies(families)
    }
    private var families: [WidgetFamily] {
        if #available(iOS 16.0, *) {
            if section == .next { return [.systemSmall,.systemMedium,.systemLarge,.accessoryInline,.accessoryRectangular,.accessoryCircular] }
            return [.systemSmall,.systemMedium,.systemLarge,.accessoryRectangular]
        }
        return [.systemSmall,.systemMedium,.systemLarge]
    }
}

@available(iOS 15.0, *)
struct F1NextWidget: Widget {
    var body: some WidgetConfiguration { F1InfoConfiguration(section: .next).body }
}

@available(iOS 15.0, *)
struct F1WeekendWidget: Widget {
    var body: some WidgetConfiguration { F1InfoConfiguration(section: .weekend).body }
}

@available(iOS 15.0, *)
struct F1TimingWidget: Widget {
    var body: some WidgetConfiguration { F1InfoConfiguration(section: .timing).body }
}

@available(iOS 15.0, *)
struct F1StandingsWidget: Widget {
    var body: some WidgetConfiguration { F1InfoConfiguration(section: .standings).body }
}

@available(iOS 15.0, *)
struct F1FavoritesWidget: Widget {
    var body: some WidgetConfiguration { F1InfoConfiguration(section: .favorites).body }
}

@available(iOS 15.0, *)
struct F1NewsWidget: Widget {
    var body: some WidgetConfiguration { F1InfoConfiguration(section: .news).body }
}

@available(iOS 15.0, *)
struct F1QuizWidget: Widget {
    var body: some WidgetConfiguration { F1InfoConfiguration(section: .quiz).body }
}

private func f1WidgetColor(_ rgb: UInt32) -> Color {
    Color(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
}

@available(iOS 15.0, *)
private struct F1WidgetView: View {
    let entry: F1WidgetEntry
    let section: F1WidgetSection
    @Environment(\.widgetFamily) private var family
    private var accent: Color { entry.state?.circuitTintRGB.map(f1WidgetColor) ?? .orange }
    private var background: some View {
        ZStack {
            Color(red: 0.045, green: 0.052, blue: 0.07)
            RadialGradient(colors: [accent.opacity(0.38), .clear], center: .topTrailing, startRadius: 0, endRadius: 210)
        }
    }
    var body: some View {
        if #available(iOS 17.0, *) {
            content.containerBackground(for: .widget) { background }
        } else {
            content.padding(10).background { background }
        }
    }
    @ViewBuilder private var content: some View {
        if #available(iOS 16.0, *), [.accessoryCircular, .accessoryRectangular, .accessoryInline].contains(family) {
            if family == .accessoryInline {
                Text(entry.state?.title ?? "Formula 1").widgetURL(link)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    if let state = entry.state, section != .next && section != .weekend {
                        if state.hidden && section != .quiz {
                            Text(state.hiddenLabel).font(.caption).lineLimit(2)
                        } else if let row = rows(state).first {
                            Text(row.shortTitle ?? row.title).font(.caption.bold()).lineLimit(1)
                            Text(row.detail).font(.caption2.monospacedDigit()).lineLimit(1)
                        } else { Text("Formula 1").font(.caption.bold()) }
                    } else {
                        Text(entry.state?.title ?? "Formula 1").font(.caption.bold()).lineLimit(1)
                        if let date = entry.state?.date, date > entry.date { Text(date, style: .timer).monospacedDigit().font(.caption) }
                        else { Text(entry.state?.subtitle ?? "FlashGram").font(.caption2).lineLimit(1) }
                    }
                }.widgetURL(link)
            }
        } else {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Image(systemName: "flag.checkered").foregroundColor(accent)
                    Text("Formula 1").font(.caption2.weight(.bold)).foregroundColor(accent)
                    Spacer()
                    if let state = entry.state, state.isStale(now: entry.date) {
                        Image(systemName: "clock").font(.caption2).accessibilityLabel(Text(state.staleLabel))
                    }
                }
                if let state = entry.state {
                    if section == .next || section == .weekend {
                        if family == .systemSmall {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(state.title).font(.headline.bold()).lineLimit(2).minimumScaleFactor(0.7)
                                Text(state.subtitle).font(.caption2).lineLimit(1).foregroundColor(.white.opacity(0.7))
                                HStack(alignment: .center, spacing: 3) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        if let date = state.date, date > entry.date {
                                            let days = Int(date.timeIntervalSince(entry.date)) / 86_400
                                            if days > 0 {
                                                Text("\(days) " + (state.daysLabel ?? "Days")).font(.system(size: 19, weight: .black, design: .monospaced)).foregroundColor(accent).lineLimit(1).minimumScaleFactor(0.6)
                                            }
                                            Text(date.addingTimeInterval(-Double(days) * 86_400), style: .timer).font(.system(size: 14, weight: .bold, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.65)
                                        } else if let date = state.date { Text(date, style: .date).font(.caption) }
                                    }
                                    Spacer(minLength: 0)
                                    if let id = state.circuitGeometryID, let geometry = F1CircuitGeometry.geometry(id: id) {
                                        F1CircuitArt(geometry: geometry, tint: accent).frame(width: 63, height: 60)
                                    }
                                }
                            }
                        } else {
                            HStack(alignment: .center, spacing: 8) {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(state.title).font(.headline.bold()).lineLimit(2).minimumScaleFactor(0.7)
                                    Text(state.subtitle).font(.caption2).lineLimit(1).foregroundColor(.white.opacity(0.7))
                                    if let date = state.date, date > entry.date {
                                        countdown(date: date, state: state)
                                    } else if let date = state.date {
                                        Text(date, style: .date).font(.caption)
                                    }
                                }
                                Spacer(minLength: 0)
                                if let id = state.circuitGeometryID, let geometry = F1CircuitGeometry.geometry(id: id) {
                                    F1CircuitArt(geometry: geometry, tint: accent).frame(width: family == .systemLarge ? 140 : 110, height: family == .systemLarge ? 116 : 88)
                                }
                            }
                        }
                    }
                    if state.hidden && ![.next,.weekend,.quiz].contains(section) {
                        Text(state.hiddenLabel).font(.caption)
                    } else {
                        if section == .standings && family == .systemLarge {
                            Text(state.driversLabel ?? "Drivers").font(.caption.bold()).foregroundColor(.white.opacity(0.65))
                            listRows(state.standings, limit: 4, ranked: true)
                            Text(state.teamsLabel ?? "Teams").font(.caption.bold()).foregroundColor(.white.opacity(0.65))
                            listRows(state.teams, limit: 3, ranked: true)
                        } else {
                            if section == .timing, let title = state.timingTitle ?? state.resultTitle {
                                Text(title).font(.caption.bold()).lineLimit(1)
                            }
                            if rows(state).isEmpty && section != .next && section != .weekend {
                                Text("Open FlashGram").font(.headline)
                                Text(section.title.replacingOccurrences(of: "Formula 1 · ", with: "")).font(.caption).foregroundColor(.white.opacity(0.7))
                            }
                            listRows(rows(state), limit: family == .systemLarge ? 7 : family == .systemMedium ? (section == .weekend ? 1 : 4) : section == .standings ? 3 : 2, ranked: section == .standings)
                        }
                    }
                } else {
                    Text(section.title.replacingOccurrences(of: "Formula 1 · ", with: "")).font(.headline)
                    Image(systemName: "arrow.clockwise").font(.title2).foregroundColor(accent)
                    Text("Open FlashGram to update").font(.caption).foregroundColor(.white.opacity(0.7))
                }
                Spacer(minLength: 0)
            }.foregroundColor(.white).widgetURL(link).frame(maxWidth: .infinity,maxHeight: .infinity,alignment: .topLeading)
        }
    }
    @ViewBuilder private func listRows(_ rows: [F1WidgetRow], limit: Int, ranked: Bool) -> some View {
        ForEach(Array(rows.prefix(limit).enumerated()), id: \.offset) { index, row in
            HStack(spacing: 4) {
                if ranked {
                    Capsule().fill(row.accentRGB.map(f1WidgetColor) ?? accent).frame(width: 3, height: 19)
                    Text(String(index + 1)).font(.caption2.bold().monospacedDigit()).foregroundColor(.white.opacity(0.65))
                }
                Text(family == .systemSmall ? row.shortTitle ?? row.title : row.title).font(.caption.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 2)
                Text(row.detail).font(.caption.weight(.bold).monospacedDigit()).lineLimit(1).foregroundColor(row.accentRGB.map(f1WidgetColor) ?? .white)
            }
        }
    }

    @ViewBuilder private func countdown(date: Date, state: F1WidgetState) -> some View {
        let days = Int(max(0, date.timeIntervalSince(entry.date))) / 86_400
        let remaining = date.addingTimeInterval(-Double(days) * 86_400)
        HStack(alignment: .lastTextBaseline, spacing: 5) {
            if days > 0 {
                VStack(alignment: .leading, spacing: 1) {
                    Text(String(days)).font(.system(size: 30, weight: .heavy, design: .monospaced))
                    Text(state.daysLabel ?? "Days").font(.system(size: 9, weight: .medium))
                }.foregroundColor(accent)
            }
            Text(remaining, style: .timer)
                .font(.system(size: 23, weight: .semibold, design: .monospaced))
                .foregroundColor(.white).lineLimit(1).minimumScaleFactor(0.55)
        }.lineLimit(1).minimumScaleFactor(0.6)
    }

    private var link: URL? {
        if section == .timing, let state = entry.state {
            if !state.timing.isEmpty, let id = state.timingSessionID { return F1DeepLink(route: "live", sessionID: id).url }
            if !state.result.isEmpty, let id = state.resultSessionID { return F1DeepLink(route: "session", sessionID: id).url }
            return F1DeepLink(route: "live").url
        }
        let id = [.next,.weekend].contains(section) ? entry.state?.sessionID : nil
        return F1DeepLink(route: section.route, sessionID: id).url
    }
    private func rows(_ state: F1WidgetState) -> [F1WidgetRow] {
        switch section {
        case .next: return []
        case .weekend: return state.schedule
        case .timing: return state.timing.isEmpty ? state.result : state.timing
        case .standings: return state.standings
        case .favorites: return state.favorites
        case .news: return state.news
        case .quiz: return state.quiz
        }
    }
}

@available(iOS 16.2, *)
struct F1LiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: F1ActivityAttributes.self) { context in
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Formula 1", systemImage: "flag.checkered").font(.caption.weight(.heavy)).foregroundColor(.orange)
                    Text(context.attributes.title).font(.headline).lineLimit(2)
                    Text(context.state.status).font(.caption)
                }
                Spacer()
                VStack(alignment: .trailing) {
                    if let date = context.state.date, date > Date() {
                        Text(date, style: .timer).font(.title2.bold().monospacedDigit())
                    } else {
                        Text(context.state.detail).font(.subheadline.bold()).lineLimit(2)
                        Text(context.state.updated, style: .relative).font(.caption2)
                    }
                }
            }.padding(15).activityBackgroundTint(Color(red:0.13,green:0.045,blue:0.04)).foregroundColor(.white)
                .widgetURL(F1DeepLink(route: "session",sessionID:context.attributes.sessionID).url)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "flag.checkered").foregroundColor(.orange)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let date = context.state.date, date > Date() {
                        Text(date,style:.timer).font(.headline.monospacedDigit())
                    } else { Text(context.state.detail).font(.caption).lineLimit(1) }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.attributes.title + " · " + context.state.status).font(.subheadline).lineLimit(2)
                }
            } compactLeading: {
                Image(systemName: "flag.checkered").foregroundColor(.orange)
            } compactTrailing: {
                if let date = context.state.date, date > Date() {
                    Text(date,style:.timer).monospacedDigit().frame(maxWidth: 60)
                } else { Text("F1").font(.caption.bold()) }
            } minimal: {
                Image(systemName: "flag.checkered").foregroundColor(.orange)
            }.widgetURL(F1DeepLink(route: "session",sessionID:context.attributes.sessionID).url)
        }
    }
}
#endif
