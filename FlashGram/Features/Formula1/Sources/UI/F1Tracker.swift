import Foundation
import GGFormula1Core

/// The measured track lines in the app bundle.
enum F1TrackLibrary {
    private static let lines: [String: F1TrackLine] = {
        guard let url = F1CarLibrary.url(F1TrackLine.fileName), let data = try? Data(contentsOf: url) else { return [:] }
        return F1TrackLine.read(data)
    }()

    static func line(_ circuit: F1Circuit) -> F1TrackLine? {
        return F1CircuitGeometry.match(circuit).flatMap { self.lines[$0.id] }
    }
}

/// Keeps the cars' positions around the moment on screen loaded, a minute ahead of the playback.
@MainActor
final class F1Tracker: ObservableObject {
    /// A lap to draw the circuit from when it is not among the bundled ones.
    struct Lap { let number: Int, start: Date, duration: Double }

    let positions = F1CarPositions()
    @Published private(set) var line: F1TrackLine?
    /// The minute on screen is not here yet.
    @Published private(set) var isWaiting = true
    @Published private(set) var hasFailed = false
    /// The service has no positions for this time: of some sessions there are none at all.
    @Published private(set) var isEmpty = false

    private let session: F1Session, repository: F1Repository
    private var lap: Lap?
    private var minutes: Set<Int> = [], failures: [Int: Int] = [:]
    private var task: Task<Void, Never>?
    private var wanted = 0
    private var isLineChecked = false
    /// How many maps are on screen: nothing is downloaded for none.
    private var viewers = 0

    init(session: F1Session, repository: F1Repository, circuit: F1Circuit) {
        self.session = session
        self.repository = repository
        self.line = F1TrackLibrary.line(circuit)
    }

    deinit { self.task?.cancel() }

    func reset(lap: Lap?) {
        self.task?.cancel()
        self.task = nil
        self.lap = lap
        self.minutes = []
        self.failures = [:]
        self.positions.removeAll()
        self.isWaiting = true
        self.hasFailed = false
        self.isEmpty = false
    }

    func appear() { self.viewers += 1 }
    func disappear() { self.viewers = max(0, self.viewers - 1) }

    /// The live service's own records.
    func add(_ events: [F1FeedEvent]) {
        var samples: [Int: [F1CarPositions.Sample]] = [:]
        for event in events where event.type == "location" {
            let p = event.payload
            guard let number = p["driver_number"].int, let x = p["x"].double, let y = p["y"].double, x != 0 || y != 0 else { continue }
            samples[number, default: []].append(F1CarPositions.Sample(time: event.time.timeIntervalSince1970, x: x / 10, y: y / 10, z: (p["z"].double ?? 0) / 10))
        }
        guard !samples.isEmpty else { return }
        self.positions.add(samples)
        self.isWaiting = false
    }

    /// Follows a live session a few seconds behind its newest record, so that there is always a next one to go to.
    func followLive(until date: Date, uptime: Double) {
        guard let latest = self.positions.latest else { return }
        let target = min(date.timeIntervalSince1970, latest - 3.5), shown = self.positions.time(at: uptime), gap = target - shown
        if abs(gap) > 8 {
            self.positions.setClock(time: target, uptime: uptime, rate: 1)
        } else {
            self.positions.setClock(time: shown, uptime: uptime, rate: min(1.3, max(0.5, 1 + gap * 0.12)))
        }
    }

    /// The moment on screen, and how fast it goes on. Zero when paused.
    func follow(_ date: Date, uptime: Double, rate: Double) {
        let time = date.timeIntervalSince1970
        self.positions.setClock(time: time, uptime: uptime, rate: rate)
        self.wanted = Int((time / 60).rounded(.down))
        let isHere = self.minutes.contains(self.wanted)
        if self.isWaiting == isHere { self.isWaiting = !isHere }
        guard self.viewers > 0, self.task == nil else { return }
        // A minute early at normal speed, more when time runs faster; the last seconds before it too, to start from.
        let ahead = Int(((time + 25 * max(1, rate)) / 60).rounded(.down)), behind = Int(((time - 3) / 60).rounded(.down))
        let order = [self.wanted, behind] + Array(self.wanted ... max(self.wanted, ahead)) + (rate > 0 ? [self.wanted + 1] : [])
        guard let next = order.first(where: { !self.minutes.contains($0) && (self.failures[$0] ?? 0) < 4 }) else { return }
        self.task = Task { [weak self] in
            await self?.load(next)
            self?.task = nil
        }
    }

    private func load(_ minute: Int) async {
        do {
            if self.line == nil { try await self.measure() }
            let start = Double(minute * 60)
            let samples = try await self.repository.locations(self.session, from: start, to: start + 60, driver: nil)
            guard !Task.isCancelled else { return }
            if !self.isLineChecked, let line = self.line, !samples.isEmpty {
                self.isLineChecked = true
                // Another layout, or other coordinates, than the bundled line has.
                if await Self.isFar(samples, line) { try await self.measure() }
            }
            self.positions.add(samples)
            self.positions.trim(to: Double((self.wanted - 4) * 60) ... Double((self.wanted + 12) * 60))
            self.minutes = self.minutes.filter { $0 >= self.wanted - 3 && $0 <= self.wanted + 11 }
            self.minutes.insert(minute)
            self.hasFailed = false
            if minute == self.wanted || !samples.isEmpty { self.isEmpty = samples.isEmpty }
        } catch {
            guard !Task.isCancelled else { return }
            self.failures[minute, default: 0] += 1
            if minute == self.wanted { self.hasFailed = true }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }

    func retry() {
        self.failures = [:]
        self.hasFailed = false
    }

    /// Draws the circuit from one clean lap of the session.
    private func measure() async throws {
        guard let lap = self.lap else { throw F1ProviderError.unavailable }
        let start = lap.start.timeIntervalSince1970
        let samples = try await self.repository.locations(self.session, from: start - 3, to: start + lap.duration + 3, driver: lap.number)
        guard let line = await Self.outline(samples, number: lap.number, start: start, duration: lap.duration, id: "session-\(self.session.id)") else { throw F1ProviderError.malformed }
        self.isLineChecked = true
        self.line = line
    }

    private nonisolated static func outline(_ samples: [Int: [F1CarPositions.Sample]], number: Int, start: Double, duration: Double, id: String) async -> F1TrackLine? {
        let positions = F1CarPositions()
        positions.add(samples)
        var points: [F1TrackLine.Point] = []
        for step in 0 ..< Int(duration / 0.05) {
            guard let place = positions.place(of: number, at: start + Double(step) * 0.05) else { continue }
            if let last = points.last, hypot(place.x - last.x, place.y - last.y) < 9 { continue }
            points.append(F1TrackLine.Point(x: place.x, y: place.y, z: place.z))
        }
        // The end of the lap meets its beginning.
        while points.count > 20, let first = points.first, let last = points.last, hypot(first.x - last.x, first.y - last.y) < 7 { points.removeLast() }
        guard let first = points.first, let last = points.last, hypot(first.x - last.x, first.y - last.y) < 250 else { return nil }
        return F1TrackLine(id: id, points: points)
    }

    private nonisolated static func isFar(_ samples: [Int: [F1CarPositions.Sample]], _ line: F1TrackLine) async -> Bool {
        let path = line.path(step: 20)
        let distances = samples.values.flatMap { list in stride(from: 0, to: list.count, by: 25).map { list[$0] } }.map { sample in
            path.map { hypot($0.x - sample.x, $0.y - sample.y) }.min() ?? 0
        }.sorted()
        return !distances.isEmpty && distances[distances.count / 2] > 60
    }
}
