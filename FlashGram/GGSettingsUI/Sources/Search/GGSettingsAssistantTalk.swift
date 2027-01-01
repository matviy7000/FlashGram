import Foundation

/// What a phrase asks for besides a setting of the menu: a place in the app, music, a chat, a question, or just a word
/// to the assistant. Foundation only, like the rest of the assistant's language: it is tested on the host.
enum GGSettingsAssistantTalk: Equatable {
    enum Place: String, CaseIterable, Codable {
        case formula1, race, season, standings, drivers, teams, circuits, raceNews, quiz, startLights
        case music, contacts, savedMessages, calls
        case profile, notifications, privacy, storage, appearance, folders, language, powerSaving, telegramSettings, phoneSettings
        case settings

        /// `flashgram://` links go to the features, `tg://` ones to Telegram's own settings.
        var link: String? {
            switch self {
            case .formula1: return "flashgram://formula1/home"
            case .race: return "flashgram://formula1/live"
            case .season: return "flashgram://formula1/season"
            case .standings: return "flashgram://formula1/standings"
            case .drivers: return "flashgram://formula1/drivers"
            case .teams: return "flashgram://formula1/teams"
            case .circuits: return "flashgram://formula1/circuits"
            case .raceNews: return "flashgram://formula1/news"
            case .quiz: return "flashgram://formula1/quiz"
            case .startLights: return "flashgram://formula1/reaction"
            case .contacts: return "flashgram://contacts"
            case .phoneSettings: return "flashgram://ios_settings"
            case .calls: return "tg://settings/calls"
            case .savedMessages: return "tg://settings/saved-messages"
            case .profile: return "tg://settings/edit"
            case .notifications: return "tg://settings/notifications"
            case .privacy: return "tg://settings/privacy"
            case .storage: return "tg://settings/data"
            case .appearance: return "tg://settings/appearance"
            case .folders: return "tg://settings/folders"
            case .language: return "tg://settings/language"
            case .powerSaving: return "tg://settings/power-saving"
            case .telegramSettings: return "tg://settings"
            case .music, .settings: return nil
            }
        }
    }

    enum Music: Equatable {
        case play, shuffle, pause, next, previous
        case named(String)
    }

    enum Question: String, Codable {
        case nextRace, championship
    }

    case greeting
    case thanks
    case help
    case undo
    case open(Place)
    case music(Music)
    case ask(Question)
    /// Only opens the chat; the text waits in its input field, and the person sends it.
    case chat(name: String, draft: String?)

    // MARK: Reading a phrase

    static func parse(_ input: String) -> Self? {
        let phrase = GGSettingsAssistantCommand.cleanPhrase(input)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?…)(👋🙏❤️👍"))
        guard !phrase.isEmpty else { return nil }
        if self.greetings.contains(phrase) { return .greeting }
        let words = phrase.replacingOccurrences(of: ",", with: "")
        if words.split(separator: " ").count <= 4, self.thankings.contains(where: { words == $0 || words.hasPrefix($0 + " ") }) { return .thanks }
        if self.undos.contains(phrase) || self.undoPatterns.contains(where: { words.range(of: $0, options: .regularExpression) != nil }) { return .undo }
        if GGSettingsAssistantCommand.asksForOverview(input) || self.helps.contains(phrase) { return .help }
        if let music = self.music(phrase) { return .music(music) }
        if let chat = self.chat(input) { return chat }
        if let question = self.question(phrase) { return .ask(question) }
        return self.place(phrase).map(Self.open)
    }

    private static let greetings: Set<String> = [
        "привіт", "привітик", "вітаю", "добрий день", "доброго дня", "добрий вечір", "доброго вечора", "доброго ранку", "добрий ранок", "хай", "хелоу", "здоров", "здорово", "як справи", "ку",
        "привет", "здравствуй", "здравствуйте", "добрый день", "добрый вечер", "доброе утро", "как дела", "hello", "hi", "hey", "good morning", "good evening", "how are you", "مرحبا", "السلام عليكم"
    ]
    private static let thankings: [String] = [
        "дякую", "дяка", "дякс", "щиро дякую", "супер", "клас", "круто", "молодець", "чудово", "топ", "ідеально", "спасибо", "благодарю", "отлично", "класс", "thanks", "thank you", "thx", "great", "perfect", "شكرا"
    ]
    private static let undos: Set<String> = [
        "скасуй", "скасувати", "скасуй останнє", "скасуй зміни", "скасуй це", "відміни", "відмінити", "відміни останнє", "відміни це", "поверни", "поверни назад", "поверни все назад", "поверни як було",
        "поверни все як було", "зроби як було", "зроби назад", "верни", "верни назад", "верни як було", "як було", "назад", "не те", "ні поверни",
        "отмени", "отменить", "отмени последнее", "верни как было", "верни всё назад", "верни все назад", "сделай как было", "как было",
        "undo", "undo it", "undo that", "undo this", "revert", "revert it", "change it back", "put it back", "go back", "تراجع"
    ]
    private static let undoPatterns = [
        #"^(?:поверни|повертай|верни|скасуй|відміни|отмени)(?:\s+(?:мені|усе|все|всё|це|ці|эти|зміни|изменения|останні|последние|останнє|попереднє))*(?:\s+(?:як було|назад|обратно|как было|раніше|на місце))*$"#,
        #"^(?:зроби|сделай)(?:\s+(?:усе|все|всё))?\s+(?:як було|назад|як раніше|как было|как раньше)$"#
    ]
    private static let helps: Set<String> = [
        "допоможи", "допомога", "поможи", "що можеш", "шо можеш", "що ти можеш робити", "шо ти можеш", "що ти можеш зробити", "що вмієш", "шо вмієш", "хто ти", "ти хто", "як тобою користуватись",
        "як тобою користуватися", "команди", "помощь", "помоги", "что умеешь", "что ты можешь", "кто ты", "команды", "help", "help me", "who are you", "commands", "مساعدة"
    ]

    // MARK: Music

    private static let songs = #"(?:музик[уаи]|музичк[уа]|музон|музыку|музыка|пісн[юяі]|пісеньку|песн[юя]|трек[иа]?|плеєр|плеер|плейлист|music|song|songs|track|player|playlist|الموسيقى)"#

    private static func music(_ phrase: String) -> Music? {
        func matches(_ pattern: String) -> Bool { return phrase.range(of: "^(?:" + pattern + ")$", options: .regularExpression) != nil }
        let mine = #"(?:(?:мою|мої|якусь|якось|будь-яку|мне|мою любимую|some|my|the)\s+)?"#
        if matches(#"(?:наступн\w+|далі|дальше|следующ\w+|next|skip)(?:\s+\#(self.songs))?|(?:перемкни|переключи|пропусти|skip|увімкни|включи|постав|play)\s+(?:на\s+)?(?:наступн\w+|следующ\w+|цю|эту|the next|this|next)(?:\s+\#(self.songs))?"#),
           phrase != "далі", phrase != "дальше" {
            return .next
        }
        if ["الأغنية التالية", "التالي", "المقطع التالي"].contains(phrase) { return .next }
        if matches(#"(?:попередн\w+|предыдущ\w+|previous)\s+\#(self.songs)|(?:перемкни|переключи|увімкни|включи|постав|поверни|верни|play)\s+(?:на\s+)?(?:попередн\w+|предыдущ\w+|минул\w+|the previous|previous)(?:\s+\#(self.songs))?"#) {
            return .previous
        }
        if matches(#"(?:пауза|паузу|стоп музика|на паузу|постав на паузу|постав паузу|поставь на паузу|поставь паузу|pause|pause it)|(?:зупини|спини|вимкни|виключи|вируби|останови|выключи|приглуши зовсім|stop|pause|turn off|أوقف)\s+\#(mine)\#(self.songs)"#) {
            return .pause
        }
        if matches(#"(?:перемішай|перемешай|shuffle)(?:\s+\#(mine)\#(self.songs))?|(?:увімкни|ввімкни|включи|запусти|постав|play)\s+\#(mine)\#(self.songs)\s+(?:впереміш|вперемішку|вперемешку|випадково|рандомно|on shuffle|shuffled)|(?:увімкни|ввімкни|включи|постав)\s+(?:щось|шось|що-небудь|что-нибудь|рандомну\s+\#(self.songs)|випадкову\s+\#(self.songs))"#) {
            return .shuffle
        }
        if matches(#"(?:увімкни|ввімкни|включи|вруби|запусти|грай|зіграй|постав|продовж|заграй|поставь|играй|продолжи|play|resume|start|turn on|شغّل)\s+\#(mine)\#(self.songs)|(?:грай|play|resume|продовж грати)"#) {
            return .play
        }
        // A name after the word: "увімкни пісню Shape of You", "постав плейлист Дорога".
        let named = #"^(?:увімкни|ввімкни|включи|вруби|запусти|зіграй|постав|заграй|поставь|play|start)\s+(?:(?:мій|мою|my|the)\s+)?(?:пісню|песню|трек|плейлист|song|track|playlist)\s+(.+)$"#
        if let regex = try? NSRegularExpression(pattern: named), let match = regex.firstMatch(in: phrase, range: NSRange(phrase.startIndex..., in: phrase)),
           let range = Range(match.range(at: 1), in: phrase) {
            let name = phrase[range].trimmingCharacters(in: CharacterSet(charactersIn: " \"«»“”'"))
            // "постав плейлисти сіткою" is a setting.
            return name.isEmpty ? nil : .named(name)
        }
        return nil
    }

    // MARK: Chats

    private static let chatPatterns: [NSRegularExpression] = [
        #"^(?:відкрий|покажи|знайди|перейди (?:в|у|до)|зайди (?:в|у)|открой|найди|перейди в|open|show|go to)\s+(?:(?:мій|мою|мне|my|the)\s+)?(?:чат|чатик|діалог|переписку|листування|диалог|chat|conversation|messages)\s+(?:(?:з|із|зі|с|со|with|from)\s+)?(?<name>.+)$"#,
        #"^(?:напиши|напишіть|відпиши|write to|write|message|text|send a message to)\s+(?:(?:повідомлення|смс|сообщение|a message)\s+)?(?:(?:до|для|to)\s+)?(?<name>[^\s,:]+(?:\s+(?-i:\p{Lu})[^\s,:]*)?)(?:\s*[,:]\s*|\s+(?:що|шо|щоб|что|that|saying)\s+|\s+|$)(?<text>.*)$"#
    ].compactMap { try? NSRegularExpression(pattern: $0, options: .caseInsensitive) }

    /// Read from what was typed: a name and a message keep their capital letters.
    private static func chat(_ input: String) -> Self? {
        var raw = input.prefix(400).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // The polite words before the request, by their length in the cleaned phrase.
        let clean = GGSettingsAssistantCommand.cleanPhrase(input)
        if let start = raw.range(of: String(clean.prefix(6)), options: [.caseInsensitive, .widthInsensitive])?.lowerBound { raw = String(raw[start...]) }
        for (index, pattern) in self.chatPatterns.enumerated() {
            guard let match = pattern.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
                  let range = Range(match.range(withName: "name"), in: raw) else { continue }
            let name = raw[range].trimmingCharacters(in: CharacterSet(charactersIn: " .,!?«»\"“”"))
            guard name.count >= 2, name.count <= 48, !self.notNames.contains(name.lowercased()) else { return nil }
            var draft: String?
            if index == 1, let text = Range(match.range(withName: "text"), in: raw) {
                let value = raw[text].trimmingCharacters(in: .whitespaces)
                draft = value.isEmpty ? nil : value
            }
            return .chat(name: name, draft: draft)
        }
        return nil
    }

    private static let notNames: Set<String> = ["мені", "мне", "me", "щось", "що", "шо", "как", "як", "код", "текст", "вірш", "лист", "повідомлення", "settings", "налаштування", "список", "фон", "превʼю", "прев'ю"]

    // MARK: Questions

    private static func has(_ phrase: String, _ parts: [String]) -> Bool { return parts.contains(where: phrase.contains) }

    private static let racing = ["формул", "formula", "f1", "ф1", "гонк", "гонок", "перегон", "гран-прі", "гран прі", "гранпрі", "гран-при", "гран при", "grand prix", "race", "болід", "чемпіонат", "чемпионат", "سباق", "فورمولا"]

    private static func question(_ phrase: String) -> Question? {
        guard self.has(phrase, self.racing + ["кваліфікац", "квалификац", "qualifying", "спринт", "sprint"]) else { return nil }
        if self.has(phrase, ["коли", "наступн", "найближч", "когда", "следующ", "ближайш", "when", "next", "متى", "القادم", "скільки до", "сколько до", "how long"]),
           !self.has(phrase, ["відкрий", "открой", "open "]) {
            return .nextRace
        }
        if self.has(phrase, ["хто лід", "хто перш", "лідиру", "лидир", "хто очол", "кто лид", "кто перв", "who lead", "who is lead", "who's lead", "leading", "хто вигра", "кто выиг", "хто чемпіон", "кто чемпион", "who won", "champion is", "يتصدر", "المتصدر"]) {
            return .championship
        }
        return nil
    }

    // MARK: Places

    private static let openVerbs = ["відкрий", "відкрити", "відкривай", "покажи", "показати", "перейди", "зайди", "запусти", "знайди", "хочу подивитись", "подивитись", "подивитися", "веди", "давай",
                                    "открой", "открыть", "покажи", "перейди", "зайди", "open", "show me", "show", "go to", "take me to", "launch", "افتح"]
    private static let joints: Set<Substring> = ["в", "у", "до", "на", "мої", "мій", "мою", "мені", "мне", "мои", "the", "my", "to", "me", "розділ", "сторінку", "екран", "раздел", "страницу", "экран", "вкладку", "page", "screen", "tab"]

    /// Exact names only; the menu's own rows are asked first, and nothing here changes anything.
    private static let names: [(Place, [String])] = [
        (.race, ["лайв", "live", "лайв гонки", "лайв формули", "таймінг", "таймінги", "live timing", "онлайн гонка", "гонку", "гонка", "трансляцію гонки", "карту гонки", "прямой эфир гонки"]),
        (.season, ["календар гонок", "розклад гонок", "розклад формули", "розклад формули 1", "календар формули", "календар формули 1", "календар f1", "розклад f1", "сезон", "календарь гонок", "расписание гонок", "race calendar", "race schedule", "f1 calendar", "f1 schedule"]),
        (.standings, ["таблицю", "турнірну таблицю", "залік", "залік пілотів", "залік гонщиків", "очки", "очки пілотів", "таблицю формули", "таблицю формули 1", "таблицу", "зачёт", "standings", "f1 standings", "championship standings"]),
        (.drivers, ["пілотів", "пілоти", "гонщиків", "гонщики", "гонщиків формули 1", "пілотів формули 1", "пилотов", "гонщиков", "drivers", "f1 drivers"]),
        (.teams, ["команди формули", "команди формули 1", "команди f1", "болід", "боліди", "машини формули", "3д боліди", "3d боліди", "конюшни", "болиды", "f1 teams", "f1 cars", "cars"]),
        (.circuits, ["траси", "трасу", "траси формули", "траси формули 1", "карти трас", "трассы", "circuits", "tracks", "f1 circuits"]),
        (.raceNews, ["новини", "новини формули", "новини формули 1", "новини f1", "новости", "новости формулы 1", "f1 news", "news"]),
        (.quiz, ["вікторину", "вікторина", "квіз", "викторину", "quiz"]),
        (.startLights, ["стартові вогні", "гру на реакцію", "гра на реакцію", "гру стартові вогні", "світлофор", "стартовые огни", "игру на реакцию", "игра на реакцию", "светофор", "start lights", "starting lights", "reaction game", "أضواء الانطلاق"]),
        (.formula1, ["формулу 1", "формула 1", "формулу", "формула", "формулу один", "формула один", "формулу1", "ф1", "f1", "formula 1", "formula one", "formula1"]),
        (.music, ["музику", "музика", "мою музику", "плеєр", "плейлисти", "мої плейлисти", "медіатеку", "музыку", "музыка", "плеер", "плейлисты", "music", "player", "playlists", "music library"]),
        (.contacts, ["контакти", "контакты", "contacts", "людей", "друзів"]),
        (.savedMessages, ["збережені", "збережене", "збережені повідомлення", "обране", "избранное", "сохранённые", "сохраненные", "saved messages", "saved"]),
        (.calls, ["дзвінки", "звонки", "calls", "останні дзвінки"]),
        (.profile, ["профіль", "редагування профілю", "профиль", "profile", "edit profile", "аватарку"]),
        (.notifications, ["сповіщення", "налаштування сповіщень", "сповіщення telegram", "уведомления", "notifications", "notification settings"]),
        (.privacy, ["конфіденційність", "приватність telegram", "приватність телеграм", "налаштування приватності telegram", "конфиденциальность", "privacy", "privacy settings"]),
        (.storage, ["памʼять", "пам'ять", "пам’ять", "сховище", "кеш", "дані та памʼять", "дані й сховище", "использование памяти", "данные и память", "storage", "cache", "data and storage"]),
        (.appearance, ["оформлення telegram", "теми telegram", "шпалери", "обої", "обои", "оформление telegram", "wallpapers", "telegram appearance"]),
        (.folders, ["папки telegram", "папки з чатами", "папки с чатами", "chat folders", "папки чатів"]),
        (.language, ["мову", "мова", "мову telegram", "зміну мови", "язык", "language"]),
        (.powerSaving, ["енергозбереження", "режим енергозбереження", "энергосбережение", "power saving"]),
        (.telegramSettings, ["налаштування telegram", "налаштування телеграм", "налаштування телеграма", "настройки telegram", "настройки телеграм", "telegram settings"]),
        (.phoneSettings, ["налаштування айфона", "налаштування телефона", "налаштування ios", "налаштування телефону", "дозволи", "настройки айфона", "настройки телефона", "настройки ios", "ios settings", "iphone settings", "phone settings"]),
        (.settings, ["налаштування", "налаштування flashgram", "налаштування флешграм", "меню flashgram", "настройки", "настройки flashgram", "settings", "flashgram settings"])
    ]

    private static func place(_ phrase: String) -> Place? {
        var rest = phrase
        var isOpening = false
        while let verb = self.openVerbs.first(where: { rest.hasPrefix($0 + " ") }) {
            rest = String(rest.dropFirst(verb.count + 1))
            isOpening = true
        }
        var words = rest.split(separator: " ")
        while words.count > 1, let first = words.first, self.joints.contains(first) { words.removeFirst() }
        rest = words.joined(separator: " ")
        for (place, names) in self.names where names.contains(rest) {
            // A bare word that a setting may be named by is left to the menu's search.
            return isOpening || self.isUnmistakable(place) ? place : nil
        }
        // A slip of a finger in a longer name.
        guard isOpening, rest.count >= 6 else { return nil }
        let near = self.names.filter { _, names in names.contains(where: { $0.count >= 6 && GGSettingsAssistantSpelling.distance($0, rest, limit: 1) <= 1 }) }.map(\.0)
        return near.count == 1 ? near.first : nil
    }

    private static func isUnmistakable(_ place: Place) -> Bool {
        switch place {
        case .formula1, .season, .standings, .drivers, .circuits, .quiz, .startLights, .contacts, .savedMessages, .telegramSettings, .phoneSettings: return true
        default: return false
        }
    }
}

/// What one message asks for, in the order it is done.
enum GGSettingsAssistantPlan: Equatable {
    enum Step: Equatable {
        case talk(GGSettingsAssistantTalk)
        case edit(GGSettingsAssistantCommand)
        case tabs(GGSettingsAssistantTabs.Request)
    }

    case talk(GGSettingsAssistantTalk)
    /// A guess took a verb over to the next name ("вимкни сніг і блискавки"): a setting may have "і" in its own name,
    /// so the whole phrase is looked for first.
    case steps([Step], isGuess: Bool)
    /// One setting, or a question about one.
    case setting

    static func make(_ input: String) -> Self {
        let parts = GGSettingsAssistantCommand.parts(of: input)
        if let tabs = GGSettingsAssistantTabs.parse(input), parts.count == 1 || GGSettingsAssistantTabs.isWhole(input) { return .steps([.tabs(tabs)], isGuess: false) }
        if let talk = GGSettingsAssistantTalk.parse(input) {
            // A question is recognised by its words anywhere: "вимкни сніг і скажи, коли гонка" is two requests.
            let hidesEdit = parts.count > 1 && parts.contains { part in
                GGSettingsAssistantTalk.parse(part) == nil && GGSettingsAssistantCommand.parse(part).map { $0.operation != .find } == true
            }
            if case .ask = talk, hidesEdit {} else { return .talk(talk) }
        }
        guard (2 ... GGSettingsAssistantCommand.maximumEdits).contains(parts.count) else { return .setting }
        var steps: [Step] = [], verb: GGSettingsAssistantCommand.Operation?, isGuess = false
        for part in parts {
            if let tabs = GGSettingsAssistantTabs.parse(part), GGSettingsAssistantTabs.isWhole(part) {
                steps.append(.tabs(tabs))
                verb = nil
                continue
            }
            if let talk = GGSettingsAssistantTalk.parse(part) {
                if talk != .greeting, talk != .thanks { steps.append(.talk(talk)) }
                verb = nil
                continue
            }
            guard let command = GGSettingsAssistantCommand.parse(part) else { return .setting }
            if command.operation != .find {
                steps.append(.edit(command))
                verb = command.operation
                continue
            }
            guard !GGSettingsAssistantCommand.isReadOnlyRequest(part), let shared = verb else { return .setting }
            switch shared {
            case .toggle, .step, .shift, .reset: steps.append(.edit(GGSettingsAssistantCommand(subject: command.subject, operation: shared)))
            case .set, .find: return .setting
            }
            isGuess = true
        }
        return steps.isEmpty ? .setting : .steps(steps, isGuess: isGuess)
    }
}

/// Finds a chat by a name in any case: "з Олегом", "Олені".
enum GGSettingsAssistantNames {
    private static func words(_ text: String) -> [String] {
        return text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil).split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "ʼ" && $0 != "’" }).map(String.init)
    }

    /// What to look for: the name as it is, then without its last letters.
    static func queries(_ name: String) -> [String] {
        let words = self.words(name)
        guard !words.isEmpty else { return [] }
        var result: [String] = []
        for cut in 0 ... 3 {
            let query = words.map { word in String(word.dropLast(min(cut, max(0, word.count - (word.count > 4 ? 3 : 2))))) }.joined(separator: " ")
            if !result.contains(query) { result.append(query) }
        }
        return result
    }

    /// 0 = another person, 1 = exactly this name.
    static func similarity(_ name: String, to title: String) -> Double {
        let wanted = self.words(name), known = self.words(title)
        guard !wanted.isEmpty, !known.isEmpty else { return 0 }
        var total = 0.0
        for word in wanted {
            let best = known.map { other -> Double in
                if word == other { return 1 }
                if other.hasPrefix(word), word.count >= 2 { return 0.72 }
                let shared = zip(word, other).prefix(while: { $0 == $1 }).count
                let lost = word.count - shared, added = other.count - shared
                guard shared >= 2, lost <= 3, added <= 2, lost + added <= shared + 1 else { return 0 }
                return 0.95 - 0.05 * Double(lost + added)
            }.max() ?? 0
            if best == 0 { return 0 }
            total += best
        }
        return total / Double(wanted.count)
    }
}

/// Slips of the finger: a wrong, missing, extra or swapped letter, and text typed in the wrong keyboard layout.
enum GGSettingsAssistantSpelling {
    /// Damerau–Levenshtein; anything over `limit` is `limit + 1`.
    static func distance(_ a: String, _ b: String, limit: Int) -> Int {
        let a = Array(a), b = Array(b)
        guard abs(a.count - b.count) <= limit else { return limit + 1 }
        guard !a.isEmpty, !b.isEmpty else { return max(a.count, b.count) }
        var before: [Int] = [], last = Array(0 ... b.count)
        for i in 1 ... a.count {
            var row = [i] + [Int](repeating: 0, count: b.count)
            for j in 1 ... b.count {
                row[j] = min(last[j] + 1, row[j - 1] + 1, last[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { row[j] = min(row[j], before[j - 2] + 1) }
            }
            if row.min().map({ $0 > limit }) == true { return limit + 1 }
            (before, last) = (last, row)
        }
        return last[b.count]
    }

    private static let keys: [Character: Character] = Dictionary(uniqueKeysWithValues: zip("qwertyuiop[]asdfghjkl;'zxcvbnm,.`", "йцукенгшщзхїфівапролджєячсмитьбюʼ"))

    /// "dbvryb cysu" → "вимкни снігу"; nil when there is something else than Latin letters in it.
    static func relaid(_ input: String) -> String? {
        let text = input.lowercased()
        guard text.contains(where: \.isLetter), !text.unicodeScalars.contains(where: { (0x0400 ... 0x052F).contains($0.value) }) else { return nil }
        return String(text.map { self.keys[$0] ?? $0 })
    }
}
