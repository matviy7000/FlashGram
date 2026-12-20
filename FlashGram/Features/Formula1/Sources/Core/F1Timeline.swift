import Foundation

public enum F1FeedMode: String, Codable, Sendable {
    case archive, live, replay
}

public enum F1Phase: String, Codable, Sendable {
    case scheduled, running, suspended, finishing, provisional, final, cancelled, unknown
}

public struct F1LiveDriver: Identifiable, Codable, Equatable, Sendable {
    public var id: Int { number }
    public let number: Int
    public let name: String
    public let code: String
    public let team: String?
    public let color: String?

    public init?(_ json: F1JSON) {
        guard let number = json["driver_number"].int else { return nil }
        self.number = number
        name = json["full_name"].text ?? json["broadcast_name"].text ?? String(number)
        code = json["name_acronym"].text ?? String(number)
        team = json["team_name"].text; color = json["team_colour"].text
    }
}

public struct F1FeedEvent: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let sequence: Int?
    public let revision: Int
    public let time: Date
    public let type: String
    public let payload: F1JSON

    public init(id: String, sequence: Int? = nil, revision: Int = 1, time: Date, type: String, payload: F1JSON) {
        self.id = id; self.sequence = sequence; self.revision = revision; self.time = time; self.type = type; self.payload = payload
    }
}

public struct F1Feed: Codable, Sendable {
    public var sessionKey: Int
    public var mode: F1FeedMode
    public var start: Date
    public var end: Date?
    public var drivers: [F1LiveDriver]
    public var events: [F1FeedEvent]
    public var fetchedAt: Date
    public var missing: [String]

    public init(sessionKey: Int, mode: F1FeedMode, start: Date, end: Date?, drivers: [F1LiveDriver], events: [F1FeedEvent], fetchedAt: Date = Date(), missing: [String] = []) {
        self.sessionKey = sessionKey; self.mode = mode; self.start = start; self.end = end
        self.drivers = drivers; self.events = events; self.fetchedAt = fetchedAt; self.missing = missing
    }

    public var earliest: Date { max(start, events.map(\.time).min() ?? start) }
    public var latest: Date { max(earliest, events.map(\.time).max() ?? start) }

    public static let maximumEvents = 150_000

    /// A completed lap is available only at its finish time. Untimed tyre records are
    /// tied to each driver's actual lap start; final results appear at the session end.
    public static func archive(sessionKey: Int, start: Date, end: Date?, tables: [String: [F1JSON]], missing: [String] = []) -> F1Feed {
        let drivers = (tables["drivers"] ?? []).compactMap(F1LiveDriver.init)
        var lapStarts: [String: Date] = [:]
        for lap in tables["laps"] ?? [] {
            if let number = lap["driver_number"].int, let index = lap["lap_number"].int,
               let date = F1Date.parse(lap["date_start"].text) {
                lapStarts["\(number):\(index)"] = date
            }
        }
        var result: [F1FeedEvent] = []
        for (type, records) in tables where type != "drivers" {
            for (index, record) in records.enumerated() {
                let number = record["driver_number"].int
                let lap = record["lap_number"].int ?? record["lap_start"].int
                var time = F1Date.parse(record["date"].text)
                if type == "laps" {
                    if let begin = F1Date.parse(record["date_start"].text), let seconds = record["lap_duration"].double, seconds > 0 {
                        time = begin.addingTimeInterval(seconds)
                    }
                } else if type == "stints" {
                    if let number, let lap { time = lapStarts["\(number):\(lap)"] }
                } else if type == "starting_grid" {
                    time = start
                } else if type == "session_result" {
                    time = end
                }
                guard let time else { continue }
                // Result-specific fields such as the eventual end of a stint are withheld
                // from the timeline until they are actually observable.
                var payload = record
                if type == "stints" {
                    var fields = record.fields
                    fields.removeValue(forKey: "lap_end")
                    payload = .object(fields)
                }
                let id = "\(sessionKey):\(type):\(number ?? 0):\(lap ?? 0):\(F1Date.encode(time)):\(index)"
                result.append(F1FeedEvent(id: id, time: time, type: type, payload: payload))
            }
        }
        result.sort { $0.time == $1.time ? $0.id < $1.id : $0.time < $1.time }
        if result.count > maximumEvents { result = Array(result.prefix(maximumEvents)) }
        return F1Feed(sessionKey: sessionKey, mode: .archive, start: start, end: end, drivers: f1Unique(drivers), events: result, missing: missing)
    }
}

public struct F1DriverTiming: Equatable, Identifiable, Sendable {
    public let id: Int
    public var position: Int?
    public var grid: Int?
    public var gap: F1JSON = .null
    public var interval: F1JSON = .null
    public var lap: Int?
    public var lastLap: Double?
    public var bestLap: Double?
    public var sectors: [Double?] = [nil, nil, nil]
    public var compound: String?
    public var stintStart: Int?
    public var tyreStartAge: Int?
    public var pitCount = 0
    public var lastPit: Double?
    public var pitLaneDuration: Double?
    public var x: Double?
    public var y: Double?
    public var locationTime: Date?
    public var speed: Double?
    public var gear: Int?
    public var throttle: Double?
    public var brake: Double?
    public var result: F1JSON = .null
    public var points: Double?
    public var championshipPosition: Int?

    public var tyreAge: Int? {
        guard let lap, let stintStart, let tyreStartAge else { return nil }
        return max(0, lap - stintStart + tyreStartAge + 1)
    }
}

public struct F1TimingSnapshot: Equatable, Sendable {
    public var time: Date
    public var phase: F1Phase = .unknown
    public var drivers: [Int: F1DriverTiming] = [:]
    public var raceControl: [F1FeedEvent] = []
    public var radio: [F1FeedEvent] = []
    public var pits: [F1FeedEvent] = []
    public var weather: F1JSON = .null
    public var trackFlag: String?
    public var teamChampionship: [String: F1JSON] = [:]
    public var leaderLap: Int? { drivers.values.compactMap(\.lap).max() }

    fileprivate mutating func apply(_ event: F1FeedEvent) {
        time = event.time
        let p = event.payload
        switch event.type {
        case "race_control":
            raceControl.append(event)
            if raceControl.count > 350 { raceControl.removeFirst(raceControl.count - 350) }
            let category = (p["category"].text ?? "").uppercased()
            let flag = p["flag"].text
            if p["scope"].text?.lowercased() == "track" || category == "SAFETY CAR" { trackFlag = flag ?? p["message"].text }
            let message = (p["message"].text ?? "").uppercased()
            if flag == "RED" { phase = .suspended }
            else if flag == "CHEQUERED" || message.contains("SESSION FINISHED") { phase = .finishing }
            else if flag == "GREEN" || message.contains("SESSION STARTED") || message.contains("SESSION RESUMED") { phase = .running }
        case "weather": weather = p
        case "team_radio":
            radio.append(event)
            if radio.count > 180 { radio.removeFirst(radio.count - 180) }
        case "championship_teams":
            if let team = p["team_name"].text { teamChampionship[team] = p }
        default: break
        }
        guard let number = p["driver_number"].int else { return }
        var driver = drivers[number] ?? F1DriverTiming(id: number)
        switch event.type {
        case "position":
            driver.position = p["position"].int ?? driver.position
        case "intervals":
            driver.gap = p["gap_to_leader"]; driver.interval = p["interval"]
        case "laps":
            driver.lap = p["lap_number"].int ?? driver.lap
            driver.lastLap = p["lap_duration"].double
            if let lap = driver.lastLap, lap > 0, p["is_pit_out_lap"].bool != true {
                driver.bestLap = min(lap, driver.bestLap ?? lap)
            }
            driver.sectors = ["duration_sector_1", "duration_sector_2", "duration_sector_3"].map { p[$0].double }
            if phase == .unknown || phase == .scheduled { phase = .running }
        case "stints":
            driver.compound = p["compound"].text; driver.stintStart = p["lap_start"].int; driver.tyreStartAge = p["tyre_age_at_start"].int
        case "pit":
            driver.pitCount += 1
            driver.lastPit = p["stop_duration"].double
            driver.pitLaneDuration = p["lane_duration"].double ?? p["pit_duration"].double
            pits.append(event)
        case "location":
            driver.x = p["x"].double; driver.y = p["y"].double; driver.locationTime = event.time
        case "car_data":
            driver.speed = p["speed"].double; driver.throttle = p["throttle"].double; driver.gear = p["n_gear"].int; driver.brake = p["brake"].double
        case "starting_grid": driver.grid = p["position"].int
        case "session_result":
            driver.result = p
            phase = .provisional
        case "championship_drivers":
            driver.points = p["points_current"].double
            driver.championshipPosition = p["position_current"].int
        default: break
        }
        drivers[number] = driver
    }
}

/// One clock for the tower, graphs, weather, maps and exports. Duplicate revisions replace
/// their event, never add another pit stop. Backward seeks reset then replay deterministically.
public struct F1Timeline: Sendable {
    private var eventsByID: [String: F1FeedEvent] = [:]
    public private(set) var events: [F1FeedEvent] = []
    private var index = 0
    private var current: F1TimingSnapshot
    private let start: Date

    public init(start: Date, events: [F1FeedEvent] = []) {
        self.start = start
        self.current = F1TimingSnapshot(time: start)
        self.merge(events)
    }

    public mutating func merge(_ additions: [F1FeedEvent]) {
        var changed = false
        for event in additions {
            if let previous = eventsByID[event.id], previous.revision >= event.revision { continue }
            eventsByID[event.id] = event
            changed = true
        }
        guard changed else { return }
        events = eventsByID.values.sorted { lhs, rhs in
            if lhs.time != rhs.time { return lhs.time < rhs.time }
            if let left = lhs.sequence, let right = rhs.sequence, left != right { return left < right }
            return lhs.id < rhs.id
        }
        if events.count > F1Feed.maximumEvents {
            events.removeFirst(events.count - F1Feed.maximumEvents)
            eventsByID = Dictionary(uniqueKeysWithValues: events.map { ($0.id, $0) })
        }
        index = 0
        current = F1TimingSnapshot(time: start)
    }

    public mutating func snapshot(at date: Date) -> F1TimingSnapshot {
        if date < current.time {
            index = 0
            current = F1TimingSnapshot(time: start)
        }
        while index < events.count, events[index].time <= date {
            current.apply(events[index]); index += 1
        }
        current.time = date
        return current
    }

    public static func displayTime(now: Date, delay: Int, latest: Date) -> Date {
        min(latest, now.addingTimeInterval(-Double(min(120, max(0, delay)))))
    }
}

public enum F1PointsRules {
    /// Full-distance estimates only. Official standings are always obtained from the provider.
    public static func points(year: Int, position: Int, sprint: Bool = false) -> Double? {
        let values: [Double]
        if sprint {
            guard year >= 2021 else { return nil }
            values = year == 2021 ? [3, 2, 1] : [8, 7, 6, 5, 4, 3, 2, 1]
        } else if year >= 2010 { values = [25,18,15,12,10,8,6,4,2,1] }
        else if year >= 2003 { values = [10,8,6,5,4,3,2,1] }
        else if year >= 1991 { values = [10,6,4,3,2,1] }
        else { return nil }
        guard position > 0 else { return nil }
        return position <= values.count ? values[position - 1] : 0
    }

    public static func fastestLapBonus(year: Int, position: Int) -> Double {
        year >= 2019 && year <= 2024 && (1...10).contains(position) ? 1 : 0
    }
}
