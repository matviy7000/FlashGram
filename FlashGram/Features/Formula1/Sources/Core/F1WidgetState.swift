import Foundation

public struct F1WidgetRow: Codable, Identifiable, Sendable {
    public var id: String { title + detail }
    public let title: String
    public let detail: String
    public let accentRGB: UInt32?
    public let shortTitle: String?
    /// The constructor, also of a driver.
    public let teamID: String?
    /// The family name of a driver, for narrow places.
    public let familyName: String?
    public let date: Date?
    public init(title: String, detail: String, accentRGB: UInt32? = nil, shortTitle: String? = nil, teamID: String? = nil, familyName: String? = nil, date: Date? = nil) {
        self.title = title; self.detail = detail; self.accentRGB = accentRGB; self.shortTitle = shortTitle
        self.teamID = teamID; self.familyName = familyName; self.date = date
    }

    public init(_ standing: F1Standing) {
        let team = standing.team?.id ?? standing.teams.last?.id
        self.init(title: standing.name, detail: standing.points.map { $0.formatted(.number.precision(.fractionLength(0...2))) } ?? "—",
                  accentRGB: F1RacingPalette.teamRGB(team), shortTitle: standing.driver?.initials, teamID: team, familyName: standing.driver?.familyName)
    }
}

public struct F1WidgetState: Codable, Sendable {
    public static let version = 1
    public static let fileName = "flashgram-formula1-widget-v1.json"
    public var schemaVersion = Self.version
    public let writtenAt: Date
    public let title: String
    public let subtitle: String
    public let date: Date?
    public let sessionID: String?
    public let schedule: [F1WidgetRow]
    public let standings: [F1WidgetRow]
    public let teams: [F1WidgetRow]
    public let favorites: [F1WidgetRow]
    public let timing: [F1WidgetRow]
    public let result: [F1WidgetRow]
    public let news: [F1WidgetRow]
    public let quiz: [F1WidgetRow]
    public let staleLabel: String
    public let hiddenLabel: String
    public let hidden: Bool
    public let circuitGeometryID: String?
    public let circuitTintRGB: UInt32?
    public let daysLabel: String?
    public let driversLabel: String?
    public let teamsLabel: String?
    public let timingSessionID: String?
    public let timingTitle: String?
    public let resultSessionID: String?
    public let resultTitle: String?
    /// The race of the event, not its next session.
    public let raceDate: Date?
    public let raceHasTime: Bool?
    public let favoriteTeamID: String?
    /// The language of the app, for the words that the widget adds.
    public let language: String?

    public init(writtenAt: Date = Date(), title: String, subtitle: String, date: Date?, sessionID: String?, schedule: [F1WidgetRow] = [], standings: [F1WidgetRow] = [], teams: [F1WidgetRow] = [], favorites: [F1WidgetRow] = [], timing: [F1WidgetRow] = [], result: [F1WidgetRow] = [], news: [F1WidgetRow] = [], quiz: [F1WidgetRow] = [], staleLabel: String, hiddenLabel: String, hidden: Bool, circuitGeometryID: String? = nil, circuitTintRGB: UInt32? = nil, daysLabel: String? = nil, driversLabel: String? = nil, teamsLabel: String? = nil, timingSessionID: String? = nil, timingTitle: String? = nil, resultSessionID: String? = nil, resultTitle: String? = nil, raceDate: Date? = nil, raceHasTime: Bool? = nil, favoriteTeamID: String? = nil, language: String? = nil) {
        self.writtenAt = writtenAt; self.title = title; self.subtitle = subtitle; self.date = date; self.sessionID = sessionID
        self.schedule = schedule; self.standings = hidden ? [] : standings; self.teams = hidden ? [] : teams
        self.favorites = hidden ? [] : favorites; self.timing = hidden ? [] : timing; self.result = hidden ? [] : result
        self.news = hidden ? [] : news; self.quiz = quiz
        self.staleLabel = staleLabel; self.hiddenLabel = hiddenLabel; self.hidden = hidden; self.circuitGeometryID = circuitGeometryID; self.circuitTintRGB = circuitTintRGB; self.daysLabel = daysLabel
        self.driversLabel = driversLabel; self.teamsLabel = teamsLabel
        self.timingSessionID = hidden ? nil : timingSessionID; self.timingTitle = hidden ? nil : timingTitle
        self.resultSessionID = hidden ? nil : resultSessionID; self.resultTitle = hidden ? nil : resultTitle
        self.raceDate = raceDate; self.raceHasTime = raceHasTime; self.favoriteTeamID = favoriteTeamID; self.language = language
    }

    #if os(iOS)
    public static func sharedContainer(bundle: Bundle = .main, isExtension: Bool) -> URL? {
        var candidates: [String] = []
        if let identifier = bundle.bundleIdentifier {
            let hostID = isExtension ? identifier.split(separator: ".").dropLast().joined(separator: ".") : identifier
            if !hostID.isEmpty { candidates.append("group." + hostID) }
        }
        // Sideloaders can change the bundle identifier or App Group. Check the
        // groups in the installed profile, then ask iOS for the actual container.
        let profile = bundle.bundleURL.appendingPathComponent("embedded.mobileprovision")
        if let size = try? profile.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 4 * 1024 * 1024,
           let bytes = try? Data(contentsOf: profile),
           let begin = bytes.range(of: Data("<?xml".utf8)), let end = bytes.range(of: Data("</plist>".utf8), in: begin.lowerBound..<bytes.endIndex),
           let plist = try? PropertyListSerialization.propertyList(from: bytes.subdata(in: begin.lowerBound..<end.upperBound), options: [], format: nil) as? [String: Any],
           let entitlements = plist["Entitlements"] as? [String: Any],
           let groups = entitlements["com.apple.security.application-groups"] as? [String] {
            candidates.append(contentsOf: groups.filter { $0.hasPrefix("group.") && !$0.contains("*") })
        }
        for group in candidates {
            if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) { return container }
        }
        return nil
    }
    #endif

    public func write(container: URL) throws {
        try JSONEncoder().encode(self).write(to: container.appendingPathComponent(Self.fileName), options: .atomic)
    }

    public static func read(container: URL) -> F1WidgetState? {
        guard let data = try? Data(contentsOf: container.appendingPathComponent(fileName)), data.count < 128 * 1024,
              let state = try? JSONDecoder().decode(F1WidgetState.self, from: data), state.schemaVersion == version else { return nil }
        return state
    }

    /// Public data with the favourite team that only the app knows.
    public func with(favoriteTeamID id: String?) -> F1WidgetState {
        return F1WidgetState(writtenAt: writtenAt, title: title, subtitle: subtitle, date: date, sessionID: sessionID, schedule: schedule, standings: standings, teams: teams, favorites: favorites,
                             timing: timing, result: result, news: news, quiz: quiz, staleLabel: staleLabel, hiddenLabel: hiddenLabel, hidden: hidden, circuitGeometryID: circuitGeometryID,
                             circuitTintRGB: circuitTintRGB, daysLabel: daysLabel, driversLabel: driversLabel, teamsLabel: teamsLabel, timingSessionID: timingSessionID, timingTitle: timingTitle,
                             resultSessionID: resultSessionID, resultTitle: resultTitle, raceDate: raceDate, raceHasTime: raceHasTime, favoriteTeamID: id, language: language)
    }

    public func isStale(now: Date) -> Bool { now.timeIntervalSince(writtenAt) > 900 }
}

/// The texts that a snapshot made outside of the app needs.
public struct F1WidgetWords: Sendable {
    public var days = "Days", drivers = "Drivers", teams = "Teams", stale = "Last updated", hidden = "Open FlashGram"
    public var seasonBreak = "Season break", pending = "Calendar pending"
    public var session: @Sendable (F1SessionKind) -> String = { kind in
        switch kind {
        case .practice1: return "Practice 1"
        case .practice2: return "Practice 2"
        case .practice3: return "Practice 3"
        case .sprintShootout, .sprintQualifying: return "Sprint qualifying"
        case .sprint: return "Sprint"
        case .qualifying: return "Qualifying"
        case .race: return "Race"
        case .other: return "Session"
        }
    }
    public init() {}
}

/// Public schedule and standings are also usable by an installed widget when a
/// sideloaded build has no shared App Group entitlement.
public enum F1WidgetPublicData {
    public static func snapshot(events: [F1Event], drivers: [F1Standing], teams: [F1Standing], now: Date = Date(), words: F1WidgetWords = F1WidgetWords(), locale: Locale = .current) -> F1WidgetState? {
        let future = events.flatMap { event in event.sessions.map { (event, $0) } }
            .filter { !$0.1.cancelled && $0.1.start > now }
            .min { $0.1.start < $1.1.start }
        guard future != nil || !drivers.isEmpty || !teams.isEmpty else { return nil }
        func title(_ session: F1Session) -> String { return session.name ?? words.session(session.kind) }
        return F1WidgetState(writtenAt: now, title: future?.0.name ?? words.seasonBreak, subtitle: future.map { title($0.1) } ?? words.pending,
            date: future?.1.hasTime == true ? future?.1.start : nil, sessionID: future?.1.id,
            schedule: future?.0.sessions.filter { !$0.cancelled && $0.start >= now }.map {
                F1WidgetRow(title: title($0), detail: $0.hasTime ? $0.start.formatted(Date.FormatStyle(locale: locale).weekday(.abbreviated).hour().minute()) : $0.start.formatted(Date.FormatStyle(locale: locale).month(.abbreviated).day()), date: $0.start)
            } ?? [], standings: drivers.map(F1WidgetRow.init), teams: teams.map(F1WidgetRow.init),
            staleLabel: words.stale, hiddenLabel: words.hidden, hidden: false,
            circuitGeometryID: future.flatMap { F1CircuitGeometry.match($0.0.circuit)?.id },
            circuitTintRGB: future.map { F1RacingPalette.circuitRGB($0.0.circuit.id) },
            daysLabel: words.days, driversLabel: words.drivers, teamsLabel: words.teams,
            raceDate: future?.0.race?.start, raceHasTime: future?.0.race?.hasTime)
    }
}

public struct F1DeepLink: Equatable, Sendable {
    public let route: String
    public let sessionID: String?

    public init(route: String, sessionID: String? = nil) {
        self.route = route; self.sessionID = sessionID
    }

    public var url: URL? {
        var components = URLComponents()
        components.scheme = "flashgram"; components.host = "formula1"; components.path = "/" + route
        if let sessionID { components.queryItems = [URLQueryItem(name: "session", value: sessionID)] }
        return components.url
    }

    public init?(url: URL) {
        guard ["flashgram", "ghostgram", "gg"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.lowercased() == "formula1",
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        let route = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let allowed = ["", "home", "season", "live", "session", "standings", "drivers", "teams", "circuits", "quiz", "news", "preferences", "games", "reaction"]
        guard allowed.contains(route) else { return nil }
        let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "session" })?.value
        if let id {
            guard id.count <= 80, id.range(of: #"^[0-9]{4}-[0-9]{1,3}:[a-zA-Z0-9]+$"#, options: .regularExpression) != nil else { return nil }
        }
        self.route = route.isEmpty ? "home" : route; self.sessionID = id
    }
}

#if os(iOS) && canImport(ActivityKit)
import ActivityKit

@available(iOS 16.2, *)
public struct F1ActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public var status: String
        public var detail: String
        public var date: Date?
        public var updated: Date
        public init(status: String, detail: String, date: Date?, updated: Date = Date()) {
            self.status = status; self.detail = detail; self.date = date; self.updated = updated
        }
    }
    public let title: String
    public let sessionID: String
    public init(title: String, sessionID: String) { self.title = title; self.sessionID = sessionID }
}
#endif
