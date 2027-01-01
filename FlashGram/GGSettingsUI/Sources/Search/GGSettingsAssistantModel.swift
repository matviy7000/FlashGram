import Foundation

struct GGSettingsAssistantCommand: Equatable {
    enum Operation: Equatable, Codable {
        case find
        case toggle(Bool)
        case set(String)
        case step(Int)
        /// By a stated amount: "збільш на 20%".
        case shift(Double)
        /// Back to what it was before anyone changed it.
        case reset
    }

    let subject: String
    let operation: Operation

    private static let verbs: [(prefixes: [String], operation: Operation)] = [
        (["turn off", "switch off", "disable", "вимкни", "вимкнути", "вимкнеш", "вимикай", "виключи", "виключити", "відключи", "відключити", "відруби", "деактивуй", "прибери", "забери", "убери", "выключи", "выключить", "отключи", "отключить", "أوقف", "عطّل"], .toggle(false)),
        (["turn on", "switch on", "enable", "увімкни", "увімкнути", "увімкнеш", "ввімкни", "ввімкнути", "включи", "включити", "вмикай", "вмикни", "вмикнеш", "вруби", "запусти", "запустити", "активуй", "активувати", "включить", "شغّل", "فعّل"], .toggle(true)),
        (["turn down", "reduce", "lower", "зменши", "зменш", "зменшити", "приглуши", "приглушити", "послаб", "скрути", "понизь", "уменьши", "خفّض"], .step(-1)),
        (["turn up", "increase", "raise", "збільши", "збільш", "збільшити", "підсиль", "посиль", "підніми", "підкрути", "увеличь", "повысь", "ارفع"], .step(1)),
        (["reset", "restore", "скинь", "скинути", "скидай", "сбрось", "сбросить", "أعد ضبط"], .reset),
        (["set", "change", "switch to", "встанови", "встановити", "вистав", "виставити", "постав", "поставити", "зміни", "змінити", "поміняй", "поміняти", "зроби", "зробити", "перемкни", "перемкнути", "переключи", "переключити", "установи", "установить", "поменяй", "измени", "غيّر", "اضبط"], .set("")),
        (["show me", "where can i find", "where is", "how do i enable", "how do i disable", "find", "open", "show",
          "де знайти", "де знаходиться", "як знайти", "як відкрити", "як увімкнути", "як включити", "як вимкнути",
          "чи увімкнено", "чи ввімкнено", "чи включено", "чи вимкнено", "чи працює", "чи активний", "чи активна",
          "чи увімкнений", "чи увімкнена", "чи увімкнені", "чи ввімкнений", "чи ввімкнена", "чи ввімкнені", "чи вимкнений", "чи вимкнена", "чи вимкнені", "чи працюють", "чи активні",
          "включен ли", "включена ли", "включены ли", "включено ли", "is the", "are the",
          "знайди", "відкрий", "покажи", "підкажи", "скажи", "де", "где найти", "как включить", "как выключить", "открой", "найди", "أين", "افتح"], .find)
    ]

    private static let leadIns = ["а ти можеш", "чи можна", "чи можеш", "а можеш", "ти можеш", "тепер давай", "а тепер", "тепер",
                                   "мені потрібно", "мені треба", "я б хотіла", "я б хотів", "було б добре", "будь ласка", "будь-ласка",
                                   "вибач", "давай", "можеш", "можна", "я хочу", "хочу", "прошу", "пліз", "шоб", "щоб", "щоби",
                                   "а ну", "ану", "ну", "дивись", "слухай", "коротше", "короче", "зможеш", "будь добрий",
                                   "please", "can you", "could you", "i want you to", "пожалуйста", "можешь", "можно", "من فضلك",
                                   "привіт", "привітик", "вітаю", "добрий день", "добрий вечір", "добрий ранок", "хай", "привет", "здравствуй", "добрый день", "hello", "hi", "hey",
                                   "окей", "добре", "ок", "ok", "okay", "ладно", "хорошо", "бот", "асистент", "ассистент", "flashgram ai", "флешграм ай", "друже", "бро", "bro",
                                   "а", "і ще", "а ще", "ще", "ще раз", "також", "ещё", "еще", "also", "швиденько", "швидко", "быстро", "сделай так чтобы", "тепер", "зараз", "потім", "теперь", "сейчас", "now", "зроби так щоб", "зроби так шоб", "зроби мені", "мне нужно", "мне надо", "я хочу чтобы"]

    static func cleanPhrase(_ input: String) -> String {
        var phrase = String(input.prefix(400))
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while let lead = self.leadIns.first(where: { phrase.hasPrefix($0 + " ") || phrase.hasPrefix($0 + ",") }) {
            phrase = String(phrase.dropFirst(lead.count).drop(while: { $0.isWhitespace || $0 == "," }))
        }
        let trailingPoliteness = #"[\s,]+(?:будь[ -]ласка|пліз|please|пожалуйста)(?=[.!?…]*$)"#
        return phrase.replacingOccurrences(of: trailingPoliteness, with: "", options: .regularExpression)
    }

    private static let editSeparator = try! NSRegularExpression(
        pattern: #"(?:\s*[,;]\s*(?:(?:і|й|та|а|и)\s+)?(?:потім|then|затем|ще|також|ещё|also)\s+|\s*[;\n]+\s*|,\s+(?:(?:і|й|та|а|и|and)\s+)?|\s+(?:(?:і|й|та|а|и)\s+)?(?:потім|затем)\s+|\s+(?:and then|then|а також|а ще|і|й|та|и|and|plus|плюс)\s+)"#,
        options: .caseInsensitive
    )

    /// The longest list of edits taken from one message.
    static let maximumEdits = 6

    static func parts(of input: String) -> [String] {
        let bounded = self.cleanPhrase(String(input.prefix(400)).replacingOccurrences(of: #"\s*[\r\n]+\s*"#, with: "; ", options: .regularExpression))
        var start = bounded.startIndex
        var parts: [String] = []
        for match in self.editSeparator.matches(in: bounded, range: NSRange(bounded.startIndex..., in: bounded)) {
            guard let range = Range(match.range, in: bounded) else { continue }
            parts.append(String(bounded[start ..< range.lowerBound]))
            start = range.upperBound
        }
        parts.append(String(bounded[start...]))
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func editSequence(_ input: String) -> [Self]? {
        let parts = self.parts(of: input)
        guard (2 ... self.maximumEdits).contains(parts.count) else { return nil }
        let commands = parts.compactMap(self.parse)
        guard commands.count == parts.count, commands.allSatisfy({ $0.operation != .find }) else { return nil }
        return commands
    }

    /// A phrase as the person meant it: "вмкни сніг" and "dbvryb cysu" are "вимкни сніг(у)". The first word is mended
    /// only into a verb that it is one slip away from, and only if all such verbs ask for the same.
    static func mended(_ input: String) -> String {
        var text = input
        if let relaid = GGSettingsAssistantSpelling.relaid(input), let verb = self.cleanPhrase(relaid).split(separator: " ").first,
           self.statedOperation(String(verb), includeSet: true) != nil || self.verbs.last?.prefixes.contains(String(verb)) == true {
            text = relaid
        }
        let phrase = self.cleanPhrase(text)
        guard let word = phrase.split(separator: " ").first.map(String.init), word.count >= 5, phrase.count > word.count else { return text }
        let known = self.verbs.flatMap { entry in entry.prefixes.filter { !$0.contains(" ") && $0.count >= 5 }.map { ($0, entry.operation) } }
        guard !known.contains(where: { $0.0 == word }) else { return text }
        let near = known.filter { GGSettingsAssistantSpelling.distance($0.0, word, limit: 1) <= 1 }
        guard let first = near.first, near.allSatisfy({ $0.1 == first.1 }) else { return text }
        return first.0 + phrase.dropFirst(word.count)
    }

    static func parse(_ input: String) -> Self? {
        let clean = self.cleanPhrase(input)
        let phrase = clean.trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?…"))
            .replacingOccurrences(of: #",(?=\s+(?:щоб|щоби|шоб)\b)"#, with: "", options: .regularExpression)
        guard !phrase.isEmpty else {
            return nil
        }
        let readOnly = self.isReadOnlyRequest(input)
        if !readOnly, let command = self.visibilityCommand(phrase) {
            return command
        }
        if !readOnly, let theme = self.requestedFlashTheme(phrase) {
            return Self(subject: "FlashGram style", operation: .set(theme))
        }

        for (prefixes, operation) in self.verbs {
            guard !readOnly || operation == .find else { continue }
            for prefix in prefixes {
                let prefix = prefix.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil) + " "
                guard phrase.hasPrefix(prefix) else {
                    continue
                }
                let subject = String(phrase.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !subject.isEmpty else {
                    return nil
                }
                switch operation {
                case .set:
                    if ["щоб ", "щоби ", "шоб "].contains(where: { subject.hasPrefix($0) }),
                       let command = self.desiredState("хочу " + subject, subject: self.cleanPhrase(subject)) {
                        return command
                    }
                    return self.targetValue(subject) ?? self.playlistLayout(subject) ?? self.relativeAdjustment(subject) ?? Self(subject: subject, operation: .find)
                case .step:
                    if let target = self.targetValue(subject, separators: [" до ", " to "]), ![" на ", " by "].contains(where: subject.contains) {
                        return target
                    }
                    // A stated amount should not silently become a single slider tick.
                    if let amount = self.targetValue(subject, separators: [" на ", " by "]), case let .set(value) = amount.operation {
                        if self.extreme(value) != nil { return amount }
                        guard case let .step(direction) = operation, let number = self.number(value) else { return Self(subject: subject, operation: .find) }
                        return Self(subject: amount.subject, operation: .shift(abs(number) * Double(direction)))
                    }
                case .reset:
                    let target = subject.replacingOccurrences(of: #"\s+(?:до стандартн\w+|за замовчуванням|на стандартн\w+|по умолчанию|to default|to defaults)$"#, with: "", options: .regularExpression)
                    return Self(subject: target, operation: .reset)
                default: break
                }
                return Self(subject: subject, operation: operation)
            }
        }
        // A wish states what should be, so it is read before the read-only
        // early exit: "хочу щоб не було снігу" starts with "не" but is an edit.
        // The wish is detected on the raw input: politeness and the wish itself
        // are already stripped from `phrase`.
        if self.isWish(input), let command = self.desiredState(input, subject: phrase) {
            return command
        }
        if readOnly {
            return Self(subject: phrase, operation: .find)
        }
        for prefix in ["turn ", "switch "] where phrase.hasPrefix(prefix) {
            let target = phrase.dropFirst(prefix.count).trimmingCharacters(in: .punctuationCharacters)
            for (suffix, enabled) in [(" on", true), (" off", false)] where target.hasSuffix(suffix) {
                let subject = String(target.dropLast(suffix.count))
                if !subject.isEmpty {
                    return Self(subject: subject, operation: .toggle(enabled))
                }
            }
        }
        for (suffix, enabled) in [(" вимкни", false), (" виключи", false), (" відключи", false), (" увімкни", true), (" включи", true), (" ввімкни", true)] where phrase.hasSuffix(suffix) {
            return Self(subject: String(phrase.dropLast(suffix.count)), operation: .toggle(enabled))
        }
        if !clean.hasSuffix("?"), let setting = self.targetValue(phrase, separators: ["=", ": "]) {
            return setting
        }
        if !readOnly, let adjustment = self.relativeAdjustment(phrase) {
            return adjustment
        }
        // "блискавки на максимум": no verb, but nothing else than a value.
        if !readOnly, let target = self.targetValue(phrase, separators: [" на ", " to ", " إلى "]), case let .set(value) = target.operation, self.extreme(value) != nil || self.number(value) != nil {
            return target
        }
        return Self(subject: phrase, operation: .find)
    }

    /// Where in its range a slider goes: "на максимум", "до половини".
    static func extreme(_ value: String) -> Double? {
        switch self.fold(value).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)) {
        case "максимум", "максимуму", "максимальну", "максимально", "макс", "повну", "повну потужність", "всю", "всю катушку", "полную", "max", "maximum", "full", "the maximum", "the max", "الحد الاقصى", "الحد الأقصى", "الأقصى", "أقصى حد": return 1
        case "минимум", "минимума", "мінімум", "мінімуму", "минимальную", "мінімальну", "мінімально", "мин", "мін", "min", "minimum", "the minimum", "الحد الادنى", "الحد الأدنى", "الأدنى": return 0
        case "половину", "половини", "половина", "наполовину", "середину", "середнє", "средне", "half", "the middle", "middle", "النصف": return 0.5
        default: return nil
        }
    }

    private static let stateQuestions: [NSRegularExpression] = [
        #"^чи\s+(?:увімкнен|ввімкнен|включен|вимкнен|виключен|працю|активн)\w*\s+(?:зараз\s+|[ву] мене\s+)*(.+)$"#,
        #"^(?:увімкнен|ввімкнен|включен|вимкнен|виключен|выключен|работа)\w*\s+ли\s+(?:сейчас\s+|у меня\s+)*(.+)$"#,
        #"^(.+?)\s+(?:зараз\s+|сейчас\s+)?(?:увімкнен|ввімкнен|включен|вимкнен|виключен|выключен|працю|работа)\w*\?$"#,
        #"^(?:а\s+)?(?:шо|що|что|як|как)\s+(?:там\s+)?(?:з|із|зі|с|со|по)\s+(.+)$"#,
        #"^(?:яка|яке|який|які|какая|какое|какой|какие|what is|what's)\s+(?:зараз\s+|сейчас\s+|у мене\s+|в мене\s+|now\s+)*(?:the\s+|my\s+)?(.+)$"#,
        #"^(?:is|are)\s+(?:the\s+|my\s+)?(.+?)\s+(?:turned\s+)?(?:on|off|enabled|disabled|active|working)$"#,
        #"^هل\s+(.+?)\s+(?:مفع|معط)\S*$"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    /// What "чи увімкнено сніг?" or "шо там з блискавками?" is about: it wants to hear how the setting is now.
    static func stateSubject(_ input: String) -> String? {
        let clean = self.cleanPhrase(input).replacingOccurrences(of: "ё", with: "е")
        let phrase = clean.trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?…؟"))
        for (index, question) in self.stateQuestions.enumerated() {
            // The state named last is a question only with its mark: "зроби щоб сніг був увімкнений" is a wish.
            let text = index == 2 ? phrase + (clean.contains("?") ? "?" : "") : phrase
            guard let match = question.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let range = Range(match.range(at: 1), in: text) else { continue }
            let subject = text[range].trimmingCharacters(in: .whitespaces)
            if index == 2, self.statedOperation(String(subject.prefix(while: { $0 != " " })), includeSet: true) != nil { continue }
            if !subject.isEmpty { return subject }
        }
        return nil
    }

    /// "не вимикай сніг": nothing is to be done.
    static func isRefusal(_ input: String) -> Bool {
        return self.cleanPhrase(input).range(of: #"^(?:не\s+(?:вимикай|вимкни|вмикай|увімкни|чіпай|змінюй|міняй|роби|став|треба|потрібно|трогай|меняй|включай|выключай|надо|нужно)|don't|do not|لا)(?:\s|$)"#, options: .regularExpression) != nil
    }

    private static func targetValue(_ input: String, separators: [String] = [" як у ", " як в ", " на ", " to ", " до ", " إلى ", "="]) -> Self? {
        for separator in separators {
            guard let split = input.range(of: separator, options: .backwards) else { continue }
            var setting = input[..<split.lowerBound].trimmingCharacters(in: .whitespaces)
            var value = input[split.upperBound...].trimmingCharacters(in: .whitespaces)
            // "постав 30% на блискавки" states the value first: the number is
            // the value and the rest is the setting, whichever side it is on.
            if self.number(setting) != nil, self.number(value) == nil {
                swap(&setting, &value)
            }
            if !setting.isEmpty && !value.isEmpty {
                return Self(subject: setting, operation: .set(value))
            }
        }
        return self.percentageSuffix(input)
    }

    private static func percentageSuffix(_ input: String) -> Self? {
        let pattern = #"\s+[+-]?\d+(?:[.,]\d+)?\s*(?:%|відсотків|відсотки|процентів|процентов|percent)$"#
        guard let range = input.range(of: pattern, options: .regularExpression), range.lowerBound != input.startIndex else { return nil }
        let subject = String(input[..<range.lowerBound])
            .replacingOccurrences(of: #"\s+(?:на|by)$"#, with: "", options: .regularExpression)
        guard !subject.isEmpty else { return nil }
        return Self(subject: subject, operation: .set(input[range].trimmingCharacters(in: .whitespaces)))
    }

    private static func playlistLayout(_ input: String) -> Self? {
        guard input.hasPrefix("плейлисти ") else { return nil }
        let value = String(input.dropFirst("плейлисти ".count))
        guard ["списком", "сіткою", "плиткою", "переліком"].contains(value) else { return nil }
        return Self(subject: "плейлисти", operation: .set(value))
    }

    /// Looks up a verb in the parser's own table without full parsing.
    /// Used by inferEdit to find normalised intent for bare verb phrases.
    static func statedOperation(_ verb: String, includeSet: Bool = false) -> Operation? {
        let folded = self.fold(verb)
        for (prefixes, operation) in Self.verbs where operation != .find && (includeSet || operation != .set("")) {
            if prefixes.contains(where: { self.fold($0) == folded }) { return operation }
        }
        return nil
    }

    /// A wish opens with "хочу/щоб/треба/want" and states a wanted state; a
    /// question that merely contains those words ("як хочу змінити") is not one.
    /// Lead-ins before the wish are skipped ("ну дивись, я хочу, шоб…").
    static func isWish(_ input: String) -> Bool {
        let raw = input.prefix(400).folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?…"))
        let wish = #"^(?:я\s+)?(?:хочу|хочеться|хотів|хотіла|мені треба|мені потрібно|треба|потрібно|щоб|щоби|шоб|want|i want)\b"#
        func opensWithWish(_ text: Substring) -> Bool {
            text.range(of: wish, options: [.regularExpression, .caseInsensitive]) != nil
        }
        var text = raw[...]
        while !opensWithWish(text), let lead = Self.leadIns.first(where: { text.hasPrefix($0 + " ") || text.hasPrefix($0 + ",") }) {
            text = text.dropFirst(lead.count).drop(while: { $0.isWhitespace || $0 == "," })
        }
        return opensWithWish(text)
    }

    private static func desiredState(_ input: String, subject: String) -> Self? {
        let full = self.fold(input).trimmingCharacters(in: .whitespacesAndNewlines)
        guard full.range(of: #"^(?:щоб|щоби|шоб)\b|(?:хочу|потрібно|треба|було б добре|want)\b"#, options: .regularExpression) != nil else { return nil }
        var subject = subject
        while let range = subject.range(of: #"^(?:хочу|хотів|хотіла|мені треба|треба|потрібно|щоб|щоби|шоб)\s+"#, options: [.regularExpression, .caseInsensitive]) {
            subject.removeSubrange(range)
        }
        for prefix in ["не було видно ", "не було помітно ", "не показувало "] where subject.hasPrefix(prefix) {
            return self.visibilityCommand("сховай " + subject.dropFirst(prefix.count))
        }
        // "хочу щоб не було снігу": the wish carries the negation in front.
        for prefix in ["не було ", "не треба ", "не хочу ", "без "] where subject.hasPrefix(prefix) {
            let target = String(subject.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            if !target.isEmpty { return Self(subject: target, operation: .toggle(false)) }
        }
        let endings: [(Bool, [String])] = [
            (false, ["не було видно", "не світилися", "не працювали", "не працювала", "не працював", "не працює", "були вимкнені", "було вимкнено", "була вимкнена", "був вимкнений", "не було", "не буде", "не хочу"]),
            (true, ["було видно", "світилися", "працювали", "працювала", "працював", "працює", "були увімкнені", "було увімкнено", "була увімкнена", "був увімкнений"])
        ]
        for (enabled, options) in endings {
            if let ending = options.first(where: { subject.hasSuffix(" " + $0) }) {
                let target = String(subject.dropLast(ending.count + 1))
                return Self(subject: target, operation: .toggle(enabled))
            }
        }
        return self.relativeAdjustment(subject)
    }

    private static let visibilityVerbs: [(String, Bool)] = [
        ("не показуй", false), ("не відображай", false), ("сховай", false), ("приховай", false),
        ("зроби видимим", true), ("зроби видимою", true), ("покажи знову", true)
    ]

    private static func visibilityCommand(_ phrase: String) -> Self? {
        for (verb, show) in self.visibilityVerbs where phrase.hasPrefix(verb + " ") {
            let command = Self(subject: String(phrase.dropFirst(verb.count + 1)), operation: .toggle(show))
            if command.invertedToggle() != nil || command.stormToggle() != nil { return command }
            if ["місто", "силует міста", "місто на фоні", "будинки", "будинки на фоні", "сніг", "снігопад"].contains(command.normalizedToggleSubject) {
                return command
            }
            // Other visibility controls may be labelled directly as “Hide …”.
            return Self(subject: "приховати " + command.subject, operation: .toggle(!show))
        }
        return nil
    }

    private static func requestedFlashTheme(_ phrase: String) -> String? {
        let aliases: [(String, [String])] = [
            ("reverseFlash", ["reverse flash", "reverse-flash", "реверс флеш", "реверс", "зворотна", "зворотну", "зворотний флеш", "зворотній флеш", "зворотного флеша", "зворотнього флеша", "обратный флеш", "обратного флеша"]),
            ("flash", ["flashgram", "флешграм", "флеш", "флеша", "звичайного флеша", "звичайний флеш", "flash gram"]),
            ("off", ["стандартну", "класичну", "звичайну", "стандартна тема", "класична тема", "класика", "класику", "класична", "классика", "классику", "классическую", "classic"]),
        ]
        let normalized = phrase.trimmingCharacters(in: .punctuationCharacters)
        let disabling = ["вимкни", "вимкнути", "виключи", "відключи", "disable", "turn off"]
        let verbs = ["увімкни", "увімкнути", "увімкнеш", "ввімкни", "включи", "включити", "постав", "поставити", "встанови", "встановити",
                     "зміни", "змінити", "перемкни", "перемкнути", "переключи", "переключити",
                     "поверни", "повернути", "зроби", "зробити", "enable", "turn on", "switch to", "change", "set", "установи", "измени"]
        guard let verb = (verbs + disabling).first(where: { normalized.hasPrefix($0 + " ") }) else { return nil }
        var target = String(normalized.dropFirst(verb.count + 1))
        let prefixes = ["на ", "тему ", "тема ", "режим ", "оформлення "]
        while let prefix = prefixes.first(where: { target.hasPrefix($0) }) {
            target.removeFirst(prefix.count)
        }
        if target.hasSuffix(" тему") { target.removeLast(" тему".count) }
        if disabling.contains(verb) {
            return ["тему", "тему флеша", "оформлення", "flashgram style"].contains(target)
                || aliases.contains(where: { $0.1.contains(target) }) ? "off" : nil
        }
        return aliases.first(where: { $0.1.contains(target) })?.0
    }

    private static let relativeAdjustmentSuffixes: [(Int, [String])] = [
        (1, ["більш яскравими", "більш густими", "сильнішими", "яскравішими", "густішими", "сильніші", "яскравіші", "густіші", "гучнішим", "яскравіше", "сильніше", "голосніше", "гучніше", "більшими", "більше",
              "інтенсивніше", "інтенсивніша", "яскравішою", "сильнішою", "гучнішою", "жорсткіше", "виразніше", "помітніше", "інтенсивніші", "гучніші",
              "brighter", "louder", "stronger", "bigger", "more", "higher"]),
        (-1, ["менш яскравими", "менш густими", "слабшими", "тьмянішими", "слабші", "тьмяніші", "тихішим", "слабше", "тихіше", "меншими", "менше",
              "менш інтенсивним", "менш інтенсивна", "менш яскравим", "менш яскравою", "тихіша", "тихішою", "слабшою",
              "quieter", "dimmer", "weaker", "smaller", "less", "lower", "softer"]),
    ]

    /// "зроби анімацію набору швидше" is about its speed.
    private static let speeds: [(suffix: String, direction: Int, before: String, after: String)] = [
        ("швидше", 1, "швидкість ", ""), ("швидшою", 1, "швидкість ", ""), ("повільніше", -1, "швидкість ", ""), ("повільнішою", -1, "швидкість ", ""),
        ("быстрее", 1, "скорость ", ""), ("медленнее", -1, "скорость ", ""), ("faster", 1, "", " speed"), ("slower", -1, "", " speed")
    ]

    private static func relativeAdjustment(_ subject: String) -> Self? {
        for speed in self.speeds where subject.hasSuffix(" " + speed.suffix) {
            let target = subject.dropLast(speed.suffix.count + 1).replacingOccurrences(of: #"\s+(?:трошки|трохи|набагато|чуть|немного|a bit|a little)$"#, with: "", options: .regularExpression)
            guard !target.isEmpty else { return nil }
            let isNamed = ["швидк", "скорост", "speed"].contains(where: target.contains)
            return Self(subject: isNamed ? target : speed.before + target + speed.after, operation: .step(speed.direction))
        }
        let text = subject.trimmingCharacters(in: .punctuationCharacters)
            .replacingOccurrences(of: #"^(?:трохи|трошки|ледь|ще|будь ласка)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
        func target(_ raw: String) -> String {
            raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"\s+(?:трошки|трохи|ледь|набагато|дуже|була|був|було|стала|стало|стануть|роби|зроби)$"#, with: "", options: .regularExpression)
        }
        for (direction, names) in self.relativeAdjustmentSuffixes {
            if let suffix = names.first(where: { text.hasSuffix(" " + $0) }) {
                let value = target(String(text.dropLast(suffix.count + 1)))
                if !value.isEmpty { return Self(subject: value, operation: .step(direction)) }
            }
        }
        // The amount can also lead: "трохи тихіше музику", "гучніше зроби музику".
        let normalized = text.folding(options: [.caseInsensitive], locale: nil)
            .replacingOccurrences(of: #"^(?:трохи|трошки|ледь|ще|будь ласка)\s+"#, with: "", options: .regularExpression)
        for (direction, names) in self.relativeAdjustmentSuffixes {
            for name in names where normalized.hasPrefix(name + " ") {
                let value = target(String(text.dropFirst(name.count + 1)))
                    .replacingOccurrences(of: #"^(?:зроби|звук|музику|музика)\s+"#, with: "", options: .regularExpression)
                if !value.isEmpty { return Self(subject: value, operation: .step(direction)) }
            }
        }
        // "хочу більше блискавок": the amount stands between the wish and the target.
        let pattern = #"^(?:хочу|хочеться|хотів б|хотіла б|потрібно|треба)\s+(?:ще\s+)?(?:трохи\s+|трошки\s+)?(більше|менше|сильніше|слабше|яскравіше|тихіше|гучніше)\s+(.+)$"#
        if let range = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
            let amount = String(text[range]).folding(options: [.caseInsensitive], locale: nil)
            let value = target(String(text[range.upperBound...]))
            if !value.isEmpty {
                let more = ["більше", "сильніше", "яскравіше", "гучніше"].contains(where: { amount.hasSuffix($0) })
                return Self(subject: value, operation: .step(more ? 1 : -1))
            }
        }
        return nil
    }

    static func asksForOverview(_ input: String) -> Bool {
        let phrase = self.cleanPhrase(input).trimmingCharacters(in: .punctuationCharacters)
        return ["що ти вмієш", "шо ти вмієш", "що можна змінити", "що ти можеш", "покажи меню", "показати меню", "покажи всі налаштування", "які є налаштування",
                "что ты умеешь", "покажи меню настроек", "what can you do", "show all settings", "show settings menu",
                "ماذا يمكنك أن تفعل", "اعرض جميع الإعدادات"].contains(phrase)
    }

    static func isReadOnlyRequest(_ input: String) -> Bool {
        let phrase = self.cleanPhrase(input)
        if self.visibilityVerbs.contains(where: { phrase.hasPrefix($0.0 + " ") }) { return false }
        return self.verbs.last?.prefixes.contains(where: { phrase.hasPrefix($0 + " ") }) == true
            || ["як ", "де ", "чи ", "чому ", "що ", "шо ", "для чого ", "как ", "где ", "почему ", "how ", "where ", "why ", "is ", "what ", "не ", "я не хочу ", "don't ", "do not ", "لا "].contains(where: { phrase.hasPrefix($0) })
    }

    /// Ukrainian and Russian share a script. Only load both lookup tables for Cyrillic input.
    static func alternateLanguages(for text: String, current: String) -> [String] {
        let containsCyrillic = text.unicodeScalars.contains { (0x0400 ... 0x052F).contains($0.value) }
        let containsLatin = text.unicodeScalars.contains { (0x0041 ... 0x005A).contains($0.value) || (0x0061 ... 0x007A).contains($0.value) }
        var languages: [String] = containsCyrillic ? ["uk", "ru"] : []
        if containsLatin {
            languages.append("en")
        }
        return languages.filter { $0 != current }
    }

    /// Some switches store whether an effect is hidden. A command naming the effect applies the opposite value.
    func invertedToggle() -> (rowId: String, value: Bool)? {
        guard case let .toggle(show) = self.operation else {
            return nil
        }
        switch self.normalizedToggleSubject {
        case "прев ю чатів", "прев ю в списку чатів", "превю чатів", "превью чатов", "превью в списке чатов", "chat previews", "chat list previews":
            return ("interface.chatList.hidePreview", !show)
        case "папку усі чати", "папка усі чати", "папку всі чати", "папку все чаты", "папка все чаты", "all chats folder":
            return ("interface.folders.hideAllChats", !show)
        case "ефект видалення", "анімацію видалення", "анімацію при видаленні", "ефект видалення повідомлень", "ефект таноса", "щелчок таноса",
             "эффект удаления", "анимацию удаления", "эффект удаления сообщений", "эффект таноса", "щёлчок таноса", "deletion effect", "message deletion animation", "dust effect", "thanos snap":
            return ("chats.noDeleteEffect", !show)
        case "кільця історій", "кільця навколо аватарів від історій", "кольца историй", "кольца сторис", "story rings", "story rings on avatars":
            return ("interface.chatList.hideStoryRings", !show)
        case "мій онлайн", "статус онлайн", "що я онлайн", "шо я онлайн", "моя активність", "мою активність", "online status":
            return ("ghostMode.hideOnline", !show)
        case "мій номер", "мій номер телефону", "номер телефону в налаштуваннях", "номер в налаштуваннях", "phone number in settings":
            return ("ghostMode.hidePhoneInSettings", !show)
        default:
            return nil
        }
    }

    func stormToggle() -> Bool? {
        guard case let .toggle(enabled) = self.operation else { return nil }
        switch self.normalizedToggleSubject {
        case "блискавки", "блискавки на фоні", "блискавки шторму", "блискавки на задньому фоні", "анімацію блискавок", "живий шторм", "грозу", "гроза",
             "молнии", "молнии на фоне", "молнии шторма", "анимацию молний", "lightning", "lightning animation", "storm lightning", "background lightning":
            return enabled
        default:
            return nil
        }
    }

    private var normalizedToggleSubject: String {
        return self.subject.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: { (!$0.isLetter && !$0.isNumber) || $0 == "ʼ" })
            .filter { $0 != "the" }.joined(separator: " ")
    }

    static func number(_ value: String) -> Double? {
        let value = self.fold(value)
        let trimmed = value.replacingOccurrences(of: #"\s*(%|відсотків|відсотки|відсоток|відсотка|процентів|процентов|percent)\s*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "−", with: "-")
        if let number = Double(trimmed), number.isFinite {
            return number
        }
        let small = ["нуль", "один", "два", "три", "чотири", "пять", "шість", "сім", "вісім", "девять",
                     "десять", "одинадцять", "дванадцять", "тринадцять", "чотирнадцять", "пятнадцять", "шістнадцять", "сімнадцять", "вісімнадцять", "девятнадцять"]
        let tens = ["двадцять", "тридцять", "сорок", "пятдесят", "шістдесят", "сімдесят", "вісімдесят", "девяносто", "сто"]
        let words = trimmed.filter { !"ʼ’'".contains($0) }.split(whereSeparator: \.isWhitespace).map(String.init)
        if words.count == 1, let word = words.first, let index = small.firstIndex(of: word) {
            return Double(index)
        }
        if let first = words.first, let ten = tens.firstIndex(of: first) {
            let base = (ten + 2) * 10
            if words.count == 1 { return Double(base) }
            if words.count == 2, base < 100, let unit = small.prefix(10).firstIndex(of: words[1]), unit > 0 {
                return Double(base + unit)
            }
        }
        return nil
    }

    static func boolean(_ value: String) -> Bool? {
        switch self.fold(value).trimmingCharacters(in: .whitespacesAndNewlines) {
        case "увімкнено", "ввімкнено", "включено", "увімк", "увімкнути", "включить", "on", "enabled", "true", "مفعّل": return true
        case "вимкнено", "виключено", "выключено", "вимк", "вимкнути", "выключить", "off", "disabled", "false", "معطّل": return false
        default: return nil
        }
    }

    static func followUp(_ input: String) -> Operation? {
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?"), !self.isReadOnlyRequest(input) else { return nil }
        let text = self.cleanPhrase(input).trimmingCharacters(in: CharacterSet(charactersIn: " ,.!…"))
        let normalized = self.fold(text)
        for prefix in ["на ", "до ", "to "] where normalized.hasPrefix(prefix) {
            let value = String(text.dropFirst(prefix.count))
            if !value.isEmpty {
                return .set(value)
            }
        }
        if self.number(text) != nil {
            return .set(text)
        }
        guard !normalized.isEmpty else { return nil }
        let bare = self.fold(text.replacingOccurrences(of: #"\s+(?:його|її|це|їх|it)$"#, with: "", options: .regularExpression))
        for (prefixes, operation) in self.verbs where operation != .find && operation != .set("") {
            if prefixes.contains(where: { self.fold($0) == bare }) { return operation }
        }
        let relative = bare.replacingOccurrences(of: #"^(?:ще|трохи|трошки)\s+"#, with: "", options: .regularExpression)
        if let command = self.relativeAdjustment("setting " + relative), command.subject == "setting" {
            return command.operation
        }
        return nil
    }

    static func selectsClarification(_ input: String, labelled label: String) -> Bool {
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?"), !self.isReadOnlyRequest(input) else { return false }
        return self.fold(input).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            == self.fold(label).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
    }

    fileprivate static func fold(_ value: String) -> String {
        return value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}

/// Compares a phrase to the menu's own labels and example phrases using character trigrams.
enum GGSettingsAssistantModel {
    struct Candidate {
        let id: String
        let labels: [String]
    }

    struct Match {
        let id: String
        let score: Double
    }

    private struct Word {
        let text: String
        let trigrams: Set<String>

        init(_ text: String) {
            self.text = text
            let characters = Array("^" + text + "$")
            self.trigrams = Set((0 ..< (characters.count - 2)).map { index in
                String(characters[index ... (index + 2)])
            })
        }

        func similarity(to other: Word) -> Double {
            if self.text == other.text {
                return 1.0
            }
            let prefixLength = zip(self.text, other.text).prefix(while: { $0.0 == $0.1 }).count
            if prefixLength >= 3, min(self.text.count, other.text.count) >= 4, prefixLength * 3 >= min(self.text.count, other.text.count) * 2 {
                return 0.91
            }
            let shorter = min(self.text.count, other.text.count)
            if shorter >= 5 {
                let limit = shorter >= 9 ? 2 : 1
                if GGSettingsAssistantSpelling.distance(self.text, other.text, limit: limit) <= limit { return 0.88 }
            }
            return 2.0 * Double(self.trigrams.intersection(other.trigrams).count) / Double(self.trigrams.count + other.trigrams.count)
        }
    }

    /// 1 = the same word; from 0.87 up it is another form of it or a slip of the finger.
    static func similarity(_ lhs: String, _ rhs: String) -> Double {
        return Word(lhs).similarity(to: Word(rhs))
    }

    static func rank(_ query: String, in candidates: [Candidate]) -> [Match] {
        let queryWords = self.words(query)
        guard !queryWords.isEmpty else {
            return []
        }
        return candidates.compactMap { candidate -> Match? in
            let score = candidate.labels.enumerated().map { index, label in
                self.score(queryWords, against: self.words(label)) * (index == 0 ? 1.0 : 0.97)
            }.max() ?? 0.0
            return score >= 0.59 ? Match(id: candidate.id, score: score) : nil
        }.sorted { lhs, rhs in
            if lhs.score == rhs.score {
                return lhs.id < rhs.id
            }
            return lhs.score > rhs.score
        }
    }

    /// Loose matching supplies candidates to the model. Only `rank` may authorize an explicit edit.
    static func rankForLookup(_ subject: String, in candidates: [Candidate]) -> [Match] {
        let filler: Set<Substring> = ["я", "мені", "будь", "ласка", "щоб", "щоби", "хочу", "треба", "взагалі",
                                      "налаштування", "налаштуванні", "знайти", "поміняти", "поміняй", "допоможи", "формат",
                                      "мне", "хочу", "чтобы", "настройки", "пожалуйста", "setting", "settings", "please", "want"]
        let terms = self.editTargetWords(subject).filter { !filler.contains($0) && $0.contains(where: \.isLetter) }
        let strict = self.rank(subject, in: candidates)
        let lookup = self.rank(terms.joined(separator: " "), in: candidates)
        if !strict.isEmpty || !lookup.isEmpty {
            var seen = Set<String>()
            return (strict + lookup).filter { seen.insert($0.id).inserted }
        }

        let query = Set(terms.prefix(8)).map { Word(String($0.prefix(40))) }
        guard query.count >= 2 else { return [] }
        let partial = candidates.compactMap { candidate -> Match? in
            let score = candidate.labels.map { label -> Double in
                let words = self.words(label)
                let overlap = query.filter { term in words.contains(where: { term.similarity(to: $0) >= 0.83 }) }.count
                guard overlap >= 2 else { return 0 }
                return Double(overlap) / Double(max(query.count, words.count))
            }.max() ?? 0
            return score > 0 ? Match(id: candidate.id, score: score) : nil
        }.sorted { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }
        if !partial.isEmpty { return partial }
        var seen = Set<String>()
        return terms.filter { $0.count >= 5 }.prefix(3).flatMap { term in
            self.rank(String(term), in: candidates).prefix(2).filter { $0.score >= 0.83 && seen.insert($0.id).inserted }
        }
    }

    static func isConfident(_ matches: [Match]) -> Bool {
        guard let first = matches.first, first.score >= 0.82 else {
            return false
        }
        return matches.count == 1 || first.score - matches[1].score >= 0.09
    }

    static func canApply(_ command: GGSettingsAssistantCommand, matches: [Match], aliases: [String]) -> Bool {
        guard self.isConfident(matches) else { return false }
        if command.operation == .find { return true }
        let subject = self.editTargetWords(command.subject)
        guard subject.count == 1, let word = subject.first else { return subject.count > 1 }
        // One word is enough when it is a whole name of the setting, in any case: "невидимку" is "невидимка".
        return aliases.contains { alias in
            let name = self.editTargetWords(alias)
            return name == subject || (name.count == 1 && name[0].count >= 5 && word.count >= 5 && abs(name[0].count - word.count) <= 2 && name[0].dropLast(2) == word.prefix(name[0].count - 2))
        }
    }

    private static func editTargetWords(_ value: String) -> [Substring] {
        GGSettingsAssistantCommand.fold(value)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .filter { !["the", "a", "an"].contains($0) }
    }

    private static func words(_ value: String) -> [Word] {
        return self.editTargetWords(value)
            .prefix(16)
            .map { Word(String($0.prefix(40))) }
    }

    private static func score(_ query: [Word], against label: [Word]) -> Double {
        guard !label.isEmpty else {
            return 0.0
        }
        if query.map(\.text) == label.map(\.text) {
            return 1.0
        }
        let similarities = query.map { word in
            label.map { word.similarity(to: $0) }.max() ?? 0.0
        }
        guard similarities.allSatisfy({ $0 >= 0.40 }) else {
            return 0.0
        }
        let coverage = similarities.reduce(0.0, +) / Double(similarities.count)
        let extraWords = max(0, label.count - query.count)
        return coverage / (1.0 + 0.10 * Double(extraWords))
    }
}
