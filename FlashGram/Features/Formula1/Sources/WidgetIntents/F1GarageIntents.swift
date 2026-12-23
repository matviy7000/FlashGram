#if os(iOS) && canImport(AppIntents)
import AppIntents
import Foundation
import GGCore
import GGFormula1Core

/// The car of the Garage widgets that are switched with their arrows. Kept in the extension itself: a free-team
/// sideload may come without the App Group.
public enum F1GarageChoice {
    private static let key = "formula1.garage.team"

    public static var car: F1TeamCar? { return F1TeamCar.car(UserDefaults.standard.string(forKey: self.key)) }

    /// Goes on from the stored car, not from the one in the tapped picture: quick taps come before the new picture does.
    public static func turn(from shown: String, by step: Int) {
        let next = (self.car ?? F1TeamCar.car(shown) ?? F1TeamCar.all[0]).next(step)
        UserDefaults.standard.set(next.id, forKey: self.key)
    }
}

/// An answer to "Team" in "Edit Widget".
@available(iOS 17.0, *)
public struct F1GarageTeam: AppEntity {
    public static var typeDisplayRepresentation: TypeDisplayRepresentation = "Team"
    public static var defaultQuery = F1GarageTeamQuery()
    /// The arrows on the widget decide.
    static let arrows = "arrows"

    public let id: String

    public var car: F1TeamCar? { return F1TeamCar.car(self.id) }

    public var displayRepresentation: DisplayRepresentation {
        guard let car = self.car else { return DisplayRepresentation(title: "\(GGStrings.Formula1.garageArrows)") }
        return DisplayRepresentation(title: "\(car.team)", subtitle: "\(car.chassis)")
    }
}

@available(iOS 17.0, *)
public struct F1GarageTeamQuery: EntityQuery {
    public init() {}

    /// The system asks for the names without drawing the widget, so nothing has told the strings the language yet.
    private func all() -> [F1GarageTeam] {
        GGLocalization.shared.setTelegramLanguageCode(Locale.preferredLanguages.first ?? "en")
        return [F1GarageTeam(id: F1GarageTeam.arrows)] + F1TeamCar.all.map { F1GarageTeam(id: $0.id) }
    }

    public func entities(for identifiers: [String]) async throws -> [F1GarageTeam] { return self.all().filter { identifiers.contains($0.id) } }
    public func suggestedEntities() async throws -> [F1GarageTeam] { return self.all() }
    public func defaultResult() async -> F1GarageTeam? { return self.all().first }
}

/// "Edit Widget" of the Garage.
@available(iOS 17.0, *)
public struct F1GarageConfigurationIntent: WidgetConfigurationIntent {
    public static var title: LocalizedStringResource = "Garage"
    public static var isDiscoverable = false

    @Parameter(title: "Team") public var team: F1GarageTeam?

    public init() {}
}

/// An arrow of the Garage widget. It runs in the extension, and the system draws the widget again after it.
@available(iOS 17.0, *)
public struct F1GarageTurnIntent: AppIntent {
    public static var title: LocalizedStringResource = "Another team"
    public static var isDiscoverable = false

    @Parameter(title: "Team") public var shown: String
    @Parameter(title: "Step") public var step: Int

    public init() {}

    public init(shown: String, step: Int) {
        self.shown = shown
        self.step = step
    }

    public func perform() async throws -> some IntentResult {
        F1GarageChoice.turn(from: self.shown, by: self.step)
        return .result()
    }
}
#endif
