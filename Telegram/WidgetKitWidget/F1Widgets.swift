#if arch(arm64) || arch(x86_64)
import AppIntents
import Foundation
import SwiftUI
import WidgetKit
import GGFormula1Core
import GGFormula1Artwork
import GGFormula1WidgetIntents
import ActivityKit
import GGCore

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
        return F1WidgetPublicData.snapshot(events: events, drivers: drivers, teams: teams, now: now, words: F1WidgetText.words(), locale: F1WidgetText.locale)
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

@available(iOS 15.0, *)
struct F1PrimaryWidgetBundle: WidgetBundle {
    var body: some Widget {
        F1GarageWidget()
        F1NextWidget()
        F1WeekendWidget()
        F1TimingWidget()
        F1StandingsWidget()
        F1TeamsWidget()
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
struct F1WidgetProvider: TimelineProvider {
    let section: F1WidgetSection

    fileprivate func resolve() async -> (state: F1WidgetState?, isShared: Bool) {
        let shared = f1WidgetState()
        F1WidgetText.adopt(shared)
        guard [.garage, .next, .weekend, .standings, .teams].contains(section) else { return (shared, shared != nil) }
        let needsTable = [.garage, .standings, .teams].contains(section)
        if let shared {
            if needsTable && shared.hidden { return (shared, true) }
            // Written by a version that kept only the first rows, without their teams.
            let isFull = shared.teams.first?.teamID != nil
            if !shared.isStale(now: Date()) && (needsTable ? isFull : shared.date != nil) { return (shared, true) }
        }
        guard let publicState = await F1WidgetPublicLoader.shared.load() else { return (shared, shared != nil) }
        if needsTable {
            if publicState.teams.isEmpty && publicState.standings.isEmpty { return (shared ?? publicState, shared != nil) }
            return (section == .garage ? publicState.with(favoriteTeamID: shared?.favoriteTeamID) : publicState, shared != nil)
        }
        if let shared, let date = shared.date, date > Date(), publicState.date == nil { return (shared, true) }
        return (publicState, shared != nil)
    }

    func placeholder(in context: Context) -> F1WidgetEntry { F1WidgetEntry(date: Date(), state: nil, isShared: true) }
    func getSnapshot(in context: Context, completion: @escaping (F1WidgetEntry) -> Void) {
        Task {
            let found = await resolve()
            completion(F1WidgetEntry(date: Date(), state: found.state, isShared: found.isShared))
        }
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<F1WidgetEntry>) -> Void) {
        Task { completion(await timeline()) }
    }

    fileprivate func timeline() async -> Timeline<F1WidgetEntry> {
        let found = await resolve()
        let now = Date()
        var dates = [now]
        // The countdowns change their days by themselves, also when the system allows no update for long.
        for start in Set([found.state?.date, found.state?.raceDate].compactMap { $0 }) where start > now {
            let days = Int(start.timeIntervalSince(now)) / 86_400
            dates += (0 ... min(days, 3)).map { start.addingTimeInterval(-Double(days - $0) * 86_400 + 1) }
        }
        var midnight = Calendar.current.startOfDay(for: now)
        for _ in 0 ..< 3 {
            guard let next = Calendar.current.date(byAdding: .day, value: 1, to: midnight) else { break }
            midnight = next
            dates.append(next)
        }
        let refresh = now.addingTimeInterval(found.state == nil ? 5 * 60 : 15 * 60)
        let entries = dates.sorted().map { F1WidgetEntry(date: $0, state: found.state, isShared: found.isShared) }
        return Timeline(entries: entries, policy: .after(refresh))
    }
}

/// The Garage with a team of its own: the one from "Edit Widget", or the one its arrows have come to.
@available(iOS 17.0, *)
struct F1GarageProvider: AppIntentTimelineProvider {
    private let source = F1WidgetProvider(section: .garage)

    private func dressed(_ entry: F1WidgetEntry, _ configuration: F1GarageConfigurationIntent) -> F1WidgetEntry {
        var entry = entry
        entry.car = configuration.team?.car
        entry.hasArrows = entry.car == nil
        if entry.hasArrows { entry.car = F1GarageChoice.car }
        return entry
    }

    func placeholder(in context: Context) -> F1WidgetEntry { return self.source.placeholder(in: context) }

    func snapshot(for configuration: F1GarageConfigurationIntent, in context: Context) async -> F1WidgetEntry {
        let found = await self.source.resolve()
        return self.dressed(F1WidgetEntry(date: Date(), state: found.state, isShared: found.isShared), configuration)
    }

    func timeline(for configuration: F1GarageConfigurationIntent, in context: Context) async -> Timeline<F1WidgetEntry> {
        let timeline = await self.source.timeline()
        return Timeline(entries: timeline.entries.map { self.dressed($0, configuration) }, policy: timeline.policy)
    }
}

@available(iOS 15.0, *)
private struct F1InfoConfiguration {
    let section: F1WidgetSection
    @MainActor var body: some WidgetConfiguration {
        F1WidgetText.adopt(nil)
        return StaticConfiguration(kind: "FlashGram.Formula1." + section.rawValue, provider: F1WidgetProvider(section: section)) { entry in
            F1WidgetView(entry: entry, section: section)
        }
        .configurationDisplayName("Formula 1 · " + section.title)
        .description(section == .garage ? GGStrings.Formula1.garageWidget : "FlashGram")
        .supportedFamilies(section.families)
        .contentMarginsDisabled()
    }
}

@available(iOS 15.0, *)
struct F1GarageWidget: Widget {
    var body: some WidgetConfiguration {
        if #available(iOS 17.0, *) {
            F1WidgetText.adopt(nil)
            return AppIntentConfiguration(kind: "FlashGram.Formula1.garage", intent: F1GarageConfigurationIntent.self, provider: F1GarageProvider()) { entry in
                F1WidgetView(entry: entry, section: .garage)
            }
            .configurationDisplayName("Formula 1 · " + F1WidgetSection.garage.title)
            .description(GGStrings.Formula1.garageWidget)
            .supportedFamilies(F1WidgetSection.garage.families)
            .contentMarginsDisabled()
        }
        return F1InfoConfiguration(section: .garage).body
    }
}

@available(iOS 15.0, *)
struct F1TeamsWidget: Widget {
    var body: some WidgetConfiguration { F1InfoConfiguration(section: .teams).body }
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
