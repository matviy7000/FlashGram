import GGCore
import Foundation
import SwiftUI
import AVFoundation
import GGFormula1Core

struct F1GraphPoint: Equatable, Sendable { let x: Double, y: Double }
struct F1GraphSeries { let name: String; let color: Color; let values: [F1GraphPoint] }

struct F1LineGraph: View {
    let series: [F1GraphSeries]
    let colors: F1Colors
    var inverted = false
    @State private var cursor: CGFloat?
    private var points: [F1GraphPoint] { series.flatMap(\.values).filter { $0.x.isFinite && $0.y.isFinite } }

    var body: some View {
        if points.isEmpty {
            F1Empty(text: GGStrings.Formula1.unavailable, colors: colors)
        } else {
            let x0 = points.map(\.x).min() ?? 0
            let x1 = max(x0+1, points.map(\.x).max() ?? 1)
            let y0 = points.map(\.y).min() ?? 0
            let y1 = max(y0+0.01, points.map(\.y).max() ?? 1)
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text(String(format: "%.1f", inverted ? y0 : y1)).font(.caption.monospacedDigit())
                    Spacer()
                    ForEach(Array(series.enumerated()), id: \.offset) { _, line in
                        Label(line.name, systemImage: "circle.fill").font(.caption).foregroundColor(line.color)
                    }
                }
                GeometryReader { geometry in
                    Canvas { context, size in
                        for i in 0...4 {
                            var grid = Path()
                            let y = size.height * CGFloat(i) / 4
                            grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: size.width, y: y))
                            context.stroke(grid, with: .color(colors.subtle), lineWidth: 1)
                        }
                        for line in series {
                            var path = Path()
                            var previous: Double?
                            for point in line.values where point.x.isFinite && point.y.isFinite {
                                let x = size.width * CGFloat((point.x-x0)/(x1-x0))
                                let fraction = CGFloat((point.y-y0)/(y1-y0))
                                let y = size.height * (inverted ? fraction : 1-fraction)
                                if previous == nil { path.move(to: CGPoint(x: x, y: y)) }
                                else { path.addLine(to: CGPoint(x: x, y: y)) }
                                previous = point.x
                            }
                            context.stroke(path, with: .color(line.color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        }
                        if let cursor {
                            let x = min(size.width, max(0, cursor))
                            var line = Path(); line.move(to: CGPoint(x: x,y: 0)); line.addLine(to: CGPoint(x: x,y: size.height))
                            context.stroke(line, with: .color(colors.primary.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [4,4]))
                        }
                    }.gesture(DragGesture(minimumDistance: 0).onChanged { cursor = $0.location.x })
                    if let cursor {
                        let value = x0 + (x1-x0) * Double(min(1,max(0,cursor/max(1,geometry.size.width))))
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(series.enumerated()), id: \.offset) { _, line in
                                if let point = line.values.min(by: { abs($0.x-value) < abs($1.x-value) }) {
                                    Text(line.name + " · " + String(format: "%.2f", point.y)).font(.caption.monospacedDigit())
                                }
                            }
                        }.padding(8).background(RoundedRectangle(cornerRadius: 8).fill(colors.panel)).allowsHitTesting(false)
                    }
                }.frame(height: 170)
                HStack {
                    Text(String(format: "%.1f", inverted ? y1 : y0))
                    Spacer()
                    Text(String(format: "%.0f – %.0f", x0, x1))
                }.font(.caption.monospacedDigit()).foregroundColor(colors.secondary)
            }.accessibilityElement(children: .contain)
        }
    }
}

private actor F1PlaybackEngine {
    private var timeline = F1Timeline(start: .distantPast)
    func reset(_ feed: F1Feed) { timeline = F1Timeline(start: feed.start, events: feed.events) }
    func merge(_ events: [F1FeedEvent]) { timeline.merge(events) }
    func snapshot(_ date: Date) -> F1TimingSnapshot { timeline.snapshot(at: date) }
    func series(type: String, numbers: [Int], through: Date) -> [Int: [F1GraphPoint]] {
        let endpoint = type == "lap" ? "laps" : type == "gap" ? "intervals" : type == "speed" ? "car_data" : "position"
        var output: [Int: [F1GraphPoint]] = [:]
        for event in timeline.events {
            if event.time > through { break }
            let p = event.payload
            guard event.type == endpoint, let number = p["driver_number"].int, numbers.contains(number) else { continue }
            let value: Double?
            let x: Double
            switch type {
            case "lap":
                value = p["is_pit_out_lap"].bool == true ? nil : p["lap_duration"].double
                x = p["lap_number"].double ?? 0
            case "gap":
                value = p["gap_to_leader"].double
                x = event.time.timeIntervalSince1970
            case "speed":
                value = p["speed"].double
                x = event.time.timeIntervalSince1970
            default:
                value = p["position"].double
                x = event.time.timeIntervalSince1970
            }
            if let value, value.isFinite { output[number, default: []].append(F1GraphPoint(x: x, y: value)) }
        }
        for number in Array(output.keys) {
            let values = output[number] ?? []
            if values.count > 1000 {
                let step = max(1, values.count / 500)
                var sampled: [F1GraphPoint] = []
                for offset in stride(from: 0, to: values.count, by: step) {
                    let slice = values[offset..<min(values.count, offset+step)]
                    if let minimum = slice.min(by: { $0.y < $1.y }), let maximum = slice.max(by: { $0.y < $1.y }) {
                        sampled += [minimum, maximum].sorted { $0.x < $1.x }
                    }
                }
                output[number] = sampled
            }
        }
        if type != "lap", let first = output.values.flatMap({ $0 }).map(\.x).min() {
            for number in Array(output.keys) { output[number] = output[number]?.map { F1GraphPoint(x: $0.x-first, y: $0.y) } }
        }
        return output
    }
}

@MainActor
final class F1LiveModel: ObservableObject {
    let session: F1Session
    let repository: F1Repository
    private let engine = F1PlaybackEngine()
    @Published var snapshot: F1TimingSnapshot?
    @Published var drivers: [F1LiveDriver] = []
    @Published var mode: F1FeedMode?
    @Published var loading = true
    @Published var failed = false
    @Published var stale = false
    @Published var missing: [String] = []
    @Published var playing = true
    @Published var rate = 1.0
    @Published var position = 0.0
    @Published var duration = 0.0
    @Published var delay: Int
    @Published var updated: Date?
    @Published var selectedA: Int?
    @Published var selectedB: Int?
    @Published var graphValues: [Int: [F1GraphPoint]] = [:]
    @Published var locationSamples: [F1JSON] = []
    @Published var audioError = false
    @Published var radioPlaying: String?
    private var audio: AVAudioPlayer?
    private var startDate: Date
    private var latestDate: Date
    private var liveCursor = 0
    private var followLive = true
    private var lastPoll = Date.distantPast
    private var lastTick = ProcessInfo.processInfo.systemUptime
    private var attempt = 0
    private var lastGraphUpdate = Date.distantPast

    init(session: F1Session, repository: F1Repository, delay: Int) {
        self.session = session; self.repository = repository; self.delay = delay
        startDate = session.start; latestDate = session.start
    }

    var displayDate: Date { startDate.addingTimeInterval(position) }
    var sortedDrivers: [F1LiveDriver] {
        drivers.sorted {
            let lhs = snapshot?.drivers[$0.number]?.position ?? Int.max
            let rhs = snapshot?.drivers[$1.number]?.position ?? Int.max
            return lhs == rhs ? $0.number < $1.number : lhs < rhs
        }
    }

    func load(gateway: String, forceGateway: Bool = false) async {
        loading = true; failed = false; stale = false; snapshot = nil; mode = nil
        liveCursor = 0; position = 0; duration = 0; followLive = true
        do {
            let feed: F1Feed
            if !forceGateway, let end = session.end, end <= Date() {
                feed = try await repository.archive(session)
            } else {
                feed = try await repository.gatewayFeed(gateway: gateway, session: session)
            }
            guard !Task.isCancelled else { return }
            await engine.reset(feed)
            mode = feed.mode; drivers = feed.drivers; missing = feed.missing
            updated = feed.fetchedAt; startDate = feed.start; latestDate = max(feed.start, feed.events.map(\.time).max() ?? feed.start)
            duration = max(0, latestDate.timeIntervalSince(startDate))
            liveCursor = feed.events.compactMap(\.sequence).max() ?? 0
            selectedA = drivers.first?.number; selectedB = drivers.dropFirst().first?.number
            if feed.mode == .live { position = max(0, F1Timeline.displayTime(now: Date(), delay: delay, latest: latestDate).timeIntervalSince(startDate)) }
            else { position = max(0, feed.earliest.timeIntervalSince(startDate)); followLive = false }
            snapshot = await engine.snapshot(displayDate)
            loading = false; lastTick = ProcessInfo.processInfo.systemUptime; lastPoll = Date()
        } catch {
            if !Task.isCancelled { loading = false; failed = true }
        }
    }

    func loop(gateway: String, active: @escaping @MainActor () -> Bool) async {
        while !Task.isCancelled {
            if active(), mode != nil {
                let now = Date()
                if mode == .live || mode == .replay {
                    let interval = min(30.0, 3 * pow(2, Double(attempt)))
                    if now.timeIntervalSince(lastPoll) >= interval, !gateway.isEmpty {
                        lastPoll = now
                        do {
                            let next = try await repository.gatewayFeed(gateway: gateway, session: session, after: liveCursor)
                            guard !Task.isCancelled else { return }
                            // A missing sequence means the server's retained log was replaced.
                            let first = next.events.compactMap(\.sequence).min()
                            if let first, first > liveCursor + 1, liveCursor != 0 {
                                await load(gateway: gateway, forceGateway: true)
                            } else {
                                await engine.merge(next.events)
                                liveCursor = max(liveCursor, next.events.compactMap(\.sequence).max() ?? 0)
                                if !next.drivers.isEmpty { drivers = next.drivers }
                                latestDate = max(latestDate, next.events.map(\.time).max() ?? latestDate)
                                duration = max(0, latestDate.timeIntervalSince(startDate))
                                updated = next.fetchedAt; missing = next.missing
                                stale = now.timeIntervalSince(next.fetchedAt) > 30 || (mode == .live && now.timeIntervalSince(latestDate) > 90)
                                attempt = 0
                            }
                        } catch {
                            stale = true; attempt = min(4, attempt+1)
                        }
                    }
                }
                if radioPlaying != nil && audio?.isPlaying != true { stopAudio() }
                let elapsed = min(2, ProcessInfo.processInfo.systemUptime - lastTick)
                if followLive && mode == .live {
                    position = max(0, F1Timeline.displayTime(now: now, delay: delay, latest: latestDate).timeIntervalSince(startDate))
                } else if playing {
                    position = min(duration, position + elapsed * rate)
                }
                snapshot = await engine.snapshot(displayDate)
            }
            lastTick = ProcessInfo.processInfo.systemUptime
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    func seek(_ value: Double) async {
        followLive = false
        position = min(duration, max(0,value))
        snapshot = await engine.snapshot(displayDate)
    }

    func goLive() { followLive = mode == .live; playing = true }

    func togglePlaying() {
        if playing { followLive = false }
        playing.toggle()
    }

    func graph(_ type: String, force: Bool = false) async {
        if !force && Date().timeIntervalSince(lastGraphUpdate) < 2 { return }
        lastGraphUpdate = Date()
        graphValues = await engine.series(type: type, numbers: [selectedA,selectedB].compactMap { $0 }, through: displayDate)
    }

    func sample() async {
        guard mode == .archive else { return }
        let now = displayDate
        let raw = try? await repository.samples(session, endpoint: "location", driver: nil, time: now)
        locationSamples = raw ?? []
        let telemetry = try? await repository.samples(session, endpoint: "car_data", driver: selectedA, time: now)
        var events: [F1FeedEvent] = []
        for (type, records) in [("location", raw ?? []), ("car_data", telemetry ?? [])] {
            for (index, record) in records.enumerated() {
                if let time = F1Date.parse(record["date"].text) {
                    events.append(F1FeedEvent(id: "sample:\(type):\(record["driver_number"].text ?? "0"):\(F1Date.encode(time)):\(index)", time: time, type: type, payload: record))
                }
            }
        }
        await engine.merge(events)
        snapshot = await engine.snapshot(now)
    }

    func playRadio(_ event: F1FeedEvent) async {
        if radioPlaying == event.id { stopAudio(); return }
        stopAudio(); audioError = false
        guard let raw = event.payload["recording_url"].text else { audioError = true; return }
        do {
            let bytes = try await repository.radioData(raw)
            guard !Task.isCancelled else { return }
            let player = try AVAudioPlayer(data: bytes)
            self.audio = player
            if player.play() { radioPlaying = event.id }
            else { audioError = true }
        } catch { audioError = true }
    }

    func stopAudio() { audio?.stop(); audio = nil; radioPlaying = nil }
}

/// A breathing dot: the session is on now.
struct F1LiveDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false
    var body: some View {
        Circle().frame(width: 7, height: 7).opacity(dim ? 0.25 : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: dim)
            .onAppear { dim = !reduceMotion }.accessibilityHidden(true)
    }
}

struct F1LiveScreen: View {
    @ObservedObject var model: F1CenterModel
    let event: F1Event
    let session: F1Session
    @StateObject private var live: F1LiveModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var section = 0
    @State private var graph = "lap"
    @State private var share: F1ShareImage?
    @State private var forceGateway = false
    @State private var reload = 0
    @State private var lastSystemUpdate = Date.distantPast
    @State private var lastAlertID: String?
    @State private var alertText: String?

    init(model: F1CenterModel, event: F1Event, session: F1Session, initialSection: Int = 0) {
        self.model = model; self.event = event; self.session = session
        self._section = State(initialValue: initialSection)
        self._live = StateObject(wrappedValue: F1LiveModel(session: session, repository: model.repository, delay: model.preferences.tvDelay))
    }

    private var colors: F1Colors { model.colors }
    private var allowed: Bool {
        model.preferences.permits(session: session, now: Date(), live: live.mode == .live || (session.end ?? .distantFuture) > Date())
    }

    private var summary: some View {
        F1Card(colors: colors) {
            HStack {
                Text(event.name).font(.headline)
                Spacer()
                HStack(spacing: 6) {
                    if live.mode == .live { F1LiveDot() }
                    Text(status).font(.caption.weight(.heavy))
                }
                .foregroundColor(live.mode == .live ? .white : colors.accent)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(Capsule().fill(live.mode == .live ? Color.racing(0xe0201b) : colors.subtle))
            }
            Text(session.title).f1Display(24)
            if allowed, let snapshot = live.snapshot { lap(snapshot) }
            if let updated = live.updated {
                Text(GGStrings.Formula1.updated + " · " + model.date(updated)).font(.caption2).foregroundColor(colors.secondary)
            }
            if live.loading { ProgressView().frame(maxWidth: .infinity) }
            if live.mode == .archive && !model.preferences.gateway.isEmpty { replayAction }
            if live.failed {
                Text(GGStrings.Formula1.gatewayInfo).font(.caption).foregroundColor(colors.secondary)
                F1Action(title: GGStrings.Formula1.retry, symbol: "arrow.clockwise", colors: colors) { reload += 1 }
                if !model.preferences.gateway.isEmpty { replayAction }
            }
        }
    }

    private var replayAction: some View {
        F1Action(title: GGStrings.Formula1.testReplay, symbol: "play.circle", colors: colors) { forceGateway = true; reload += 1 }
    }

    private func lap(_ snapshot: F1TimingSnapshot) -> some View {
        let laps = snapshot.leaderLap.map(String.init) ?? "—"
        return HStack {
            Label(snapshot.trackFlag ?? GGStrings.Formula1.pending, systemImage: "flag.fill").font(.caption)
            Spacer()
            Text(GGStrings.Formula1.laps + " " + laps).font(.headline.monospacedDigit())
        }
    }

    private static var sectionTitles: [String] { [
        GGStrings.Formula1.live, GGStrings.Formula1.battle, GGStrings.Formula1.map, GGStrings.Formula1.control,
        GGStrings.Formula1.tyres, GGStrings.Formula1.weather, GGStrings.Formula1.radio, GGStrings.Formula1.standings
    ] }

    private var sections: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(0 ..< Self.sectionTitles.count, id: \.self) { index in
                        Button {
                            withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86)) { section = index; proxy.scrollTo(index, anchor: .center) }
                        } label: {
                            Text(Self.sectionTitles[index]).font(.subheadline.weight(.semibold)).padding(.horizontal, 15).padding(.vertical, 10)
                                .background(Capsule().fill(section == index ? colors.accent : colors.panel))
                                .foregroundColor(section == index ? (colors.dark ? Color.black : Color.white) : colors.primary)
                        }.buttonStyle(F1PressStyle()).id(index)
                    }
                }
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    summary
                    if allowed, let alertText {
                        F1Card(colors: colors) { Label(alertText, systemImage: "flag.fill").font(.subheadline.weight(.semibold)) }
                    }
                    if !allowed {
                        F1Card(colors: colors) {
                            Text(GGStrings.Formula1.hidden).font(.headline)
                            F1Action(title: GGStrings.Formula1.reveal, symbol: "eye", colors: colors) { model.reveal(session) }
                        }
                    } else if live.mode != nil {
                        controls
                        sections
                        switch section {
                        case 0: tower
                        case 1: compare
                        case 2: track
                        case 3: messages
                        case 4: strategy
                        case 5: weather
                        case 6: radio
                        default: championship
                        }
                        if !live.missing.isEmpty { Text(GGStrings.Formula1.partial + " · " + live.missing.joined(separator: ", ")).font(.caption).foregroundColor(colors.secondary) }
                        F1Action(title: GGStrings.Formula1.share, symbol: "square.and.arrow.up", colors: colors) {
                            let rows = live.sortedDrivers.prefix(8).map { driver in
                                let value = live.snapshot?.drivers[driver.number]
                                return "\(value?.position.map(String.init) ?? "—")   \(driver.name)   \(f1LapTime(value?.bestLap))"
                            }
                            share = F1ShareImage(title: event.name, subtitle: session.title + " · " + model.date(live.displayDate), lines: Array(rows), source: GGStrings.Formula1.timingSource, colors: colors)
                            model.edit({ $0.sharedCount += 1 }, publish: false)
                        }
                        Text(GGStrings.Formula1.timingSource).font(.caption).foregroundColor(colors.secondary)
                    }
                }.padding(16).frame(maxWidth: 1000).frame(maxWidth: .infinity)
            }
        }
        .task(id: reload) {
            guard allowed else { return }
            await live.load(gateway: model.preferences.gateway, forceGateway: forceGateway)
            if live.mode == .archive { model.edit({ $0.replayCount += 1 }, publish: false) }
            await live.loop(gateway: model.preferences.gateway, active: { scenePhase == .active })
        }
        .onChange(of: allowed) { permitted in if permitted { reload += 1 } else { live.stopAudio(); live.playing = false } }
        .onChange(of: live.snapshot?.time) { _ in
            if section == 1 { Task { await live.graph(graph) } }
            if let event = live.snapshot?.raceControl.last, event.id != lastAlertID {
                let previous = lastAlertID
                lastAlertID = event.id
                if previous != nil, allowed, live.mode == .live, model.preferences.liveAlerts,
                   let text = event.payload["message"].text {
                    alertText = text
                    Task {
                        try? await Task.sleep(nanoseconds: 5_000_000_000)
                        if lastAlertID == event.id { alertText = nil }
                    }
                }
            }
            if allowed, live.mode == .live, Date().timeIntervalSince(lastSystemUpdate) >= 30 {
                lastSystemUpdate = Date()
                let rows = live.sortedDrivers.prefix(5).map { driver in
                    F1WidgetRow(title: driver.name, detail: live.snapshot?.drivers[driver.number]?.position.map(String.init) ?? "—", accentRGB: driver.color.flatMap { UInt32($0, radix: 16) }, shortTitle: driver.code)
                }
                model.publishWidget(force: true, timing: Array(rows), timingSession: session, timingEvent: event)
                Task { await F1Activities.update(session: session, status: status, detail: rows.first.map { $0.detail + " " + $0.title } ?? GGStrings.Formula1.pending) }
            }
        }
        .onDisappear { live.stopAudio() }
        .onChange(of: scenePhase) { phase in if phase != .active { live.stopAudio() } }
        .sheet(item: $share) { F1ShareSheet(image: $0.image) }
    }

    private var status: String {
        if live.stale { return GGStrings.Formula1.stale }
        if live.mode == .archive { return GGStrings.Formula1.archive }
        if live.mode == .replay { return GGStrings.Formula1.testReplay }
        if live.mode == .live {
            switch live.snapshot?.phase {
            case .running: return GGStrings.Formula1.running
            case .suspended: return GGStrings.Formula1.suspended
            case .finishing, .provisional: return GGStrings.Formula1.provisional
            case .final: return GGStrings.Formula1.finished
            default: return GGStrings.Formula1.pending
            }
        }
        return live.loading ? GGStrings.Formula1.connecting : GGStrings.Formula1.noLive
    }

    private var controls: some View {
        F1Card(colors: colors) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text(model.date(live.displayDate, session: session)).font(.subheadline.monospacedDigit())
                    Spacer()
                    Text(String(format: "%.1f×", live.rate)).font(.caption.monospacedDigit()).foregroundColor(colors.accent)
                }
                Slider(value: Binding(get: { live.position }, set: { value in Task { await live.seek(value) } }), in: 0...max(1, live.duration))
                HStack {
                    F1Action(title: live.playing ? GGStrings.Formula1.pause : GGStrings.Formula1.play, symbol: live.playing ? "pause.fill" : "play.fill", colors: colors) { live.togglePlaying() }
                    Menu {
                        ForEach([0.5,1,2,4], id: \.self) { value in Button(String(format: "%.1f×", value)) { live.rate = value } }
                    } label: {
                        Text(String(format: "%.1f×", live.rate)).font(.headline).padding(12).background(RoundedRectangle(cornerRadius: 12).fill(colors.subtle))
                    }
                    if live.mode == .live { F1Action(title: GGStrings.Formula1.liveEdge, symbol: "forward.end", colors: colors) { live.goLive() } }
                }
                if live.mode == .live {
                    Text(GGStrings.Formula1.delay + " \(live.delay) s").font(.caption)
                    Slider(value: Binding(get: { Double(live.delay) }, set: { value in
                        live.delay = Int(value); model.edit { $0.preferences.tvDelay = Int(value) }
                    }), in: 0...120, step: 1)
                }
            }
        }
    }

    private var tower: some View {
        F1Card(colors: colors) {
            VStack(spacing: 0) {
                HStack {
                    Text("P").frame(width: 29)
                    Text(GGStrings.Formula1.drivers)
                    Spacer()
                    Text(GGStrings.Formula1.gap).frame(width: 62)
                    Text(GGStrings.Formula1.bestLap).frame(width: 72)
                    Text(GGStrings.Formula1.tyres).frame(width: 42)
                }.font(.caption2.weight(.semibold)).foregroundColor(colors.secondary).padding(.bottom, 10)
                ForEach(live.sortedDrivers) { driver in
                    let value = live.snapshot?.drivers[driver.number]
                    Button {
                        live.selectedA = driver.number
                        if live.selectedB == driver.number { live.selectedB = live.drivers.first { $0.number != driver.number }?.number }
                        section = 1
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(value?.position.map(String.init) ?? "—").font(.headline.monospacedDigit()).frame(width: 29)
                                RoundedRectangle(cornerRadius: 2).fill(colors.racingColor(driver.color)).frame(width: 4,height: 32)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(model.preferences.compactTower ? driver.code : driver.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    if !model.preferences.compactTower { Text(driver.team ?? "").font(.caption2).foregroundColor(colors.secondary).lineLimit(1) }
                                }
                                Spacer(minLength: 1)
                                Text(value?.gap.display ?? "—").font(.caption.monospacedDigit()).frame(width: 62,alignment: .trailing).lineLimit(1).minimumScaleFactor(0.7)
                                Text(f1LapTime(value?.bestLap)).font(.caption.monospacedDigit()).frame(width: 72,alignment: .trailing)
                                tyre(value).frame(width: 42)
                            }
                            if !model.preferences.compactTower {
                                let lapLabel = GGStrings.Formula1.lastLap + " " + f1LapTime(value?.lastLap)
                                let intervalLabel = GGStrings.Formula1.interval + " " + (value?.interval.display ?? "—")
                                Text(lapLabel + "  ·  " + intervalLabel).font(.caption2.monospacedDigit()).foregroundColor(colors.secondary).padding(.leading, 35)
                            }
                        }.padding(.vertical, 8).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Divider().overlay(colors.subtle)
                }
            }
        }
    }

    private func tyre(_ timing: F1DriverTiming?) -> some View {
        let compound = timing?.compound ?? "—"
        let color: Color = compound == "SOFT" ? .red : compound == "MEDIUM" ? .yellow : compound == "HARD" ? .gray : compound == "INTERMEDIATE" ? .green : compound == "WET" ? .blue : colors.secondary
        return VStack(spacing: 2) {
            Text(String(compound.prefix(1))).font(.caption.bold()).foregroundColor(color)
            Text(timing?.tyreAge.map(String.init) ?? "—").font(.caption2.monospacedDigit())
        }.accessibilityLabel(Text(compound + " " + (timing?.tyreAge.map(String.init) ?? "")))
    }

    private var compare: some View {
        F1Card(colors: colors) {
            VStack(alignment: .leading, spacing: 10) {
                Picker(GGStrings.Formula1.drivers, selection: $live.selectedA) {
                    Text(GGStrings.Formula1.choose).tag(Int?.none)
                    ForEach(live.drivers) { driver in Text(driver.name).tag(Optional(driver.number)) }
                }
                Picker(GGStrings.Formula1.compare, selection: $live.selectedB) {
                    Text(GGStrings.Formula1.choose).tag(Int?.none)
                    ForEach(live.drivers.filter { $0.number != live.selectedA }) { driver in Text(driver.name).tag(Optional(driver.number)) }
                }
                HStack(alignment: .top) {
                    comparisonColumn(live.selectedA)
                    comparisonColumn(live.selectedB)
                }
                Picker(GGStrings.Formula1.analysis, selection: $graph) {
                    Text(GGStrings.Formula1.lapTimes).tag("lap"); Text(GGStrings.Formula1.trace).tag("position"); Text(GGStrings.Formula1.gap).tag("gap"); Text(GGStrings.Formula1.telemetry).tag("speed")
                }.pickerStyle(.segmented)
                let series = [live.selectedA, live.selectedB].compactMap { number -> F1GraphSeries? in
                    guard let number, let driver = live.drivers.first(where: { $0.number == number }) else { return nil }
                    return F1GraphSeries(name: driver.code, color: number == live.selectedA ? colors.accent : .cyan, values: live.graphValues[number] ?? [])
                }
                F1LineGraph(series: series, colors: colors, inverted: graph == "position")
                if graph == "speed" {
                    F1Action(title: GGStrings.Formula1.sample, symbol: "waveform", colors: colors) { Task { await live.sample(); await live.graph(graph, force: true) } }
                }
            }
        }
        .task(id: "\(live.selectedA ?? 0):\(live.selectedB ?? 0):\(graph)") {
            await live.graph(graph, force: true)
            if let a = live.selectedA, let b = live.selectedB, a != b, live.snapshot?.drivers[a] != nil, live.snapshot?.drivers[b] != nil {
                model.edit({ $0.comparedPairs.insert("\(session.id):\(min(a,b)):\(max(a,b))") }, publish: false)
            }
        }
    }

    private func comparisonColumn(_ number: Int?) -> some View {
        let driver = live.drivers.first { $0.number == number }
        let value = number.flatMap { live.snapshot?.drivers[$0] }
        return VStack(alignment: .leading, spacing: 8) {
            Text(driver?.code ?? "—").font(.title2.bold()).foregroundColor(colors.racingColor(driver?.color))
            Text(GGStrings.Formula1.position + " " + (value?.position.map(String.init) ?? "—"))
            Text(GGStrings.Formula1.lastLap + " " + f1LapTime(value?.lastLap))
            Text(GGStrings.Formula1.bestLap + " " + f1LapTime(value?.bestLap))
            Text(GGStrings.Formula1.gap + " " + (value?.gap.display ?? "—"))
            Text(GGStrings.Formula1.sectors)
            Text((value?.sectors ?? []).map { $0.map { String(format:"%.3f", $0) } ?? "—" }.joined(separator: " / ")).font(.caption.monospacedDigit())
            Text(GGStrings.Formula1.speed + " " + model.speed(value?.speed))
            tyre(value)
        }.font(.caption).frame(maxWidth: .infinity, alignment: .leading).padding(10).background(RoundedRectangle(cornerRadius: 12).fill(colors.subtle))
    }

    private var track: some View {
        F1Card(colors: colors) {
            VStack(alignment: .leading, spacing: 12) {
                Text(GGStrings.Formula1.approximate).font(.headline)
                if let snapshot = live.snapshot {
                    F1TrackGraph(points: snapshot.drivers, samples: live.locationSamples.filter { (F1Date.parse($0["date"].text) ?? .distantFuture) <= live.displayDate }, colors: colors)
                }
                F1Action(title: GGStrings.Formula1.sample, symbol: "location", colors: colors) { Task { await live.sample() } }
                F1Action(title: GGStrings.Formula1.map, symbol: "map", colors: colors) { model.push(.circuit(event.circuit.id)) }
            }
        }
    }

    private var messages: some View {
        F1Card(colors: colors) {
            let events = live.snapshot?.raceControl ?? []
            if events.isEmpty { F1Empty(text: GGStrings.Formula1.unavailable, colors: colors) }
            ForEach(events.reversed()) { message in
                F1Row(title: message.payload["message"].text ?? message.payload["category"].text ?? "—", subtitle: model.date(message.time, session: session), detail: message.payload["flag"].text, chevron: false, colors: colors)
                Divider()
            }
        }
    }

    private var strategy: some View {
        F1Card(colors: colors) {
            Text(GGStrings.Formula1.tyres).font(.headline)
            ForEach(live.sortedDrivers) { driver in
                let timing = live.snapshot?.drivers[driver.number]
                HStack {
                    Text(driver.code).font(.headline.monospacedDigit()).frame(width: 54)
                    tyre(timing)
                    Text(timing?.compound ?? "—").font(.caption)
                    Spacer()
                    Text(GGStrings.Formula1.pits + " " + String(timing?.pitCount ?? 0)).font(.caption.monospacedDigit())
                }
            }
            Text(GGStrings.Formula1.pits).font(.headline).padding(.top, 12)
            ForEach((live.snapshot?.pits ?? []).reversed()) { pit in
                F1Row(title: "#" + (pit.payload["driver_number"].text ?? "—"), subtitle: GGStrings.Formula1.laps + " " + (pit.payload["lap_number"].text ?? "—"), detail: pit.payload["stop_duration"].display ?? pit.payload["pit_duration"].display, chevron: false, colors: colors)
            }
            let pitDurations = (live.snapshot?.pits ?? []).compactMap { $0.payload["lane_duration"].double ?? $0.payload["pit_duration"].double }.filter { $0 > 0 }.sorted()
            if !pitDurations.isEmpty {
                Text(GGStrings.Formula1.pitEstimate + " " + String(format:"%.1f s", pitDurations[pitDurations.count/2])).font(.caption).foregroundColor(colors.secondary)
            }
        }
    }

    private var weather: some View {
        F1Card(colors: colors) {
            let weather = live.snapshot?.weather ?? .null
            HStack {
                VStack(alignment: .leading) {
                    Text(GGStrings.Formula1.airTemp).font(.caption)
                    Text(model.temperature(weather["air_temperature"].double)).font(.largeTitle.bold())
                }; Spacer()
                VStack(alignment: .trailing) {
                    Text(GGStrings.Formula1.trackTemp).font(.caption)
                    Text(model.temperature(weather["track_temperature"].double)).font(.largeTitle.bold())
                }
            }
            F1Row(title: GGStrings.Formula1.humidity, detail: weather["humidity"].text.map { $0+"%" }, chevron: false, colors: colors)
            F1Row(title: GGStrings.Formula1.wind, detail: model.speed(weather["wind_speed"].double.map { $0 * 3.6 }), chevron: false, colors: colors)
            F1Row(title: GGStrings.Formula1.rain, detail: weather["rainfall"].display, chevron: false, colors: colors)
        }
    }

    private var radio: some View {
        F1Card(colors: colors) {
            if live.audioError { Text(GGStrings.Formula1.unavailable).font(.caption).foregroundColor(colors.secondary) }
            let items = live.snapshot?.radio ?? []
            if items.isEmpty { F1Empty(text: GGStrings.Formula1.unavailable, colors: colors) }
            ForEach(items.reversed()) { item in
                Button { Task { await live.playRadio(item) } } label: {
                    F1Row(title: live.drivers.first(where: { $0.number == item.payload["driver_number"].int })?.name ?? "#"+(item.payload["driver_number"].text ?? ""), subtitle: model.date(item.time, session: session), symbol: live.radioPlaying == item.id ? "stop.circle.fill" : "play.circle.fill", colors: colors)
                }.buttonStyle(.plain)
            }
            Text(GGStrings.Formula1.radioInfo).font(.caption).foregroundColor(colors.secondary)
        }
    }

    private var championship: some View {
        F1Card(colors: colors) {
            let rows = live.sortedDrivers.filter { live.snapshot?.drivers[$0.number]?.points != nil }.sorted { (live.snapshot?.drivers[$0.number]?.championshipPosition ?? Int.max) < (live.snapshot?.drivers[$1.number]?.championshipPosition ?? Int.max) }
            if rows.isEmpty { F1Empty(text: GGStrings.Formula1.unavailable, colors: colors) }
            else {
                Text(GGStrings.Formula1.provisional).font(.caption).foregroundColor(colors.secondary)
                ForEach(rows) { driver in
                    F1Row(title: driver.name, detail: f1Points(live.snapshot?.drivers[driver.number]?.points), chevron: false, colors: colors)
                }
                let teams = (live.snapshot?.teamChampionship ?? [:]).values.sorted { ($0["position_current"].int ?? Int.max) < ($1["position_current"].int ?? Int.max) }
                ForEach(Array(teams.enumerated()), id: \.offset) { _, team in
                    F1Row(title: team["team_name"].text ?? "—", detail: team["points_current"].text, chevron: false, colors: colors)
                }
            }
        }
    }
}

struct F1TrackGraph: View {
    let points: [Int: F1DriverTiming]
    let samples: [F1JSON]
    let colors: F1Colors

    var body: some View {
        let coords = points.values.compactMap { value -> (Int, Double, Double)? in
            guard let x = value.x, let y = value.y else { return nil }
            return (value.id, x, y)
        }
        let traces = samples.compactMap { record -> (Double, Double)? in
            guard let x = record["x"].double, let y = record["y"].double else { return nil }
            return (x,y)
        }
        let xs = coords.map(\.1) + traces.map(\.0)
        let ys = coords.map(\.2) + traces.map(\.1)
        if let minX = xs.min(), let minY = ys.min(), !coords.isEmpty {
            let rangeX = max(1,(xs.max() ?? minX)-minX)
            let rangeY = max(1,(ys.max() ?? minY)-minY)
            Canvas { context, size in
                let scale = min((size.width-40)/rangeX, (size.height-40)/rangeY)
                let origin = CGPoint(x: (size.width-rangeX*scale)/2,y: (size.height-rangeY*scale)/2)
                func project(_ x: Double, _ y: Double) -> CGPoint {
                    CGPoint(x: origin.x+(x-minX)*scale,y: size.height-origin.y-(y-minY)*scale)
                }
                for point in traces {
                    let p = project(point.0,point.1)
                    context.fill(Path(ellipseIn: CGRect(x:p.x-1,y:p.y-1,width:2,height:2)), with:.color(colors.secondary.opacity(0.2)))
                }
                for (number,x,y) in coords {
                    let p = project(x,y)
                    context.fill(Path(ellipseIn: CGRect(x:p.x-7,y:p.y-7,width:14,height:14)), with:.color(colors.accent))
                    context.draw(Text(String(number)).font(.caption2.bold()).foregroundColor(colors.dark ? .black : .white), at:p)
                }
            }.frame(height: 260).accessibilityLabel(Text(GGStrings.Formula1.approximate))
        } else { F1Empty(text: GGStrings.Formula1.unavailable, colors: colors) }
    }
}
