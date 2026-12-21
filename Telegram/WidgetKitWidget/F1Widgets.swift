#if arch(arm64) || arch(x86_64)
import Foundation
import SwiftUI
import WidgetKit
import GGFormula1Core
import ActivityKit

@available(iOS 15.0, *)
private func f1WidgetState() -> F1WidgetState? {
    guard let identifier = Bundle.main.bundleIdentifier,
          let dot = identifier.lastIndex(of: "."),
          let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group." + String(identifier[..<dot])) else { return nil }
    return F1WidgetState.read(container: container)
}

enum F1WidgetSection: String {
    case next, weekend, timing, standings, favorites, news, quiz
    var title: String {
        switch self {
        case .next: return "Formula 1 · Next"
        case .weekend: return "Formula 1 · Weekend"
        case .timing: return "Formula 1 · Timing"
        case .standings: return "Formula 1 · Standings"
        case .favorites: return "Formula 1 · Favorites"
        case .news: return "Formula 1 · News"
        case .quiz: return "Formula 1 · Quiz"
        }
    }
    var route: String {
        switch self {
        case .next, .weekend: return "session"
        case .timing: return "live"
        case .standings: return "season"
        case .favorites: return "drivers"
        case .news: return "news"
        case .quiz: return "quiz"
        }
    }
}

@available(iOS 15.0, *)
struct F1PrimaryWidgetBundle: WidgetBundle {
    var body: some Widget {
        F1NextWidget()
        F1WeekendWidget()
        F1TimingWidget()
        F1StandingsWidget()
    }
}

@available(iOS 15.0, *)
struct F1SecondaryWidgetBundle: WidgetBundle {
    var body: some Widget {
        F1FavoritesWidget()
        F1NewsWidget()
        F1QuizWidget()
    }
}

@available(iOS 15.0, *)
struct F1WidgetEntry: TimelineEntry {
    let date: Date
    let state: F1WidgetState?
}
@available(iOS 15.0, *)
struct F1WidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> F1WidgetEntry { F1WidgetEntry(date: Date(), state: nil) }
    func getSnapshot(in context: Context, completion: @escaping (F1WidgetEntry) -> Void) {
        completion(F1WidgetEntry(date: Date(), state: f1WidgetState()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<F1WidgetEntry>) -> Void) {
        let state = f1WidgetState()
        let now = Date()
        let refresh = now.addingTimeInterval(15 * 60)
        let entry = F1WidgetEntry(date: now, state: state)
        if let start = state?.date, start > now && start < refresh {
            completion(Timeline(entries: [entry, F1WidgetEntry(date: start, state: state)], policy: .after(refresh)))
        } else {
            completion(Timeline(entries: [entry], policy: .after(refresh)))
        }
    }
}

@available(iOS 15.0, *)
private struct F1InfoConfiguration {
    let section: F1WidgetSection
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "FlashGram.Formula1." + section.rawValue, provider: F1WidgetProvider()) { entry in
            F1WidgetView(entry: entry, section: section)
        }
        .configurationDisplayName(section.title)
        .description("FlashGram")
        .supportedFamilies(families)
    }
    private var families: [WidgetFamily] {
        if #available(iOS 16.0, *) {
            if section == .next { return [.systemSmall,.systemMedium,.systemLarge,.accessoryInline,.accessoryRectangular,.accessoryCircular] }
            return [.systemSmall,.systemMedium,.systemLarge,.accessoryRectangular]
        }
        return [.systemSmall,.systemMedium,.systemLarge]
    }
}

@available(iOS 15.0, *)
struct F1NextWidget: Widget {
    var body: some WidgetConfiguration { F1InfoConfiguration(section: .next).body }
}

@available(iOS 15.0, *)
struct F1WeekendWidget: Widget {
    var body: some WidgetConfiguration { F1InfoConfiguration(section: .weekend).body }
}

@available(iOS 15.0, *)
struct F1TimingWidget: Widget {
    var body: some WidgetConfiguration { F1InfoConfiguration(section: .timing).body }
}

@available(iOS 15.0, *)
struct F1StandingsWidget: Widget {
    var body: some WidgetConfiguration { F1InfoConfiguration(section: .standings).body }
}

@available(iOS 15.0, *)
struct F1FavoritesWidget: Widget {
    var body: some WidgetConfiguration { F1InfoConfiguration(section: .favorites).body }
}

@available(iOS 15.0, *)
struct F1NewsWidget: Widget {
    var body: some WidgetConfiguration { F1InfoConfiguration(section: .news).body }
}

@available(iOS 15.0, *)
struct F1QuizWidget: Widget {
    var body: some WidgetConfiguration { F1InfoConfiguration(section: .quiz).body }
}

@available(iOS 15.0, *)
private struct F1WidgetTrack: View {
    let geometry: F1CircuitGeometry
    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) * 0.91
            let points = geometry.points.map { CGPoint(x: size.width / 2 + CGFloat($0.x - 0.5) * scale,
                                                       y: size.height / 2 + CGFloat($0.y - 0.5) * scale) }
            guard points.count > 2 else { return }
            var path = Path()
            path.addLines(points)
            path.closeSubpath()
            context.stroke(path, with: .color(.red.opacity(0.2)), style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round))
            context.stroke(path, with: .color(.orange), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            if let first = points.first {
                context.fill(Path(ellipseIn: CGRect(x: first.x - 3, y: first.y - 3, width: 6, height: 6)), with: .color(.white))
            }
        }.accessibilityHidden(true)
    }
}

@available(iOS 15.0, *)
private struct F1WidgetView: View {
    let entry: F1WidgetEntry
    let section: F1WidgetSection
    @Environment(\.widgetFamily) private var family
    private let background = LinearGradient(colors: [Color(red: 0.28, green: 0.09, blue: 0.08), Color(red: 0.045, green: 0.052, blue: 0.07)], startPoint: .topTrailing, endPoint: .bottomLeading)
    var body: some View {
        if #available(iOS 17.0, *) {
            content.containerBackground(background, for: .widget)
        } else {
            content.padding(10).background(background)
        }
    }
    @ViewBuilder private var content: some View {
        if #available(iOS 16.0, *), [.accessoryCircular, .accessoryRectangular, .accessoryInline].contains(family) {
            if family == .accessoryInline {
                Text(entry.state?.title ?? "Formula 1").widgetURL(link)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.state?.title ?? "Formula 1").font(.caption.bold()).lineLimit(1)
                    if let date = entry.state?.date, date > entry.date { Text(date, style: .timer).monospacedDigit().font(.caption) }
                    else { Text(entry.state?.subtitle ?? "FlashGram").font(.caption2).lineLimit(1) }
                }.widgetURL(link)
            }
        } else {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Image(systemName: "flag.checkered").foregroundColor(.orange)
                    Text("FlashGram").font(.caption2.weight(.bold)).foregroundColor(.orange)
                    Spacer()
                    if let state = entry.state, state.isStale(now: entry.date) {
                        Image(systemName: "clock").font(.caption2).accessibilityLabel(Text(state.staleLabel))
                    }
                }
                if let state = entry.state {
                    if section == .next || section == .weekend {
                        HStack(alignment: .center, spacing: 8) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(state.title).font(.headline.bold()).lineLimit(2).minimumScaleFactor(0.7)
                                Text(state.subtitle).font(.caption2).lineLimit(1).foregroundColor(.white.opacity(0.7))
                                if let date = state.date, date > entry.date {
                                    Text(date, style: .timer).font(.system(.title2, design: .monospaced).weight(.heavy)).foregroundColor(.orange).lineLimit(1).minimumScaleFactor(0.6)
                                } else if let date = state.date {
                                    Text(date, style: .date).font(.caption)
                                }
                            }
                            Spacer(minLength: 0)
                            if family != .systemSmall, let id = state.circuitGeometryID, let geometry = F1CircuitGeometry.geometry(id: id) {
                                F1WidgetTrack(geometry: geometry).frame(width: 104, height: 88)
                            }
                        }

                    }
                    if state.hidden && ![.next,.weekend,.quiz].contains(section) {
                        Text(state.hiddenLabel).font(.caption)
                    } else {
                        ForEach(Array(rows(state).prefix(family == .systemLarge ? 7 : family == .systemMedium ? (section == .weekend ? 1 : 4) : section == .standings ? 3 : 2).enumerated()), id: \.offset) { index, row in
                            HStack(spacing: 4) {
                                if section == .standings { Text(String(index + 1)).font(.caption2.bold().monospacedDigit()).foregroundColor(.orange) }
                                Text(row.title).font(.caption.weight(.semibold)).lineLimit(1)
                                Spacer(minLength: 2)
                                Text(row.detail).font(.caption2.monospacedDigit()).lineLimit(1)
                            }
                        }
                    }
                } else {
                    Text("Formula 1").font(.headline)
                    Image(systemName: "flag.checkered").font(.largeTitle)
                    Text("FlashGram").font(.caption)
                }
                Spacer(minLength: 0)
            }.foregroundColor(.white).widgetURL(link).frame(maxWidth: .infinity,maxHeight: .infinity,alignment: .topLeading)
        }
    }
    private var link: URL? {
        let id = [.next,.weekend,.timing].contains(section) ? entry.state?.sessionID : nil
        return F1DeepLink(route: section.route, sessionID: id).url
    }
    private func rows(_ state: F1WidgetState) -> [F1WidgetRow] {
        switch section {
        case .next: return []
        case .weekend: return state.schedule
        case .timing: return state.timing.isEmpty ? state.result : state.timing
        case .standings: return family == .systemLarge ? state.standings + state.teams : state.standings
        case .favorites: return state.favorites
        case .news: return state.news
        case .quiz: return state.quiz
        }
    }
}

@available(iOS 16.2, *)
struct F1LiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: F1ActivityAttributes.self) { context in
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Formula 1", systemImage: "flag.checkered").font(.caption.weight(.heavy)).foregroundColor(.orange)
                    Text(context.attributes.title).font(.headline).lineLimit(2)
                    Text(context.state.status).font(.caption)
                }
                Spacer()
                VStack(alignment: .trailing) {
                    if let date = context.state.date, date > Date() {
                        Text(date, style: .timer).font(.title2.bold().monospacedDigit())
                    } else {
                        Text(context.state.detail).font(.subheadline.bold()).lineLimit(2)
                        Text(context.state.updated, style: .relative).font(.caption2)
                    }
                }
            }.padding(15).activityBackgroundTint(Color(red:0.13,green:0.045,blue:0.04)).foregroundColor(.white)
                .widgetURL(F1DeepLink(route: "session",sessionID:context.attributes.sessionID).url)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "flag.checkered").foregroundColor(.orange)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let date = context.state.date, date > Date() {
                        Text(date,style:.timer).font(.headline.monospacedDigit())
                    } else { Text(context.state.detail).font(.caption).lineLimit(1) }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.attributes.title + " · " + context.state.status).font(.subheadline).lineLimit(2)
                }
            } compactLeading: {
                Image(systemName: "flag.checkered").foregroundColor(.orange)
            } compactTrailing: {
                if let date = context.state.date, date > Date() {
                    Text(date,style:.timer).monospacedDigit().frame(maxWidth: 60)
                } else { Text("F1").font(.caption.bold()) }
            } minimal: {
                Image(systemName: "flag.checkered").foregroundColor(.orange)
            }.widgetURL(F1DeepLink(route: "session",sessionID:context.attributes.sessionID).url)
        }
    }
}
#endif
