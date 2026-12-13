import Foundation

struct GGSettingsAssistantCommand: Equatable {
    enum Operation: Equatable, Codable {
        case find
        case toggle(Bool)
        case set(String)
        case step(Int)
    }

    let subject: String
    let operation: Operation

    private static let verbs: [(prefixes: [String], operation: Operation)] = [
        (["turn off", "switch off", "disable", "вимкни", "вимкнути", "виключи", "виключити", "відключи", "відключити", "выключи", "выключить", "отключи", "отключить", "أوقف", "عطّل"], .toggle(false)),
        (["turn on", "switch on", "enable", "увімкни", "увімкнути", "включи", "вмикай", "активуй", "включить", "شغّل", "فعّل"], .toggle(true)),
        (["turn down", "reduce", "lower", "зменш", "приглуши", "понизь", "уменьши", "خفّض"], .step(-1)),
        (["turn up", "increase", "raise", "збільш", "посиль", "увеличь", "повысь", "ارفع"], .step(1)),
        (["set", "change", "switch to", "встанови", "вистав", "постав", "зміни", "зроби", "зробити", "перемкни", "переключи", "установи", "установить", "поменяй", "измени", "غيّر", "اضبط"], .set("")),
        (["show me", "where can i find", "where is", "how do i enable", "how do i disable", "find", "open", "show",
          "де знайти", "де знаходиться", "як знайти", "як відкрити", "як увімкнути", "як включити", "як вимкнути",
          "знайди", "відкрий", "покажи", "де", "где найти", "как включить", "как выключить", "открой", "найди", "أين", "افتح"], .find)
    ]

    private static let leadIns = ["а можеш", "чи можеш", "ти можеш", "я хочу щоб", "хочу щоб", "я б хотів", "мені треба",
                                   "вибач", "будь ласка", "можеш", "можна", "я хочу", "хочу", "прошу",
                                   "please", "can you", "could you", "пожалуйста", "можешь", "можно", "من فضلك"]

    private static func cleanPhrase(_ input: String) -> String {
        var phrase = String(input.prefix(200))
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while let lead = self.leadIns.first(where: { phrase.hasPrefix($0 + " ") || phrase.hasPrefix($0 + ",") }) {
            phrase = String(phrase.dropFirst(lead.count).drop(while: { $0.isWhitespace || $0 == "," }))
        }
        return phrase
    }

    static func parse(_ input: String) -> Self? {
        let phrase = self.cleanPhrase(input)
        guard !phrase.isEmpty else {
            return nil
        }
        if let theme = self.requestedFlashTheme(phrase) {
            return Self(subject: "FlashGram style", operation: .set(theme))
        }

        for (prefixes, operation) in self.verbs {
            for prefix in prefixes {
                let prefix = prefix.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil) + " "
                guard phrase.hasPrefix(prefix) else {
                    continue
                }
                let subject = String(phrase.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !subject.isEmpty else {
                    return nil
                }
                if operation == .set("") {
                    for separator in [" на ", " to ", " до ", " إلى ", "="] {
                        if let split = subject.range(of: separator, options: .backwards) {
                            let setting = String(subject[..<split.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                            let tail = subject[split.upperBound...]
                            let value = String(tail.reversed().drop(while: { $0.isWhitespace || ".!?".contains($0) }).reversed())
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            if !setting.isEmpty && !value.isEmpty {
                                return Self(subject: setting, operation: .set(value))
                            }
                        }
                    }
                    return self.relativeAdjustment(subject) ?? Self(subject: subject, operation: .find)
                }
                return Self(subject: subject, operation: operation)
            }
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
        return Self(subject: phrase, operation: .find)
    }

    private static func requestedFlashTheme(_ phrase: String) -> String? {
        let aliases: [(String, [String])] = [
            ("reverseFlash", ["reverse flash", "reverse-flash", "зворотний флеш", "зворотній флеш", "зворотного флеша", "зворотнього флеша", "обратный флеш", "обратного флеша"]),
            ("flash", ["flashgram", "флешграм", "тему флеша", "режим флеша", "flash gram"]),
        ]
        let normalized = phrase.trimmingCharacters(in: .punctuationCharacters)
        let verbs = ["увімкни", "увімкнути", "включи", "включити", "постав", "поставити", "встанови", "встановити",
                     "зміни", "змінити", "перемкни", "перемкнути", "переключи", "переключити",
                     "enable", "turn on", "switch to", "change", "set", "установи", "измени"]
        guard let verb = verbs.first(where: { normalized.hasPrefix($0 + " ") }) else { return nil }
        var target = String(normalized.dropFirst(verb.count + 1))
        let prefixes = ["на ", "тему ", "режим "]
        if let prefix = prefixes.first(where: { target.hasPrefix($0) }) {
            target.removeFirst(prefix.count)
        }
        return aliases.first(where: { $0.1.contains(target) })?.0
    }

    private static func relativeAdjustment(_ subject: String) -> Self? {
        let text = subject.trimmingCharacters(in: .punctuationCharacters)
        let endings: [(Int, [String])] = [
            (1, ["сильнішими", "яскравішими", "густішими", "гучнішим", "яскравіше", "сильніше", "голосніше", "більшими", "stronger", "brighter", "louder"]),
            (-1, ["слабшими", "тьмянішими", "тихішим", "слабше", "тихіше", "меншими", "dimmer", "weaker", "quieter"]),
        ]
        for (direction, names) in endings {
            if let suffix = names.first(where: { text.hasSuffix(" " + $0) }) {
                let target = String(text.dropLast(suffix.count + 1))
                if !target.isEmpty { return Self(subject: target, operation: .step(direction)) }
            }
        }
        return nil
    }

    static func asksForOverview(_ input: String) -> Bool {
        let phrase = self.cleanPhrase(input).trimmingCharacters(in: .punctuationCharacters)
        return ["що ти вмієш", "що можна змінити", "що ти можеш", "покажи меню", "показати меню", "покажи всі налаштування", "які є налаштування",
                "что ты умеешь", "покажи меню настроек", "what can you do", "show all settings", "show settings menu",
                "ماذا يمكنك أن تفعل", "اعرض جميع الإعدادات"].contains(phrase)
    }

    static func isReadOnlyRequest(_ input: String) -> Bool {
        let phrase = self.cleanPhrase(input)
        return self.verbs.last?.prefixes.contains(where: { phrase.hasPrefix($0 + " ") }) == true
            || ["як ", "де ", "как ", "где ", "how ", "where ", "не ", "don't ", "do not ", "لا "].contains(where: { phrase.hasPrefix($0) })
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
        default:
            return nil
        }
    }

    func stormToggle() -> Bool? {
        guard case let .toggle(enabled) = self.operation else { return nil }
        switch self.normalizedToggleSubject {
        case "блискавки", "блискавки на фоні", "блискавки шторму", "блискавки на задньому фоні", "анімацію блискавок", "живий шторм",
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
        let trimmed = value.replacingOccurrences(of: #"\s*(%|відсотків|відсотки|процентів|процентов|percent)\s*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        guard let number = Double(trimmed), number.isFinite else {
            return nil
        }
        return number
    }

    static func followUp(_ input: String) -> Operation? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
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
        return nil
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
            return 2.0 * Double(self.trigrams.intersection(other.trigrams).count) / Double(self.trigrams.count + other.trigrams.count)
        }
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
        return subject.count > 1 || (subject.count == 1 && aliases.contains { self.editTargetWords($0) == subject })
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
