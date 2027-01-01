import GGCore
import SwiftUI
import MapKit
import UIKit
import GGFormula1Core
import GGFormula1Artwork

struct F1SeasonView: View {
    @ObservedObject var model: F1CenterModel
    @State private var section = 0
    var body: some View {
        let colors = model.colors
        F1SectionTitle(GGStrings.Formula1.season, detail: String(model.year))
        F1Card(colors: colors) {
            let events = model.season?.events ?? []
            let completed = events.filter { event in
                guard let race = event.race, !race.cancelled else { return false }
                return (race.end ?? race.start.addingTimeInterval(3 * 3600)) < Date()
            }.count
            let progress = Double(completed) / Double(max(1, events.count))
            HStack(alignment: .bottom) {
                Text("\(completed) / \(events.count)").font(.system(size: 39, weight: .black, design: .monospaced))
                Spacer()
                Text("\(Int(progress * 100))%").font(.title.bold()).foregroundColor(colors.accent)
            }
            Text(GGStrings.Formula1.finished).font(.caption.weight(.semibold)).foregroundColor(colors.secondary)
            F1Meter(share: progress, tint: colors.accent, track: colors.subtle).frame(height: 5)
            HStack {
                metric(GGStrings.Formula1.drivers, String(model.season?.drivers.count ?? 0))
                metric(GGStrings.Formula1.teams, String(model.season?.teams.count ?? 0))
            }
        }
        if let season = model.season, model.preferences.permitsSeason(season, now: Date()), let leader = season.driverStandings.first {
            F1StandingHero(entry: leader, colors: colors, year: season.year, openLabel: GGStrings.Formula1.recap) { model.push(.recap) }.frame(height: 248).f1Card()
        }
        HStack(spacing: 10) {
            F1Tile(GGStrings.Formula1.standings, "trophy", colors) { model.push(.standings) }
            F1Tile(GGStrings.Formula1.simulator, "chart.line.uptrend.xyaxis", colors) { model.push(.simulator) }
            F1Tile(GGStrings.Formula1.recap, "chart.bar", colors) { model.push(.recap) }
        }.f1Reveal()
        Picker(GGStrings.Formula1.season, selection: $section) {
            Text(GGStrings.Formula1.calendar).tag(0)
            Text(GGStrings.Formula1.drivers).tag(1)
            Text(GGStrings.Formula1.teams).tag(2)
        }.pickerStyle(.segmented)
        if section == 0 {
            F1CalendarView(model: model)
        } else {
            F1StandingsView(model: model, initialSelection: section - 1, showsPicker: false).id(section)
        }
    }
    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading) { Text(value).font(.title2.bold()); Text(title).font(.caption).foregroundColor(model.colors.secondary) }
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct F1CalendarView: View {
    @ObservedObject var model: F1CenterModel
    @State private var filter = 0
    @State private var search = ""
    private var events: [F1Event] {
        (model.season?.events ?? []).filter { event in
            let future = event.sessions.contains { $0.isUpcoming(at: Date()) }
            let matches = search.isEmpty || [event.name, event.circuit.country, event.circuit.name].contains { $0.localizedCaseInsensitiveContains(search) }
            return matches && (filter == 0 || filter == 1 && future || filter == 2 && !future || filter == 3 && event.isSprint)
        }
    }
    private var featured: F1Event? {
        guard filter != 2, search.isEmpty else { return nil }
        return events.first { $0.sessions.contains { $0.isUpcoming(at: Date()) } }
    }
    private func shortDate(_ event: F1Event, format: String) -> String {
        return model.date(event.race?.start ?? event.firstDate, session: event.race, template: format)
    }
    var body: some View {
        let colors = model.colors
        F1SectionTitle(GGStrings.Formula1.calendar)
        if let source = model.season?.calendarSourceURL, let url = URL(string: source) {
            Link("FIA / Formula 1 · " + GGStrings.Formula1.calendar, destination: url).font(.caption)
        }
        TextField(GGStrings.Formula1.search, text: $search).padding(12).background(RoundedRectangle(cornerRadius: 12).fill(colors.panel))
        Picker(GGStrings.Formula1.calendar, selection: $filter) {
            Text(GGStrings.Formula1.all).tag(0); Text(GGStrings.Formula1.upcoming).tag(1); Text(GGStrings.Formula1.past).tag(2); Text(GGStrings.Formula1.sprint).tag(3)
        }.pickerStyle(.segmented)
        if events.isEmpty {
            F1Empty(text: model.loading ? GGStrings.Formula1.loading : GGStrings.Formula1.noEvents, colors: colors)
        }
        if let event = featured,
           let session = event.sessions.first(where: { $0.isUpcoming(at: Date()) }) {
            Button { model.push(.event(event.id)) } label: { F1RaceHero(model: model, event: event, session: session) }.buttonStyle(F1PressStyle())
        }
        ForEach(events.filter { $0.id != featured?.id }) { event in
            Button { model.push(.event(event.id)) } label: {
                F1Card(colors: colors) {
                    HStack(alignment: .top, spacing: 14) {
                        VStack(spacing: 3) {
                            Text(shortDate(event, format: "d")).font(.system(.title2, design: .monospaced).weight(.heavy))
                            Text(shortDate(event, format: "MMM")).font(.caption.weight(.medium))
                        }.foregroundColor(colors.primary).frame(width: 48).padding(.vertical, 7)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(event.name).font(.headline)
                            Text("R" + String(format: "%02d", event.round) + " · " + event.circuit.locality).font(.caption.weight(.semibold)).foregroundColor(colors.circuit(event.circuit))
                            Text(event.circuit.country).font(.caption).foregroundColor(colors.secondary)
                            if event.isSprint { Text(GGStrings.Formula1.sprint).font(.caption.weight(.bold)).foregroundColor(colors.accent) }
                        }
                        Spacer(minLength: 3)
                        F1CircuitArt(geometry: F1CircuitGeometry.match(event.circuit), tint: colors.circuit(event.circuit), dimensional: false).frame(width: 64, height: 54)
                        Image(systemName: "chevron.right").font(.caption).foregroundColor(colors.secondary)
                    }
                }
            }.buttonStyle(F1PressStyle()).f1Card()
        }
    }
}

struct F1EventView: View {
    @ObservedObject var model: F1CenterModel
    let event: F1Event
    @State private var allReminders = false
    var body: some View {
        let colors = model.colors
        F1RaceHero(model: model, event: event, session: event.sessions.first(where: { $0.isUpcoming(at: Date()) }))
        if let race = event.race, model.preferences.permits(session: race, now: Date(), live: false),
           let rows = model.results[race.id], !rows.isEmpty {
            F1Card(colors: colors) {
                HStack(spacing: 12) {
                    ForEach(Array(rows.prefix(3).enumerated()), id: \.element.id) { index, row in
                        F1Metric(title: row.driver.name, value: "P\(index + 1) · " + row.driver.initials, tint: colors.team(row.team?.id), size: 20)
                    }
                }
                if let laps = rows.first?.laps { F1Metric(title: GGStrings.Formula1.laps, value: String(laps), tint: colors.primary, size: 25) }
                F1Action(title: GGStrings.Formula1.results, symbol: "trophy.fill", colors: colors, emphasized: true) { model.push(.session(race.id)) }
            }
        }
        if event.isSprint { Label(GGStrings.Formula1.sprint, systemImage: "flag.2.crossed").font(.caption.weight(.bold)).foregroundColor(colors.accent) }
        HStack(spacing: 10) {
            F1Tile(GGStrings.Formula1.map, "map", colors) { model.push(.circuit(event.circuit.id)) }
            F1Tile(GGStrings.Formula1.predictions, "trophy", colors) { model.push(.predictions) }
            F1Tile(GGStrings.Formula1.reminders, "bell", colors) {
                Task {
                    guard await F1Reminders.authorize() else { model.notice = GGStrings.Formula1.permission; return }
                    model.edit { fan in
                        for session in event.sessions where session.start > Date() && session.hasTime && !session.cancelled {
                            fan.preferences.reminderIDs.insert(session.id)
                        }
                    }
                    await F1Reminders.reconcile(account: model.account, events: model.currentEvents, preferences: model.preferences)
                    model.notice = GGStrings.Formula1.reminders
                }
            }
        }.f1Reveal()
        F1SectionTitle(GGStrings.Formula1.weekend)
        ForEach(event.sessions) { session in
            Button { model.push(.session(session.id)) } label: {
                F1Card(colors: colors) {
                    F1Row(title: session.title, subtitle: model.date(session.start, session: session, time: session.hasTime),
                          detail: session.cancelled ? GGStrings.Formula1.cancelled : session.endsBefore(Date()) ? GGStrings.Formula1.finished : session.start > Date() ? GGStrings.Formula1.scheduled : GGStrings.Formula1.pending,
                          symbol: session.kind == .race ? "flag.checkered" : "timer", colors: colors)
                }
            }.buttonStyle(F1PressStyle()).f1Card()
        }
        Text(GGStrings.Formula1.seasonSource).font(.caption).foregroundColor(colors.secondary)
        .onAppear { model.edit({ $0.viewedEvents.insert(event.id) }, publish: false) }
        .task(id: event.id) {
            if let race = event.race, !race.cancelled, (race.end ?? race.start.addingTimeInterval(3 * 3600)) <= Date() {
                await model.loadResult(event: event, session: race)
            }
        }
    }
}

private struct F1RaceDebriefHeader: View {
    let event: F1Event
    let rows: [F1Result]
    let colors: F1Colors

    var body: some View {
        if let winner = rows.first(where: { $0.position == 1 }) {
            let tint = colors.team(winner.team?.id)
            ZStack(alignment: .bottomTrailing) {
                F1HeroBackground(tint: tint)
                F1RacingPhoto(article: winner.driver.infoURL, isDriver: true, teamID: winner.team?.id, tint: tint, driverID: winner.driver.id)
                    .frame(width: 176, height: 236)
                LinearGradient(colors: [.black.opacity(0.6), .black.opacity(0.1), .clear], startPoint: .leading, endPoint: .trailing).allowsHitTesting(false)
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 8) {
                        Text(GGStrings.Formula1.debrief).font(.caption.weight(.heavy)).foregroundColor(tint)
                        Label(GGStrings.Formula1.finished, systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.bold)).foregroundColor(.white.opacity(0.85))
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Text(event.name).f1Display(23).lineLimit(3).minimumScaleFactor(0.7).frame(maxWidth: 214, alignment: .leading)
                    Text(GGStrings.Formula1.winner).font(.caption.weight(.semibold)).foregroundColor(.white.opacity(0.7))
                    Text(winner.driver.name).font(.system(size: 25, weight: .heavy)).lineLimit(2).frame(maxWidth: 195, alignment: .leading)
                    Text(winner.team?.name ?? "").font(.subheadline.weight(.semibold)).foregroundColor(tint)
                    HStack(spacing: 10) {
                        if let laps = winner.laps { F1Metric(title: GGStrings.Formula1.laps, value: String(laps), tint: .white, size: 22) }
                        if let fastest = rows.first(where: { $0.fastestRank == 1 }), let time = fastest.fastestLap {
                            F1Metric(title: GGStrings.Formula1.fastest, value: time, tint: .white, size: 20)
                        }
                    }.frame(maxWidth: 195)
                }.padding(16)
            }.foregroundColor(.white).clipShape(RoundedRectangle(cornerRadius: 27, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 27, style: .continuous).strokeBorder(tint.opacity(0.3)))
                .f1Reveal()
        }
    }
}

struct F1SessionView: View {
    @ObservedObject var model: F1CenterModel
    let event: F1Event
    let session: F1Session
    @State private var share: F1ShareImage?
    @State private var reminderBusy = false
    @State private var startingGrid = false
    @State private var showingStory = false
    @State private var isLoading = false
    private var allowed: Bool { model.preferences.permits(session: session, now: Date(), live: false) }
    var body: some View {
        let colors = model.colors
        if allowed, (session.kind == .race || session.kind == .sprint), let rows = model.results[session.id], !rows.isEmpty {
            F1RaceDebriefHeader(event: event, rows: rows, colors: colors)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    debriefPill(GGStrings.Formula1.summary, active: !showingStory) { withAnimation(F1PageMotion.page) { showingStory = false } }
                    debriefPill(GGStrings.Formula1.story, active: showingStory) { withAnimation(F1PageMotion.page) { showingStory = true } }
                    debriefPill(GGStrings.Formula1.strategy, active: false) { openArchive(section: 4) }
                    debriefPill(GGStrings.Formula1.radio, active: false) { openArchive(section: 6) }
                }
            }
            if showingStory {
                F1Card(colors: colors) {
                    Text(GGStrings.Formula1.story).font(.title2.weight(.heavy))
                    if let winner = rows.first {
                        F1Row(title: winner.driver.name, subtitle: GGStrings.Formula1.winner, detail: winner.time, symbol: "trophy.fill", chevron: false, colors: colors)
                        if let laps = winner.laps { F1Row(title: GGStrings.Formula1.laps, detail: String(laps), symbol: "flag.checkered", chevron: false, colors: colors) }
                    }
                    if let fastest = rows.first(where: { $0.fastestRank == 1 }) {
                        F1Row(title: fastest.driver.name, subtitle: GGStrings.Formula1.fastest, detail: fastest.fastestLap, symbol: "bolt.fill", chevron: false, colors: colors)
                    }
                    ForEach(rows.filter { ($0.grid ?? 0) > 0 }.sorted { ($0.grid ?? 0) - ($0.position ?? 0) > ($1.grid ?? 0) - ($1.position ?? 0) }.prefix(3)) { row in
                        if let grid = row.grid, let position = row.position, grid > position {
                            F1Row(title: row.driver.name, subtitle: GGStrings.Formula1.grid + " P\(grid)", detail: "+\(grid - position)", symbol: "arrow.up.right", chevron: false, colors: colors)
                        }
                    }
                    if session.openF1Key != nil {
                        F1Action(title: GGStrings.Formula1.control, symbol: "flag", colors: colors) { openArchive(section: 3) }
                    }
                }
            }
        }
        F1Card(colors: colors) {
            Text(event.name).font(.title2.bold())
            Text(session.title).font(.headline).foregroundColor(colors.accent)
            Text(model.date(session.start, session: session, time: session.hasTime)).font(.subheadline)
            if let end = session.end {
                Text(model.date(end, session: session)).font(.caption).foregroundColor(colors.secondary)
            }
            if session.openF1Key != nil {
                F1Action(title: session.endsBefore(Date()) ? GGStrings.Formula1.replay : GGStrings.Formula1.live, symbol: "waveform.path", colors: colors, emphasized: true) { model.push(.timing(session.id)) }
            }
            if session.start > Date(), session.hasTime, !session.cancelled {
                F1Action(title: model.preferences.reminderIDs.contains(session.id) ? GGStrings.Formula1.reminder + " ✓" : GGStrings.Formula1.reminder, symbol: "bell", colors: colors) {
                    if reminderBusy { return }
                    reminderBusy = true
                    Task {
                        defer { reminderBusy = false }
                        if model.preferences.reminderIDs.contains(session.id) {
                            model.edit { $0.preferences.reminderIDs.remove(session.id) }
                        } else if await F1Reminders.authorize() {
                            model.edit { $0.preferences.reminderIDs.insert(session.id) }
                        } else { model.notice = GGStrings.Formula1.permission }
                        await F1Reminders.reconcile(account: model.account, events: model.currentEvents, preferences: model.preferences)
                    }
                }.disabled(reminderBusy)
                if F1Alarms.supported {
                    F1Action(title: GGStrings.Formula1.alarm + (F1Alarms.isScheduled(account: model.account, sessionID: session.id) ? " ✓" : ""), symbol: "alarm", colors: colors) {
                        Task {
                            let ok = await F1Alarms.toggle(account: model.account, event: event, session: session, minutes: model.preferences.reminderMinutes)
                            model.notice = ok ? GGStrings.Formula1.done : GGStrings.Formula1.permission
                        }
                    }
                } else if !GGCore.isMac {
                    Text(GGStrings.Formula1.alarmFallback).font(.caption).foregroundColor(colors.secondary)
                }
                F1Action(title: GGStrings.Formula1.addCalendar, symbol: "calendar.badge.plus", colors: colors) {
                    Task { model.notice = await F1Calendar.add(event: event, session: session, account: model.account) ? GGStrings.Formula1.calendarAdded : GGStrings.Formula1.permission }
                }
                if F1Activities.isSupported {
                    F1Action(title: GGStrings.Formula1.activity, symbol: "timer", colors: colors) {
                        Task { model.notice = await F1Activities.start(event: event, session: session) ? GGStrings.Formula1.activity : GGStrings.Formula1.unavailable }
                    }
                }
            }
            if session.openF1Key != nil, !session.endsBefore(Date()), !model.preferences.gateway.isEmpty {
                F1Action(title: GGStrings.Formula1.backgroundAlerts + (F1PushManager.shared.isRegistered(account: model.account, session: session.id) ? " ✓" : ""), symbol: "bell.badge", colors: colors) {
                    Task {
                        let ok = await F1PushManager.shared.toggle(account: model.account, session: session, gateway: model.preferences.gateway, delay: model.preferences.tvDelay)
                        model.notice = ok ? GGStrings.Formula1.done : GGStrings.Formula1.pushInfo
                    }
                }
            }
            F1Action(title: GGStrings.Formula1.map, symbol: "map", colors: colors) { model.push(.circuit(event.circuit.id)) }
        }
        F1SectionTitle(GGStrings.Formula1.results)
        if !allowed {
            F1Card(colors: colors) {
                Label(GGStrings.Formula1.hidden, systemImage: "eye.slash")
                F1Action(title: GGStrings.Formula1.reveal, symbol: "eye", colors: colors) { model.reveal(session); Task { await model.loadResult(event: event, session: session) } }
            }
        } else if let rows = model.results[session.id], !rows.isEmpty {
            if session.kind == .race || session.kind == .sprint {
                F1Card(colors: colors) {
                    F1PodiumCard(places: rows.prefix(3).map { row in
                        F1PodiumCard.Place(id: row.driver.id, name: row.driver.name, article: row.driver.infoURL, initials: row.driver.initials, detail: row.time ?? f1Points(row.points), teamID: row.team?.id)
                    }, colors: colors) { model.push(.driver($0)) }
                    if let fastest = rows.first(where: { $0.fastestRank == 1 }) {
                        Label(GGStrings.Formula1.fastest + " · " + fastest.driver.name + " " + (fastest.fastestLap ?? ""), systemImage: "bolt.fill")
                            .font(.caption).foregroundColor(colors.accent)
                    }
                }
            }
            if session.kind == .race || session.kind == .sprint {
                Picker(GGStrings.Formula1.results, selection: $startingGrid) {
                    Text(GGStrings.Formula1.results).tag(false)
                    Text(GGStrings.Formula1.grid).tag(true)
                }.pickerStyle(.segmented)
            }
            F1Card(colors: colors) {
                Text(startingGrid ? GGStrings.Formula1.grid : GGStrings.Formula1.classification)
                    .font(.system(size: 21, weight: .heavy)).accessibilityAddTraits(.isHeader)
                F1RowColumns {
                ForEach(startingGrid ? rows.sorted { ($0.grid ?? 0) == 0 ? false : ($1.grid ?? 0) == 0 || ($0.grid ?? 0) < ($1.grid ?? 0) } : rows) { row in
                    VStack(alignment: .leading, spacing: 12) {
                    Button { model.push(.driver(row.driver.id)) } label: {
                        let tint = colors.team(row.team?.id)
                        HStack(spacing: 9) {
                            Capsule().fill(tint).frame(width: 4, height: 47)
                            Text(startingGrid ? row.grid.map(String.init) ?? "—" : row.positionText ?? row.position.map(String.init) ?? "—")
                                .font(.headline.monospacedDigit()).frame(width: 27)
                            F1DriverAvatar(article: row.driver.infoURL, fallback: row.driver.initials, tint: tint)
                                .frame(width: 42, height: 42)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(row.driver.initials).font(.system(size: 18, weight: .heavy)).foregroundColor(colors.primary)
                                Text(row.driver.name).font(.subheadline.weight(.medium)).lineLimit(2)
                                Text(row.team?.name ?? "").font(.caption).foregroundColor(tint).lineLimit(2)
                                if session.kind == .qualifying {
                                    Text(row.qualifying.map { $0 ?? "—" }.joined(separator: " / ")).font(.caption2.monospacedDigit()).foregroundColor(colors.secondary)
                                }
                            }
                            Spacer(minLength: 3)
                            if !startingGrid {
                                VStack(alignment: .trailing, spacing: 4) {
                                    if row.position == 1 && (session.kind == .race || session.kind == .sprint) {
                                        Text(GGStrings.Formula1.winner).font(.subheadline.weight(.heavy)).foregroundColor(tint).lineLimit(1).minimumScaleFactor(0.65)
                                    } else if let value = row.time ?? row.status {
                                        Text(value).font(.system(size: 15, weight: .bold, design: .monospaced)).lineLimit(2).minimumScaleFactor(0.65)
                                    }
                                    if let points = row.points { Text(f1Points(points) + " " + GGStrings.Formula1.points).font(.caption2.weight(.semibold)).foregroundColor(colors.secondary) }
                                }
                            }
                        }.padding(.vertical, 8).contentShape(Rectangle())
                    }.buttonStyle(F1PressStyle())
                    Divider().overlay(colors.subtle)
                    }
                }
                }
            }
            F1Action(title: GGStrings.Formula1.share, symbol: "square.and.arrow.up", colors: colors) {
                share = F1ShareImage(title: event.name, subtitle: session.title, lines: rows.prefix(10).map { "\($0.positionText ?? "—")   \($0.driver.name)   \(f1Points($0.points))" }, source: GGStrings.Formula1.seasonSource, colors: colors)
                model.edit({ $0.sharedCount += 1 }, publish: false)
            }
            if session.kind == .race || session.kind == .sprint {
                let saved = model.fan.savedRaces?[session.id] != nil
                F1Action(title: saved ? GGStrings.Formula1.savedRace : GGStrings.Formula1.saveRace, symbol: saved ? "bookmark.fill" : "bookmark", colors: colors) {
                    model.edit({ $0.toggleSavedRace(event: event, session: session) }, publish: false)
                }
            }
        } else if let rows = model.rawResults[session.id], !rows.isEmpty {
            F1Card(colors: colors) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    let driver = model.rawResultDrivers[session.id]?.first(where: { $0.number == row["driver_number"].int })
                    F1Row(title: driver?.name ?? "#" + (row["driver_number"].text ?? "—"), subtitle: [driver?.team, row["duration"].display ?? row["gap_to_leader"].display].compactMap { $0 }.joined(separator: " · "), detail: row["position"].text, chevron: false, colors: colors)
                }
            }
        } else {
            F1Empty(text: isLoading ? GGStrings.Formula1.loading : model.resultErrors.contains(session.id) ? GGStrings.Formula1.unavailable : GGStrings.Formula1.noResults, colors: colors)
            F1Action(title: GGStrings.Formula1.refresh, symbol: "arrow.clockwise", colors: colors) { Task { await load(force: true) } }
        }
        Text(session.kind.resultEndpoint != nil ? GGStrings.Formula1.seasonSource : GGStrings.Formula1.timingSource).font(.caption).foregroundColor(colors.secondary)
        .task(id: allowed) { if allowed { await load(force: false) } }
        .f1Share($share)
    }

    private func debriefPill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.semibold)).padding(.horizontal, 15).padding(.vertical, 11)
                .foregroundColor(active ? (model.colors.dark ? Color.black : Color.white) : model.colors.primary)
                .background(active ? model.colors.accent : model.colors.panel, in: Capsule())
        }.buttonStyle(F1PressStyle())
    }

    private func openArchive(section: Int) {
        if session.openF1Key != nil {
            model.push(.timingSection(session.id, section))
        } else {
            model.notice = GGStrings.Formula1.noLive
        }
    }

    private func load(force: Bool) async {
        isLoading = true
        await model.loadResult(event: event, session: session, force: force)
        isLoading = false
    }
}

struct F1StandingsView: View {
    @ObservedObject var model: F1CenterModel
    @State private var selected: Int
    @State private var share: F1ShareImage?
    let showsPicker: Bool
    init(model: F1CenterModel, initialSelection: Int = 0, showsPicker: Bool = true) {
        self.model = model; self._selected = State(initialValue: initialSelection); self.showsPicker = showsPicker
    }
    var body: some View {
        let colors = model.colors
        if showsPicker {
            Picker(GGStrings.Formula1.standings, selection: $selected) { Text(GGStrings.Formula1.drivers).tag(0); Text(GGStrings.Formula1.teams).tag(1) }.pickerStyle(.segmented)
        }
        Group {
        if let season = model.season {
            if model.preferences.permitsSeason(season, now: Date()) {
                let entries = selected == 0 ? season.driverStandings : season.teamStandings
                if let leader = entries.first {
                    F1StandingHero(entry: leader, colors: colors, year: season.year) { model.push(selected == 0 ? .driver(leader.id) : .team(leader.id)) }
                        .frame(height: 264)
                }
                F1Card(colors: colors) {
                    F1RowColumns {
                        ForEach(entries) { entry in
                            VStack(alignment: .leading, spacing: 12) {
                                Button { model.push(selected == 0 ? .driver(entry.id) : .team(entry.id)) } label: {
                                    F1StandingRow(entry: entry, colors: colors, leader: entries.first?.points, year: season.year)
                                }.buttonStyle(F1PressStyle())
                                Divider().overlay(colors.subtle)
                            }
                        }
                    }
                }
                if entries.isEmpty { F1Empty(text: GGStrings.Formula1.noResults, colors: colors) }
                else {
                    F1Action(title: GGStrings.Formula1.share, symbol: "square.and.arrow.up", colors: colors) {
                        share = F1ShareImage(title: GGStrings.Formula1.standings + " " + String(season.year), subtitle: selected == 0 ? GGStrings.Formula1.drivers : GGStrings.Formula1.teams,
                                             lines: entries.prefix(12).map { "\($0.positionText ?? "—")   \($0.name)   \(f1Points($0.points))" }, source: GGStrings.Formula1.seasonSource, colors: colors)
                        model.edit({ $0.sharedCount += 1 }, publish: false)
                    }
                }
            } else {
                F1Empty(text: GGStrings.Formula1.hidden, colors: colors)
                F1Action(title: GGStrings.Formula1.revealSeason, symbol: "eye", colors: colors) { model.edit { $0.preferences.revealedSeasons.insert(season.year) } }
            }
        } else { F1Empty(text: GGStrings.Formula1.loading, colors: colors) }
        }
        .f1Share($share)
    }
}

struct F1DirectoryIndex: View {
    @ObservedObject var model: F1CenterModel
    @Binding var search: String
    var body: some View {
        let colors = model.colors
        F1SectionTitle(GGStrings.Formula1.standings)
        TextField(GGStrings.Formula1.search, text: $search).padding(13).background(RoundedRectangle(cornerRadius: 14).fill(colors.panel))
        if search.isEmpty {
            HStack(spacing: 10) {
                F1Tile(GGStrings.Formula1.drivers, "person.2.fill", colors) { model.push(.drivers) }
                F1Tile(GGStrings.Formula1.teams, "flag.2.crossed", colors) { model.push(.teams) }
                F1Tile(GGStrings.Formula1.circuits, "map", colors) { model.push(.circuits) }
            }.f1Reveal()
            F1StandingsView(model: model)
        } else {
            let season = model.season
            ForEach((season?.drivers ?? []).filter { [$0.name, $0.code ?? "", $0.number ?? ""].contains(where: { $0.localizedCaseInsensitiveContains(search) }) }) { driver in
                Button { model.push(.driver(driver.id)) } label: { F1Card(colors: colors) { F1Row(title: driver.name, subtitle: driver.nationality, detail: driver.number, colors: colors) } }.buttonStyle(F1PressStyle()).f1Card()
            }
            ForEach((season?.teams ?? []).filter { $0.name.localizedCaseInsensitiveContains(search) }) { team in
                Button { model.push(.team(team.id)) } label: { F1Card(colors: colors) { F1Row(title: team.name, colors: colors) } }.buttonStyle(F1PressStyle()).f1Card()
            }
            ForEach((season?.circuits ?? []).filter { ($0.name + $0.country + $0.locality).localizedCaseInsensitiveContains(search) }) { circuit in
                Button { model.push(.circuit(circuit.id)) } label: { F1Card(colors: colors) { F1Row(title: circuit.name, subtitle: circuit.country, colors: colors) } }.buttonStyle(F1PressStyle()).f1Card()
            }
        }
    }
}

enum F1CatalogKind { case drivers, teams, circuits }

struct F1CatalogView: View {
    @ObservedObject var model: F1CenterModel
    let kind: F1CatalogKind
    @State private var search = ""
    @State private var favoritesOnly = false
    @State private var sort = 0
    @State private var historical = false
    @State private var allCircuits: [F1Circuit] = []
    @State private var teamID = ""
    var body: some View {
        let colors = model.colors
        TextField(GGStrings.Formula1.search, text: $search).padding(12).background(RoundedRectangle(cornerRadius: 12).fill(colors.panel))
        Toggle(GGStrings.Formula1.favorites, isOn: $favoritesOnly)
        Picker(GGStrings.Formula1.sort, selection: $sort) {
            Text(GGStrings.Formula1.name).tag(0); Text(GGStrings.Formula1.position).tag(1); Text(GGStrings.Formula1.number).tag(2)
        }.pickerStyle(.segmented)
        Group {
        if let season = model.season {
            let permits = model.preferences.permitsSeason(season, now: Date())
            switch kind {
            case .drivers:
                Picker(GGStrings.Formula1.teams, selection: $teamID) {
                    Text(GGStrings.Formula1.all).tag("")
                    ForEach(season.teams) { team in Text(team.name).tag(team.id) }
                }.pickerStyle(.menu)
                let entries = season.drivers.filter { driver in
                    let standing = season.driverStandings.first { $0.id == driver.id }
                    return (!favoritesOnly || model.preferences.favoritesDrivers.contains(driver.id))
                        && (teamID.isEmpty || (permits && standing?.teams.contains(where: { $0.id == teamID }) == true))
                        && (search.isEmpty || ([driver.name, driver.code ?? "", driver.number ?? ""] + (permits ? standing?.teams.map(\.name) ?? [] : [])).contains { $0.localizedCaseInsensitiveContains(search) })
                }.sorted { lhs, rhs in
                    if sort == 1 && permits {
                        return (season.driverStandings.first { $0.id == lhs.id }?.position ?? Int.max) < (season.driverStandings.first { $0.id == rhs.id }?.position ?? Int.max)
                    }
                    if sort == 2 { return (Int(lhs.number ?? "") ?? Int.max) < (Int(rhs.number ?? "") ?? Int.max) }
                    return lhs.name < rhs.name
                }
                ForEach(entries) { driver in
                    F1Card(colors: colors) {
                        HStack {
                            Button { model.push(.driver(driver.id)) } label: {
                                HStack(spacing: 12) {
                                    F1DriverAvatar(article: driver.infoURL, fallback: driver.initials, tint: colors.team(permits ? season.driverStandings.first(where: { $0.id == driver.id })?.teams.last?.id : nil))
                                        .frame(width: 46, height: 46)
                                    F1Row(title: driver.name, subtitle: driver.nationality, detail: driver.number, chevron: false, colors: colors)
                                }
                            }.buttonStyle(F1PressStyle())
                            Button { model.toggleDriver(driver.id) } label: {
                                Image(systemName: model.preferences.favoritesDrivers.contains(driver.id) ? "star.fill" : "star").foregroundColor(colors.accent).frame(width: 40, height: 44)
                            }.buttonStyle(F1PressStyle()).accessibilityLabel(Text(GGStrings.Formula1.favorites))
                        }
                    }
                }
            case .teams:
                let entries = season.teams.filter { (!favoritesOnly || model.preferences.favoritesTeams.contains($0.id)) && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)) }.sorted { lhs, rhs in
                    if sort == 1 && permits { return (season.teamStandings.first { entry in entry.id == lhs.id }?.position ?? Int.max) < (season.teamStandings.first { entry in entry.id == rhs.id }?.position ?? Int.max) }
                    return lhs.name < rhs.name
                }
                ForEach(entries) { team in
                    F1Card(colors: colors) {
                        HStack {
                            Button { model.push(.team(team.id)) } label: {
                                if let car = F1CarLibrary.car(team.id, year: season.year) {
                                    HStack(spacing: 12) {
                                        F1CarStill(id: car.id, side: 360).frame(width: 118)
                                            .background(Capsule().fill(colors.team(team.id).opacity(0.22)).blur(radius: 14))
                                        F1Row(title: team.name, subtitle: car.chassis, chevron: false, colors: colors)
                                    }
                                } else {
                                    F1Row(title: team.name, subtitle: team.nationality, symbol: "flag.2.crossed", chevron: false, colors: colors)
                                }
                            }.buttonStyle(F1PressStyle())
                            Button { model.toggleTeam(team.id) } label: { Image(systemName: model.preferences.favoritesTeams.contains(team.id) ? "star.fill" : "star").foregroundColor(colors.accent).frame(width: 40, height: 44) }.buttonStyle(F1PressStyle())
                        }
                    }
                }
            case .circuits:
                Toggle(GGStrings.Formula1.history, isOn: $historical)
                let entries = (historical ? allCircuits : season.circuits).filter {
                    (!favoritesOnly || model.preferences.favoriteCircuitIDs.contains($0.id)) && (search.isEmpty || ($0.name + $0.country + $0.locality).localizedCaseInsensitiveContains(search))
                }.sorted { $0.name < $1.name }
                ForEach(entries) { circuit in
                    F1Card(colors: colors) {
                        HStack {
                            Button { F1CircuitCache.shared.add(circuit); model.push(.circuit(circuit.id)) } label: {
                                F1Row(title: circuit.name, subtitle: circuit.locality + " · " + circuit.country, symbol: "map", chevron: false, colors: colors)
                            }.buttonStyle(F1PressStyle())
                            Button { model.toggleCircuit(circuit.id) } label: { Image(systemName: model.preferences.favoriteCircuitIDs.contains(circuit.id) ? "star.fill" : "star").foregroundColor(colors.accent).frame(width: 40, height: 44) }.buttonStyle(F1PressStyle())
                        }
                    }
                }
                if historical && allCircuits.isEmpty { F1Empty(text: GGStrings.Formula1.loading, colors: colors) }
            }
        } else { F1Empty(text: GGStrings.Formula1.loading, colors: colors) }
        }
        .task(id: historical) {
            if historical && allCircuits.isEmpty { allCircuits = (try? await model.repository.historicalCircuits()) ?? [] }
        }
    }
}

@MainActor
final class F1CircuitCache {
    static let shared = F1CircuitCache()
    private var circuits: [String: F1Circuit] = [:]
    func add(_ circuit: F1Circuit) { circuits[circuit.id] = circuit }
    func get(_ id: String) -> F1Circuit? { circuits[id] }
}

struct F1CircuitDetail: View {
    @ObservedObject var model: F1CenterModel
    let id: String
    @Environment(\.f1FullScreen) private var fullScreen
    @State private var satellite = false
    @State private var mapVisible = false
    @State private var threeD = false
    var body: some View {
        let colors = model.colors
        if let circuit = model.currentEvents.map(\.circuit).first(where: { $0.id == id }) ?? model.season?.circuits.first(where: { $0.id == id }) ?? F1CircuitCache.shared.get(id) {
            let tint = colors.circuit(circuit)
            VStack(alignment: .leading, spacing: 12) {
                Text(circuit.name).font(.system(size: 30, weight: .heavy)).lineLimit(3)
                Text(circuit.locality + " · " + circuit.country).font(.subheadline.weight(.semibold)).foregroundColor(tint)
                if let geometry = F1CircuitGeometry.match(circuit) {
                    if let line = F1TrackLibrary.line(circuit) {
                        Button { fullScreen?(F1TrackPage(circuit: circuit, line: line, tint: tint)) } label: {
                            F1TrackView(line: line, tint: F1RacingPalette.circuitRGB(circuit.id), isInteractive: false).frame(height: GGCore.isMac ? 420 : 260).frame(maxWidth: .infinity)
                                .overlay(alignment: .bottomTrailing) {
                                    Label(GGStrings.Formula1.trackModel, systemImage: "arrow.up.left.and.arrow.down.right").font(.caption.weight(.bold))
                                        .padding(.horizontal, 11).padding(.vertical, 8).background(Capsule().fill(.black.opacity(0.45)))
                                }.contentShape(Rectangle())
                        }.buttonStyle(F1PressStyle()).padding(.horizontal, -8)
                    } else {
                        F1CircuitArt(geometry: geometry, tint: tint).frame(height: 195)
                    }
                    HStack(spacing: 10) {
                        F1Metric(title: GGStrings.Formula1.circuitLength, value: String(format: "%.3f km", Double(geometry.lengthMetres) / 1000), tint: .white, size: 27)
                        if let altitude = geometry.altitudeMetres {
                            F1Metric(title: GGStrings.Formula1.altitude, value: "\(altitude) m", tint: tint, size: 27)
                        }
                    }
                    Link("F1 circuit geometry · MIT", destination: URL(string: "https://github.com/bacinger/f1-circuits")!).font(.caption2).foregroundColor(.white.opacity(0.6))
                }
            }.padding(18).frame(maxWidth: .infinity, alignment: .leading).foregroundColor(.white)
                .background { F1HeroBackground(tint: tint).clipShape(RoundedRectangle(cornerRadius: 23)) }
                .f1Card()
            HStack(spacing: 8) {
                if circuit.latitude != nil && circuit.longitude != nil {
                    F1Action(title: GGStrings.Formula1.map, symbol: "map", colors: colors) { withAnimation(.easeInOut(duration: 0.22)) { mapVisible.toggle() } }
                }
                F1Action(title: GGStrings.Formula1.favorites, symbol: model.preferences.favoriteCircuitIDs.contains(id) ? "star.fill" : "star", colors: colors) { model.toggleCircuit(id) }
            }
            if mapVisible, let lat = circuit.latitude, let lon = circuit.longitude {
                F1Card(colors: colors) {
                    F1MapView(latitude: lat, longitude: lon, satellite: satellite, threeD: threeD).frame(height: 260).clipShape(RoundedRectangle(cornerRadius: 15))
                    Toggle(GGStrings.Formula1.satellite, isOn: $satellite)
                    Toggle("3D", isOn: $threeD)
                    F1Action(title: GGStrings.Formula1.route, symbol: "location", colors: colors) {
                        var components = URLComponents(string: "https://maps.apple.com/")!
                        components.queryItems = [URLQueryItem(name: "ll", value: "\(lat),\(lon)"), URLQueryItem(name: "q", value: circuit.name)]
                        if let url = components.url { UIApplication.shared.open(url) }
                    }
                    Text(String(format: "%.5f°, %.5f°", lat, lon)).font(.caption2.monospacedDigit()).foregroundColor(colors.secondary)
                }
            }
            ForEach(model.currentEvents.filter { $0.circuit.id == id }) { event in
                Button { model.push(.event(event.id)) } label: { F1Card(colors: colors) { F1Row(title: event.name, subtitle: model.date(event.firstDate, time: false), colors: colors) } }.buttonStyle(F1PressStyle()).f1Card()
            }
            if let raw = circuit.infoURL, let url = URL(string: raw), url.scheme == "https" { Link(GGStrings.Formula1.openSource, destination: url) }
            Text(GGStrings.Formula1.seasonSource).font(.caption).foregroundColor(colors.secondary)
                .onAppear { model.edit({ $0.viewedCircuits.insert(id) }, publish: false) }
        } else { F1Empty(text: GGStrings.Formula1.unavailable, colors: colors) }
    }
}

struct F1MapView: UIViewRepresentable {
    let latitude: Double, longitude: Double
    let satellite: Bool, threeD: Bool
    func makeUIView(context: Context) -> MKMapView {
        let view = MKMapView()
        let center = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        view.setRegion(MKCoordinateRegion(center: center, latitudinalMeters: 2200, longitudinalMeters: 2200), animated: false)
        return view
    }
    func updateUIView(_ view: MKMapView, context: Context) {
        let type: MKMapType = satellite ? (threeD ? .satelliteFlyover : .satellite) : .standard
        if view.mapType != type { view.mapType = type }
        let pitch: CGFloat = threeD ? 55 : 0
        if abs(view.camera.pitch - pitch) > 1 {
            let center = view.centerCoordinate
            view.setCamera(MKMapCamera(lookingAtCenter: center, fromDistance: 2400, pitch: pitch, heading: view.camera.heading), animated: true)
        }
    }
}
