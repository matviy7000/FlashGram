import Foundation

public enum F1SpoilerMode: String, Codable, CaseIterable, Sendable {
    case show, manual, timed
}

public struct F1Preferences: Codable, Equatable, Sendable {
    public var spoiler: F1SpoilerMode = .show
    public var spoilerHours = 24
    public var hideLive = false
    public var tvDelay = 0
    public var timeZone = "device"
    public var fahrenheit = false
    public var mph = false
    public var compactTower = false
    public var favoritesDrivers: Set<String> = []
    public var favoritesTeams: Set<String> = []
    public var favoriteCircuitIDs: Set<String> = []
    public var revealedSessions: Set<String> = []
    public var revealedSeasons: Set<Int> = []
    public var gateway = ""
    public var newsFeed = ""
    public var reminderMinutes = 15
    public var reminderIDs: Set<String> = []
    public var liveAlerts = false
    public var onboardingComplete = false

    public init() {}

    public func permits(session: F1Session, now: Date, live: Bool) -> Bool {
        if live && hideLive { return false }
        if spoiler == .show { return true }
        if revealedSessions.contains(session.id) { return true }
        if spoiler == .manual { return false }
        guard let end = session.end else { return false }
        return now >= end.addingTimeInterval(Double(max(1, spoilerHours)) * 3600)
    }

    /// Standings and profile statistics can reveal results of several sessions.
    public func permitsSeason(_ season: F1Season, now: Date) -> Bool {
        if spoiler == .show { return !hideLive }
        if revealedSeasons.contains(season.year) { return !hideLive }
        let past = season.events.flatMap(\.sessions).filter { !$0.cancelled && $0.start <= now }
        return !past.isEmpty && past.allSatisfy { permits(session: $0, now: now, live: false) } && !hideLive
    }

    public func formattedZone(_ session: F1Session?) -> TimeZone {
        if timeZone == "utc" { return TimeZone(secondsFromGMT: 0)! }
        if timeZone == "track", let zone = session?.timezone { return zone }
        return .current
    }
}

public struct F1QuizQuestion: Codable, Identifiable, Sendable {
    public let id: String
    public let questionKey: Int
    public let options: [String]
    public let answer: Int
    public init(id: String, questionKey: Int, options: [String], answer: Int) {
        self.id = id; self.questionKey = questionKey; self.options = options; self.answer = answer
    }
}

public enum F1Quiz {
    /// Original questions about established F1 history and rules. See module sources in README.
    public static let questions: [F1QuizQuestion] = [
        .init(id: "champion1950", questionKey: 0, options: ["Giuseppe Farina", "Juan Manuel Fangio", "Alberto Ascari", "Stirling Moss"], answer: 0),
        .init(id: "first1950", questionKey: 1, options: ["Monza", "Silverstone", "Spa-Francorchamps", "Monaco"], answer: 1),
        .init(id: "seven", questionKey: 2, options: ["Alain Prost", "Sebastian Vettel", "Michael Schumacher", "Jackie Stewart"], answer: 2),
        .init(id: "monaco", questionKey: 3, options: ["Montréal", "Singapore", "Baku", "Monte-Carlo"], answer: 3),
        .init(id: "2010", questionKey: 4, options: ["25", "20", "15", "10"], answer: 0),
        .init(id: "constructors", questionKey: 5, options: ["1950", "1958", "1968", "1980"], answer: 1),
        .init(id: "senna", questionKey: 6, options: ["Argentina", "France", "Brazil", "Italy"], answer: 2),
        .init(id: "sprint", questionKey: 7, options: ["2003", "2010", "2019", "2021"], answer: 3),
        .init(id: "suzuka", questionKey: 8, options: ["Japan", "China", "Malaysia", "Australia"], answer: 0),
        .init(id: "fangio", questionKey: 9, options: ["3", "5", "7", "8"], answer: 1),
        .init(id: "hamilton", questionKey: 10, options: ["2007", "2010", "2008", "2012"], answer: 2),
        .init(id: "spa", questionKey: 11, options: ["Germany", "France", "Austria", "Belgium"], answer: 3),
        .init(id: "lap2025", questionKey: 12, options: ["0", "1", "2", "3"], answer: 0),
        .init(id: "sprint2022", questionKey: 13, options: ["3", "8", "10", "25"], answer: 1),
        .init(id: "austin", questionKey: 14, options: ["Florida", "California", "Texas", "Nevada"], answer: 2)
    ]

    public static func dayKey(_ date: Date, zone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }

    public static func daily(_ day: String) -> [F1QuizQuestion] {
        let ordinal = Int((F1Date.parse(day) ?? Date(timeIntervalSince1970: 0)).timeIntervalSince1970 / 86_400)
        let groups = questions.count / 5
        let group = ((ordinal % groups) + groups) % groups
        return Array(questions[(group * 5)..<(group * 5 + 5)])
    }
}

public struct F1Prediction: Codable, Equatable, Sendable {
    public let eventID: String
    public var choices: [String]
    public let created: Date
    public var score: Int?
    public var void: Bool = false

    public init?(eventID: String, choices: [String], now: Date, start: Date) {
        guard now < start, choices.count == 3, Set(choices).count == 3, choices.allSatisfy({ !$0.isEmpty }) else { return nil }
        self.eventID = eventID; self.choices = choices; created = now
    }

    public mutating func grade(podium: [String], cancelled: Bool) {
        if cancelled { void = true; score = nil; return }
        guard podium.count == 3, Set(podium).count == 3 else { return }
        void = false
        score = choices.enumerated().reduce(0) { total, choice in
            total + (podium[choice.offset] == choice.element ? 5 : (podium.contains(choice.element) ? 2 : 0))
        }
    }
}

public struct F1SavedRace: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let eventName: String
    public let date: Date

    public init(event: F1Event, session: F1Session) {
        self.id = session.id; eventName = event.name; date = session.start
    }
}

/// One start of the reaction game: how long the lights had been out at the touch, or no time for a jump start.
public struct F1ReactionStart: Codable, Equatable, Sendable {
    public let seconds: Double?

    public init(seconds: Double?) { self.seconds = seconds }

    public var milliseconds: Int? { seconds.map { Int(($0 * 1000).rounded()) } }
    public var grade: F1ReactionGrade? { milliseconds.map(F1ReactionGrade.init(milliseconds:)) }
}

/// The game's own scale, fastest first. A time is graded as it is shown, in whole milliseconds.
public enum F1ReactionGrade: CaseIterable, Sendable {
    case pole, frontRow, points, back

    public init(milliseconds: Int) {
        switch milliseconds {
        case ..<200: self = .pole
        case ..<250: self = .frontRow
        case ...300: self = .points
        default: self = .back
        }
    }
}

public struct F1FanState: Codable, Sendable {
    /// Nobody answers the lights faster than this: such a touch was on its way before they went out.
    public static let fastestReaction = 0.08
    public var preferences = F1Preferences()
    public var quizAnswers: [String: [String: Int]] = [:]
    public var reactionResults: [Double] = []
    public var falseStarts = 0
    /// The last ten starts, oldest first, with the jump starts among them.
    public var recentStarts: [F1ReactionStart]?
    public var predictions: [String: F1Prediction] = [:]
    public var viewedEvents: Set<String> = []
    public var viewedDrivers: Set<String> = []
    public var viewedTeams: Set<String> = []
    public var viewedCircuits: Set<String> = []
    public var replayCount = 0
    public var comparedPairs: Set<String> = []
    public var sharedCount = 0
    public var savedRaces: [String: F1SavedRace]?

    public init() {}

    public mutating func toggleSavedRace(event: F1Event, session: F1Session) {
        if savedRaces?[session.id] != nil { savedRaces?.removeValue(forKey: session.id) }
        else { savedRaces = (savedRaces ?? [:]).merging([session.id: F1SavedRace(event: event, session: session)]) { _, new in new } }
    }

    @discardableResult public mutating func answer(day: String, question: F1QuizQuestion, option: Int) -> Bool {
        guard (0..<question.options.count).contains(option), F1Quiz.daily(day).contains(where: { $0.id == question.id }),
              quizAnswers[day]?[question.id] == nil else { return false }
        quizAnswers[day, default: [:]][question.id] = option
        return true
    }

    public func quizScore(day: String) -> Int {
        F1Quiz.daily(day).filter { quizAnswers[day]?[$0.id] == $0.answer }.count
    }

    public func streak(now: Date, zone: TimeZone = .current) -> Int {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        var date = now
        if (quizAnswers[F1Quiz.dayKey(date, zone: zone)]?.count ?? 0) < 5 {
            date = calendar.date(byAdding: .day, value: -1, to: date) ?? date
        }
        var count = 0
        while (quizAnswers[F1Quiz.dayKey(date, zone: zone)]?.count ?? 0) == 5 {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: date), previous < date else { break }
            date = previous
        }
        return count
    }

    public var bestReaction: Double? { reactionResults.filter { $0 > 0 }.min() }

    /// The last ten starts, newest first. Times from before the jump starts were kept stand in for them.
    public var starts: [F1ReactionStart] {
        (recentStarts ?? reactionResults.suffix(10).map(F1ReactionStart.init(seconds:))).reversed()
    }

    /// Of the times among the last ten starts: a jump start has none.
    public var averageReaction: Double? {
        let times = starts.compactMap(\.seconds)
        return times.isEmpty ? nil : times.reduce(0, +) / Double(times.count)
    }

    public mutating func recordReaction(seconds: Double) {
        guard seconds.isFinite, seconds >= Self.fastestReaction, seconds <= 10 else { return }
        remember(F1ReactionStart(seconds: seconds))
        reactionResults.append(seconds)
        if reactionResults.count > 1000 { reactionResults.removeFirst(reactionResults.count - 1000) }
    }

    public mutating func recordFalseStart() {
        remember(F1ReactionStart(seconds: nil))
        falseStarts += 1
    }

    private mutating func remember(_ start: F1ReactionStart) {
        recentStarts = Array((starts.reversed() + [start]).suffix(10))
    }

    public func achievementProgress(now: Date) -> [(Int, Int)] {
        let answered = quizAnswers.values.reduce(0) { $0 + $1.count }
        let correct = quizAnswers.keys.reduce(0) { $0 + quizScore(day: $1) }
        let perfect = quizAnswers.keys.filter { quizScore(day: $0) == 5 }.count
        let days = quizAnswers.values.filter { $0.count == 5 }.count
        let scored = predictions.values.filter { $0.score != nil }.count
        let score = predictions.values.compactMap(\.score).reduce(0, +)
        return [(answered, 5), (answered, 50), (correct, 25), (perfect, 1), (days, 7),
                (streak(now: now), 7), (reactionResults.count, 1), (reactionResults.count, 20),
                (bestReaction.map { $0 < 0.25 ? 1 : 0 } ?? 0, 1), (predictions.count, 1),
                (scored, 5), (score, 20), (viewedEvents.count, 5), (viewedDrivers.count, 10),
                (viewedTeams.count, 5), (viewedCircuits.count, 5), (replayCount, 1),
                (comparedPairs.count, 3), (preferences.favoritesDrivers.count + preferences.favoritesTeams.count, 3),
                (sharedCount, 3)]
    }
}
