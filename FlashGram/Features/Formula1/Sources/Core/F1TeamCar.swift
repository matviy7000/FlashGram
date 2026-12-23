import Foundation

/// A constructor's car of the 2026 season: the 3D model and the pictures in the bundles go by its id.
public struct F1TeamCar: Identifiable, Hashable, Sendable {
    public let id: String
    public let team: String
    public let chassis: String

    /// A fixed order, so that the garage gives no hint of the standings.
    public static let all = [
        F1TeamCar(id: "mclaren", team: "McLaren", chassis: "MCL40"), F1TeamCar(id: "ferrari", team: "Ferrari", chassis: "SF-26"),
        F1TeamCar(id: "red_bull", team: "Red Bull Racing", chassis: "RB22"), F1TeamCar(id: "mercedes", team: "Mercedes", chassis: "W17"),
        F1TeamCar(id: "aston_martin", team: "Aston Martin", chassis: "AMR26"), F1TeamCar(id: "williams", team: "Williams", chassis: "FW48"),
        F1TeamCar(id: "alpine", team: "Alpine", chassis: "A526"), F1TeamCar(id: "haas", team: "Haas", chassis: "VF-26"),
        F1TeamCar(id: "rb", team: "Racing Bulls", chassis: "VCARB 03"), F1TeamCar(id: "audi", team: "Audi", chassis: "R26"),
        F1TeamCar(id: "cadillac", team: "Cadillac", chassis: "MAC-26")
    ]

    public static func car(_ teamID: String?) -> F1TeamCar? {
        let id: String
        switch teamID?.lowercased() {
        case "haas_f1": id = "haas"
        case "racing_bulls", "alphatauri": id = "rb"
        case "sauber", "kick_sauber": id = "audi"
        case "aston_martin_f1_team": id = "aston_martin"
        case let other?: id = other
        case nil: return nil
        }
        return self.all.first { $0.id == id }
    }

    /// The car that many places further on, round and round.
    public func next(_ step: Int) -> F1TeamCar {
        let all = Self.all, place = all.firstIndex(of: self) ?? 0
        return all[((place + step) % all.count + all.count) % all.count]
    }

    /// Another car every day, for a widget that cannot know the favourite team.
    public static func ofTheDay(_ date: Date, calendar: Calendar = .current) -> F1TeamCar {
        let day = calendar.ordinality(of: .day, in: .era, for: date) ?? 0
        return self.all[day % self.all.count]
    }
}
