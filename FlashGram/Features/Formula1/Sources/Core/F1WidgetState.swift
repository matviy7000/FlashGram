import Foundation

public struct F1WidgetRow: Codable, Identifiable, Sendable {
    public var id: String { title + detail }
    public let title: String
    public let detail: String
    public let accentRGB: UInt32?
    public let shortTitle: String?
    public init(title: String, detail: String, accentRGB: UInt32? = nil, shortTitle: String? = nil) {
        self.title = title; self.detail = detail; self.accentRGB = accentRGB; self.shortTitle = shortTitle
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

    public init(writtenAt: Date = Date(), title: String, subtitle: String, date: Date?, sessionID: String?, schedule: [F1WidgetRow] = [], standings: [F1WidgetRow] = [], teams: [F1WidgetRow] = [], favorites: [F1WidgetRow] = [], timing: [F1WidgetRow] = [], result: [F1WidgetRow] = [], news: [F1WidgetRow] = [], quiz: [F1WidgetRow] = [], staleLabel: String, hiddenLabel: String, hidden: Bool, circuitGeometryID: String? = nil, circuitTintRGB: UInt32? = nil, daysLabel: String? = nil, driversLabel: String? = nil, teamsLabel: String? = nil, timingSessionID: String? = nil, timingTitle: String? = nil, resultSessionID: String? = nil, resultTitle: String? = nil) {
        self.writtenAt = writtenAt; self.title = title; self.subtitle = subtitle; self.date = date; self.sessionID = sessionID
        self.schedule = schedule; self.standings = hidden ? [] : standings; self.teams = hidden ? [] : teams
        self.favorites = hidden ? [] : favorites; self.timing = hidden ? [] : timing; self.result = hidden ? [] : result
        self.news = hidden ? [] : news; self.quiz = quiz
        self.staleLabel = staleLabel; self.hiddenLabel = hiddenLabel; self.hidden = hidden; self.circuitGeometryID = circuitGeometryID; self.circuitTintRGB = circuitTintRGB; self.daysLabel = daysLabel
        self.driversLabel = driversLabel; self.teamsLabel = teamsLabel
        self.timingSessionID = hidden ? nil : timingSessionID; self.timingTitle = hidden ? nil : timingTitle
        self.resultSessionID = hidden ? nil : resultSessionID; self.resultTitle = hidden ? nil : resultTitle
    }

    public func write(container: URL) throws {
        try JSONEncoder().encode(self).write(to: container.appendingPathComponent(Self.fileName), options: .atomic)
    }

    public static func read(container: URL) -> F1WidgetState? {
        guard let data = try? Data(contentsOf: container.appendingPathComponent(fileName)), data.count < 128 * 1024,
              let state = try? JSONDecoder().decode(F1WidgetState.self, from: data), state.schemaVersion == version else { return nil }
        return state
    }

    public func isStale(now: Date) -> Bool { now.timeIntervalSince(writtenAt) > 900 }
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
        let allowed = ["", "home", "season", "live", "session", "standings", "drivers", "teams", "circuits", "quiz", "news", "preferences"]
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
