import SwiftUI
import UIKit
import GGCore
import GGFormula1Core
import GGFormula1Artwork
import Vision
import CoreImage

extension Color {
    static func racing(_ rgb: UInt32) -> Color {
        Color(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

extension F1Colors {
    func team(_ id: String?) -> Color {
        F1RacingPalette.teamRGB(id).map(Color.racing) ?? accent
    }

    func circuit(_ circuit: F1Circuit) -> Color {
        .racing(F1RacingPalette.circuitRGB(circuit.id))
    }
}

extension View {
    /// Actual Liquid Glass on supported systems, and a material capsule on older devices.
    @ViewBuilder func f1Glass(clear: Bool = false, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            let style: Glass = clear ? .clear : .regular
            self.glassEffect(interactive ? style.interactive() : style, in: Capsule())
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
            HStack(alignment: .center, spacing: 10) {
                // A piece of kerb: the mark of every section.
                F1Kerb().fill(LinearGradient(colors: [.racing(0xff6a3c), .racing(0xe0201b)], startPoint: .top, endPoint: .bottom)).frame(width: 19, height: 22)
                Text(title).f1Display(23)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            if let detail { Text(detail).font(.subheadline).foregroundColor(.secondary) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Two slanted strokes.
struct F1Kerb: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let stroke = rect.width * 0.30, lean = rect.width * 0.32
        for x in [rect.minX, rect.minX + rect.width * 0.38] {
            path.move(to: CGPoint(x: x + lean, y: rect.minY))
            path.addLine(to: CGPoint(x: x + lean + stroke, y: rect.minY))
            path.addLine(to: CGPoint(x: x + stroke, y: rect.maxY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
            path.closeSubpath()
        }
        return path
    }
}

struct F1Metric: View {
    let title: String
    let value: String
    let tint: Color
    var size: CGFloat = 30
    /// Off for what changes every second: the roll is drawn anew for every frame.
    var isRolling = true
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            let number = Text(value).font(.system(size: size, weight: .black, design: .monospaced))
                .foregroundColor(tint).lineLimit(1).minimumScaleFactor(0.5)
            if isRolling { number.f1Rolling(value) } else { number }
            Text(title).font(.caption.weight(.semibold)).foregroundColor(.white.opacity(0.65))
                .lineLimit(2).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct F1DriverAvatar: View {
    let article: String?
    let fallback: String
    let tint: Color
    @State private var photo: UIImage?
    private static let side = 300

    private static func key(_ article: String) -> String { return "\(article)@\(side)" }

    var body: some View {
        GeometryReader { geometry in
            if let photo = photo ?? article.flatMap({ F1Pictures.cached(Self.key($0)) }) {
                Image(uiImage: photo).resizable().scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top).clipped()
            } else {
                Text(fallback).font(.system(size: min(geometry.size.width * 0.36, 20), weight: .black, design: .monospaced))
                    .foregroundColor(tint).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(tint.opacity(0.15))
            }
        }.clipShape(Circle()).task(id: article) {
            photo = article.flatMap { F1Pictures.cached(Self.key($0)) }
            guard photo == nil, let article, let value = await F1Repository.shared.profileMedia(article: article, thumbnailPixels: 240, includeBiography: false),
                  let bytes = value.image, !Task.isCancelled else { return }
            let loaded = await F1Pictures.image(bytes, key: article, side: Self.side)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.18)) { photo = loaded }
        }.accessibilityHidden(true)
    }
}

/// The drawn figures: one for each driver of 2026 in the helmet and the suit of that season, one for each team for everybody else.
enum F1DriverFigure {
    private static let teams: [String: String] = [
        "antonelli": "mercedes", "russell": "mercedes", "norris": "mclaren", "piastri": "mclaren", "leclerc": "ferrari", "hamilton": "ferrari",
        "max_verstappen": "red_bull", "hadjar": "red_bull", "albon": "williams", "sainz": "williams", "alonso": "aston_martin", "stroll": "aston_martin",
        "gasly": "alpine", "colapinto": "alpine", "ocon": "haas", "bearman": "haas", "lawson": "rb", "arvid_lindblad": "rb",
        "hulkenberg": "audi", "bortoleto": "audi", "perez": "cadillac", "bottas": "cadillac"
    ]
    private static let models: [String: String] = [
        "ferrari": "Scarlet", "red_bull": "Navy", "mercedes": "Teal", "mclaren": "Papaya", "aston_martin": "Aston", "williams": "Williams",
        "alpine": "Alpine", "haas": "Haas", "rb": "RB", "audi": "Audi", "cadillac": "Cadillac"
    ]
    private static func team(_ id: String?) -> String? {
        switch id?.lowercased() {
        case "haas_f1": return "haas"
        case "racing_bulls", "alphatauri": return "rb"
        case "sauber", "kick_sauber": return "audi"
        case let id: return id
        }
    }

    /// The picture's name. A driver's own figure wears the team of 2026, so it is not shown with another one.
    static func name(driverID: String?, teamID: String?) -> String? {
        guard let team = team(teamID) else { return nil }
        if let driverID, teams[driverID] == team { return "F1Driver-\(driverID).heic" }
        return models[team].map { "Formula1Driver\($0).heic" }
    }
}

/// Original racing illustrations: body colors follow the selected constructor.
/// Actual driver photographs remain available on the corresponding driver profiles.
struct F1RenderedArtwork: View {
    let isDriver: Bool
    let teamID: String?
    let tint: Color
    var driverID: String? = nil

    private var dedicatedModel: String? {
        return isDriver ? F1DriverFigure.name(driverID: driverID, teamID: teamID) : nil
    }

    var body: some View {
        Group {
            if let dedicatedModel {
                F1BundledPicture(name: dedicatedModel, side: 1100)
            } else {
                let name = isDriver ? "Formula1DriverModel.heic" : "Formula1CarModel.heic"
                ZStack {
                    F1BundledPicture(name: name, side: 1100).colorMultiply(tint)
                    // Keep specular highlights neutral while recoloring the body panels.
                    F1BundledPicture(name: name, side: 1100).opacity(0.19)
                }
            }
        }.mask(LinearGradient(colors: [.black, .black, .black.opacity(0.9), .clear], startPoint: .top, endPoint: .bottom))
            .accessibilityHidden(true)
    }
}

/// The original photo remains available with its credit. Vision isolates the foreground
/// on supported devices, and all other devices use the same photograph with a soft edge.
private actor F1PhotoCutouts {
    static let shared = F1PhotoCutouts()
    private let context = CIContext()

    func cutout(data: Data, key: String) -> UIImage? {
        if let cached = F1Pictures.cached(key) { return cached }
        guard #available(iOS 17.0, *) else { return nil }
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(data: data)
        guard (try? handler.perform([request])) != nil,
              let observation = request.results?.first, !observation.allInstances.isEmpty,
              let pixels = try? observation.generateMaskedImage(ofInstances: observation.allInstances, from: handler, croppedToInstancesExtent: true) else { return nil }
        let image = CIImage(cvPixelBuffer: pixels)
        return context.createCGImage(image, from: image.extent).map { F1Pictures.store($0, for: key) }
    }
}

struct F1RacingPhoto: View {
    let article: String?
    let isDriver: Bool
    let teamID: String?
    let tint: Color
    var driverID: String? = nil
    @State private var media: F1ProfileMedia?
    @State private var picture: UIImage?
    @State private var cutout: UIImage?

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let photo = cutout ?? picture {
                GeometryReader { geometry in
                    Image(uiImage: photo).resizable().aspectRatio(contentMode: isDriver ? .fill : .fit)
                        .frame(width: geometry.size.width, height: geometry.size.height, alignment: isDriver ? .top : .center)
                        .clipped()
                        .mask(LinearGradient(colors: [.black, .black, .black.opacity(0.85), .clear], startPoint: .top, endPoint: .bottom))
                        .mask(LinearGradient(colors: cutout == nil ? [.clear, .black, .black] : [.black, .black], startPoint: .leading, endPoint: .trailing))
                }
                if let credit = media?.credit, let url = media?.photoSource {
                    Link(destination: url) {
                        Label(credit, systemImage: "info.circle").font(.system(size: 8, weight: .medium))
                            .lineLimit(1).minimumScaleFactor(0.7).foregroundColor(.white.opacity(0.85))
                            .padding(5).background(.black.opacity(0.45), in: Capsule())
                    }.accessibilityLabel(Text(credit + " · cropped / Wikimedia Commons"))
                }
            } else {
                F1RenderedArtwork(isDriver: isDriver, teamID: teamID, tint: tint, driverID: driverID)
            }
        }.task(id: article) {
            media = nil; picture = nil; cutout = nil
            guard let article else { return }
            let loaded = await F1Repository.shared.profileMedia(article: article, includeBiography: false)
            guard !Task.isCancelled, let loaded, let data = loaded.image else { return }
            let plain = await F1Pictures.image(data, key: article, side: 1000)
            guard !Task.isCancelled else { return }
            media = loaded
            withAnimation(.easeOut(duration: 0.2)) { picture = plain }
            let foreground = await F1PhotoCutouts.shared.cutout(data: data, key: article + "#cutout")
            guard !Task.isCancelled, let foreground else { return }
            withAnimation(.easeInOut(duration: 0.25)) { cutout = foreground }
        }
    }
}

struct F1HeroBackground: View {
    let tint: Color
    var glint = true
    var body: some View {
        ZStack {
            Color.racing(0x0c0e13)
            LinearGradient(colors: [.black, tint.opacity(0.30), tint.opacity(0.64), .black], startPoint: .topLeading, endPoint: .bottomTrailing)
            F1SpeedLines().fill(LinearGradient(colors: [.white.opacity(0.11), .white.opacity(0.02)], startPoint: .top, endPoint: .bottom))
            RadialGradient(colors: [tint.opacity(0.45), .clear], center: .trailing, startRadius: 5, endRadius: 280)
            if glint { F1Glint() }
            LinearGradient(colors: [.clear, .black.opacity(0.9)], startPoint: .center, endPoint: .bottom)
        }
    }
}

struct F1StandingRow: View {
    let entry: F1Standing
    let colors: F1Colors
    /// The leader's points: with them the row draws how close it is.
    var leader: Double? = nil
    var year: Int? = nil
    var body: some View {
        let tint = colors.team(entry.team?.id ?? entry.teams.last?.id)
        HStack(spacing: 12) {
            Capsule().fill(tint).frame(width: 4, height: 42)
            Text(entry.positionText ?? entry.position.map(String.init) ?? "—").font(.system(size: 21, weight: .heavy, design: .monospaced))
                .foregroundColor(colors.secondary).frame(width: 30, alignment: .leading)
            if let driver = entry.driver {
                F1DriverAvatar(article: driver.infoURL, fallback: driver.initials, tint: tint).frame(width: 38, height: 38)
            } else if let car = F1CarLibrary.car(entry.team?.id, year: year ?? 0) {
                F1CarStill(id: car.id, side: 360).frame(width: 84)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(entry.name).font(.system(size: 17, weight: .bold)).lineLimit(2).minimumScaleFactor(0.8)
                if !entry.teams.isEmpty { Text(entry.teams.map(\.name).joined(separator: " · ")).font(.caption.weight(.semibold)).foregroundColor(tint).lineLimit(2) }
                if let leader, leader > 0, let points = entry.points {
                    F1Meter(share: points / leader, tint: tint, track: colors.subtle).frame(height: 4)
                }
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
    @Environment(\.f1IsShown) private var isShown

    var body: some View {
        // The pages beside the open one and below it stay built, and need no clock.
        if isShown {
            TimelineView(.periodic(from: Date(), by: 1)) { timeline in
                row(Int(max(0, date.timeIntervalSince(timeline.date))))
            }
        } else {
            row(Int(max(0, date.timeIntervalSince(Date()))))
        }
    }

    private func row(_ remaining: Int) -> some View {
        HStack(alignment: .top, spacing: 10) {
            part(GGStrings.Formula1.days, remaining / 86400, accent)
            part(GGStrings.Formula1.hours, remaining / 3600 % 24, .white)
            part(GGStrings.Formula1.countdownMinutes, remaining / 60 % 60, .white)
            part(GGStrings.Formula1.countdownSeconds, remaining % 60, .white.opacity(0.75), isRolling: false)
        }
    }

    private func part(_ title: String, _ value: Int, _ tint: Color, isRolling: Bool = true) -> some View {
        F1Metric(title: title, value: String(format: "%02d", value), tint: tint, size: 33, isRolling: isRolling)
    }
}

struct F1PointsBars: View {
    let values: [Double]
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isGrown = false
    var body: some View {
        GeometryReader { geometry in
            let maximum = max(1, values.max() ?? 1)
            let spacing = min(5, geometry.size.width / CGFloat(max(1, values.count * 3)))
            HStack(alignment: .bottom, spacing: spacing) {
                ForEach(values.indices, id: \.self) { index in
                    VStack(spacing: 5) {
                        Capsule().fill(LinearGradient(colors: [tint, tint.opacity(0.45)], startPoint: .top, endPoint: .bottom)).opacity(values[index] > 0 ? 1 : 0.35)
                            .frame(height: max(3, (geometry.size.height - 17) * CGFloat(max(0, values[index]) / maximum)))
                            .scaleEffect(y: isGrown || reduceMotion ? 1 : 0.02, anchor: .bottom)
                            .animation(.spring(response: 0.5, dampingFraction: 0.78).delay(Double(index) * 0.018), value: isGrown)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        Text(index == 0 || index == values.count - 1 || (index + 1).isMultiple(of: 4) ? String(index + 1) : " ")
                            .font(.system(size: 8, weight: .medium, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.6).foregroundColor(.white.opacity(0.55))
                    }.accessibilityLabel(Text("\(index + 1): \(f1Points(values[index]))"))
                }
            }
        }.frame(height: 94).onAppear { isGrown = true }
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
        let size = CGSize(width: 42, height: 26)
        let height = size.width * source.size.height / source.size.width
        return UIGraphicsImageRenderer(size: size).image { _ in
            source.draw(in: CGRect(x: 0, y: (size.height - height) / 2, width: size.width, height: height))
        }.withTintColor(.white, renderingMode: .alwaysOriginal)
    }
}

/// The app emblem's two angular steps, scaled for the small navigation control.
struct F1FlashGramBolt: Shape {
    func path(in rect: CGRect) -> Path {
        let points: [CGPoint] = [
            CGPoint(x: 0.97, y: 0.02), CGPoint(x: 0.46, y: 0.43),
            CGPoint(x: 0.82, y: 0.35), CGPoint(x: 0.39, y: 0.69),
            CGPoint(x: 0.72, y: 0.61), CGPoint(x: 0.03, y: 0.98),
            CGPoint(x: 0.26, y: 0.69), CGPoint(x: 0.10, y: 0.71),
            CGPoint(x: 0.46, y: 0.43), CGPoint(x: 0.20, y: 0.49)
        ]
        var path = Path()
        path.addLines(points.map { CGPoint(x: rect.minX + $0.x * rect.width, y: rect.minY + $0.y * rect.height) })
        path.closeSubpath()
        return path
    }
}

struct F1SpotlightCarousel: View {
    @ObservedObject var model: F1CenterModel
    let season: F1Season
    @State private var selected = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        .task(id: "\(selected)-\(model.tab == .home && model.route == nil && !reduceMotion)") {
            guard model.tab == .home, model.route == nil, !reduceMotion, entries.count > 1 else { return }
            do { try await Task.sleep(nanoseconds: 7_000_000_000) } catch { return }
            guard !Task.isCancelled, model.tab == .home, model.route == nil, entries.count > 1 else { return }
            withAnimation(.easeInOut(duration: 0.42)) { selected = (selected + 1) % entries.count }
        }
    }
}

struct F1StandingHero: View {
    let entry: F1Standing
    let colors: F1Colors
    let year: Int
    var openLabel: String? = nil
    var eyebrow: String? = nil
    let open: () -> Void
    var body: some View {
        let tint = colors.team(entry.team?.id ?? entry.teams.last?.id)
        ZStack(alignment: .bottomLeading) {
            F1HeroBackground(tint: tint)
            GeometryReader { size in
                Text(entry.driver?.number ?? String(entry.name.prefix(3)).uppercased())
                    .font(.system(size: min(138, size.size.width * 0.40), weight: .black, design: .monospaced))
                    .foregroundColor(tint.opacity(0.22)).lineLimit(1)
                    .position(x: size.size.width * 0.58, y: size.size.height * 0.38)
                Group {
                    if entry.driver != nil {
                        F1RenderedArtwork(isDriver: true, teamID: entry.teams.last?.id, tint: tint, driverID: entry.driver?.id)
                    } else if let car = F1CarLibrary.car(entry.team?.id, year: year) {
                        F1CarStill(id: car.id, side: 1536).scaleEffect(1.12)
                    } else {
                        F1RacingPhoto(article: F1PhotoCatalog.carArticle(teamID: entry.team?.id, year: year), isDriver: false, teamID: entry.team?.id, tint: tint)
                    }
                }
                    .frame(width: size.size.width * (entry.driver == nil ? 0.91 : 0.72), height: size.size.height * (entry.driver == nil ? 0.70 : 0.98))
                    .position(x: size.size.width * (entry.driver == nil ? 0.52 : 0.69), y: size.size.height * (entry.driver == nil ? 0.60 : 0.49))
            }
            LinearGradient(colors: [.black.opacity(0.72), .black.opacity(0.18), .clear], startPoint: .leading, endPoint: .trailing)
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 9) {
                Text(eyebrow ?? (String(year) + " · " + (entry.driver == nil ? GGStrings.Formula1.teams : GGStrings.Formula1.drivers)))
                    .font(.caption.weight(.bold)).foregroundColor(tint)
                Text(entry.name).f1Display(23).lineLimit(2).minimumScaleFactor(0.6)
                    .frame(maxWidth: entry.driver == nil ? 260 : 196, alignment: .leading)
                if let team = entry.teams.last { Text(team.name).font(.subheadline.weight(.semibold)).foregroundColor(tint) }
                Spacer(minLength: 6)
                HStack(spacing: 4) {
                    F1Metric(title: GGStrings.Formula1.position, value: entry.positionText ?? entry.position.map(String.init) ?? "—", tint: .white, size: 25)
                    F1Metric(title: GGStrings.Formula1.wins, value: entry.wins.map(String.init) ?? "—", tint: .white, size: 25)
                }.frame(maxWidth: 155)
                HStack(alignment: .bottom, spacing: 6) {
                    F1CountUp(value: entry.points).font(.system(size: 55, weight: .light, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.5)
                    Text(GGStrings.Formula1.points).font(.caption.weight(.bold)).padding(.bottom, 9)
                    Spacer()
                    Button(action: open) {
                        Image(systemName: "arrow.up.right").font(.system(size: 19, weight: .semibold)).frame(width: 44, height: 44).f1Glass()
                    }.buttonStyle(.plain).accessibilityLabel(Text(openLabel ?? GGStrings.Formula1.profile))
                }
            }.padding(18)
        }.foregroundColor(.white).clipShape(RoundedRectangle(cornerRadius: 27, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 27, style: .continuous).strokeBorder(tint.opacity(0.3)))
            .contentShape(Rectangle()).onTapGesture(perform: open)
            .f1Reveal()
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
            Text(event.name).f1Display(27).lineLimit(3).minimumScaleFactor(0.7)
            HStack(spacing: 5) {
                VStack(alignment: .leading, spacing: 9) {
                    Text(event.circuit.locality + " · " + event.circuit.country).font(.subheadline.weight(.semibold)).foregroundColor(tint)
                    Text(model.date(event.firstDate, time: false) + " – " + model.date(event.lastDate, time: false)).font(.caption)
                    if let geometry = F1CircuitGeometry.match(event.circuit) {
                        F1Metric(title: GGStrings.Formula1.circuitLength, value: String(format: "%.3f km", Double(geometry.lengthMetres) / 1000), tint: .white, size: 23)
                    }
                }
                F1LivingCircuit(geometry: F1CircuitGeometry.match(event.circuit), tint: tint).frame(width: 156, height: 128)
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

/// Five small pairs of lights, for a tile.
struct F1StartLights: View {
    let lights: Int
    var body: some View {
        HStack(spacing: 7) {
            ForEach(0..<5, id: \.self) { position in
                VStack(spacing: 6) {
                    ForEach(0..<2, id: \.self) { _ in
                        let lit = position < lights
                        Circle()
                            .fill(RadialGradient(colors: lit ? [.racing(0xffd1b5), .racing(0xff371e), .racing(0xae0804), .racing(0x550805)] : [.racing(0x34383c), .racing(0x16181a), .racing(0x08090a)], center: UnitPoint(x: 0.29, y: 0.26), startRadius: 0, endRadius: 40))
                            .overlay(Circle().strokeBorder(.black.opacity(0.8), lineWidth: 2))
                            .overlay(alignment: .topLeading) {
                                Circle().fill(.white.opacity(lit ? 0.3 : 0.09)).frame(width: 9,height: 7).blur(radius: 2).padding(8)
                            }
                            .shadow(color: lit ? .red.opacity(0.85) : .clear, radius: 13)
                            .aspectRatio(1, contentMode: .fit)
                    }
                }.padding(6).background(.black.opacity(0.38), in: RoundedRectangle(cornerRadius: 13))
                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.065)))
            }
        }
        .padding(12)
        .background(LinearGradient(colors: [.racing(0x313234), .racing(0x101012)], startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.17)))
        .overlay(alignment: .bottom) {
            Capsule().fill(Color.racing(0xff3b24)).frame(height: 2).padding(.horizontal, 15).shadow(color: .red.opacity(0.7), radius: 8)
        }.accessibilityHidden(true)
    }
}

/// The gantry over the start line at its full width: five columns of four lamps, of which the lower two are the red ones.
struct F1StartGantry: View {
    let lights: Int

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { size in
                ForEach([0.272, 0.728], id: \.self) { x in
                    Rectangle().fill(LinearGradient(colors: [.racing(0x161617), .racing(0x2f2f31), .racing(0x161617)], startPoint: .leading, endPoint: .trailing))
                        .frame(width: 13).position(x: size.size.width * x, y: size.size.height / 2)
                }
            }.frame(height: 22)
            GeometryReader { size in
                let unit = size.size.width / 360
                HStack(spacing: 11 * unit) {
                    ForEach(0..<5, id: \.self) { column(lit: $0 < lights, unit: unit) }
                }
                .frame(width: size.size.width, height: size.size.height)
                .background { housing(unit) }
            }.aspectRatio(360 / 197, contentMode: .fit)
        }.accessibilityHidden(true)
    }

    private func housing(_ unit: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14 * unit, style: .continuous)
        return shape.fill(LinearGradient(colors: [.racing(0x2b2b2c), .racing(0x161617), .racing(0x070707)], startPoint: .top, endPoint: .bottom))
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.34), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom)))
            .overlay(alignment: .bottom) { Rectangle().fill(Color.racing(0xd63d28)).frame(height: 2).padding(.horizontal, 10 * unit) }
    }

    private func column(lit: Bool, unit: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 13 * unit, style: .continuous)
        return VStack(spacing: 5 * unit) {
            ForEach(0..<4, id: \.self) { row in lamp(red: row >= 2, lit: lit && row >= 2, unit: unit).frame(width: 36.5 * unit, height: 36.5 * unit) }
        }
        .frame(width: 58 * unit, height: 171 * unit)
        .background {
            shape.fill(LinearGradient(colors: [.racing(0x1b1b1c), .racing(0x0d0d0d)], startPoint: .top, endPoint: .bottom))
            if lit {
                shape.fill(RadialGradient(colors: [.racing(0xff4526).opacity(0.62), .racing(0xff2a12).opacity(0.2), .clear], center: UnitPoint(x: 0.5, y: 0.75), startRadius: 0, endRadius: 82 * unit))
            }
        }
        .overlay(shape.strokeBorder(.white.opacity(0.075)))
        .background {
            if lit {
                // What the pair throws on the housing around it.
                Ellipse().fill(RadialGradient(colors: [.racing(0xff3a20).opacity(0.75), .racing(0xc81e0c).opacity(0.28), .clear], center: .center, startRadius: 0, endRadius: 72 * unit))
                    .frame(width: 144 * unit, height: 168 * unit).offset(y: 40 * unit)
            }
        }
    }

    private func lamp(red: Bool, lit: Bool, unit: CGFloat) -> some View {
        let glass: [Color] = lit ? [.racing(0xffa184), .racing(0xf9452a), .racing(0xd3270f)]
            : red ? [.racing(0x3a0a07), .racing(0x260504), .racing(0x120202)] : [.racing(0x222223), .racing(0x141415), .racing(0x090909)]
        return ZStack {
            Circle().fill(LinearGradient(colors: lit ? [.racing(0x4d110c), .racing(0x7d1d10)] : [.racing(0x080808), .racing(0x323233)], startPoint: .top, endPoint: .bottom))
                .shadow(color: lit ? .racing(0xff3a1c).opacity(0.95) : .clear, radius: 9 * unit)
            Circle().fill(RadialGradient(colors: glass, center: UnitPoint(x: 0.5, y: lit ? 0.42 : 0.3), startRadius: 0, endRadius: 18 * unit)).padding(2.4 * unit)
            // The window of the sky on the glass.
            Ellipse().fill(.white.opacity(lit ? 0.62 : 0.13)).frame(width: 10 * unit, height: 5.6 * unit)
                .rotationEffect(.degrees(-24)).offset(x: -5.2 * unit, y: -8 * unit)
        }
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

struct F1QuickGames: View {
    @ObservedObject var model: F1CenterModel
    var body: some View {
        let colors = model.colors
        let answered = model.fan.quizAnswers[F1Quiz.dayKey(Date())]?.count ?? 0
        let achievements = model.fan.achievementProgress(now: Date())
        HStack {
            Text(GGStrings.Formula1.games).font(.subheadline.weight(.bold)).foregroundColor(colors.accent)
            Spacer()
            Button { model.push(.games) } label: { Image(systemName: "arrow.up.right").font(.subheadline.weight(.semibold)).foregroundColor(colors.secondary).frame(width: 36, height: 32) }.buttonStyle(.plain).accessibilityLabel(Text(GGStrings.Formula1.games))
        }
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 9) {
                tile(title: GGStrings.Formula1.quiz, detail: "\(answered)/5", route: .quiz) {
                    HStack(spacing: 4) {
                        ForEach(0..<5, id: \.self) { index in
                            RoundedRectangle(cornerRadius: 5).fill(index < answered ? colors.accent : colors.subtle)
                                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(colors.secondary.opacity(0.18)))
                                .frame(width: 20, height: 20)
                        }
                        Image(systemName: "flame.fill").font(.subheadline).foregroundColor(colors.accent)
                    }
                }
                tile(title: GGStrings.Formula1.reaction, detail: model.fan.bestReaction.map { String(format: "%.0f ms", $0 * 1000) } ?? GGStrings.Formula1.start, route: .reaction) {
                    HStack(spacing: 5) {
                        ForEach(0..<5, id: \.self) { _ in
                            Circle().fill(RadialGradient(colors: [.racing(0xffb9a3), .racing(0xf52b16), .racing(0x640900)], center: .topLeading, startRadius: 0, endRadius: 15))
                                .frame(width: 17, height: 17).shadow(color: .red.opacity(0.6), radius: 5)
                        }
                    }.padding(.vertical, 5).padding(.horizontal, 7).background(.black, in: RoundedRectangle(cornerRadius: 6))
                }
                tile(title: GGStrings.Formula1.achievements, detail: "\(achievements.filter { $0.0 >= $0.1 }.count)/\(achievements.count)", route: .achievements) {
                    HStack(spacing: -5) {
                        ForEach(Array([Color.racing(0xbfc6cf), .racing(0xeaca72), .racing(0xc38b60)].enumerated()), id: \.offset) { _, tint in
                            Circle().fill(LinearGradient(colors: [.white, tint, .black, tint], startPoint: .topLeading, endPoint: .bottomTrailing))
                                .overlay(Circle().fill(Color.black.opacity(0.8)).padding(3))
                                .overlay(Image(systemName: "star.fill").font(.system(size: 10, weight: .bold)).foregroundColor(tint))
                                .frame(width: 32, height: 32)
                        }
                    }
                }
            }
        }
    }

    private func tile<Artwork: View>(title: String, detail: String, route: F1Route, @ViewBuilder artwork: () -> Artwork) -> some View {
        Button { model.push(route) } label: {
            VStack(alignment: .leading, spacing: 6) {
                artwork().frame(height: 36, alignment: .leading)
                Spacer(minLength: 2)
                Text(title).font(.subheadline.bold()).lineLimit(2)
                Text(detail).font(.caption.weight(.semibold)).foregroundColor(model.colors.secondary)
            }.padding(12).frame(width: 150, height: 112, alignment: .leading)
                .background(model.colors.panel, in: RoundedRectangle(cornerRadius: 17))
                .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(model.colors.subtle))
        }.buttonStyle(.plain)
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
