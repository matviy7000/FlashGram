import SwiftUI
import GGCore
import GGFormula1Core
import UIKit

struct F1Card<Content: View>: View {
    let colors: F1Colors
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 24).fill(colors.panel))
            .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(colors.subtle, lineWidth: 1))
    }
}

struct F1Action: View {
    let title: String
    let symbol: String
    let colors: F1Colors
    var emphasized = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 42)
                .padding(.horizontal, 8)
                .background(RoundedRectangle(cornerRadius: 16).fill(emphasized ? colors.accent : colors.subtle))
                .foregroundColor(emphasized ? (colors.dark ? Color.black : Color.white) : colors.primary)
        }.buttonStyle(.plain)
    }
}

struct F1Row: View {
    let title: String
    var subtitle: String? = nil
    var detail: String? = nil
    var symbol: String? = nil
    var chevron = true
    let colors: F1Colors
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 20, weight: .semibold))
                    .foregroundColor(colors.accent).frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 10).fill(colors.subtle))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.weight(.semibold)).foregroundColor(colors.primary)
                if let subtitle { Text(subtitle).font(.caption).foregroundColor(colors.secondary) }
            }
            Spacer(minLength: 4)
            if let detail { Text(detail).font(.subheadline.monospacedDigit()).foregroundColor(colors.secondary).multilineTextAlignment(.trailing) }
            if chevron { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundColor(colors.secondary) }
        }.frame(minHeight: 48).contentShape(Rectangle())
    }
}

struct F1Empty: View {
    let text: String
    let colors: F1Colors
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "flag.checkered").font(.largeTitle).foregroundColor(colors.accent)
            Text(text).font(.subheadline).multilineTextAlignment(.center).foregroundColor(colors.secondary)
        }.frame(maxWidth: .infinity).padding(32)
    }
}

struct F1RootView: View {
    @ObservedObject var model: F1CenterModel
    let returnToFlashGram: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var currentSearch = ""
    @State private var visitedTabs: Set<F1Tab> = [.home]
    @Namespace private var navigationSelection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var colors: F1Colors { model.colors }

    var body: some View {
        VStack(spacing: 0) {
            if let route = model.route {
                HStack(spacing: 10) {
                    Button { model.pop() } label: {
                        Image(systemName: "chevron.left").font(.system(size: 19, weight: .semibold)).frame(width: 44, height: 44)
                            .f1Glass()
                    }.buttonStyle(.plain).accessibilityLabel(Text(GGStrings.Formula1.home))
                    Text(routeTitle(route)).font(.headline).lineLimit(2)
                    Spacer()
                }.padding(.horizontal, 16).padding(.vertical, 7)
            } else {
                HStack(spacing: 12) {
                    F1BrandMark().frame(width: 56, height: 26).accessibilityLabel(Text(GGStrings.Formula1.title))
                    Menu {
                        ForEach(Array(Set(model.years + [model.year, F1Date.currentYear(), F1Date.currentYear()+1])).sorted(by: >), id: \.self) { year in
                            Button(String(year)) { model.selectYear(year) }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Text(String(model.year)).font(.title3.bold().monospacedDigit())
                            Image(systemName: "chevron.down").font(.caption.weight(.bold))
                        }.padding(.horizontal, 12).padding(.vertical, 10).f1Glass()
                    }
                    if model.loading { ProgressView().scaleEffect(0.85) }
                    Spacer()
                    Button { model.choose(.catalog) } label: { Image(systemName: "magnifyingglass").frame(width: 44, height: 44).background(Circle().fill(colors.panel)) }.buttonStyle(.plain).accessibilityLabel(Text(GGStrings.Formula1.search))
                    Button { model.push(.preferences) } label: { Image(systemName: "gearshape").frame(width: 44, height: 44).background(Circle().fill(colors.panel)) }.buttonStyle(.plain).accessibilityLabel(Text(GGStrings.Formula1.preferences))
                }.padding(.horizontal, 18).padding(.vertical, 8)
            }

            ZStack(alignment: .bottom) {
                ForEach(F1Tab.allCases, id: \.self) { tab in
                    if visitedTabs.contains(tab) || model.tab == tab {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            switch tab {
                            case .home: F1HomeView(model: model)
                            case .live: F1TimingIndex(model: model)
                            case .season: F1SeasonView(model: model)
                            case .catalog: F1DirectoryIndex(model: model, search: $currentSearch)
                            case .me: F1MeView(model: model)
                            }
                        }.padding(16).padding(.bottom, 68).frame(maxWidth: 850)
                        .frame(maxWidth: .infinity)
                    }
                    .refreshable { await model.load(force: true) }
                    .opacity(model.tab == tab && model.route == nil ? 1 : 0)
                    .allowsHitTesting(model.tab == tab && model.route == nil)
                    .accessibilityHidden(model.tab != tab || model.route != nil)
                    }
                }
                if let route = model.route {
                    routeView(route).id(route).background(colors.background)
                }
                navigationBar
            }

        }
        .foregroundColor(colors.primary)
        .tint(colors.accent)
        .background(colors.background.ignoresSafeArea())
        .environment(\.colorScheme, colors.dark ? .dark : .light)
        .environment(\.locale, Locale(identifier: GGLocalization.shared.languageCode))
        .environment(\.layoutDirection, GGLocalization.shared.languageCode == "ar" ? .rightToLeft : .leftToRight)
        .task(id: model.year) { await model.load() }
        .task { await model.loadYears() }
        .onChange(of: model.tab) { tab in visitedTabs.insert(tab) }
        .onChange(of: scenePhase) { phase in
            if phase == .active { Task { await model.load() } }
        }
        .alert(GGStrings.Formula1.title, isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button(GGStrings.Formula1.done, role: .cancel) { model.notice = nil }
        } message: { Text(model.notice ?? "") }
    }

    @ViewBuilder private var navigationBar: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 7) { navigationControls }
                .padding(.horizontal, 12).padding(.bottom, 5)
        } else {
            navigationControls.padding(.horizontal, 12).padding(.bottom, 5)
        }
    }

    private var navigationControls: some View {
        HStack(spacing: 7) {
            Button(action: returnToFlashGram) {
                F1FlashGramBolt()
                    .fill(LinearGradient(colors: [.racing(0xffe7bd), .racing(0xff684a), .racing(0xc91d12)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay { F1FlashGramBolt().stroke(.white.opacity(0.36), lineWidth: 0.6) }
                    .frame(width: 27, height: 29)
                    .frame(width: 45, height: 50)
                    .f1Glass(clear: true, interactive: true)
            }.buttonStyle(.plain).accessibilityLabel(Text(GGStrings.Menu.title))
            HStack(spacing: 1) {
                ForEach(F1Tab.allCases, id: \.self) { tab in
                    Button {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.8)) { model.choose(tab) }
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: tab.symbol).font(.system(size: 18, weight: .semibold))
                            Text(tab.title).font(.system(size: 9, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.65)
                        }.frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundColor(model.tab == tab ? colors.accent : colors.primary)
                            .background {
                                if model.tab == tab {
                                    Capsule().fill(colors.dark ? Color.white.opacity(0.13) : Color.black.opacity(0.08))
                                        .matchedGeometryEffect(id: "selection", in: navigationSelection)
                                }
                            }
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(model.tab == tab ? .isSelected : [])
                }
            }.padding(3).f1Glass(clear: true, interactive: true)
        }
    }

    private func routeTitle(_ route: F1Route) -> String {
        switch route {
        case let .event(id): return model.findEvent(id)?.name ?? GGStrings.Formula1.weekend
        case let .session(id): return model.findSession(id)?.1.title ?? GGStrings.Formula1.results
        case .timing: return GGStrings.Formula1.live
        case .driver: return GGStrings.Formula1.profile
        case .team: return GGStrings.Formula1.teams
        case .circuit: return GGStrings.Formula1.circuits
        case .drivers: return GGStrings.Formula1.drivers
        case .teams: return GGStrings.Formula1.teams
        case .circuits: return GGStrings.Formula1.circuits
        case .calendar: return GGStrings.Formula1.calendar
        case .standings: return GGStrings.Formula1.standings
        case .news: return GGStrings.Formula1.news
        case .preferences: return GGStrings.Formula1.preferences
        case .games: return GGStrings.Formula1.games
        case .quiz: return GGStrings.Formula1.quiz
        case .reaction: return GGStrings.Formula1.reaction
        case .predictions: return GGStrings.Formula1.predictions
        case .achievements: return GGStrings.Formula1.achievements
        case .recap: return GGStrings.Formula1.recap
        case .simulator: return GGStrings.Formula1.simulator
        case .widgets: return GGStrings.Formula1.widgets
        }
    }

    @ViewBuilder private func routeView(_ route: F1Route) -> some View {
        if case let .timing(id) = route, let (event, session) = model.findSession(id) {
            F1LiveScreen(model: model, event: event, session: session).padding(.bottom, 78)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    switch route {
                    case let .event(id):
                        if let event = model.findEvent(id) { F1EventView(model: model, event: event) } else { F1Empty(text: GGStrings.Formula1.invalidLink, colors: colors) }
                    case let .session(id):
                        if let (event, session) = model.findSession(id) { F1SessionView(model: model, event: event, session: session) } else { F1Empty(text: GGStrings.Formula1.invalidLink, colors: colors) }
                    case .timing: F1Empty(text: GGStrings.Formula1.invalidLink, colors: colors)
                    case let .driver(id):
                        if let driver = model.season?.drivers.first(where: { $0.id == id }) { F1ProfileView(model: model, driver: driver, team: nil) }
                        else { F1Empty(text: GGStrings.Formula1.unavailable, colors: colors) }
                    case let .team(id):
                        if let team = model.season?.teams.first(where: { $0.id == id }) { F1ProfileView(model: model, driver: nil, team: team) }
                        else { F1Empty(text: GGStrings.Formula1.unavailable, colors: colors) }
                    case let .circuit(id): F1CircuitDetail(model: model, id: id)
                    case .drivers: F1CatalogView(model: model, kind: .drivers)
                    case .teams: F1CatalogView(model: model, kind: .teams)
                    case .circuits: F1CatalogView(model: model, kind: .circuits)
                    case .calendar: F1CalendarView(model: model)
                    case .standings: F1StandingsView(model: model)
                    case .news: F1NewsView(model: model)
                    case .preferences: F1PreferencesView(model: model)
                    case .games: F1GameHubView(model: model)
                    case .quiz: F1QuizView(model: model)
                    case .reaction: F1ReactionView(model: model)
                    case .predictions: F1PredictionsView(model: model)
                    case .achievements: F1AchievementsView(model: model)
                    case .recap: F1RecapView(model: model)
                    case .simulator: F1ChampionshipView(model: model)
                    case .widgets: F1WidgetsView(model: model)
                    }
                }.padding(16).padding(.bottom, 68).frame(maxWidth: 850).frame(maxWidth: .infinity)
            }
        }
    }
}

struct F1HomeView: View {
    @ObservedObject var model: F1CenterModel
    private var colors: F1Colors { model.colors }
    private let columns = [GridItem(.adaptive(minimum: 140), spacing: 10)]
    private var completedSeason: Bool {
        guard let season = model.season, !season.partial, !season.events.isEmpty, !season.driverStandings.isEmpty else { return false }
        let races = season.events.compactMap(\.race).filter { !$0.cancelled }
        return !races.isEmpty && races.allSatisfy { ($0.end ?? $0.start.addingTimeInterval(3 * 3600)) <= Date() }
    }
    var body: some View {
        F1SectionTitle(completedSeason ? GGStrings.Formula1.seasonComplete : GGStrings.Formula1.home, detail: String(model.year) + " · " + GGStrings.Formula1.season)
        F1QuickGames(model: model)
        if let season = model.season, model.preferences.permitsSeason(season, now: Date()), !season.driverStandings.isEmpty {
            if completedSeason, let champion = season.driverStandings.first {
                F1StandingHero(entry: champion, colors: colors, year: season.year, eyebrow: GGStrings.Formula1.driverChampion) {
                    model.push(.driver(champion.id))
                }.frame(height: 298)
                if let constructor = season.teamStandings.first {
                    Button { model.push(.team(constructor.id)) } label: {
                        HStack(spacing: 12) {
                            Capsule().fill(colors.team(constructor.id)).frame(width: 4, height: 47)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(GGStrings.Formula1.teamChampion).font(.caption.weight(.semibold)).foregroundColor(colors.accent)
                                Text(constructor.name).font(.title3.bold())
                            }
                            Spacer(minLength: 4)
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(f1Points(constructor.points)).font(.system(size: 25, weight: .heavy, design: .monospaced)).foregroundColor(colors.team(constructor.id))
                                Text(GGStrings.Formula1.points).font(.caption2).foregroundColor(colors.secondary)
                            }
                        }.padding(14).background(colors.panel, in: RoundedRectangle(cornerRadius: 18))
                    }.buttonStyle(.plain)
                }
            } else {
                F1SpotlightCarousel(model: model, season: season)
            }
        }
        if let active = model.currentEvents.flatMap({ event in event.sessions.map { (event, $0) } }).first(where: { entry in
            !entry.1.cancelled && entry.1.start <= Date() && (entry.1.end ?? .distantPast) > Date()
        }) {
            F1Card(colors: colors) {
                Label(GGStrings.Formula1.pending, systemImage: "waveform.path").font(.caption.weight(.heavy)).foregroundColor(colors.accent)
                Text(active.0.name).font(.title.bold())
                F1Action(title: active.1.title + " · " + GGStrings.Formula1.live, symbol: "waveform.path", colors: colors, emphasized: true) {
                    model.push(.timing(active.1.id))
                }
            }
        }
        if let next = model.next() {
            F1RaceHero(model: model, event: next.event, session: next.session)
            HStack {
                F1Action(title: GGStrings.Formula1.weekend, symbol: "calendar", colors: colors, emphasized: true) { model.push(.event(next.event.id)) }
                F1Action(title: GGStrings.Formula1.reminder, symbol: "bell", colors: colors) { model.push(.session(next.session.id)) }
            }
            if model.forecast != .null {
                F1Card(colors: colors) {
                    HStack {
                        Image(systemName: "cloud.sun").font(.largeTitle).foregroundColor(colors.accent)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(GGStrings.Formula1.forecast).font(.headline)
                            Text(GGStrings.Formula1.forecastSource).font(.caption2).foregroundColor(colors.secondary)
                        }
                        Spacer()
                        Text(model.temperature(model.forecast["temperature_2m"].double)).font(.title.bold())
                        if let rain = model.forecast["precipitation_probability"].int {
                            Label("\(rain)%", systemImage: "drop.fill").font(.caption)
                        }
                    }
                }
            }
        } else {
            F1Card(colors: colors) {
                Text(model.loading ? GGStrings.Formula1.loading : model.error ? GGStrings.Formula1.unavailable : GGStrings.Formula1.offseason)
                    .font(.title2.bold())
                Text(model.loading ? GGStrings.Formula1.calendar : GGStrings.Formula1.noEvents).foregroundColor(colors.secondary)
                if model.error { F1Action(title: GGStrings.Formula1.retry, symbol: "arrow.clockwise", colors: colors) { Task { await model.load(force: true) } } }
            }
        }
        Button { model.choose(.live) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(GGStrings.Formula1.live).font(.system(size: 25, weight: .black))
                    Text(GGStrings.Formula1.replay + " · " + GGStrings.Formula1.weekend).font(.caption.weight(.medium)).foregroundColor(colors.secondary)
                    Image(systemName: "arrow.up.right").font(.system(size: 18, weight: .semibold)).foregroundColor(colors.accent)
                }
                Spacer(minLength: 0)
                F1RenderedArtwork(isDriver: false, teamID: nil, tint: colors.accent)
                    .frame(width: 120, height: 136).rotationEffect(.degrees(20))
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background { F1HeroBackground(tint: colors.accent).clipShape(RoundedRectangle(cornerRadius: 24)) }
                .clipShape(RoundedRectangle(cornerRadius: 24))
        }.buttonStyle(.plain)
        if let season = model.season {
            if season.cached || season.partial { Label(season.cached ? GGStrings.Formula1.cached : GGStrings.Formula1.partial, systemImage: "clock").font(.caption).foregroundColor(colors.secondary) }
            Text(GGStrings.Formula1.updated + " · " + model.date(season.fetchedAt)).font(.caption2).foregroundColor(colors.secondary)
            if model.preferences.permitsSeason(season, now: Date()) {
                if completedSeason && (!model.preferences.favoritesDrivers.isEmpty || !model.preferences.favoritesTeams.isEmpty) {
                    F1SpotlightCarousel(model: model, season: season)
                }
                F1Card(colors: colors) {
                    Text(GGStrings.Formula1.standings).font(.headline)
                    ForEach(season.driverStandings.prefix(3)) { entry in
                        Button { model.push(.driver(entry.id)) } label: {
                            F1StandingRow(entry: entry, colors: colors)
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
        if !model.preferences.onboardingComplete {
            F1Card(colors: colors) {
                Text(GGStrings.Formula1.favorites).font(.headline)
                HStack {
                    F1Action(title: GGStrings.Formula1.choose, symbol: "star", colors: colors) {
                        model.edit { $0.preferences.onboardingComplete = true }; model.choose(.catalog)
                    }
                    F1Action(title: GGStrings.Formula1.skip, symbol: "chevron.right", colors: colors) { model.edit { $0.preferences.onboardingComplete = true } }
                }
            }
        }
        LazyVGrid(columns: columns, spacing: 10) {
            shortcut(GGStrings.Formula1.drivers, "person.2.fill", .drivers)
            shortcut(GGStrings.Formula1.teams, "flag.2.crossed", .teams)
            shortcut(GGStrings.Formula1.circuits, "map", .circuits)
            shortcut(GGStrings.Formula1.standings, "chart.bar.xaxis", .standings)
            shortcut(GGStrings.Formula1.calendar, "calendar", .calendar)
            shortcut(GGStrings.Formula1.news, "newspaper", .news)
            shortcut(GGStrings.Formula1.games, "gamecontroller.fill", .games)
            shortcut(GGStrings.Formula1.predictions, "trophy", .predictions)
        }
        if let event = model.season?.events.last(where: { ($0.race?.start ?? .distantFuture) <= Date() }), let session = event.race {
            F1Card(colors: colors) {
                Button { model.push(.session(session.id)) } label: {
                    F1Row(title: event.name, subtitle: GGStrings.Formula1.debrief, symbol: "flag.checkered", colors: colors)
                }.buttonStyle(.plain)
            }
        }
        if let source = model.nextYear?.calendarSourceURL ?? model.season?.calendarSourceURL, let link = URL(string: source) {
            Link(GGStrings.Formula1.calendar + " · FIA / Formula 1", destination: link).font(.caption2)
        }
        Text(GGStrings.Formula1.sourceInfo).font(.caption2).foregroundColor(colors.secondary)
    }

    private func shortcut(_ title: String, _ symbol: String, _ route: F1Route) -> some View {
        Button { model.push(route) } label: {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: symbol).font(.title2.weight(.semibold)).foregroundColor(colors.accent)
                Text(title).font(.headline).lineLimit(2)
            }.padding(15).frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 17).fill(colors.panel))
        }.buttonStyle(.plain)
    }
}

struct F1TimingIndex: View {
    @ObservedObject var model: F1CenterModel
    var body: some View {
        let colors = model.colors
        F1Card(colors: colors) {
            Text(GGStrings.Formula1.live).font(.largeTitle.bold())
            Text(GGStrings.Formula1.gatewayInfo).font(.subheadline).foregroundColor(colors.secondary)
            F1Action(title: GGStrings.Formula1.preferences, symbol: "gearshape", colors: colors) { model.push(.preferences) }
        }
        let sessions = model.currentEvents.flatMap { event in event.sessions.map { (event, $0) } }
            .filter { $0.1.openF1Key != nil && !$0.1.cancelled }
            .sorted { $0.1.start > $1.1.start }
        if sessions.isEmpty {
            F1Empty(text: GGStrings.Formula1.unavailable, colors: colors)
        } else {
            ForEach(sessions.prefix(35), id: \.1.id) { event, session in
                Button { model.push(.timing(session.id)) } label: {
                    F1Card(colors: colors) {
                        F1Row(title: event.name, subtitle: session.title + " · " + model.date(session.start, session: session), detail: session.endsBefore(Date()) ? GGStrings.Formula1.replay : GGStrings.Formula1.scheduled, colors: colors)
                    }
                }.buttonStyle(.plain)
            }
        }
    }
}
