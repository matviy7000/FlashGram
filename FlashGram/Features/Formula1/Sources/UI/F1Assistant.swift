import Foundation
import GGCore
import GGHooks
import GGFormula1Core

/// Short answers for «FlashGram AI», from the same data as the screens. They keep to the person's
/// spoiler and time zone choices.
@MainActor
enum F1Assistant {
    static func answer(_ question: GGAssistantHooks.Formula1Question, account: Int64) async -> GGAssistantHooks.Answer? {
        let preferences = F1CenterModel.preferences(account: account)
        let repository = F1Repository.shared
        let year = F1Date.currentYear(), now = Date()
        switch question {
        case .nextRace:
            var season = try? await repository.calendar(year: year, gateway: preferences.gateway)
            if season?.next(at: now) == nil { season = try? await repository.calendar(year: year + 1, gateway: preferences.gateway) }
            guard let next = season?.next(at: now) else { return nil }
            func line(_ session: F1Session) -> String {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: GGLocalization.shared.activeLookupLanguage)
                formatter.timeZone = preferences.formattedZone(session)
                formatter.setLocalizedDateFormatFromTemplate(session.hasTime ? "EEEE d MMMM jm" : "EEEE d MMMM")
                return session.title + " · " + formatter.string(from: session.start)
            }
            var lines = [line(next.session)]
            if let race = next.event.race, race.id != next.session.id { lines.append(line(race)) }
            let relative = RelativeDateTimeFormatter()
            relative.locale = Locale(identifier: GGLocalization.shared.activeLookupLanguage)
            lines.append(relative.localizedString(for: next.session.start, relativeTo: now))
            return GGAssistantHooks.Answer(title: next.event.name, detail: lines.joined(separator: "\n"))
        case .championship:
            guard let calendar = try? await repository.calendar(year: year, gateway: preferences.gateway) else { return nil }
            let season = await repository.fillSeason(calendar)
            guard !season.driverStandings.isEmpty, preferences.permitsSeason(season, now: now) else { return nil }
            func rows(_ standings: [F1Standing]) -> String {
                return standings.prefix(3).enumerated().map { "\($0.offset + 1). \($0.element.name) — \(f1Points($0.element.points))" }.joined(separator: "\n")
            }
            var detail = rows(season.driverStandings)
            if !season.teamStandings.isEmpty { detail += "\n\n" + GGStrings.Formula1.teams + "\n" + rows(season.teamStandings) }
            return GGAssistantHooks.Answer(title: GGStrings.Formula1.standings + " \(year)", detail: detail)
        }
    }
}
