import SwiftUI
import UIKit
import GGCore
import GGFormula1Core

extension Color {
    static func racing(_ rgb: UInt32) -> Color {
        Color(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

extension F1Colors {
    func team(_ id: String?) -> Color {
        switch id?.lowercased() {
        case "ferrari": return .racing(0xef4147)
        case "red_bull": return .racing(0x4877df)
        case "mercedes": return .racing(0x4ddac4)
        case "mclaren": return .racing(0xff8c35)
        case "aston_martin", "aston_martin_f1_team": return .racing(0x28b685)
        case "williams": return .racing(0x46a4f5)
        case "alpine": return .racing(0xf28bb8)
        case "rb", "racing_bulls", "alphatauri", "toro_rosso": return .racing(0x6e9af9)
        case "haas": return .racing(0xc6c8cd)
        case "sauber", "kick_sauber": return .racing(0x63db68)
        case "audi": return .racing(0xe73d49)
        case "cadillac": return .racing(0xc5b49b)
        default: return accent
        }
    }

    func circuit(_ circuit: F1Circuit) -> Color {
        let values: [UInt32] = [0xf04e40, 0x4480ed, 0x3bb7a8, 0xeab657, 0xd853a0, 0x8768e3]
        let index = circuit.id.utf8.reduce(0) { ($0 + Int($1)) % values.count }
        return .racing(values[index])
    }
}

extension View {
    /// Actual Liquid Glass on supported systems, and a material capsule on older devices.
    @ViewBuilder func f1Glass() -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: Capsule())
        } else {
            self.background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 1))
        }
    }
}

struct F1SectionTitle: View {
    let title: String
    let detail: String?
    init(_ title: String, detail: String? = nil) { self.title = title; self.detail = detail }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 29, weight: .black, design: .default)).tracking(-0.65)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let detail { Text(detail).font(.subheadline).foregroundColor(.white.opacity(0.58)) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct F1Metric: View {
    let title: String
    let value: String
    let tint: Color
    var size: CGFloat = 30
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(value).font(.system(size: size, weight: .black, design: .monospaced))
                .foregroundColor(tint).lineLimit(1).minimumScaleFactor(0.5)
            Text(title).font(.caption.weight(.semibold)).foregroundColor(.white.opacity(0.65))
                .lineLimit(2).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct F1CircuitArt: View {
    let geometry: F1CircuitGeometry?
    let tint: Color
    var dimensional = true
    var body: some View {
        if let geometry {
            Canvas { context, size in
                let points = geometry.points
                guard points.count >= 3 else { return }
                let scale = min(size.width, size.height) * (dimensional ? 0.82 : 0.86)
                let width = max(2, scale * (dimensional ? 0.038 : 0.028))
                let projected = points.map { point -> CGPoint in
                    let x = CGFloat(point.x - 0.5) * scale
                    let y = CGFloat(point.y - 0.5) * scale
                    if dimensional {
                        return CGPoint(x: size.width * 0.5 + x * 0.88 - y * 0.45,
                                       y: size.height * 0.45 + (x * 0.42 + y * 0.88) * 0.64)
                    }
                    return CGPoint(x: size.width * 0.5 + x, y: size.height * 0.5 + y)
                }
                func path(offset: CGFloat = 0) -> Path {
                    var path = Path()
                    path.addLines(projected.map { CGPoint(x: $0.x, y: $0.y + offset) })
                    path.closeSubpath()
                    return path
                }
                if dimensional {
                    let depth = max(2, Int(scale * 0.11))
                    for layer in stride(from: depth, through: 1, by: -1) {
                        context.stroke(path(offset: CGFloat(layer)), with: .color(tint.opacity(0.42)), style: StrokeStyle(lineWidth: width * 1.52, lineCap: .round, lineJoin: .round))
                    }
                    context.stroke(path(), with: .color(.black.opacity(0.66)), style: StrokeStyle(lineWidth: width * 1.8, lineCap: .round, lineJoin: .round))
                    context.stroke(path(), with: .color(tint), style: StrokeStyle(lineWidth: width * 1.35, lineCap: .round, lineJoin: .round))
                    context.stroke(path(offset: -width * 0.12), with: .color(.white.opacity(0.40)), style: StrokeStyle(lineWidth: max(1, width * 0.27), lineCap: .round, lineJoin: .round))
                } else {
                    context.stroke(path(), with: .color(tint), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                }
                if let first = projected.first {
                    context.fill(Path(ellipseIn: CGRect(x: first.x - width * 0.65, y: first.y - width * 0.65, width: width * 1.3, height: width * 1.3)), with: .color(.white))
                }
            }.accessibilityHidden(true)
        } else {
            Image(systemName: "flag.checkered").font(.system(size: 46, weight: .light))
                .foregroundColor(tint.opacity(0.65)).frame(maxWidth: .infinity, maxHeight: .infinity).accessibilityHidden(true)
        }
    }
}

struct F1ProfilePhoto: View {
    let article: String?
    let fallback: String
    let tint: Color
    var fillsFrame = false
    var showCredit = false
    @State private var media: F1ProfileMedia?
    @State private var photo: UIImage?
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottomTrailing) {
                if let photo {
                    Image(uiImage: photo).resizable().aspectRatio(contentMode: fillsFrame ? .fill : .fit)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .mask(LinearGradient(colors: [.black, .black, .black.opacity(0.87), .clear], startPoint: .top, endPoint: .bottom))
                } else {
                    Text(fallback).font(.system(size: min(geometry.size.width * 0.46, 108), weight: .black, design: .monospaced))
                        .foregroundColor(tint.opacity(0.7)).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 20))
                }
                if showCredit, let source = media?.photoSource, photo != nil {
                    Link(destination: source) {
                        Image(systemName: "info.circle").font(.caption2.weight(.semibold)).padding(9)
                            .background(.black.opacity(0.66), in: Circle())
                    }.accessibilityLabel(Text(media?.credit ?? "Wikimedia Commons"))
                }
            }
        }.task(id: article) {
            media = nil; photo = nil
            guard let article, let value = await F1Repository.shared.profileMedia(article: article), !Task.isCancelled else { return }
            media = value
            if let bytes = value.image { photo = UIImage(data: bytes) }
        }
    }
}

struct F1HeroBackground: View {
    let tint: Color
    var body: some View {
        ZStack {
            Color.racing(0x0c0e13)
            LinearGradient(colors: [.black, tint.opacity(0.30), tint.opacity(0.64), .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [tint.opacity(0.45), .clear], center: .trailing, startRadius: 5, endRadius: 280)
            LinearGradient(colors: [.clear, .black.opacity(0.9)], startPoint: .center, endPoint: .bottom)
        }
    }
}

struct F1StandingRow: View {
    let entry: F1Standing
    let colors: F1Colors
    var body: some View {
        let tint = colors.team(entry.team?.id ?? entry.teams.last?.id)
        HStack(spacing: 12) {
            Capsule().fill(tint).frame(width: 4, height: 42)
            Text(entry.positionText ?? "—").font(.system(size: 21, weight: .heavy, design: .monospaced))
                .foregroundColor(colors.secondary).frame(width: 34, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                Text(entry.name).font(.system(size: 18, weight: .bold)).lineLimit(2)
                if !entry.teams.isEmpty { Text(entry.teams.map(\.name).joined(separator: " · ")).font(.caption.weight(.semibold)).foregroundColor(tint).lineLimit(2) }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                Text(f1Points(entry.points)).font(.system(size: 25, weight: .heavy, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.65)
                Text(GGStrings.Formula1.points).font(.caption2).foregroundColor(colors.secondary)
            }
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundColor(colors.secondary)
        }.padding(.vertical, 12).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}

struct F1Countdown: View {
    let date: Date
    let accent: Color
    var body: some View {
        TimelineView(.periodic(from: Date(), by: 1)) { timeline in
            let remaining = max(0, date.timeIntervalSince(timeline.date))
            let days = Int(remaining) / 86400
            let hours = Int(remaining) / 3600 % 24
            let minutes = Int(remaining) / 60 % 60
            HStack(alignment: .top, spacing: 12) {
                F1Metric(title: GGStrings.Formula1.days, value: String(format: "%02d", days), tint: accent, size: 35)
                F1Metric(title: GGStrings.Formula1.hours, value: String(format: "%02d", hours), tint: .white, size: 35)
                F1Metric(title: GGStrings.Formula1.countdownMinutes, value: String(format: "%02d", minutes), tint: .white, size: 35)
            }
        }
    }
}

struct F1PointsBars: View {
    let values: [Double]
    let tint: Color
    var body: some View {
        GeometryReader { geometry in
            let maximum = max(1, values.max() ?? 1)
            let spacing = min(5, geometry.size.width / CGFloat(max(1, values.count * 3)))
            HStack(alignment: .bottom, spacing: spacing) {
                ForEach(values.indices, id: \.self) { index in
                    Capsule().fill(tint.opacity(values[index] > 0 ? 1 : 0.25))
                        .frame(height: max(3, geometry.size.height * CGFloat(max(0, values[index]) / maximum)))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .accessibilityLabel(Text("\(index + 1): \(f1Points(values[index]))"))
                }
            }
        }.frame(height: 94)
    }
}

struct F1BrandMark: View {
    var body: some View {
        if let image = UIImage(named: "Formula1Mark") {
            Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
        } else {
            Image(systemName: "flag.checkered").foregroundColor(.red)
        }
    }

    static func tabImage() -> UIImage? {
        guard let source = UIImage(named: "Formula1Mark") else { return nil }
        let size = CGSize(width: 34, height: 26)
        let height = size.width * source.size.height / source.size.width
        return UIGraphicsImageRenderer(size: size).image { _ in
            source.draw(in: CGRect(x: 0, y: (size.height - height) / 2, width: size.width, height: height))
        }.withRenderingMode(.alwaysOriginal)
    }
}

struct F1SpotlightCarousel: View {
    @ObservedObject var model: F1CenterModel
    let season: F1Season
    @State private var selected = 0

    private var entries: [F1Standing] {
        let favorites = season.driverStandings.filter { model.preferences.favoritesDrivers.contains($0.id) }
            + season.teamStandings.filter { model.preferences.favoritesTeams.contains($0.id) }
        var seen = Set<String>()
        return Array((favorites + Array(season.driverStandings.prefix(2)) + Array(season.teamStandings.prefix(1))).filter { seen.insert($0.id).inserted }.prefix(5))
    }

    var body: some View {
        VStack(spacing: 10) {
            TabView(selection: $selected) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    F1StandingHero(entry: entry, colors: model.colors, year: season.year) {
                        model.push(entry.driver != nil ? .driver(entry.id) : .team(entry.id))
                    }.tag(index)
                }
            }.tabViewStyle(.page(indexDisplayMode: .never)).frame(height: 282)
            HStack(spacing: 7) {
                ForEach(entries.indices, id: \.self) { index in
                    Button { selected = index } label: {
                        Capsule().fill(index == selected ? Color.white : Color.white.opacity(0.26))
                            .frame(width: index == selected ? 25 : 7, height: 7)
                            .padding(.vertical, 7)
                    }.buttonStyle(.plain).accessibilityLabel(Text("\(index + 1) / \(entries.count)"))
                }
            }
        }.onChange(of: entries.map(\.id)) { _ in selected = 0 }
    }
}

struct F1StandingHero: View {
    let entry: F1Standing
    let colors: F1Colors
    let year: Int
    let open: () -> Void
    var body: some View {
        let tint = colors.team(entry.team?.id ?? entry.teams.last?.id)
        ZStack(alignment: .bottomLeading) {
            F1HeroBackground(tint: tint)
            GeometryReader { size in
                F1ProfilePhoto(article: entry.driver?.infoURL ?? entry.team?.infoURL,
                               fallback: entry.driver?.initials ?? String(entry.name.prefix(3)).uppercased(), tint: tint,
                               fillsFrame: true, showCredit: true)
                    .frame(width: size.size.width * 0.56, height: size.size.height * 0.83)
                    .position(x: size.size.width * 0.75, y: size.size.height * 0.45)
            }
            VStack(alignment: .leading, spacing: 9) {
                Text(String(year) + " · " + (entry.driver == nil ? GGStrings.Formula1.teams : GGStrings.Formula1.drivers))
                    .font(.caption.weight(.bold)).foregroundColor(tint)
                Text(entry.name).font(.system(size: 27, weight: .black)).lineLimit(2).minimumScaleFactor(0.7)
                    .frame(maxWidth: 210, alignment: .leading)
                if let team = entry.teams.last { Text(team.name).font(.subheadline.weight(.semibold)).foregroundColor(tint) }
                Spacer(minLength: 6)
                HStack(spacing: 4) {
                    F1Metric(title: GGStrings.Formula1.position, value: entry.positionText ?? "—", tint: .white, size: 25)
                    F1Metric(title: GGStrings.Formula1.wins, value: entry.wins.map(String.init) ?? "—", tint: .white, size: 25)
                }.frame(maxWidth: 155)
                HStack(alignment: .bottom, spacing: 6) {
                    Text(f1Points(entry.points)).font(.system(size: 55, weight: .light, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.5)
                    Text(GGStrings.Formula1.points).font(.caption.weight(.bold)).padding(.bottom, 9)
                    Spacer()
                    Button(action: open) {
                        Image(systemName: "arrow.up.right").font(.system(size: 19, weight: .semibold)).frame(width: 44, height: 44).f1Glass()
                    }.buttonStyle(.plain).accessibilityLabel(Text(GGStrings.Formula1.profile))
                }
            }.padding(18)
        }.foregroundColor(.white).clipShape(RoundedRectangle(cornerRadius: 27))
    }
}

struct F1RaceHero: View {
    @ObservedObject var model: F1CenterModel
    let event: F1Event
    let session: F1Session?
    var body: some View {
        let tint = model.colors.circuit(event.circuit)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(GGStrings.Formula1.round + " " + String(format: "%02d", event.round))
                    .font(.caption.weight(.heavy)).foregroundColor(tint)
                Spacer()
                Text(String(event.year)).font(.caption.monospacedDigit()).foregroundColor(.white.opacity(0.6))
            }
            Text(event.name).font(.system(size: 31, weight: .black)).tracking(-0.6)
            HStack(spacing: 5) {
                VStack(alignment: .leading, spacing: 9) {
                    Text(event.circuit.locality + " · " + event.circuit.country).font(.subheadline.weight(.semibold)).foregroundColor(tint)
                    Text(model.date(event.firstDate, time: false) + " – " + model.date(event.lastDate, time: false)).font(.caption)
                    if let geometry = F1CircuitGeometry.match(event.circuit) {
                        F1Metric(title: GGStrings.Formula1.circuitLength, value: String(format: "%.3f km", Double(geometry.lengthMetres) / 1000), tint: .white, size: 23)
                    }
                }
                F1CircuitArt(geometry: F1CircuitGeometry.match(event.circuit), tint: tint).frame(width: 146, height: 120)
            }
            if let session {
                Divider().overlay(.white.opacity(0.12))
                Text(session.title + " · " + model.date(session.start, session: session, time: session.hasTime)).font(.subheadline.weight(.medium))
                if session.isUpcoming(at: Date()) && session.hasTime { F1Countdown(date: session.start, accent: tint) }
            }
        }.padding(19).frame(maxWidth: .infinity, alignment: .leading)
            .foregroundColor(.white).background { F1HeroBackground(tint: tint).clipShape(RoundedRectangle(cornerRadius: 27)) }
    }
}

struct F1StartLights: View {
    let lights: Int
    var body: some View {
        HStack(spacing: 7) {
            ForEach(0..<5, id: \.self) { position in
                VStack(spacing: 8) {
                    ForEach(0..<2, id: \.self) { _ in
                        Circle().fill(RadialGradient(colors: position < lights ? [.white, .racing(0xff4c30), .racing(0x7d0808)] : [.racing(0x363b44), .racing(0x101217)], center: .topLeading, startRadius: 0, endRadius: 42))
                            .overlay(Circle().strokeBorder(.black.opacity(0.7), lineWidth: 3))
                            .shadow(color: position < lights ? .red.opacity(0.75) : .clear, radius: 11)
                            .aspectRatio(1, contentMode: .fit)
                    }
                }.padding(6).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
            }
        }.padding(12).background(LinearGradient(colors: [.racing(0x30333c), .black], startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 17))
        .accessibilityHidden(true)
    }
}

struct F1Medal: View {
    let symbol: String
    let tint: Color
    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [.white, tint, .black, tint], startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().fill(RadialGradient(colors: [tint.opacity(0.3), .black], center: .topLeading, startRadius: 0, endRadius: 58)).padding(6)
            Circle().strokeBorder(tint.opacity(0.75), style: StrokeStyle(lineWidth: 1, dash: [2, 4])).padding(10)
            Image(systemName: symbol).font(.system(size: 27, weight: .heavy)).foregroundColor(tint)
        }.shadow(color: .black.opacity(0.5), radius: 6, y: 3).accessibilityHidden(true)
    }
}

struct F1GameHubView: View {
    @ObservedObject var model: F1CenterModel
    var body: some View {
        let colors = model.colors
        let progress = model.fan.achievementProgress(now: Date())
        F1SectionTitle(GGStrings.Formula1.games)
        Button { model.push(.quiz) } label: {
            F1Card(colors: colors) {
                HStack(spacing: 8) {
                    ForEach(1...5, id: \.self) { index in
                        Text(String(index)).font(.title.bold().monospacedDigit())
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(colors.subtle, in: RoundedRectangle(cornerRadius: 12))
                    }
                }.foregroundColor(colors.accent)
                F1Row(title: GGStrings.Formula1.quiz, subtitle: GGStrings.Formula1.streak + " · " + String(model.fan.streak(now: Date())), colors: colors)
            }
        }.buttonStyle(.plain)
        Button { model.push(.reaction) } label: {
            F1Card(colors: colors) {
                F1StartLights(lights: 5)
                F1Row(title: GGStrings.Formula1.reaction, subtitle: GGStrings.Formula1.best + " · " + (model.fan.bestReaction.map { String(format: "%.0f ms", $0 * 1000) } ?? "—"), colors: colors)
            }
        }.buttonStyle(.plain)
        Button { model.push(.predictions) } label: {
            F1Card(colors: colors) {
                HStack(alignment: .bottom, spacing: 7) {
                    ForEach([2, 1, 3], id: \.self) { position in
                        VStack(spacing: 9) {
                            Image(systemName: "questionmark").font(.title3.bold())
                            Text(String(position)).font(.system(size: 36, weight: .black, design: .monospaced))
                                .frame(maxWidth: .infinity, minHeight: position == 1 ? 73 : position == 2 ? 55 : 43)
                                .background(colors.subtle, in: RoundedRectangle(cornerRadius: 10))
                        }.foregroundColor(position == 1 ? colors.accent : colors.secondary)
                    }
                }
                F1Row(title: GGStrings.Formula1.predictions, colors: colors)
            }
        }.buttonStyle(.plain)
        Button { model.push(.achievements) } label: {
            F1Card(colors: colors) {
                HStack(spacing: -9) {
                    F1Medal(symbol: "bolt.fill", tint: .racing(0xbfc6cf))
                    F1Medal(symbol: "flag.checkered", tint: .racing(0xeaca72))
                    F1Medal(symbol: "book.fill", tint: .racing(0xc38b60))
                }.frame(height: 80).frame(maxWidth: .infinity)
                F1Row(title: GGStrings.Formula1.achievements, detail: "\(progress.filter { $0.0 >= $0.1 }.count)/\(progress.count)", colors: colors)
            }
        }.buttonStyle(.plain)
    }
}
