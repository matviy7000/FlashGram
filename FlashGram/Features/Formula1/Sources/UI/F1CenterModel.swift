import Foundation
import SwiftUI
import GGCore
import GGFormula1Core
import WidgetKit

extension F1SessionKind {
    var title: String {
        switch self {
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
}
extension F1Session {
    var title: String { name ?? kind.title }
}

enum F1Tab: String, CaseIterable {
    case home, live, season, catalog, me
    var title: String {
        switch self {
        case .home: return GGStrings.Formula1.home
        case .live: return GGStrings.Formula1.live
        case .season: return GGStrings.Formula1.season
        case .catalog: return GGStrings.Formula1.standings
        case .me: return GGStrings.Formula1.me
        }
    }
    var symbol: String {
        switch self {
        case .home: return "house.fill"
        case .live: return "waveform.path"
        case .season: return "calendar"
        case .catalog: return "trophy.fill"
        case .me: return "person.crop.circle"
        }
    }
}

enum F1Route: Hashable {
    case event(String), session(String), timing(String), timingSection(String, Int), driver(String), team(String), circuit(String)
    case drivers, teams, circuits, calendar, standings, news, preferences, games, quiz, reaction, predictions, achievements, recap, simulator, widgets
}

struct F1Colors {
    let dark: Bool
    let accent: Color
    let background: Color
    let panel: Color
    let subtle: Color
    let primary: Color
    let secondary: Color

    init(dark: Bool) {
        self.dark = dark
        func color(_ hex: UInt32) -> Color {
            Color(red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
        }
        self.accent = dark ? color(0xff523b) : color(0xb82722)
        background = dark ? color(0x09090b) : color(0xf3f4f6)
        panel = dark ? color(0x141416) : .white
        subtle = dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
        primary = dark ? .white : color(0x15161b)
        secondary = dark ? color(0xc8c5c8) : color(0x565862)
    }

    func racingColor(_ hex: String?) -> Color {
        guard let hex, hex.count == 6, let value = UInt32(hex, radix: 16) else { return accent }
        return Color(red: Double((value >> 16) & 255)/255, green: Double((value >> 8) & 255)/255, blue: Double(value & 255)/255)
    }
}

private final class F1FanStore {
    private static let queue = DispatchQueue(label: "org.flashgram.formula1.preferences", qos: .utility)
    private let file: URL
    init(account: Int64) {
        let root = GGCore.environment.map { URL(fileURLWithPath: $0.appGroupPath) } ?? FileManager.default.temporaryDirectory
        self.file = root.appendingPathComponent("flashgram/formula1/fan-\(account).json")
    }
    func read() -> F1FanState {
        Self.queue.sync {
            guard let data = try? Data(contentsOf: file), data.count < 2 * 1024 * 1024 else { return F1FanState() }
            return (try? JSONDecoder().decode(F1FanState.self, from: data)) ?? F1FanState()
        }
    }
    func remove() {
        let file = self.file
        Self.queue.async { try? FileManager.default.removeItem(at: file) }
    }
    func save(_ state: F1FanState) {
        let file = self.file
        Self.queue.async {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(state) { try? data.write(to: file, options: .atomic) }
        }
    }
}

@MainActor
final class F1CenterModel: ObservableObject {
    let repository = F1Repository.shared
    let account: Int64
    let colors: F1Colors
    private let store: F1FanStore
    @Published private(set) var fan: F1FanState
    @Published private(set) var tab: F1Tab = .home
    let turn = F1TabMotion(count: F1Tab.allCases.count)
    @Published var path: [F1Route] = []
    /// What the buttons of a Mac's window take of the header.
    @Published var windowInset: CGFloat = 0
    /// A window with room for three cards in a row.
    @Published var fitsThreeCards = false
    @Published var year: Int
    @Published var years: [Int] = []
    @Published var season: F1Season?
    @Published var nextYear: F1Season?
    @Published var loading = false
    @Published var error = false
    @Published var notice: String?
    @Published var results: [String: [F1Result]] = [:]
    @Published var rawResults: [String: [F1JSON]] = [:]
    @Published var rawResultDrivers: [String: [F1LiveDriver]] = [:]
    @Published var resultErrors: Set<String> = []
    @Published var forecast: F1JSON = .null
    @Published var news: [F1News] = []
    @Published var newsError = false
    @Published var pendingLink: F1DeepLink?
    /// Changes when the open tab is chosen again: its page returns to the top.
    @Published private(set) var topRequest = 0
    private var formatters: [String: DateFormatter] = [:]
    private static let widgetQueue = DispatchQueue(label: "org.flashgram.formula1.widgets", qos: .utility)
    private var requestGeneration = 0
    private var lastWidgetWrite: Date = .distantPast

    init(account: Int64, colors: F1Colors, link: F1DeepLink?) {
        self.account = account; self.colors = colors; self.store = F1FanStore(account: account)
        self.fan = store.read()
        self.year = F1Date.currentYear()
        self.pendingLink = link
        if let id = link?.sessionID, let season = Int(id.split(separator: "-").first ?? "") { self.year = season }
        self.applyLinkIfReady()
    }

    /// What the account chose, for code that runs without the screen.
    static func preferences(account: Int64) -> F1Preferences {
        return F1FanStore(account: account).read().preferences
    }

    static func removeAccount(_ account: Int64) {
        F1FanStore(account: account).remove()
        if let path = GGCore.environment?.appGroupPath {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: path).appendingPathComponent(F1WidgetState.fileName))
        }
        if let container = F1WidgetState.sharedContainer(isExtension: false) {
            try? FileManager.default.removeItem(at: container.appendingPathComponent(F1WidgetState.fileName))
        }
        WidgetCenter.shared.reloadAllTimelines()
    }

    var preferences: F1Preferences { fan.preferences }
    var currentEvents: [F1Event] { (season?.events ?? []) + (nextYear?.events ?? []) }
    var route: F1Route? { path.last }
    func push(_ route: F1Route) {
        guard path.last != route else { return }
        navigate { path.append(route) }
    }
    func pop() {
        guard !path.isEmpty else { return }
        navigate { path.removeLast() }
    }
    func choose(_ tab: F1Tab) {
        if self.tab == tab && path.isEmpty { topRequest += 1; return }
        // The strip moves by itself: a SwiftUI animation around it would move it twice.
        turn.show(F1Tab.allCases.firstIndex(of: tab) ?? 0, animated: path.isEmpty)
        if path.isEmpty { self.tab = tab } else { navigate { self.tab = tab; path = [] } }
    }

    /// A published change announces itself before it is made. When something else was published without an
    /// animation just before, SwiftUI redraws at that announcement, with the old value, and misses the new one:
    /// so the change is announced again once it is made.
    private func navigate(_ change: () -> Void) {
        withAnimation(F1PageMotion.page) {
            change()
            objectWillChange.send()
        }
    }

    func edit(_ change: (inout F1FanState) -> Void, publish: Bool = true) {
        let previous = fan.preferences
        change(&fan)
        if previous.spoiler != fan.preferences.spoiler || previous.hideLive != fan.preferences.hideLive {
            Task { await F1Activities.end() }
        }
        store.save(fan)
        if publish { publishWidget(force: true) }
    }

    func binding<Value>(_ key: WritableKeyPath<F1Preferences, Value>) -> Binding<Value> {
        Binding(get: { self.fan.preferences[keyPath: key] }, set: { value in
            self.edit { $0.preferences[keyPath: key] = value }
        })
    }

    func toggleDriver(_ id: String) {
        edit { if !$0.preferences.favoritesDrivers.insert(id).inserted { $0.preferences.favoritesDrivers.remove(id) } }
    }
    func toggleTeam(_ id: String) {
        edit { if !$0.preferences.favoritesTeams.insert(id).inserted { $0.preferences.favoritesTeams.remove(id) } }
    }
    func toggleCircuit(_ id: String) {
        edit { if !$0.preferences.favoriteCircuitIDs.insert(id).inserted { $0.preferences.favoriteCircuitIDs.remove(id) } }
    }

    func findEvent(_ id: String) -> F1Event? { currentEvents.first { $0.id == id } }
    func findSession(_ id: String) -> (F1Event, F1Session)? {
        for event in currentEvents { if let session = event.sessions.first(where: { $0.id == id }) { return (event, session) } }
        return nil
    }
    func next(now: Date = Date()) -> (event: F1Event, session: F1Session)? {
        season?.next(at: now) ?? nextYear?.next(at: now)
    }

    func load(force: Bool = false) async {
        requestGeneration += 1
        let token = requestGeneration, selected = year
        loading = true; error = false
        if season?.year != selected { season = nil; nextYear = nil; forecast = .null }
        if season == nil, let cached = await repository.cachedCalendar(year: selected), token == requestGeneration {
            season = cached
            applyLinkIfReady()
        }
        do {
            let calendar = try await repository.calendar(year: selected, force: force, gateway: preferences.gateway)
            guard token == requestGeneration, !Task.isCancelled else { return }
            season = calendar
            applyLinkIfReady()
            publishWidget(force: true)
            let complete = await repository.fillSeason(calendar, force: force)
            guard token == requestGeneration, !Task.isCancelled else { return }
            season = complete
            if selected == F1Date.currentYear(), complete.next(at: Date()) == nil {
                let future = try? await repository.calendar(year: selected + 1, force: force, gateway: preferences.gateway)
                guard token == requestGeneration, !Task.isCancelled else { return }
                nextYear = future
            }
            loading = false
            applyLinkIfReady()
            publishWidget(force: true)
            if let next = next() {
                let value = try? await repository.forecast(next.event.circuit, at: next.session.start)
                if token == requestGeneration { forecast = value ?? .null }
            }
            await F1Reminders.reconcile(account: account, events: currentEvents, preferences: preferences)
            await F1Alarms.reconcile(account: account, events: currentEvents, minutes: preferences.reminderMinutes)
        } catch {
            if token == requestGeneration && !Task.isCancelled { loading = false; self.error = true }
        }
    }

    func loadYears() async {
        if let result = try? await repository.years() { years = result }
    }

    func selectYear(_ year: Int) {
        guard self.year != year else { return }
        path = []; self.year = year; results = [:]; rawResults = [:]; rawResultDrivers = [:]; resultErrors = []
    }

    func open(_ link: F1DeepLink) {
        if let id = link.sessionID, let year = Int(id.split(separator: "-").first ?? ""), year != self.year {
            selectYear(year)
        }
        pendingLink = link
        applyLinkIfReady()
    }

    private func applyLinkIfReady() {
        guard let link = pendingLink else { return }
        if let id = link.sessionID {
            guard findSession(id) != nil else {
                let requestedYear = Int(id.split(separator: "-").first ?? "")
                if season?.year == requestedYear && !loading { pendingLink = nil; notice = GGStrings.Formula1.invalidLink }
                return
            }
            path = [link.route == "live" ? .timing(id) : .session(id)]
        } else {
            switch link.route {
            case "live": choose(.live)
            case "season": choose(.season)
            case "standings": path = [.standings]
            case "drivers": path = [.drivers]
            case "teams": path = [.teams]
            case "circuits": path = [.circuits]
            case "news": path = [.news]
            case "quiz": path = [.quiz]
            case "preferences": path = [.preferences]
            case "games": path = [.games]
            case "reaction": path = [.games, .reaction]
            default: choose(.home)
            }
        }
        pendingLink = nil
    }

    func loadResult(event: F1Event, session: F1Session, force: Bool = false) async {
        if !force && (results[session.id] != nil || rawResults[session.id] != nil) { return }
        guard preferences.permits(session: session, now: Date(), live: false) else { return }
        resultErrors.remove(session.id)
        do {
            let rows = try await repository.results(event: event, session: session, force: force)
            guard !Task.isCancelled else { return }
            if !rows.isEmpty {
                results[session.id] = rows
                if rows.count >= 3, fan.predictions[session.id] != nil {
                    let podium = rows.prefix(3).map(\.driver.id)
                    edit { $0.predictions[session.id]?.grade(podium: podium, cancelled: session.cancelled) }
                }
            } else if let key = session.openF1Key, let end = session.end, end <= Date() {
                async let classification = repository.openF1("session_result", query: ["session_key": String(key)], force: force)
                async let participants = try? repository.openF1("drivers", query: ["session_key": String(key)])
                let (raw, drivers) = try await (classification, participants)
                guard !Task.isCancelled else { return }
                rawResults[session.id] = raw
                rawResultDrivers[session.id] = (drivers ?? []).compactMap(F1LiveDriver.init)
            } else {
                results[session.id] = []
            }
            publishWidget(force: true)
        } catch {
            if !Task.isCancelled { resultErrors.insert(session.id) }
        }
    }

    func reveal(_ session: F1Session) { edit { $0.preferences.revealedSessions.insert(session.id) } }

    func loadNews(force: Bool = false) async {
        if preferences.spoiler != .show || preferences.hideLive { news = []; return }
        do {
            news = try await repository.news(feed: preferences.newsFeed, force: force)
            newsError = false
            publishWidget(force: true)
        } catch { if !Task.isCancelled { newsError = true } }
    }

    func date(_ date: Date, session: F1Session? = nil, time: Bool = true) -> String {
        return formatter(session, key: time ? "time" : "day") {
            $0.dateStyle = .medium
            $0.timeStyle = time ? .short : .none
        }.string(from: date)
    }

    func date(_ date: Date, session: F1Session?, template: String) -> String {
        return formatter(session, key: template) { $0.setLocalizedDateFormatFromTemplate(template) }.string(from: date)
    }

    /// Making a formatter is slow, and every row of a list needs one.
    private func formatter(_ session: F1Session?, key: String, configure: (DateFormatter) -> Void) -> DateFormatter {
        let language = GGLocalization.shared.languageCode, zone = preferences.formattedZone(session)
        let key = "\(key)|\(language)|\(zone.identifier)"
        if let formatter = formatters[key] { return formatter }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: language)
        formatter.timeZone = zone
        configure(formatter)
        formatters[key] = formatter
        return formatter
    }

    func temperature(_ celsius: Double?) -> String {
        guard let celsius else { return "—" }
        let value = preferences.fahrenheit ? celsius * 1.8 + 32 : celsius
        return String(format: "%.0f°%@", value, preferences.fahrenheit ? "F" : "C")
    }

    func speed(_ kmh: Double?) -> String {
        guard let kmh else { return "—" }
        return String(format: "%.0f %@", preferences.mph ? kmh * 0.621371 : kmh, preferences.mph ? "mph" : "km/h")
    }

    func publishWidget(force: Bool = false, timing: [F1WidgetRow] = [], timingSession: F1Session? = nil, timingEvent: F1Event? = nil) {
        guard let container = F1WidgetState.sharedContainer(isExtension: false) ?? GGCore.environment.map({ URL(fileURLWithPath: $0.appGroupPath) }),
              force || Date().timeIntervalSince(lastWidgetWrite) > 60 else { return }
        lastWidgetWrite = Date()
        let next = next()
        let permits = season.map { preferences.permitsSeason($0, now: Date()) } ?? false
        let drivers = season?.driverStandings ?? []
        let standings = drivers.map(F1WidgetRow.init), teams = (season?.teamStandings ?? []).map(F1WidgetRow.init)
        let favorites = drivers.filter { preferences.favoritesDrivers.contains($0.id) }.prefix(6).map(F1WidgetRow.init)
        let latestEvent = (season?.events ?? []).last { event in
            event.race.map { results[$0.id]?.isEmpty == false } ?? false
        }
        let latestRace = latestEvent?.race
        let result = latestRace.flatMap { results[$0.id] }?.prefix(3).map { F1WidgetRow(title: $0.driver.name, detail: $0.positionText ?? "—", accentRGB: F1RacingPalette.teamRGB($0.team?.id), shortTitle: $0.driver.initials) } ?? []
        let quizDay = F1Quiz.dayKey(Date())
        // The first of the favourite teams, in the order of the garage.
        let favoriteCar = F1TeamCar.all.first { car in preferences.favoritesTeams.contains { F1TeamCar.car($0) == car } }
        let snapshot = F1WidgetState(
            title: next?.event.name ?? GGStrings.Formula1.offseason,
            subtitle: next?.session.title ?? GGStrings.Formula1.noEvents,
            date: next?.session.hasTime == true ? next?.session.start : nil,
            sessionID: next?.session.id,
            schedule: next?.event.sessions.prefix(7).map { F1WidgetRow(title: $0.title, detail: date($0.start, session: $0, time: $0.hasTime), date: $0.start) } ?? [],
            standings: standings, teams: teams, favorites: Array(favorites),
            timing: timing, result: Array(result),
            news: news.prefix(3).map { F1WidgetRow(title: $0.title, detail: $0.source) },
            quiz: [F1WidgetRow(title: GGStrings.Formula1.quiz, detail: "\(fan.quizScore(day: quizDay))/5")],
            staleLabel: GGStrings.Formula1.cached, hiddenLabel: GGStrings.Formula1.hidden, hidden: !permits,
            circuitGeometryID: next.flatMap { F1CircuitGeometry.match($0.event.circuit)?.id },
            circuitTintRGB: next.map { F1RacingPalette.circuitRGB($0.event.circuit.id) }, daysLabel: GGStrings.Formula1.days,
            driversLabel: GGStrings.Formula1.drivers, teamsLabel: GGStrings.Formula1.teams,
            timingSessionID: timingSession?.id, timingTitle: timingEvent?.name, resultSessionID: latestRace?.id, resultTitle: latestEvent?.name,
            raceDate: next?.event.race?.start, raceHasTime: next?.event.race?.hasTime, favoriteTeamID: favoriteCar?.id, language: GGLocalization.shared.languageCode
        )
        Self.widgetQueue.async {
            try? snapshot.write(container: container)
            for section in ["garage", "next", "weekend", "timing", "standings", "teams", "favorites", "news", "quiz"] {
                WidgetCenter.shared.reloadTimelines(ofKind: "FlashGram.Formula1." + section)
            }
        }
    }
}

func f1Points(_ points: Double?) -> String {
    guard let points else { return "—" }
    return points.formatted(.number.precision(.fractionLength(0...2)))
}

func f1LapTime(_ value: Double?) -> String {
    guard let value, value > 0, value.isFinite, value < 3600 else { return "—" }
    return String(format: "%d:%06.3f", Int(value) / 60, value.truncatingRemainder(dividingBy: 60))
}

func f1Countdown(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(min(seconds, 3650 * 86400)))
    return String(format: "%02d:%02d:%02d:%02d", total / 86400, total / 3600 % 24, total / 60 % 60, total % 60)
}
