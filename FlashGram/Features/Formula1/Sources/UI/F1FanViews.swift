import SwiftUI
import UIKit
import GGFormula1Core
import GGCore

struct F1ProfileView: View {
    @ObservedObject var model: F1CenterModel
    let driver: F1Driver?
    let team: F1Team?
    @State private var races: [F1JSON] = []
    @State private var years: [Int] = []
    @State private var loading = false
    @State private var failed = false
    @State private var compareID = ""
    @State private var share: F1ShareImage?
    @State private var media: F1ProfileMedia?
    @State private var portrait: UIImage?
    @State private var showPortrait = false
    @Environment(\.f1FullScreen) private var fullScreen
    private var id: String { driver?.id ?? team?.id ?? "" }
    private var name: String { driver?.name ?? team?.name ?? "" }
    private var results: [F1Result] { races.flatMap { $0["Results"].list.compactMap(F1Result.init) } }
    private var allowed: Bool { model.season.map { model.preferences.permitsSeason($0, now: Date()) } ?? false }

    private var isFavorite: Bool { driver != nil ? model.preferences.favoritesDrivers.contains(id) : model.preferences.favoritesTeams.contains(id) }

    private var favorite: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.spring(response: 0.3, dampingFraction: 0.5)) {
                if driver != nil { model.toggleDriver(id) } else { model.toggleTeam(id) }
            }
        } label: {
            Image(systemName: isFavorite ? "star.fill" : "star").font(.system(size: 19, weight: .semibold))
                .foregroundColor(isFavorite ? .racing(0xffc83d) : .white).scaleEffect(isFavorite ? 1.12 : 1)
                .frame(width: 44, height: 44).f1Glass(interactive: true)
        }.buttonStyle(F1PressStyle()).accessibilityLabel(Text(GGStrings.Formula1.favorites)).accessibilityAddTraits(isFavorite ? .isSelected : [])
    }

    var body: some View {
        let colors = model.colors
        let entry = (driver != nil ? model.season?.driverStandings : model.season?.teamStandings)?.first { $0.id == id }
        let tint = colors.team(team?.id ?? (allowed ? entry?.teams.last?.id : nil))
        let constructor = team?.id ?? (allowed ? entry?.teams.last?.id : nil)
        let car = F1CarLibrary.car(constructor, year: model.year)
        VStack(alignment: .leading, spacing: 12) {
            ZStack(alignment: .bottomLeading) {
                F1HeroBackground(tint: tint)
                GeometryReader { size in
                    if driver != nil {
                        Text(driver?.number ?? "").font(.system(size: 148, weight: .black, design: .monospaced))
                            .foregroundColor(tint.opacity(0.19)).position(x: size.size.width * 0.62, y: 80)
                        Group {
                            if showPortrait {
                                F1RacingPhoto(article: driver?.infoURL, isDriver: true, teamID: constructor, tint: tint)
                            } else {
                                F1RenderedArtwork(isDriver: true, teamID: constructor, tint: tint)
                            }
                        }
                        .frame(width: size.size.width * 0.79, height: size.size.height * 0.86)
                        .position(x: size.size.width * 0.68, y: size.size.height * 0.57)
                    } else {
                        if let car {
                            Text(car.chassis).font(.system(size: 104, weight: .black)).italic().lineLimit(1).minimumScaleFactor(0.4)
                                .foregroundColor(.white.opacity(0.08)).padding(.horizontal, 12)
                                .position(x: size.size.width * 0.5, y: size.size.height * 0.40)
                            Button { fullScreen?(F1CarViewer(car: car, colors: colors)) } label: {
                                F1CarStill(id: car.id, side: 1536).frame(width: size.size.width * 1.04)
                            }.buttonStyle(F1PressStyle()).position(x: size.size.width * 0.5, y: size.size.height * 0.53)
                                .accessibilityLabel(Text(GGStrings.Formula1.carModel))
                        } else {
                            F1RacingPhoto(article: F1PhotoCatalog.carArticle(teamID: constructor, year: model.year), isDriver: false, teamID: constructor, tint: tint)
                                .frame(width: size.size.width * 0.94, height: size.size.height * 0.53)
                                .position(x: size.size.width * 0.5, y: size.size.height * 0.57)
                        }
                    }
                }
                LinearGradient(colors: [.black.opacity(driver == nil ? 0.3 : 0.76), .black.opacity(0.12), .clear], startPoint: .leading, endPoint: .trailing)
                    .allowsHitTesting(false)
                VStack(alignment: .leading, spacing: 8) {
                    if let number = driver?.number {
                        Text("#" + number).font(.system(size: 30, weight: .heavy, design: .monospaced)).foregroundColor(tint)
                    }
                    Text(name).f1Display(driver == nil ? 28 : 25).lineLimit(2).minimumScaleFactor(0.6)
                        .frame(maxWidth: driver == nil ? 270 : 206, alignment: .leading)
                    if let nationality = driver?.nationality ?? team?.nationality { Text(nationality).font(.subheadline.weight(.semibold)) }
                    Spacer()
                    if allowed {
                        HStack(spacing: 14) {
                            F1Metric(title: GGStrings.Formula1.position, value: entry?.positionText ?? "—", tint: .white, size: 29)
                            F1Metric(title: GGStrings.Formula1.wins, value: entry?.wins.map(String.init) ?? "—", tint: .white, size: 29)
                            if driver == nil { F1Metric(title: GGStrings.Formula1.points, value: f1Points(entry?.points), tint: tint, size: 32) }
                        }.frame(maxWidth: driver == nil ? .infinity : 128)
                        if driver != nil {
                            VStack(alignment: .leading, spacing: 2) {
                                F1CountUp(value: entry?.points).font(.system(size: 47, weight: .black, design: .monospaced)).foregroundColor(tint)
                                Text(GGStrings.Formula1.points).font(.caption.weight(.semibold)).foregroundColor(.white.opacity(0.65))
                            }.accessibilityElement(children: .combine)
                        }
                    }
                }.padding(20).allowsHitTesting(false)
            }.frame(height: driver == nil ? 330 : 390).foregroundColor(.white)
                .overlay(alignment: .topTrailing) { favorite.padding(14) }
                .clipShape(RoundedRectangle(cornerRadius: 27, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 27, style: .continuous).strokeBorder(tint.opacity(0.3)))
                .f1Reveal()
            if driver != nil {
                HStack(spacing: 10) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.23)) { showPortrait.toggle() }
                    } label: {
                        Label(showPortrait ? GGStrings.Formula1.driverRender : GGStrings.Formula1.driverPhoto,
                              systemImage: showPortrait ? "person.crop.rectangle" : "photo")
                            .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 42).f1Glass(interactive: true)
                    }.buttonStyle(F1PressStyle())
                    if car != nil {
                        Button { if let car { fullScreen?(F1CarViewer(car: car, colors: colors)) } } label: {
                            Label(GGStrings.Formula1.carModel, systemImage: "cube.transparent").font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 42).f1Glass(interactive: true)
                        }.buttonStyle(F1PressStyle())
                    }
                }
                if let birth = driver?.birth { Text(GGStrings.Formula1.born + " " + birth).font(.caption).foregroundColor(colors.secondary) }
            } else if car != nil {
                F1Action(title: GGStrings.Formula1.carModel, symbol: "cube.transparent", colors: colors, emphasized: true) { if let car { fullScreen?(F1CarViewer(car: car, colors: colors)) } }
            }
        }
        if let media, let image = portrait {
            F1Card(colors: colors) {
                HStack(spacing: 12) {
                    if driver != nil {
                        Image(uiImage: image).resizable().scaledToFill().frame(width: 62, height: 72, alignment: .top).clipShape(RoundedRectangle(cornerRadius: 12))
                    } else {
                        // A team's picture is its logo, drawn for a light page.
                        Image(uiImage: image).resizable().scaledToFit().padding(9).frame(width: 96, height: 62).background(.white, in: RoundedRectangle(cornerRadius: 12))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(name).font(.headline)
                        if let nationality = driver?.nationality ?? team?.nationality { Text(nationality).font(.caption).foregroundColor(colors.secondary) }
                        if let credit = media.credit, let source = media.photoSource {
                            Link(credit, destination: source).font(.caption2).foregroundColor(colors.secondary).lineLimit(2)
                        }
                    }
                    Spacer()
                }
            }
        }
        if allowed, let season = model.season {
            let entry = (driver != nil ? season.driverStandings : season.teamStandings).first { $0.id == id }
            if !results.isEmpty {
                F1Card(colors: colors) {
                    HStack {
                        F1Metric(title: GGStrings.Formula1.starts, value: String(results.count), tint: tint)
                        F1Metric(title: GGStrings.Formula1.podiums, value: String(results.filter { (1...3).contains($0.position ?? 0) }.count), tint: tint)
                        F1Metric(title: GGStrings.Formula1.grid + " P1", value: String(results.filter { $0.grid == 1 }.count), tint: tint)
                    }
                }
            }
            if driver != nil, let entry {
                F1Card(colors: colors) {
                    Text(GGStrings.Formula1.roster).font(.headline)
                    ForEach(entry.teams) { team in
                        Button { model.push(.team(team.id)) } label: { F1Row(title: team.name, symbol: "flag.2.crossed", colors: colors) }.buttonStyle(F1PressStyle())
                    }
                }
                F1Card(colors: colors) {
                    Text(GGStrings.Formula1.battle).font(.headline)
                    Picker(GGStrings.Formula1.choose, selection: $compareID) {
                        Text(GGStrings.Formula1.choose).tag("")
                        ForEach(season.drivers.filter { $0.id != id }) { other in Text(other.name).tag(other.id) }
                    }
                    if let other = season.driverStandings.first(where: { $0.id == compareID }) {
                        HStack {
                            metric(name, f1Points(entry.points))
                            metric(other.name, f1Points(other.points))
                        }
                        Text(GGStrings.Formula1.points).font(.caption).foregroundColor(colors.secondary)
                    }
                }
            } else if let team {
                let lineup = season.driverStandings.filter { $0.teams.contains(where: { $0.id == team.id }) }
                F1Card(colors: colors) {
                    Text(GGStrings.Formula1.roster).font(.headline)
                    ForEach(lineup) { row in
                        Button { model.push(.driver(row.id)) } label: { F1Row(title: row.name, detail: f1Points(row.points), colors: colors) }.buttonStyle(F1PressStyle())
                    }
                }
            }
            if loading { ProgressView().frame(maxWidth: .infinity) }
            if failed { Text(GGStrings.Formula1.partial).foregroundColor(colors.secondary) }
            if !races.isEmpty {
                let points = races.map { $0["Results"].list.compactMap { $0["points"].double }.reduce(0, +) }
                F1Card(colors: colors) {
                    Text(GGStrings.Formula1.points).font(.headline)
                    F1PointsBars(values: points, tint: tint)
                }
                F1Card(colors: colors) {
                    Text(GGStrings.Formula1.season).font(.headline)
                    ForEach(Array(races.enumerated()), id: \.offset) { _, race in
                        let round = race["round"].int
                        let rows = race["Results"].list.compactMap(F1Result.init)
                        Button {
                            if let round { model.push(.event("\(season.year)-\(round)")) }
                        } label: {
                            F1Row(title: race["raceName"].text ?? "—", subtitle: rows.map { $0.driver.initials + " P" + ($0.positionText ?? "—") }.joined(separator: " · "), detail: f1Points(rows.compactMap(\.points).reduce(0, +)), colors: colors)
                        }.buttonStyle(F1PressStyle())
                    }
                }
            }
            if !years.isEmpty {
                F1Card(colors: colors) {
                    Text(GGStrings.Formula1.career).font(.headline)
                    Text(years.map(String.init).joined(separator: " · ")).font(.subheadline).foregroundColor(colors.secondary)
                }
            }
            F1Action(title: GGStrings.Formula1.share, symbol: "square.and.arrow.up", colors: colors) {
                share = F1ShareImage(title: name, subtitle: String(model.year), lines: [GGStrings.Formula1.points + " " + f1Points(entry?.points), GGStrings.Formula1.position + " " + (entry?.positionText ?? "—"), GGStrings.Formula1.wins + " " + (entry?.wins.map(String.init) ?? "—")], source: GGStrings.Formula1.seasonSource, colors: colors)
                model.edit({ $0.sharedCount += 1 }, publish: false)
            }
        } else {
            F1Empty(text: GGStrings.Formula1.hidden, colors: colors)
            F1Action(title: GGStrings.Formula1.revealSeason, symbol: "eye", colors: colors) { model.edit { $0.preferences.revealedSeasons.insert(model.year) } }
        }
        if let media, let bio = media.biography, !bio.isEmpty {
            F1Card(colors: colors) {
                F1SectionTitle(GGStrings.Formula1.about)
                Text(bio).font(.body).foregroundColor(colors.primary).lineSpacing(4)
                Link("Wikipedia · CC BY-SA", destination: media.article).font(.caption)
            }
        }
        if let raw = driver?.infoURL ?? team?.infoURL, let url = URL(string: raw), ["http","https"].contains(url.scheme ?? "") {
            Link(GGStrings.Formula1.openSource, destination: url)
        }
        Text(GGStrings.Formula1.seasonSource).font(.caption).foregroundColor(colors.secondary)
        .task(id: driver?.infoURL ?? team?.infoURL) {
            guard let article = driver?.infoURL ?? team?.infoURL else { return }
            let loaded = await model.repository.profileMedia(article: article)
            guard !Task.isCancelled else { return }
            media = loaded
            if let data = loaded?.image { portrait = await F1Pictures.image(data, key: article, side: 300) }
        }
        .task(id: allowed) {
            model.edit({ state in if driver != nil { state.viewedDrivers.insert(id) } else { state.viewedTeams.insert(id) } }, publish: false)
            guard allowed else { return }
            loading = true
            async let raceData = try? model.repository.seasonResults(year: model.year, driverID: driver?.id, teamID: team?.id)
            async let careerData = try? model.repository.career(driverID: driver?.id, teamID: team?.id)
            let (r,c) = await (raceData,careerData)
            guard !Task.isCancelled else { return }
            races = r ?? []; years = (c ?? []).compactMap { $0["season"].int }.sorted(by: >); failed = r == nil || c == nil; loading = false
        }
        .sheet(item: $share) { F1ShareSheet(image: $0.image) }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(value).font(.title2.bold().monospacedDigit()).lineLimit(2).minimumScaleFactor(0.65)
            Text(title).font(.caption).foregroundColor(model.colors.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct F1MeView: View {
    @ObservedObject var model: F1CenterModel
    var body: some View {
        let colors = model.colors
        F1SectionTitle(GGStrings.Formula1.me)
        F1Card(colors: colors) {
            Button { model.push(.games) } label: {
                let earned = model.fan.achievementProgress(now: Date()).filter { $0.0 >= $0.1 }.count
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(GGStrings.Formula1.games).font(.system(size: 23, weight: .black))
                        Text("\(earned)/\(model.fan.achievementProgress(now: Date()).count) · " + GGStrings.Formula1.achievements).font(.caption.weight(.medium)).foregroundColor(colors.secondary)
                    }
                    Spacer(minLength: 3)
                    HStack(spacing: -12) {
                        F1Medal(symbol: "bolt.fill", tint: .racing(0xbfc6cf))
                        F1Medal(symbol: "flag.checkered", tint: .racing(0xeaca72))
                        F1Medal(symbol: "book.fill", tint: .racing(0xc38b60))
                    }.frame(width: 118, height: 57)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundColor(colors.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(F1PressStyle())
            HStack {
                VStack(alignment: .leading) {
                    Text(String(model.fan.streak(now: Date()))).font(.title.bold())
                    Text(GGStrings.Formula1.streak).font(.caption).foregroundColor(colors.secondary)
                }
                Spacer()
                VStack(alignment: .trailing) {
                    Text(model.fan.bestReaction.map { String(format: "%.0f ms", $0 * 1000) } ?? "—").font(.title.bold())
                    Text(GGStrings.Formula1.best).font(.caption).foregroundColor(colors.secondary)
                }
            }
        }
        F1Card(colors: colors) {
            ForEach([(GGStrings.Formula1.quiz, "questionmark.circle", F1Route.quiz), (GGStrings.Formula1.reaction, "bolt.fill", .reaction), (GGStrings.Formula1.predictions, "trophy", .predictions), (GGStrings.Formula1.achievements, "medal", .achievements), (GGStrings.Formula1.recap, "chart.bar", .recap), (GGStrings.Formula1.widgets, "rectangle.split.2x2", .widgets), (GGStrings.Formula1.preferences, "gearshape", .preferences)], id: \.0) { title, icon, route in
                Button { model.push(route) } label: { F1Row(title: title, symbol: icon, colors: colors) }.buttonStyle(F1PressStyle())
            }
        }
        if let saved = model.fan.savedRaces, !saved.isEmpty {
            F1Card(colors: colors) {
                Text(GGStrings.Formula1.history).font(.headline)
                ForEach(saved.values.sorted { $0.date > $1.date }) { race in
                    Button { model.open(F1DeepLink(route: "session", sessionID: race.id)) } label: {
                        F1Row(title: race.eventName, subtitle: model.date(race.date, time: false), symbol: "bookmark.fill", colors: colors)
                    }.buttonStyle(F1PressStyle())
                }
            }
        }
        F1Card(colors: colors) {
            Text(GGStrings.Formula1.favorites).font(.headline)
            if let season = model.season {
                ForEach(season.drivers.filter { model.preferences.favoritesDrivers.contains($0.id) }) { driver in
                    Button { model.push(.driver(driver.id)) } label: { F1Row(title: driver.name, symbol: "star.fill", colors: colors) }.buttonStyle(F1PressStyle())
                }
                ForEach(season.teams.filter { model.preferences.favoritesTeams.contains($0.id) }) { team in
                    Button { model.push(.team(team.id)) } label: { F1Row(title: team.name, symbol: "star.fill", colors: colors) }.buttonStyle(F1PressStyle())
                }
            }
            F1Action(title: GGStrings.Formula1.choose, symbol: "person.2", colors: colors) { model.choose(.catalog) }
        }
    }
}

struct F1PreferencesView: View {
    @ObservedObject var model: F1CenterModel
    @State private var gatewayStatus: String?
    @State private var registrationKey = ""
    var body: some View {
        let colors = model.colors
        F1Card(colors: colors) {
            Text(GGStrings.Formula1.spoilers).font(.headline)
            Picker(GGStrings.Formula1.spoilers, selection: model.binding(\.spoiler)) {
                Text(GGStrings.Formula1.show).tag(F1SpoilerMode.show); Text(GGStrings.Formula1.manual).tag(F1SpoilerMode.manual); Text(GGStrings.Formula1.timed).tag(F1SpoilerMode.timed)
            }.pickerStyle(.menu)
            if model.preferences.spoiler == .timed {
                Stepper(GGStrings.Formula1.hours + " \(model.preferences.spoilerHours)", value: model.binding(\.spoilerHours), in: 1...168)
            }
            Toggle(GGStrings.Formula1.hideLive, isOn: model.binding(\.hideLive))
        }
        F1Card(colors: colors) {
            Text(GGStrings.Formula1.timeZone).font(.headline)
            Picker(GGStrings.Formula1.timeZone, selection: model.binding(\.timeZone)) {
                Text(GGStrings.Formula1.device).tag("device"); Text(GGStrings.Formula1.trackTime).tag("track"); Text("UTC").tag("utc")
            }.pickerStyle(.menu)
            Toggle("°F", isOn: model.binding(\.fahrenheit))
            Toggle("mph", isOn: model.binding(\.mph))
            Toggle(GGStrings.Formula1.compact, isOn: model.binding(\.compactTower))
            Text(GGStrings.Formula1.delay + " · \(model.preferences.tvDelay) s").font(.headline)
            Slider(value: Binding(get: { Double(model.preferences.tvDelay) }, set: { value in model.edit { $0.preferences.tvDelay = Int(value.rounded()) } }), in: 0...120, step: 1)
        }
        F1Card(colors: colors) {
            Text(GGStrings.Formula1.reminders).font(.headline)
            Stepper(GGStrings.Formula1.minutes + " \(model.preferences.reminderMinutes)", value: model.binding(\.reminderMinutes), in: 5...120, step: 5)
                .onChange(of: model.preferences.reminderMinutes) { _ in
                    Task { await F1Reminders.reconcile(account: model.account, events: model.currentEvents, preferences: model.preferences) }
                }
            Toggle(GGStrings.Formula1.liveAlerts, isOn: model.binding(\.liveAlerts))
            F1Action(title: GGStrings.Formula1.widgets, symbol: "rectangle.split.2x2", colors: colors) { model.push(.widgets) }
        }
        F1Card(colors: colors) {
            Text(GGStrings.Formula1.gateway).font(.headline)
            TextField("https://", text: model.binding(\.gateway)).textInputAutocapitalization(.never).autocorrectionDisabled()
                .padding(12).background(RoundedRectangle(cornerRadius: 12).fill(colors.subtle))
            Text(GGStrings.Formula1.gatewayInfo).font(.caption).foregroundColor(colors.secondary)
            F1Action(title: GGStrings.Formula1.refresh, symbol: "antenna.radiowaves.left.and.right", colors: colors) {
                Task {
                    gatewayStatus = GGStrings.Formula1.connecting
                    do {
                        let result = try await model.repository.liveCapabilities(gateway: model.preferences.gateway)
                        gatewayStatus = result["live"].bool == true ? GGStrings.Formula1.running : result["replay"].bool == true ? GGStrings.Formula1.testReplay : GGStrings.Formula1.denied
                    } catch { gatewayStatus = GGStrings.Formula1.unavailable }
                }
            }
            if let gatewayStatus { Text(gatewayStatus).font(.caption).foregroundColor(colors.secondary) }
            Text(GGStrings.Formula1.pushInfo).font(.caption).foregroundColor(colors.secondary)
            SecureField(GGStrings.Formula1.pushKey, text: $registrationKey).padding(12).background(RoundedRectangle(cornerRadius: 12).fill(colors.subtle))
            F1Action(title: GGStrings.Formula1.savePushKey, symbol: "key", colors: colors) {
                model.notice = F1PushManager.shared.saveSecret(registrationKey, account: model.account) ? GGStrings.Formula1.done : GGStrings.Formula1.unavailable
            }
            .onAppear { registrationKey = F1PushManager.shared.secret(account: model.account) }
            Text(GGStrings.Formula1.newsFeed).font(.headline)
            TextField("https://www.motorsport.com/rss/f1/news/", text: model.binding(\.newsFeed))
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .padding(12).background(RoundedRectangle(cornerRadius: 12).fill(colors.subtle))
        }
        F1Card(colors: colors) {
            F1Action(title: GGStrings.Formula1.cache, symbol: "trash", colors: colors) {
                Task { await model.repository.clearCache(); model.notice = GGStrings.Formula1.done }
            }
            Text(GGStrings.Formula1.sources).font(.headline)
            ForEach([("Jolpica F1", "https://github.com/jolpica/jolpica-f1"), ("OpenF1", "https://openf1.org/docs/"), ("Open-Meteo", "https://open-meteo.com/"), ("Motorsport RSS", "https://www.motorsport.com/rss/")], id: \.0) { label, raw in
                if let url = URL(string: raw) { Link(label, destination: url) }
            }
            Text(GGStrings.Formula1.sourceInfo).font(.caption).foregroundColor(colors.secondary)
        }
    }
}

struct F1NewsView: View {
    @ObservedObject var model: F1CenterModel
    @State private var filter = ""
    var body: some View {
        let colors = model.colors
        if model.preferences.spoiler != .show || model.preferences.hideLive {
            F1Empty(text: GGStrings.Formula1.hidden, colors: colors)
        } else {
            TextField(GGStrings.Formula1.search, text: $filter).padding(12).background(RoundedRectangle(cornerRadius: 12).fill(colors.panel))
            if model.news.isEmpty {
                F1Empty(text: model.newsError ? GGStrings.Formula1.unavailable : GGStrings.Formula1.loading, colors: colors)
            }
            ForEach(model.news.filter { filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter) }) { item in
                Link(destination: item.url) {
                    F1Card(colors: colors) {
                        Text(item.title).font(.headline).foregroundColor(colors.primary)
                        Text(item.source + (item.date.map { " · " + model.date($0) } ?? "")).font(.caption).foregroundColor(colors.secondary)
                    }
                }
            }
            F1Action(title: GGStrings.Formula1.refresh, symbol: "arrow.clockwise", colors: colors) { Task { await model.loadNews(force: true) } }
            .task { await model.loadNews() }
        }
    }
}

struct F1QuizView: View {
    @ObservedObject var model: F1CenterModel
    @State private var day = F1Quiz.dayKey(Date())
    @State private var questionIndex = 0
    @State private var share: F1ShareImage?
    private var questions: [F1QuizQuestion] { F1Quiz.daily(day) }
    private var answers: [String: Int] { model.fan.quizAnswers[day] ?? [:] }

    var body: some View {
        let colors = model.colors
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(GGStrings.Formula1.quiz.uppercased()).font(.caption.weight(.heavy)).tracking(1.4).foregroundColor(colors.accent)
                    Text(model.date(Date(), time: false)).font(.headline)
                }
                Spacer()
                HStack(spacing: 5) {
                    ForEach(questions.indices,id: \.self) { index in
                        Capsule().fill(index == questionIndex ? colors.accent : (answers[questions[index].id] != nil ? colors.primary : colors.subtle))
                            .frame(width: index == questionIndex ? 22 : 12, height: 5)
                    }
                }.accessibilityHidden(true)
            }
            if questions.indices.contains(questionIndex) {
                let question = questions[questionIndex]
                let chosen = answers[question.id]
                Text("\(questionIndex + 1) / \(questions.count)").font(.caption.weight(.heavy).monospacedDigit()).foregroundColor(colors.accent)
                Text(questionText(question.questionKey)).font(.system(size: 28, weight: .heavy)).fixedSize(horizontal: false, vertical: true)
                ForEach(question.options.indices, id: \.self) { index in
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            model.edit { _ = $0.answer(day: day, question: question, option: index) }
                        }
                        UISelectionFeedbackGenerator().selectionChanged()
                    } label: {
                        HStack(spacing: 14) {
                            Text(String(UnicodeScalar(65 + index) ?? "A")).font(.headline.monospacedDigit())
                                .frame(width: 34,height: 34).background(colors.subtle,in: RoundedRectangle(cornerRadius: 9))
                            Text(question.options[index]).font(.headline).multilineTextAlignment(.leading)
                            Spacer(minLength: 4)
                            if chosen != nil {
                                if index == question.answer { Image(systemName: "checkmark.circle.fill").foregroundColor(.green) }
                                else if chosen == index { Image(systemName: "xmark.circle.fill").foregroundColor(.red) }
                            }
                        }.padding(13).frame(minHeight: 57)
                            .background(colors.panel, in: RoundedRectangle(cornerRadius: 17))
                            .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(chosen != nil && index == question.answer ? .green.opacity(0.65) : colors.subtle))
                    }.buttonStyle(F1PressStyle()).disabled(chosen != nil)
                }
                if let chosen {
                    Text((chosen == question.answer ? GGStrings.Formula1.correct : GGStrings.Formula1.incorrect) + " · " + question.options[question.answer])
                        .font(.subheadline.weight(.medium)).foregroundColor(chosen == question.answer ? .green : colors.secondary)
                    F1Action(title: questionIndex == questions.count - 1 ? GGStrings.Formula1.results : GGStrings.Formula1.nextQuestion, symbol: "arrow.right", colors: colors, emphasized: true) {
                        withAnimation(.easeInOut(duration: 0.2)) { questionIndex += 1 }
                    }
                }
            } else {
                F1Card(colors: colors) {
                    Image(systemName: "medal.fill").font(.system(size: 54)).foregroundColor(colors.accent)
                    Text("\(model.fan.quizScore(day: day))/\(questions.count)").font(.system(size: 56, weight: .black, design: .monospaced))
                    Text(GGStrings.Formula1.correct).font(.headline)
                    Text(GGStrings.Formula1.streak + " \(model.fan.streak(now: Date()))").foregroundColor(colors.secondary)
                    F1Action(title: GGStrings.Formula1.share, symbol: "square.and.arrow.up", colors: colors, emphasized: true) {
                        share = F1ShareImage(title: GGStrings.Formula1.quiz, subtitle: day, lines: ["\(model.fan.quizScore(day: day))/5", GGStrings.Formula1.streak + " \(model.fan.streak(now: Date()))"], source: "FlashGram", colors: colors)
                        model.edit({ $0.sharedCount += 1 }, publish: false)
                    }
                }
            }
        }
        .padding(2)
        .onAppear { questionIndex = questions.firstIndex { answers[$0.id] == nil } ?? questions.count }
        .sheet(item: $share) { F1ShareSheet(image: $0.image) }
    }

    private func questionText(_ key: Int) -> String {
        let titles = [GGStrings.Formula1.quiz0,GGStrings.Formula1.quiz1,GGStrings.Formula1.quiz2,GGStrings.Formula1.quiz3,GGStrings.Formula1.quiz4,GGStrings.Formula1.quiz5,GGStrings.Formula1.quiz6,GGStrings.Formula1.quiz7,GGStrings.Formula1.quiz8,GGStrings.Formula1.quiz9,GGStrings.Formula1.quiz10,GGStrings.Formula1.quiz11,GGStrings.Formula1.quiz12,GGStrings.Formula1.quiz13,GGStrings.Formula1.quiz14]
        return titles.indices.contains(key) ? titles[key] : GGStrings.Formula1.quiz
    }
}

struct F1ReactionView: View {
    @ObservedObject var model: F1CenterModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var lights = 0
    @State private var state = 0
    @State private var goAt: TimeInterval = 0
    @State private var result = 0.0
    @State private var round: Task<Void, Never>?
    @State private var share: F1ShareImage?
    var body: some View {
        let colors = model.colors
        VStack(alignment: .leading, spacing: 20) {
            Text(GGStrings.Formula1.reaction.uppercased())
                .font(.system(size: 34, weight: .black)).tracking(-0.9)
            Button(action: tap) {
                VStack(spacing: 22) {
                    F1StartLights(lights: lights, fullGantry: true)
                        .frame(maxWidth: 460)
                    Text(state == 1 ? GGStrings.Formula1.reactionReady : state == 2 ? GGStrings.Formula1.reactionGo : state == 3 ? String(format: "%.0f ms", result * 1000) : state == 4 ? GGStrings.Formula1.falseStart : GGStrings.Formula1.reactionTap)
                        .font(.system(size: state == 3 ? 49 : 23, weight: .heavy))
                        .foregroundColor(state == 2 ? .green : state == 4 ? colors.accent : colors.primary)
                        .multilineTextAlignment(.center).lineLimit(3)
                    if state >= 3 { Text(GGStrings.Formula1.reactionTap).font(.subheadline.weight(.medium)).foregroundColor(colors.secondary) }
                    Text(GGStrings.Formula1.best + " · " + (model.fan.bestReaction.map { String(format: "%.0f ms", $0 * 1000) } ?? "—")).font(.subheadline.weight(.semibold)).foregroundColor(colors.secondary)
                    Spacer(minLength: 0)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }.buttonStyle(F1PressStyle())
            if state == 3 {
                F1Action(title: GGStrings.Formula1.share, symbol: "square.and.arrow.up", colors: colors) {
                    share = F1ShareImage(title: GGStrings.Formula1.reaction, subtitle: GGStrings.Formula1.best, lines: [String(format: "%.0f ms", result * 1000)], source: "FlashGram", colors: colors)
                    model.edit({ $0.sharedCount += 1 }, publish: false)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onDisappear { round?.cancel(); round = nil }
        .onChange(of: scenePhase) { phase in if phase != .active { round?.cancel(); round = nil; lights = 0; state = 0 } }
        .sheet(item: $share) { F1ShareSheet(image: $0.image) }
    }

    private func tap() {
        if state == 1 {
            round?.cancel(); lights = 0; state = 4
            model.edit({ $0.falseStarts += 1 }, publish: false)
        } else if state == 2 {
            result = ProcessInfo.processInfo.systemUptime - goAt
            state = 3
            model.edit { $0.recordReaction(seconds: result) }
        } else {
            round?.cancel(); state = 1; lights = 0
            round = Task { @MainActor in
                // The real procedure: a light a second, and once all five are on they go out after a moment nobody can guess.
                let start = ProcessInfo.processInfo.systemUptime
                for index in 1...5 {
                    guard await Self.wait(until: start + Double(index)) else { return }
                    lights = index
                }
                guard await Self.wait(until: start + 5 + Double.random(in: 0.6...3.2)) else { return }
                lights = 0; goAt = ProcessInfo.processInfo.systemUptime; state = 2
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }
    }

    /// Waits for a moment rather than a length, so the lights keep an even beat. False when the round is over.
    private static func wait(until time: TimeInterval) async -> Bool {
        let left = time - ProcessInfo.processInfo.systemUptime
        if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000)) }
        return !Task.isCancelled
    }
}

struct F1PredictionsView: View {
    @ObservedObject var model: F1CenterModel
    @State private var selectedID = ""
    @State private var choices = ["", "", ""]
    private var upcoming: [F1Session] {
        model.currentEvents.flatMap(\.sessions).filter { $0.isUpcoming(at: Date()) && [.race, .qualifying, .sprint].contains($0.kind) && $0.hasTime }.sorted { $0.start < $1.start }
    }
    var body: some View {
        let colors = model.colors
        F1Card(colors: colors) {
            Text(GGStrings.Formula1.predictions).font(.title2.bold())
            Picker(GGStrings.Formula1.session, selection: $selectedID) {
                Text(GGStrings.Formula1.choose).tag("")
                ForEach(upcoming.prefix(8)) { session in
                    Text((model.findEvent(session.eventID)?.name ?? "") + " · " + session.title).tag(session.id)
                }
            }
            if let session = upcoming.first(where: { $0.id == selectedID }) {
                Text(model.date(session.start, session: session)).font(.caption).foregroundColor(colors.secondary)
                ForEach(0..<3, id: \.self) { index in
                    Picker("P\(index + 1)", selection: $choices[index]) {
                        Text(GGStrings.Formula1.choose).tag("")
                        ForEach(model.season?.drivers ?? []) { driver in Text(driver.name).tag(driver.id) }
                    }.pickerStyle(.menu)
                }
                F1Action(title: GGStrings.Formula1.save, symbol: "checkmark", colors: colors, emphasized: true) {
                    guard let prediction = F1Prediction(eventID: session.id, choices: choices, now: Date(), start: session.start) else { model.notice = GGStrings.Formula1.predictionLocked; return }
                    model.edit { $0.predictions[session.id] = prediction }
                    model.notice = GGStrings.Formula1.done
                }.disabled(Set(choices).count != 3 || choices.contains(""))
                Text("P1/P2/P3 · 5 / 2 / 0 · 15").font(.caption).foregroundColor(colors.secondary)
            } else {
                Text(GGStrings.Formula1.noEvents).font(.subheadline).foregroundColor(colors.secondary)
            }
        }
        ForEach(model.fan.predictions.values.sorted { $0.created > $1.created }, id: \.eventID) { prediction in
            F1Card(colors: colors) {
                Text(model.findSession(prediction.eventID).map { $0.0.name + " · " + $0.1.title } ?? prediction.eventID).font(.headline)
                ForEach(Array(prediction.choices.enumerated()), id: \.offset) { index, choice in
                    Text("P\(index+1) · " + (model.season?.drivers.first(where: { $0.id == choice })?.name ?? choice))
                }
                if let session = model.findSession(prediction.eventID), model.preferences.permits(session: session.1, now: Date(), live: false) {
                    Text(prediction.score.map { "\($0)/15" } ?? GGStrings.Formula1.pending).foregroundColor(colors.accent)
                    if prediction.score == nil && session.1.start <= Date() {
                        F1Action(title: GGStrings.Formula1.results, symbol: "arrow.clockwise", colors: colors) { Task { await model.loadResult(event: session.0, session: session.1, force: true) } }
                    }
                }
            }
        }
        .onAppear { if selectedID.isEmpty { selectedID = upcoming.first?.id ?? "" } }
        .onChange(of: selectedID) { id in choices = model.fan.predictions[id]?.choices ?? ["", "", ""] }
    }
}

struct F1AchievementsView: View {
    @ObservedObject var model: F1CenterModel
    var body: some View {
        let colors = model.colors
        let progress = model.fan.achievementProgress(now: Date())
        let labels = [GGStrings.Formula1.quiz,GGStrings.Formula1.quiz,GGStrings.Formula1.correct,GGStrings.Formula1.quiz,GGStrings.Formula1.quiz,GGStrings.Formula1.streak,GGStrings.Formula1.reaction,GGStrings.Formula1.reaction,GGStrings.Formula1.best,GGStrings.Formula1.predictions,GGStrings.Formula1.predictions,GGStrings.Formula1.points,GGStrings.Formula1.weekend,GGStrings.Formula1.drivers,GGStrings.Formula1.teams,GGStrings.Formula1.circuits,GGStrings.Formula1.replay,GGStrings.Formula1.battle,GGStrings.Formula1.favorites,GGStrings.Formula1.share]
        F1Card(colors: colors) {
            Text(GGStrings.Formula1.achievements).font(.largeTitle.bold())
            Text("\(progress.filter { $0.0 >= $0.1 }.count)/\(progress.count)").font(.title3.bold().monospacedDigit())
        }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 145))], spacing: 12) {
            ForEach(progress.indices, id: \.self) { index in
                F1Card(colors: colors) {
                    let item = progress[index]
                    F1Medal(symbol: item.0 >= item.1 ? "star.fill" : "lock.fill", tint: item.0 >= item.1 ? .racing(0xe8ba64) : .gray).frame(width: 68, height: 68)
                    Text(labels[index]).font(.headline)
                    ProgressView(value: Double(min(item.0,item.1)), total: Double(item.1)).tint(colors.accent)
                    Text("\(item.0)/\(item.1)").font(.caption.monospacedDigit())
                }
            }
        }
    }
}

struct F1RecapView: View {
    @ObservedObject var model: F1CenterModel
    @State private var index = 0
    @State private var share: F1ShareImage?
    var body: some View {
        let colors = model.colors
        if let season = model.season, model.preferences.permitsSeason(season, now: Date()) {
            let cards: [(String, String, String)] = [
                (GGStrings.Formula1.drivers, season.driverStandings.first?.name ?? "—", f1Points(season.driverStandings.first?.points)),
                (GGStrings.Formula1.teams, season.teamStandings.first?.name ?? "—", f1Points(season.teamStandings.first?.points)),
                (GGStrings.Formula1.wins, season.driverStandings.max(by: { ($0.wins ?? 0) < ($1.wins ?? 0) })?.name ?? "—", String(season.driverStandings.compactMap(\.wins).max() ?? 0)),
                (GGStrings.Formula1.quiz, String(model.fan.quizAnswers.values.filter { $0.count == 5 }.count), GGStrings.Formula1.streak + " \(model.fan.streak(now: Date()))"),
                (GGStrings.Formula1.predictions, String(model.fan.predictions.values.compactMap(\.score).reduce(0, +)), GGStrings.Formula1.points)
            ]
            F1Card(colors: colors) {
                Text(String(season.year)).font(.caption.weight(.heavy)).foregroundColor(colors.accent)
                ProgressView(value: Double(index + 1), total: Double(cards.count)).tint(colors.accent)
                Text(cards[index].0).font(.title.bold())
                Text(cards[index].1).font(.system(.largeTitle, design: .rounded).weight(.heavy)).padding(.vertical, 30)
                Text(cards[index].2).font(.title2.bold()).foregroundColor(colors.accent)
                HStack {
                    F1Action(title: "◀", symbol: "chevron.left", colors: colors) { index = max(0,index-1) }.disabled(index == 0)
                    F1Action(title: "▶", symbol: "chevron.right", colors: colors) { index = min(cards.count-1,index+1) }.disabled(index == cards.count-1)
                }
                F1Action(title: GGStrings.Formula1.share, symbol: "square.and.arrow.up", colors: colors) {
                    share = F1ShareImage(title: GGStrings.Formula1.recap + " " + String(season.year), subtitle: cards[index].0, lines: [cards[index].1, cards[index].2], source: GGStrings.Formula1.seasonSource, colors: colors)
                    model.edit({ $0.sharedCount += 1 }, publish: false)
                }
            }.sheet(item: $share) { F1ShareSheet(image: $0.image) }
        } else {
            F1Empty(text: GGStrings.Formula1.hidden, colors: colors)
            F1Action(title: GGStrings.Formula1.revealSeason, symbol: "eye", colors: colors) { model.edit { $0.preferences.revealedSeasons.insert(model.year) } }
        }
    }
}

struct F1ChampionshipView: View {
    @ObservedObject var model: F1CenterModel
    @State private var choices: [String: Int] = [:]
    var body: some View {
        let colors = model.colors
        if let season = model.season, model.preferences.permitsSeason(season, now: Date()) {
            let races = season.events.filter { $0.race?.isUpcoming(at: Date()) == true }.count
            F1Card(colors: colors) {
                Text(GGStrings.Formula1.simulator).font(.title2.bold())
                Text(GGStrings.Formula1.estimate + " · " + String(races) + " " + GGStrings.Formula1.race).font(.caption).foregroundColor(colors.secondary)
                ForEach(season.driverStandings.prefix(10)) { entry in
                    VStack {
                        F1Row(title: entry.name, detail: f1Points(entry.points), chevron: false, colors: colors)
                        Stepper(GGStrings.Formula1.scenario + " \(choices[entry.id] ?? 0)", value: Binding(get: { choices[entry.id] ?? 0 }, set: { choices[entry.id] = $0 }), in: 0...25)
                            .font(.caption)
                    }
                }
                F1Action(title: GGStrings.Formula1.reset, symbol: "arrow.counterclockwise", colors: colors) { choices = [:] }
            }
            F1Card(colors: colors) {
                Text(GGStrings.Formula1.estimate).font(.headline)
                let estimated = season.driverStandings.map {
                    ($0.name, ($0.points ?? 0) + Double(races) * (F1PointsRules.points(year: season.year, position: choices[$0.id] ?? 0) ?? 0))
                }.sorted { $0.1 > $1.1 }
                ForEach(Array(estimated.enumerated()), id: \.offset) { index, entry in
                    F1Row(title: String(index+1) + " · " + entry.0, detail: f1Points(entry.1), chevron: false, colors: colors)
                }
            }
        } else { F1Empty(text: GGStrings.Formula1.hidden, colors: colors) }
    }
}

struct F1WidgetsView: View {
    @ObservedObject var model: F1CenterModel
    var body: some View {
        let colors = model.colors
        F1Card(colors: colors) {
            Image(systemName: "rectangle.split.2x2.fill").font(.system(size: 54)).foregroundColor(colors.accent)
            Text(GGStrings.Formula1.widgets).font(.title2.bold())
            Text(GGStrings.Formula1.activityInfo).font(.subheadline).foregroundColor(colors.secondary)
            if let next = model.next() {
                F1Action(title: GGStrings.Formula1.activity, symbol: "timer", colors: colors, emphasized: true) {
                    Task { model.notice = await F1Activities.start(event: next.event, session: next.session) ? GGStrings.Formula1.activity : GGStrings.Formula1.unavailable }
                }
            }
            F1Action(title: GGStrings.Formula1.endActivity, symbol: "stop.circle", colors: colors) {
                Task { await F1Activities.end() }
            }
            F1Action(title: GGStrings.Formula1.refresh, symbol: "arrow.clockwise", colors: colors) { model.publishWidget(force: true) }
        }
    }
}

struct F1ShareImage: Identifiable {
    let id = UUID()
    let image: UIImage
    init(title: String, subtitle: String, lines: [String], source: String, colors: F1Colors) {
        let width: CGFloat = 1080
        let height: CGFloat = 340 + CGFloat(lines.count) * 76
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height))
        image = renderer.image { context in
            UIColor(colors.background).setFill(); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            UIColor(colors.accent).setFill(); context.fill(CGRect(x: 0, y: 0, width: 16, height: height))
            let primary = UIColor(colors.primary), secondary = UIColor(colors.secondary)
            func draw(_ text: String, y: CGFloat, size: CGFloat, weight: UIFont.Weight, color: UIColor, height: CGFloat) {
                let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingTail
                (text as NSString).draw(with: CGRect(x: 54, y: y, width: width - 108, height: height),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                    attributes: [.font: UIFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: style], context: nil)
            }
            draw("FlashGram · Formula 1", y: 44, size: 32, weight: .bold, color: UIColor(colors.accent), height: 44)
            draw(title, y: 105, size: 50, weight: .heavy, color: primary, height: 115)
            draw(subtitle, y: 216, size: 33, weight: .medium, color: secondary, height: 48)
            for (index, line) in lines.enumerated() {
                draw(line, y: 272 + CGFloat(index) * 76, size: 31, weight: .semibold, color: primary, height: 68)
            }
            draw(source, y: height - 48, size: 25, weight: .regular, color: secondary, height: 40)
        }
    }
}

struct F1ShareSheet: UIViewControllerRepresentable {
    let image: UIImage
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [image], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
