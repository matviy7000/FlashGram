import Foundation

/// Provider DTO for fields that may legitimately be a number, text, array or null.
public indirect enum F1JSON: Codable, Equatable, Sendable {
    case object([String: F1JSON]), array([F1JSON]), string(String), number(Double), bool(Bool), null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let value = try? c.decode([String: F1JSON].self) { self = .object(value) }
        else if let value = try? c.decode([F1JSON].self) { self = .array(value) }
        else if let value = try? c.decode(Bool.self) { self = .bool(value) }
        else if let value = try? c.decode(Double.self) { self = .number(value) }
        else { self = .string(try c.decode(String.self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case let .object(value): try c.encode(value)
        case let .array(value): try c.encode(value)
        case let .string(value): try c.encode(value)
        case let .number(value): try c.encode(value)
        case let .bool(value): try c.encode(value)
        case .null: try c.encodeNil()
        }
    }

    public subscript(key: String) -> F1JSON {
        if case let .object(value) = self { return value[key] ?? .null }
        return .null
    }

    public var list: [F1JSON] {
        if case let .array(value) = self { return value }
        return []
    }

    public var fields: [String: F1JSON] {
        if case let .object(value) = self { return value }
        return [:]
    }

    public var text: String? {
        switch self {
        case let .string(value): return value.isEmpty ? nil : value
        case let .number(value):
            guard value.isFinite else { return nil }
            if let integer = Int(exactly: value) { return String(integer) }
            return String(value)
        default: return nil
        }
    }

    public var double: Double? {
        guard let value = self.text.flatMap(Double.init), value.isFinite else { return nil }
        return value
    }

    public var int: Int? { double.flatMap { Int(exactly: $0) } }
    public var bool: Bool? {
        if case let .bool(value) = self { return value }
        return nil
    }

    public var display: String? {
        if case .array = self { return list.map { $0.display ?? "—" }.joined(separator: " / ") }
        return text
    }
}

public enum F1Date {
    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let standard = ISO8601DateFormatter()

    public static func parse(_ value: String?) -> Date? {
        guard let value else { return nil }
        if value.count == 10 { return standard.date(from: value + "T00:00:00Z") }
        return fractional.date(from: value) ?? standard.date(from: value)
    }

    public static func encode(_ date: Date) -> String { fractional.string(from: date) }

    public static func schedule(_ value: F1JSON) -> Date? {
        guard let day = value["date"].text else { return nil }
        return parse(value["time"].text.map { day + "T" + $0 } ?? day)
    }

    public static func currentYear(_ now: Date = Date()) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.component(.year, from: now)
    }
}

public enum F1ProviderError: Error, Equatable {
    case malformed, missing, pagination, unavailable, denied, rateLimited, offline, tooLarge
}

public struct F1Page {
    public let total: Int
    public let offset: Int
    public let limit: Int
    public let records: [F1JSON]

    /// Jolpica counts the innermost entries for nested result and standings tables.
    public init(data: Data, path: [String]) throws {
        let json = try JSONDecoder().decode(F1JSON.self, from: data)["MRData"]
        guard let total = json["total"].int, let offset = json["offset"].int,
              let limit = json["limit"].int, total >= 0, offset >= 0, limit > 0 else { throw F1ProviderError.malformed }
        self.total = total; self.offset = offset; self.limit = limit
        var values = [json]
        for key in path {
            values = values.flatMap { value -> [F1JSON] in
                let next = value[key]
                if case .array = next { return next.list }
                if case .null = next { return [] }
                return [next]
            }
        }
        self.records = values
    }
}

public enum F1SessionKind: String, Codable, CaseIterable, Sendable {
    case practice1, practice2, practice3, sprintShootout, sprintQualifying, sprint, qualifying, race, other

    public var resultEndpoint: String? {
        switch self {
        case .race: return "results"
        case .qualifying: return "qualifying"
        case .sprint: return "sprint"
        default: return nil
        }
    }

    public static func openF1(_ name: String) -> Self {
        switch name.lowercased().replacingOccurrences(of: " ", with: "") {
        case "practice1", "fp1": return .practice1
        case "practice2", "fp2": return .practice2
        case "practice3", "fp3": return .practice3
        case "sprintshootout": return .sprintShootout
        case "sprintqualifying": return .sprintQualifying
        case "sprint": return .sprint
        case "qualifying": return .qualifying
        case "race": return .race
        default: return .other
        }
    }
}

public struct F1Circuit: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let locality: String
    public let country: String
    public let latitude: Double?
    public let longitude: Double?
    public let infoURL: String?

    public init?(_ json: F1JSON) {
        guard let id = json["circuitId"].text, let name = json["circuitName"].text else { return nil }
        self.id = id; self.name = name
        let location = json["Location"]
        locality = location["locality"].text ?? ""; country = location["country"].text ?? ""
        latitude = location["lat"].double; longitude = location["long"].double; infoURL = json["url"].text
    }
}

public struct F1Driver: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let code: String?
    public let number: String?
    public let nationality: String?
    public let birth: String?
    public let infoURL: String?

    public init?(_ json: F1JSON) {
        guard let id = json["driverId"].text, let surname = json["familyName"].text else { return nil }
        self.id = id; name = [json["givenName"].text, surname].compactMap { $0 }.joined(separator: " ")
        code = json["code"].text; number = json["permanentNumber"].text
        nationality = json["nationality"].text; birth = json["dateOfBirth"].text; infoURL = json["url"].text
    }

    /// "Antonelli", "de Vries".
    public var familyName: String {
        let words = name.split(separator: " ").map(String.init)
        guard let last = words.last else { return name }
        let particles: Set<String> = ["de", "di", "da", "van", "von", "del"]
        return words.count > 2 && particles.contains(words[words.count - 2].lowercased()) ? words[words.count - 2] + " " + last : last
    }

    public var initials: String {
        code ?? name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined()
    }
}

public struct F1Team: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let nationality: String?
    public let infoURL: String?

    public init?(_ json: F1JSON) {
        guard let id = json["constructorId"].text, let name = json["name"].text else { return nil }
        self.id = id; self.name = name
        nationality = json["nationality"].text; infoURL = json["url"].text
    }
}

public struct F1Session: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let eventID: String
    public let kind: F1SessionKind
    public let name: String?
    public let start: Date
    public let hasTime: Bool
    public let end: Date?
    public let openF1Key: Int?
    public let cancelled: Bool
    public let trackOffset: String?

    public init(eventID: String, kind: F1SessionKind, name: String? = nil, start: Date, hasTime: Bool = true, end: Date? = nil, openF1Key: Int? = nil, cancelled: Bool = false, trackOffset: String? = nil) {
        self.eventID = eventID; self.kind = kind; self.name = name
        self.id = eventID + ":" + kind.rawValue + (kind == .other ? ":" + (name ?? "other") : "")
        self.start = start; self.hasTime = hasTime; self.end = end
        self.openF1Key = openF1Key; self.cancelled = cancelled; self.trackOffset = trackOffset
    }

    public func isUpcoming(at now: Date) -> Bool { !cancelled && start > now }
    public func endsBefore(_ now: Date) -> Bool { end.map { $0 <= now } ?? false }

    public func enriched(with record: F1JSON) -> F1Session {
        let key = record["session_key"].int
        return F1Session(eventID: eventID, kind: kind, name: kind == .other ? record["session_name"].text : name,
                         start: F1Date.parse(record["date_start"].text) ?? start, hasTime: true,
                         end: F1Date.parse(record["date_end"].text), openF1Key: key,
                         cancelled: record["is_cancelled"].bool ?? false, trackOffset: record["gmt_offset"].text)
    }

    public var timezone: TimeZone? {
        guard let offset = trackOffset else { return nil }
        let parts = offset.trimmingCharacters(in: CharacterSet(charactersIn: "+-")).split(separator: ":")
        guard parts.count >= 2, let hours = Int(parts[0]), let minutes = Int(parts[1]), hours <= 18, minutes < 60 else { return nil }
        return TimeZone(secondsFromGMT: (offset.hasPrefix("-") ? -1 : 1) * (hours * 3600 + minutes * 60))
    }
}

public struct F1Event: Codable, Identifiable, Equatable, Sendable {
    public let year: Int
    public let round: Int
    public let name: String
    public let circuit: F1Circuit
    public var sessions: [F1Session]
    public var id: String { "\(year)-\(round)" }
    public var race: F1Session? { sessions.first { $0.kind == .race } }
    public var isSprint: Bool { sessions.contains { $0.kind == .sprint } }
    public var firstDate: Date { sessions.first?.start ?? .distantPast }
    public var lastDate: Date { sessions.last?.start ?? .distantPast }

    public init?(_ json: F1JSON) {
        guard let year = json["season"].int, let round = json["round"].int, round > 0,
              let name = json["raceName"].text, let circuit = F1Circuit(json["Circuit"]) else { return nil }
        self.year = year; self.round = round; self.name = name; self.circuit = circuit
        let id = "\(year)-\(round)"
        let keys: [(String, F1SessionKind)] = [
            ("FirstPractice", .practice1), ("SecondPractice", .practice2), ("ThirdPractice", .practice3),
            ("SprintShootout", .sprintShootout), ("SprintQualifying", .sprintQualifying),
            ("Sprint", .sprint), ("Qualifying", .qualifying)
        ]
        var sessions = keys.compactMap { key, kind -> F1Session? in
            let value = json[key]
            guard let date = F1Date.schedule(value) else { return nil }
            return F1Session(eventID: id, kind: kind, start: date, hasTime: value["time"].text != nil)
        }
        if let date = F1Date.schedule(json) {
            sessions.append(F1Session(eventID: id, kind: .race, start: date, hasTime: json["time"].text != nil))
        }
        self.sessions = sessions.sorted { $0.start < $1.start }
    }

    /// Match by the session's date AND country plus kind; never by driver number or display name.
    public func enriched(with records: [F1JSON]) -> Self {
        var event = self
        let candidates = records.filter { record in
            guard let date = F1Date.parse(record["date_start"].text) else { return false }
            let country = record["country_name"].text ?? ""
            func normalizedCountry(_ raw: String) -> String {
                let name = raw.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
                switch name {
                case "uk", "united kingdom", "great britain", "britain": return "united kingdom"
                case "usa", "united states of america", "united states": return "united states"
                case "uae", "united arab emirates": return "united arab emirates"
                default: return name
                }
            }
            return normalizedCountry(country) == normalizedCountry(circuit.country)
                && date >= firstDate.addingTimeInterval(-24 * 3600) && date <= lastDate.addingTimeInterval(36 * 3600)
        }
        event.sessions = sessions.map { session in
            let matches = candidates.filter {
                F1SessionKind.openF1($0["session_name"].text ?? "") == session.kind &&
                    abs((F1Date.parse($0["date_start"].text) ?? .distantPast).timeIntervalSince(session.start)) < 24 * 3600
            }
            return matches.count == 1 ? session.enriched(with: matches[0]) : session
        }.sorted { $0.start < $1.start }
        return event
    }
}

public struct F1Standing: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let position: Int?
    public let positionText: String?
    public let points: Double?
    public let wins: Int?
    public let driver: F1Driver?
    public let team: F1Team?
    public let teams: [F1Team]
    public var name: String { driver?.name ?? team?.name ?? id }

    public init?(_ json: F1JSON) {
        let driver = F1Driver(json["Driver"])
        let team = F1Team(json["Constructor"])
        guard let id = driver?.id ?? team?.id else { return nil }
        self.id = id; self.driver = driver; self.team = team
        self.teams = json["Constructors"].list.compactMap(F1Team.init)
        position = json["position"].int; positionText = json["positionText"].text
        points = json["points"].double; wins = json["wins"].int
    }
}

public struct F1Result: Codable, Identifiable, Equatable, Sendable {
    public var id: String { driver.id }
    public let driver: F1Driver
    public let team: F1Team?
    public let number: String?
    public let position: Int?
    public let positionText: String?
    public let grid: Int?
    public let points: Double?
    public let laps: Int?
    public let status: String?
    public let time: String?
    public let fastestLap: String?
    public let fastestRank: Int?
    public let qualifying: [String?]

    public init?(_ json: F1JSON) {
        guard let driver = F1Driver(json["Driver"]) else { return nil }
        self.driver = driver; team = F1Team(json["Constructor"])
        number = json["number"].text; position = json["position"].int; positionText = json["positionText"].text
        grid = json["grid"].int; points = json["points"].double; laps = json["laps"].int; status = json["status"].text
        time = json["Time"]["time"].text; fastestLap = json["FastestLap"]["Time"]["time"].text
        fastestRank = json["FastestLap"]["rank"].int
        qualifying = ["Q1", "Q2", "Q3"].map { json[$0].text }
    }
}

public struct F1Season: Codable, Equatable, Sendable {
    public var year: Int
    public var events: [F1Event]
    public var drivers: [F1Driver]
    public var teams: [F1Team]
    public var circuits: [F1Circuit]
    public var driverStandings: [F1Standing]
    public var teamStandings: [F1Standing]
    public var fetchedAt: Date
    public var cached: Bool
    public var partial: Bool
    public var calendarSourceURL: String?

    public init(year: Int, events: [F1Event] = [], drivers: [F1Driver] = [], teams: [F1Team] = [], circuits: [F1Circuit] = [], driverStandings: [F1Standing] = [], teamStandings: [F1Standing] = [], fetchedAt: Date = Date(), cached: Bool = false, partial: Bool = false, calendarSourceURL: String? = nil) {
        self.year = year; self.events = events; self.drivers = drivers; self.teams = teams; self.circuits = circuits
        self.driverStandings = driverStandings; self.teamStandings = teamStandings
        self.fetchedAt = fetchedAt; self.cached = cached; self.partial = partial; self.calendarSourceURL = calendarSourceURL
    }

    public func next(at now: Date) -> (event: F1Event, session: F1Session)? {
        events.flatMap { event in event.sessions.filter { $0.isUpcoming(at: now) }.map { (event, $0) } }
            .min { $0.1.start < $1.1.start }
    }

    public func event(for session: F1Session) -> F1Event? { events.first { $0.id == session.eventID } }
}

public enum F1Gap: Equatable, Sendable {
    case seconds(Double), laps(Int), label(String)

    public init?(_ value: F1JSON) {
        if let seconds = value.double { self = .seconds(seconds); return }
        guard let label = value.text else { return nil }
        let upper = label.uppercased()
        if upper.contains("LAP"), let laps = Int(upper.filter(\.isNumber)) { self = .laps(laps) }
        else { self = .label(label) }
    }
}

public func f1Unique<T: Identifiable>(_ values: [T]) -> [T] where T.ID: Hashable {
    var seen = Set<T.ID>()
    return values.filter { seen.insert($0.id).inserted }
}
