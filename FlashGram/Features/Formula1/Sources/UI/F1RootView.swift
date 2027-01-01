import SwiftUI
import GGCore
import GGFormula1Artwork
import GGFormula1Core
import Display
import UIKit

struct F1Card<Content: View>: View {
    let colors: F1Colors
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous).fill(colors.panel)
                    if colors.dark {
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .fill(LinearGradient(colors: [.white.opacity(0.055), .clear], startPoint: .top, endPoint: .center))
                    }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(LinearGradient(colors: [colors.primary.opacity(0.16), colors.primary.opacity(0.05)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .f1Reveal()
            .f1Card()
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
                .background {
                    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                    if emphasized {
                        shape.fill(LinearGradient(colors: [.racing(0xff6a3c), .racing(0xe0201b)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    } else {
                        shape.fill(colors.subtle)
                    }
                }
                .foregroundColor(emphasized ? .white : colors.primary)
        }.buttonStyle(F1PressStyle())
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

/// How far the pages and the tab bar go in a wide window.
enum F1Wide {
    /// From edge to edge of a Mac's window, as on a phone.
    static let content: CGFloat = GGCore.isMac ? .infinity : 850
    static let bar: CGFloat = 620
}

/// The part of a Mac's window that moves it: the header, where nothing else is pressed. It also tells how much of the
/// header the buttons of the window take, which is known only once it is in place.
struct F1WindowHandle: UIViewRepresentable {
    let inset: (CGFloat) -> Void

    func makeUIView(context: Context) -> Handle {
        let view = Handle()
        // A layer with nothing to draw gets no touches.
        view.layer.contents = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }.cgImage
        catalystEnableWindowDragging(on: view)
        return view
    }

    func updateUIView(_ view: Handle, context: Context) { view.inset = self.inset }

    final class Handle: UIView {
        var inset: ((CGFloat) -> Void)?
        private var told: CGFloat?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            self.measure()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            self.measure()
        }

        /// Again after the page has come in, or the window has finished growing to the full screen.
        private func measure() {
            for delay in [0, 0.5, 1.2] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, self.window != nil else { return }
                    let value = catalystWindowControlsInset(in: self, rowTop: 8)
                    guard value != self.told else { return }
                    self.told = value
                    self.inset?(value)
                }
            }
        }
    }
}

struct F1RootView: View {
    @ObservedObject var model: F1CenterModel
    let motion: F1PageMotion
    let returnToFlashGram: () -> Void
    var fullScreen: F1FullScreen?
    @Environment(\.scenePhase) private var scenePhase
    @State private var currentSearch = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var colors: F1Colors { model.colors }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if let route = model.route {
                    routeHeader(route).transition(.opacity)
                } else {
                    header.transition(.opacity)
                }
            }
            .frame(maxWidth: F1Wide.content).frame(maxWidth: .infinity).frame(height: 60)
            .background { if GGCore.isMac { F1WindowHandle { model.windowInset = $0 } } }

            ZStack(alignment: .bottom) {
                F1StackPage(motion: motion, isCovered: model.route != nil) { tabs.background(F1Backdrop(colors: colors)) }
                // The pages below the open one keep their place in the scroll; deeper ones are rebuilt on the way back.
                ForEach(Array(model.path.enumerated()).suffix(3), id: \.offset) { index, route in
                    F1StackPage(motion: motion, isCovered: index < model.path.count - 1) {
                        routeView(route).id(route)
                            .environment(\.f1IsShown, index == model.path.count - 1)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(F1Backdrop(colors: colors))
                    }
                    .transition(.move(edge: .trailing))
                    .zIndex(Double(index + 1))
                }
                navigationBar.zIndex(1000)
            }.clipped()
        }
        .foregroundColor(colors.primary)
        .tint(colors.accent)
        .background(colors.background.ignoresSafeArea())
        .environment(\.colorScheme, colors.dark ? .dark : .light)
        .environment(\.f1FullScreen, fullScreen)
        .environment(\.locale, Locale(identifier: GGLocalization.shared.languageCode))
        .environment(\.layoutDirection, GGLocalization.shared.languageCode == "ar" ? .rightToLeft : .leftToRight)
        .task(id: model.year) { await model.load() }
        .task { await model.loadYears() }
        .onChange(of: scenePhase) { phase in
            if phase == .active { Task { await model.load() } }
        }
        .alert(GGStrings.Formula1.title, isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button(GGStrings.Formula1.done, role: .cancel) { model.notice = nil }
        } message: { Text(model.notice ?? "") }
    }

    private func routeHeader(_ route: F1Route) -> some View {
        HStack(spacing: 10) {
            Button { model.pop() } label: {
                Image(systemName: "chevron.left").font(.system(size: 19, weight: .semibold)).frame(width: 44, height: 44)
                    .f1Glass()
            }.buttonStyle(F1PressStyle()).accessibilityLabel(Text(GGStrings.Formula1.home))
            Text(routeTitle(route)).font(.headline).lineLimit(2)
            Spacer()
        }.padding(.leading, max(16, model.windowInset)).padding(.trailing, 16)
    }

    @ViewBuilder private var header: some View {
        if GGCore.isMac, #available(iOS 16.0, *) {
            // Beside the buttons of a narrow window the mark goes first, then what the keyboard does as well.
            ViewThatFits(in: .horizontal) {
                headerRow()
                headerRow(hasMark: false)
                headerRow(hasMark: false, hasRefresh: false)
            }
        } else {
            headerRow(hasRefresh: false)
        }
    }

    private func headerRow(hasMark: Bool = true, hasRefresh: Bool = true) -> some View {
        HStack(spacing: 12) {
            if hasMark { F1BrandMark().frame(width: 56, height: 26).accessibilityLabel(Text(GGStrings.Formula1.title)) }
            Menu {
                ForEach(Array(Set(model.years + [model.year, F1Date.currentYear(), F1Date.currentYear()+1])).sorted(by: >), id: \.self) { year in
                    Button(String(year)) { model.selectYear(year) }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(String(model.year)).font(.title3.bold().monospacedDigit()).fixedSize()
                    Image(systemName: "chevron.down").font(.caption.weight(.bold))
                }.padding(.horizontal, 12).padding(.vertical, 10).f1Glass()
            }
            if model.loading { ProgressView().scaleEffect(0.85) }
            Spacer()
            // A mouse cannot pull the page down.
            if hasRefresh {
                Button { Task { await model.load(force: true) } } label: { Image(systemName: "arrow.clockwise").frame(width: 44, height: 44).background(Circle().fill(colors.panel)) }.buttonStyle(F1PressStyle()).disabled(model.loading).accessibilityLabel(Text(GGStrings.Formula1.refresh)).help(GGStrings.Formula1.refresh)
            }
            Button { model.choose(.catalog) } label: { Image(systemName: "magnifyingglass").frame(width: 44, height: 44).background(Circle().fill(colors.panel)) }.buttonStyle(F1PressStyle()).accessibilityLabel(Text(GGStrings.Formula1.search))
            Button { model.push(.preferences) } label: { Image(systemName: "gearshape").frame(width: 44, height: 44).background(Circle().fill(colors.panel)) }.buttonStyle(F1PressStyle()).accessibilityLabel(Text(GGStrings.Formula1.preferences))
        }.padding(.leading, max(18, model.windowInset)).padding(.trailing, 18)
    }

    private var tabs: some View {
        ZStack {
            ForEach(Array(F1Tab.allCases.enumerated()), id: \.element) { index, tab in
                F1TabSlot(motion: model.turn, index: index) {
                    F1TabPage(isOpen: model.tab == tab, topRequest: model.topRequest) {
                        switch tab {
                        case .home: F1HomeView(model: model)
                        case .live: F1TimingIndex(model: model)
                        case .season: F1SeasonView(model: model)
                        case .catalog: F1DirectoryIndex(model: model, search: $currentSearch)
                        case .me: F1MeView(model: model)
                        }
                    }
                    .environment(\.f1IsShown, model.tab == tab && model.route == nil)
                    .refreshable { await model.load(force: true) }
                    .allowsHitTesting(model.tab == tab)
                    .accessibilityHidden(model.tab != tab)
                }
            }
        }
    }

    private var navigationBar: some View {
        F1NativeNavigationBar(selection: model.tab, turn: model.turn, colors: colors, reduceMotion: reduceMotion, select: { tab in
            model.choose(tab)
        }, exit: returnToFlashGram)
        .frame(height: 54).frame(maxWidth: F1Wide.bar)
        .padding(.horizontal, 13).padding(.bottom, GGCore.isMac ? 14 : 5)
    }

    private func routeTitle(_ route: F1Route) -> String {
        switch route {
        case let .event(id): return model.findEvent(id)?.name ?? GGStrings.Formula1.weekend
        case let .session(id): return model.findSession(id)?.1.title ?? GGStrings.Formula1.results
        case .timing, .timingSection: return GGStrings.Formula1.live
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
        } else if case let .timingSection(id, section) = route, let (event, session) = model.findSession(id) {
            F1LiveScreen(model: model, event: event, session: session, initialSection: section).padding(.bottom, 78)
        } else if route == .reaction {
            F1ReactionView(model: model)
        } else {
            ScrollView {
                F1PageStack {
                    switch route {
                    case let .event(id):
                        if let event = model.findEvent(id) { F1EventView(model: model, event: event) } else { F1Empty(text: GGStrings.Formula1.invalidLink, colors: colors) }
                    case let .session(id):
                        if let (event, session) = model.findSession(id) { F1SessionView(model: model, event: event, session: session) } else { F1Empty(text: GGStrings.Formula1.invalidLink, colors: colors) }
                    case .timing, .timingSection, .reaction: F1Empty(text: GGStrings.Formula1.invalidLink, colors: colors)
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
                    case .predictions: F1PredictionsView(model: model)
                    case .achievements: F1AchievementsView(model: model)
                    case .recap: F1RecapView(model: model)
                    case .simulator: F1ChampionshipView(model: model)
                    case .widgets: F1WidgetsView(model: model)
                    }
                }.padding(16).padding(.bottom, 68).frame(maxWidth: F1Wide.content).frame(maxWidth: .infinity)
            }
        }
    }
}

/// One tab's scroll, with its own entrance.
private struct F1TabPage<Content: View>: View {
    let isOpen: Bool
    let topRequest: Int
    @ViewBuilder let content: Content
    @State private var entrance = F1Entrance()

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                F1PageStack { content }
                    .padding(16).padding(.bottom, 68).frame(maxWidth: F1Wide.content)
                    .frame(maxWidth: .infinity).id("top")
            }
            .onChange(of: topRequest) { _ in
                if isOpen { withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo("top", anchor: .top) } }
            }
        }
        .environment(\.f1Entrance, entrance)
    }
}

struct F1HomeView: View {
    @ObservedObject var model: F1CenterModel
    private var colors: F1Colors { model.colors }
    private let columns = [GridItem(.adaptive(minimum: 78), spacing: 8)]
    private var completedSeason: Bool {
        guard let season = model.season, !season.partial, !season.events.isEmpty, !season.driverStandings.isEmpty else { return false }
        let races = season.events.compactMap(\.race).filter { !$0.cancelled }
        return !races.isEmpty && races.allSatisfy { ($0.end ?? $0.start.addingTimeInterval(3 * 3600)) <= Date() }
    }
    var body: some View {
        F1SectionTitle(completedSeason ? GGStrings.Formula1.seasonComplete : GGStrings.Formula1.home, detail: String(model.year) + " · " + GGStrings.Formula1.season)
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
            VStack(spacing: 14) {
                F1RaceHero(model: model, event: next.event, session: next.session)
                HStack {
                    F1Action(title: GGStrings.Formula1.weekend, symbol: "calendar", colors: colors, emphasized: true) { model.push(.event(next.event.id)) }
                    F1Action(title: GGStrings.Formula1.reminder, symbol: "bell", colors: colors) { model.push(.session(next.session.id)) }
                }
            }.f1Card()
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
        if let season = model.season, model.preferences.permitsSeason(season, now: Date()), !season.driverStandings.isEmpty {
            if completedSeason, let champion = season.driverStandings.first {
                F1StandingHero(entry: champion, colors: colors, year: season.year, eyebrow: GGStrings.Formula1.driverChampion) {
                    model.push(.driver(champion.id))
                }.frame(height: 298).f1Card()
                if model.fitsThreeCards, let constructor = season.teamStandings.first {
                    // Three cards of a size, side by side.
                    F1StandingHero(entry: constructor, colors: colors, year: season.year, eyebrow: GGStrings.Formula1.teamChampion) {
                        model.push(.team(constructor.id))
                    }.frame(height: 298).f1Card()
                } else if let constructor = season.teamStandings.first {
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
                        }.padding(14)
                        .background(alignment: .trailing) {
                            if let car = F1CarLibrary.car(constructor.id, year: season.year) {
                                F1CarStill(id: car.id, side: 900).frame(width: 250).opacity(0.32).offset(x: 24)
                            }
                        }
                        .background(colors.panel).clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    }.buttonStyle(F1PressStyle()).f1Card()
                }
            } else {
                F1SpotlightCarousel(model: model, season: season).f1Card()
            }
        }
        F1GarageStrip(colors: colors)
        if let season = model.season {
            if season.cached || season.partial { Label(season.cached ? GGStrings.Formula1.cached : GGStrings.Formula1.partial, systemImage: "clock").font(.caption).foregroundColor(colors.secondary) }
            if model.preferences.permitsSeason(season, now: Date()) {
                if completedSeason && (!model.preferences.favoritesDrivers.isEmpty || !model.preferences.favoritesTeams.isEmpty) {
                    F1SpotlightCarousel(model: model, season: season).f1Card()
                }
                if !season.driverStandings.isEmpty {
                    F1Card(colors: colors) {
                        Text(GGStrings.Formula1.standings).font(.headline)
                        F1PodiumCard(places: season.driverStandings.prefix(3).map { entry in
                            F1PodiumCard.Place(id: entry.id, name: entry.name, article: entry.driver?.infoURL, initials: entry.driver?.initials ?? "", detail: f1Points(entry.points), teamID: entry.teams.last?.id)
                        }, colors: colors) { model.push(.driver($0)) }
                        ForEach(season.driverStandings.dropFirst(3).prefix(2)) { entry in
                            Button { model.push(.driver(entry.id)) } label: {
                                F1StandingRow(entry: entry, colors: colors, leader: season.driverStandings.first?.points)
                            }.buttonStyle(F1PressStyle())
                        }
                        F1Action(title: GGStrings.Formula1.standings, symbol: "chart.bar.xaxis", colors: colors) { model.push(.standings) }
                    }
                }
            }
        }
        F1QuickGames(model: model)
        Button { model.choose(.live) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(GGStrings.Formula1.live).font(.system(size: 25, weight: .black))
                    Text(GGStrings.Formula1.replay + " · " + GGStrings.Formula1.weekend).font(.caption.weight(.medium)).foregroundColor(colors.secondary)
                    Image(systemName: "arrow.up.right").font(.system(size: 18, weight: .semibold)).foregroundColor(colors.accent)
                }
                Spacer(minLength: 0)
                F1CarStill(id: "ferrari", side: 900).frame(width: 214).padding(.trailing, -46).padding(.vertical, -4)
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background { F1HeroBackground(tint: colors.accent).clipShape(RoundedRectangle(cornerRadius: 24)) }
                .clipShape(RoundedRectangle(cornerRadius: 24))
        }.buttonStyle(F1PressStyle()).f1Card()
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
            F1Tile(GGStrings.Formula1.drivers, "person.2.fill", colors) { model.push(.drivers) }
            F1Tile(GGStrings.Formula1.teams, "flag.2.crossed", colors) { model.push(.teams) }
            F1Tile(GGStrings.Formula1.circuits, "map", colors) { model.push(.circuits) }
            F1Tile(GGStrings.Formula1.standings, "chart.bar.xaxis", colors) { model.push(.standings) }
            F1Tile(GGStrings.Formula1.calendar, "calendar", colors) { model.push(.calendar) }
            F1Tile(GGStrings.Formula1.news, "newspaper", colors) { model.push(.news) }
            F1Tile(GGStrings.Formula1.games, "gamecontroller.fill", colors) { model.push(.games) }
            F1Tile(GGStrings.Formula1.predictions, "trophy", colors) { model.push(.predictions) }
        }
        if let event = model.season?.events.last(where: { ($0.race?.start ?? .distantFuture) <= Date() }), let session = event.race {
            F1Card(colors: colors) {
                Button { model.push(.session(session.id)) } label: {
                    F1Row(title: event.name, subtitle: GGStrings.Formula1.debrief, symbol: "flag.checkered", colors: colors)
                }.buttonStyle(F1PressStyle())
            }
        }
        if let source = model.nextYear?.calendarSourceURL ?? model.season?.calendarSourceURL, let link = URL(string: source) {
            Link(GGStrings.Formula1.calendar + " · FIA / Formula 1", destination: link).font(.caption2)
        }
        if let season = model.season {
            Text(GGStrings.Formula1.updated + " · " + model.date(season.fetchedAt)).font(.caption2).foregroundColor(colors.secondary)
        }
        Text(GGStrings.Formula1.sourceInfo).font(.caption2).foregroundColor(colors.secondary)
    }
}

/// A square shortcut: a symbol over its name.
struct F1Tile: View {
    let title: String
    let symbol: String
    let colors: F1Colors
    let action: () -> Void
    init(_ title: String, _ symbol: String, _ colors: F1Colors, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.colors = colors; self.action = action
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 23, weight: .semibold)).foregroundColor(colors.accent).frame(height: 28)
                Text(title).font(.caption.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.78)
                    .frame(height: 30)
            }.padding(8).frame(maxWidth: .infinity, minHeight: 84)
                .background(LinearGradient(colors: [colors.accent.opacity(colors.dark ? 0.12 : 0.05), .clear], startPoint: .top, endPoint: .bottom),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(colors.panel))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(colors.primary.opacity(0.09)))
        }.buttonStyle(F1PressStyle())
    }
}

/// Race weekends with timing: the one that is on, the next one, then the replays from the latest back.
struct F1TimingIndex: View {
    @ObservedObject var model: F1CenterModel

    private struct Weekend: Identifiable {
        let event: F1Event
        let sessions: [F1Session]
        var id: String { event.id }
    }

    private func weekends(now: Date) -> (current: [Weekend], next: (F1Event, F1Session)?, past: [Weekend]) {
        var current: [Weekend] = [], past: [Weekend] = []
        for event in model.currentEvents {
            let timed = event.sessions.filter { $0.openF1Key != nil && !$0.cancelled && $0.start <= now }.sorted { $0.start > $1.start }
            guard !timed.isEmpty else { continue }
            if timed.contains(where: { !$0.endsBefore(now) }) {
                current.append(Weekend(event: event, sessions: timed))
            } else {
                past.append(Weekend(event: event, sessions: timed))
            }
        }
        return (current, model.next(now: now).map { ($0.event, $0.session) }, past.sorted { $0.sessions[0].start > $1.sessions[0].start })
    }

    var body: some View {
        let colors = model.colors
        let list = weekends(now: Date())
        F1SectionTitle(GGStrings.Formula1.live, detail: GGStrings.Formula1.gatewayInfo)
        ForEach(list.current) { weekend in card(weekend, isOn: true) }
        if let (event, session) = list.next {
            Button { model.push(.event(event.id)) } label: { F1RaceHero(model: model, event: event, session: session) }.buttonStyle(F1PressStyle())
        }
        if list.past.isEmpty && list.current.isEmpty {
            F1Empty(text: model.loading ? GGStrings.Formula1.loading : GGStrings.Formula1.unavailable, colors: colors)
        } else if !list.past.isEmpty {
            F1SectionTitle(GGStrings.Formula1.replay)
            ForEach(list.past) { weekend in card(weekend, isOn: false) }
        }
        F1Action(title: GGStrings.Formula1.preferences, symbol: "gearshape", colors: colors) { model.push(.preferences) }
    }

    private func card(_ weekend: Weekend, isOn: Bool) -> some View {
        let colors = model.colors, tint = colors.circuit(weekend.event.circuit)
        return F1Card(colors: colors) {
            Button { model.push(.event(weekend.event.id)) } label: {
                HStack(spacing: 14) {
                    F1CircuitArt(geometry: F1CircuitGeometry.match(weekend.event.circuit), tint: tint, dimensional: false).frame(width: 54, height: 46)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(weekend.event.name).font(.headline).multilineTextAlignment(.leading)
                        Text(weekend.event.circuit.locality + " · " + model.date(weekend.event.lastDate, time: false)).font(.caption.weight(.medium)).foregroundColor(tint)
                    }
                    Spacer(minLength: 4)
                    if isOn { F1LiveDot().foregroundColor(colors.accent) }
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundColor(colors.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(F1PressStyle())
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(weekend.sessions) { session in
                        let isLive = !session.endsBefore(Date())
                        Button { model.push(.timing(session.id)) } label: {
                            Label(session.title, systemImage: isLive ? "waveform.path" : "play.fill").font(.caption.weight(.bold))
                                .padding(.horizontal, 13).frame(height: 36)
                                .foregroundColor(isLive || session.kind == .race ? .white : colors.primary)
                                .background(Capsule().fill(isLive || session.kind == .race
                                    ? AnyShapeStyle(LinearGradient(colors: [.racing(0xff6a3c), .racing(0xe0201b)], startPoint: .topLeading, endPoint: .bottomTrailing))
                                    : AnyShapeStyle(colors.subtle)))
                        }.buttonStyle(F1PressStyle())
                    }
                }.padding(.horizontal, 16)
            }.padding(.horizontal, -16)
        }
    }
}
