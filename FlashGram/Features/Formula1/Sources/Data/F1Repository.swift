import Foundation
import GGFormula1Core

struct F1DataPage: Sendable {
    var rows: [F1JSON] = []
    var fetchedAt = Date()
    var stale = false
}

struct F1News: Identifiable, Sendable {
    var id: String { url.absoluteString }
    let title: String
    let url: URL
    let source: String
    let date: Date?
}

actor F1Repository {
    static let shared = F1Repository()
    let http: F1HTTP
    init(http: F1HTTP = .shared) { self.http = http }

    private func jolpicaURL(_ path: String, offset: Int = 0) -> URL {
        var components = URLComponents(string: "https://api.jolpi.ca/ergast/f1/" + path + ".json")!
        components.queryItems = [URLQueryItem(name: "limit", value: "100"), URLQueryItem(name: "offset", value: String(offset))]
        return components.url!
    }

    private func page(_ path: String, keys: [String], ttl: TimeInterval, force: Bool = false) async throws -> F1DataPage {
        var result = F1DataPage()
        var offset = 0
        var seen = Set<Data>()
        for _ in 0..<60 {
            try Task.checkCancellation()
            let payload = try await http.get(jolpicaURL(path, offset: offset), ttl: ttl, force: force)
            let page = try F1Page(data: payload.data, path: keys)
            guard page.offset == offset else { throw F1ProviderError.pagination }
            if offset < page.total && (page.records.isEmpty || !seen.insert(payload.data).inserted) { throw F1ProviderError.pagination }
            result.rows.append(contentsOf: page.records)
            result.fetchedAt = min(result.fetchedAt, payload.fetchedAt); result.stale = result.stale || payload.stale
            if offset + page.limit >= page.total { return result }
            offset += page.limit
        }
        throw F1ProviderError.pagination
    }

    func years() async throws -> [Int] {
        let data = try await page("seasons", keys: ["SeasonTable", "Seasons"], ttl: 86_400)
        return Array(Set(data.rows.compactMap { $0["season"].int })).sorted(by: >)
    }

    private func ttl(year: Int) -> TimeInterval { year < F1Date.currentYear() ? 86_400 : 900 }

    func cachedCalendar(year: Int) async -> F1Season? {
        if let payload = await http.cached(jolpicaURL("\(year)/races")),
           let page = try? F1Page(data: payload.data, path: ["RaceTable", "Races"]),
           page.offset == 0, page.records.count >= page.total, !page.records.isEmpty {
            let events = f1Unique(page.records.compactMap(F1Event.init)).sorted { $0.round < $1.round }
            return F1Season(year: year, events: events, circuits: f1Unique(events.map(\.circuit)), fetchedAt: payload.fetchedAt, cached: true, partial: true)
        }
        let events = F1PublishedCalendar.events(year: year)
        guard !events.isEmpty else { return nil }
        return F1Season(year: year, events: events, circuits: f1Unique(events.map(\.circuit)), fetchedAt: F1PublishedCalendar.publishedAt, cached: true, partial: true, calendarSourceURL: F1PublishedCalendar.sourceURL)
    }

    func calendar(year: Int, force: Bool = false, gateway: String = "") async throws -> F1Season {
        guard (1950...2200).contains(year) else { throw F1ProviderError.missing }
        let published = F1PublishedCalendar.events(year: year)
        let response: F1DataPage?
        do {
            response = try await page("\(year)/races", keys: ["RaceTable", "Races"], ttl: ttl(year: year), force: force)
        } catch {
            try Task.checkCancellation()
            guard !published.isEmpty else { throw error }
            response = nil
        }
        var events = f1Unique((response?.rows ?? []).compactMap(F1Event.init)).sorted { $0.round < $1.round }
        let usesPublishedCalendar = events.isEmpty && !published.isEmpty
        if usesPublishedCalendar { events = published }
        if year >= 2023 {
            let records = try? await openF1("sessions", query: ["year": String(year)], ttl: ttl(year: year), force: force)
            if let records { events = events.map { $0.enriched(with: records) } }
            if let base = F1HTTP.validURL(gateway), let capabilities = try? await liveCapabilities(gateway: gateway), capabilities["live"].bool == true, let data = try? await http.get(base.appendingPathComponent("v1/f1/seasons/\(year)/sessions"), ttl: 300, force: force, maxBytes: 2 * 1024 * 1024),
               let discovery = try? JSONDecoder().decode([F1JSON].self, from: data.data) {
                events = events.map { $0.enriched(with: discovery) }
            }
        }
        return F1Season(year: year, events: events, circuits: f1Unique(events.map(\.circuit)),
                        fetchedAt: usesPublishedCalendar ? F1PublishedCalendar.publishedAt : response?.fetchedAt ?? Date(),
                        cached: usesPublishedCalendar || response?.stale == true, partial: true,
                        calendarSourceURL: usesPublishedCalendar ? F1PublishedCalendar.sourceURL : nil)
    }

    func fillSeason(_ calendar: F1Season, force: Bool = false) async -> F1Season {
        let year = calendar.year, lifespan = ttl(year: year)
        async let driverData = try? page("\(year)/drivers", keys: ["DriverTable", "Drivers"], ttl: lifespan, force: force)
        async let teamData = try? page("\(year)/constructors", keys: ["ConstructorTable", "Constructors"], ttl: lifespan, force: force)
        async let circuitData = try? page("\(year)/circuits", keys: ["CircuitTable", "Circuits"], ttl: lifespan, force: force)
        async let standingData = try? page("\(year)/driverstandings", keys: ["StandingsTable", "StandingsLists", "DriverStandings"], ttl: lifespan, force: force)
        async let teamStandingData = try? page("\(year)/constructorstandings", keys: ["StandingsTable", "StandingsLists", "ConstructorStandings"], ttl: lifespan, force: force)
        let (d, t, c, s, ts) = await (driverData, teamData, circuitData, standingData, teamStandingData)
        var result = calendar
        result.drivers = f1Unique((d?.rows ?? []).compactMap(F1Driver.init))
        result.teams = f1Unique((t?.rows ?? []).compactMap(F1Team.init))
        result.circuits = f1Unique(result.circuits + (c?.rows ?? []).compactMap(F1Circuit.init))
        result.driverStandings = f1Unique((s?.rows ?? []).compactMap(F1Standing.init))
        result.teamStandings = f1Unique((ts?.rows ?? []).compactMap(F1Standing.init))
        result.drivers = f1Unique(result.drivers + result.driverStandings.compactMap(\.driver))
        result.teams = f1Unique(result.teams + result.teamStandings.compactMap(\.team) + result.driverStandings.flatMap(\.teams))
        let data = [d,t,c,s,ts]
        result.cached = result.cached || data.compactMap { $0 }.contains(where: \.stale)
        result.partial = data.contains { $0 == nil }
        result.fetchedAt = data.compactMap { $0?.fetchedAt }.reduce(result.fetchedAt, min)
        return result
    }

    func results(event: F1Event, session: F1Session, force: Bool = false) async throws -> [F1Result] {
        guard let endpoint = session.kind.resultEndpoint else { return [] }
        let table = endpoint == "results" ? "Results" : (endpoint == "sprint" ? "SprintResults" : "QualifyingResults")
        let response = try await page("\(event.year)/\(event.round)/" + endpoint, keys: ["RaceTable", "Races", table], ttl: ttl(year: event.year), force: force)
        return f1Unique(response.rows.compactMap(F1Result.init))
    }

    func seasonResults(year: Int, driverID: String? = nil, teamID: String? = nil) async throws -> [F1JSON] {
        var path = String(year)
        if let driverID { path += "/drivers/" + Self.safeID(driverID) }
        if let teamID { path += "/constructors/" + Self.safeID(teamID) }
        // The per-race lists retain identity and actual round. Page results can repeat a race
        // at the boundary; the profile groups these by round.
        var races: [F1JSON] = []
        var offset = 0
        for _ in 0..<20 {
            let payload = try await http.get(jolpicaURL(path + "/results", offset: offset), ttl: ttl(year: year))
            let page = try F1Page(data: payload.data, path: ["RaceTable", "Races"])
            guard page.offset == offset else { throw F1ProviderError.pagination }
            races += page.records
            if offset + page.limit >= page.total { return races }
            guard !page.records.isEmpty else { throw F1ProviderError.pagination }
            offset += page.limit
        }
        throw F1ProviderError.pagination
    }

    func career(driverID: String? = nil, teamID: String? = nil) async throws -> [F1JSON] {
        let path = driverID.map { "drivers/" + Self.safeID($0) } ?? "constructors/" + Self.safeID(teamID ?? "")
        let response = try await page(path + "/seasons", keys: ["SeasonTable", "Seasons"], ttl: 86_400)
        return response.rows
    }

    private static func safeID(_ value: String) -> String {
        String(value.prefix(80).filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") })
    }

    func historicalCircuits() async throws -> [F1Circuit] {
        let result = try await page("circuits", keys: ["CircuitTable", "Circuits"], ttl: 86_400)
        return f1Unique(result.rows.compactMap(F1Circuit.init))
    }

    private func openF1URL(_ endpoint: String, query: [String: String]) -> URL {
        var components = URLComponents(string: "https://api.openf1.org/v1/" + endpoint)!
        components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return components.url!
    }

    func openF1(_ endpoint: String, query: [String: String], ttl: TimeInterval = 86_400, force: Bool = false) async throws -> [F1JSON] {
        let payload = try await http.get(openF1URL(endpoint, query: query), ttl: ttl, force: force, maxBytes: 30 * 1024 * 1024)
        let value = try JSONDecoder().decode(F1JSON.self, from: payload.data)
        guard case .array = value else { throw F1ProviderError.malformed }
        return value.list
    }

    func archive(_ session: F1Session, force: Bool = false) async throws -> F1Feed {
        guard let key = session.openF1Key, let end = session.end, end <= Date(), !session.cancelled else { throw F1ProviderError.unavailable }
        let endpoints = ["drivers", "position", "intervals", "laps", "stints", "pit", "race_control", "weather", "team_radio", "starting_grid", "session_result"]
        var tables: [String: [F1JSON]] = [:]
        var missing: [String] = []
        // Small waves keep memory and provider burst size bounded.
        for wave in stride(from: 0, to: endpoints.count, by: 3) {
            let names = Array(endpoints[wave..<min(wave + 3, endpoints.count)])
            let output = await withTaskGroup(of: (String, [F1JSON]?).self, returning: [(String, [F1JSON]?)].self) { group in
                for name in names {
                    group.addTask { [self] in
                        (name, try? await self.openF1(name, query: ["session_key": String(key)], force: force))
                    }
                }
                var output: [(String, [F1JSON]?)] = []
                for await value in group { output.append(value) }
                return output
            }
            try Task.checkCancellation()
            for (name, rows) in output {
                if let rows { tables[name] = rows } else { missing.append(name) }
            }
        }
        guard let drivers = tables["drivers"], !drivers.isEmpty else { throw F1ProviderError.missing }
        let feed = F1Feed.archive(sessionKey: key, start: session.start, end: end, tables: tables, missing: missing)
        guard !feed.events.isEmpty else { throw F1ProviderError.unavailable }
        return feed
    }

    func samples(_ session: F1Session, endpoint: String, driver: Int?, time: Date, seconds: Double = 30) async throws -> [F1JSON] {
        guard let key = session.openF1Key, let end = session.end, end <= Date(), ["car_data", "location"].contains(endpoint) else { throw F1ProviderError.unavailable }
        var query = ["session_key": String(key), "date>": F1Date.encode(max(session.start, time.addingTimeInterval(-seconds))), "date<": F1Date.encode(min(end, time))]
        if let driver { query["driver_number"] = String(driver) }
        return try await openF1(endpoint, query: query, ttl: 86_400)
    }

    /// Every car's position between two moments, in seconds since 1970. A minute is about 700 KB, 60 KB on the wire.
    func locations(_ session: F1Session, from: Double, to: Double, driver: Int?) async throws -> [Int: [F1CarPositions.Sample]] {
        guard let key = session.openF1Key, let end = session.end, end <= Date() else { throw F1ProviderError.unavailable }
        var query = ["session_key": String(key), "date>": F1Date.encode(Date(timeIntervalSince1970: from)), "date<": F1Date.encode(Date(timeIntervalSince1970: to))]
        if let driver { query["driver_number"] = String(driver) }
        do {
            return try F1CarPositions.read(await http.get(openF1URL("location", query: query), ttl: 30 * 86_400).data)
        } catch F1ProviderError.missing {
            // The service answers "not found" for a time without cars.
            return [:]
        }
    }

    func forecast(_ circuit: F1Circuit, at date: Date) async throws -> F1JSON {
        guard let latitude = circuit.latitude, let longitude = circuit.longitude,
              date >= Date().addingTimeInterval(-3600), date <= Date().addingTimeInterval(15 * 86_400) else { throw F1ProviderError.unavailable }
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(latitude)), URLQueryItem(name: "longitude", value: String(longitude)),
            URLQueryItem(name: "hourly", value: "temperature_2m,precipitation_probability,wind_speed_10m"),
            URLQueryItem(name: "timezone", value: "UTC"), URLQueryItem(name: "forecast_days", value: "16")
        ]
        let payload = try await http.get(components.url!, ttl: 1800, maxBytes: 200_000)
        let hourly = try JSONDecoder().decode(F1JSON.self, from: payload.data)["hourly"]
        let times = hourly["time"].list
        let target = times.enumerated().compactMap { index, value -> (Int, TimeInterval)? in
            guard let text = value.text, let time = F1Date.parse(text + ":00Z") else { return nil }
            return (index, abs(time.timeIntervalSince(date)))
        }.min { $0.1 < $1.1 }
        guard let index = target?.0 else { throw F1ProviderError.malformed }
        var fields: [String: F1JSON] = [:]
        for key in ["time", "temperature_2m", "precipitation_probability", "wind_speed_10m"] {
            let values = hourly[key].list
            if values.indices.contains(index) { fields[key] = values[index] }
        }
        return .object(fields)
    }

    func news(feed: String, force: Bool = false) async throws -> [F1News] {
        let raw = feed.isEmpty ? "https://www.motorsport.com/rss/f1/news/" : feed
        guard let url = F1HTTP.validURL(raw) else { throw F1ProviderError.denied }
        let payload = try await http.get(url, ttl: 600, force: force, maxBytes: 2 * 1024 * 1024)
        return try F1RSSParser.decode(payload.data, source: url.host ?? "")
    }

    func liveCapabilities(gateway: String) async throws -> F1JSON {
        guard let base = F1HTTP.validURL(gateway.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw F1ProviderError.unavailable }
        let url = base.appendingPathComponent("v1/f1/capabilities")
        let payload = try await http.get(url, ttl: 60, maxBytes: 250_000, cache: false)
        return try JSONDecoder().decode(F1JSON.self, from: payload.data)
    }

    func gatewayFeed(gateway: String, session: F1Session, after: Int = 0) async throws -> F1Feed {
        guard let base = F1HTTP.validURL(gateway.trimmingCharacters(in: .whitespacesAndNewlines)), let key = session.openF1Key else { throw F1ProviderError.unavailable }
        var components = URLComponents(url: base.appendingPathComponent("v1/f1/sessions/\(key)/events"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "after", value: String(after)), URLQueryItem(name: "limit", value: "5000")]
        let response = try await http.get(components.url!, ttl: 0, force: true, maxBytes: 8 * 1024 * 1024, cache: false)
        let value = try JSONDecoder().decode(F1JSON.self, from: response.data)
        guard value["schemaVersion"].int == 1, value["sessionKey"].int == key, let mode = value["mode"].text.flatMap(F1FeedMode.init(rawValue:)),
              let start = F1Date.parse(value["start"].text) else { throw F1ProviderError.malformed }
        let events = value["events"].list.compactMap { event -> F1FeedEvent? in
            guard let id = event["eventId"].text, id.count <= 200, let time = F1Date.parse(event["eventTime"].text),
                  let type = event["type"].text, let sequence = event["sequence"].int else { return nil }
            return F1FeedEvent(id: id, sequence: sequence, revision: event["revision"].int ?? 1, time: time, type: type, payload: event["payload"])
        }
        let drivers = value["drivers"].list.compactMap(F1LiveDriver.init)
        return F1Feed(sessionKey: key, mode: mode, start: start, end: F1Date.parse(value["end"].text), drivers: drivers, events: events, fetchedAt: F1Date.parse(value["fetchedAt"].text) ?? response.fetchedAt, missing: value["missing"].list.compactMap(\.text))
    }

    func radioData(_ raw: String) async throws -> Data {
        guard let url = F1HTTP.validURL(raw), url.host?.lowercased() == "livetiming.formula1.com" else { throw F1ProviderError.denied }
        return try await http.get(url, ttl: 3600, maxBytes: 4 * 1024 * 1024, cache: false).data
    }

    func clearCache() async { await http.clear() }
}

private final class F1RSSParser: NSObject, XMLParserDelegate {
    private var rows: [F1News] = []
    private var inside = false
    private var field = ""
    private var values: [String: String] = [:]
    private let source: String
    init(source: String) { self.source = source }

    static func decode(_ data: Data, source: String) throws -> [F1News] {
        let delegate = F1RSSParser(source: source)
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse() else { throw F1ProviderError.malformed }
        return f1Unique(delegate.rows).prefix(100).sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName == "item" || elementName == "entry" { inside = true; values = [:] }
        guard inside else { return }
        field = elementName
        if elementName == "link", let href = attributeDict["href"] { values["link"] = href }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inside && ["title", "link", "pubDate", "published", "updated"].contains(field), (values[field]?.count ?? 0) < 4096 { values[field, default: ""] += string }
    }
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let value = String(data: CDATABlock, encoding: .utf8) { self.parser(parser, foundCharacters: value) }
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "item" || elementName == "entry" {
            inside = false
            if let text = values["title"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty, let link = values["link"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               let url = F1HTTP.validURL(link), rows.count < 120 {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
                let date = F1Date.parse(values["published"] ?? values["updated"]) ?? values["pubDate"].flatMap { formatter.date(from: $0) }
                rows.append(F1News(title: text, url: url, source: source, date: date))
            }
        }
        field = ""
    }
}
