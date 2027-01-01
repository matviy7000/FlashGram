import Foundation
import NaturalLanguage

// The part of the assistant that reads free speech: the request may stand anywhere in the phrase, in any case and with
// words around it. Foundation only, like the rest of the assistant's language: it is tested on the host.

private func ggAssistantWords(_ text: String) -> [String] {
    let text = text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil).lowercased().filter { !"'ʼ’`".contains($0) }
    // Folding the marks of Cyrillic letters would make "й" an "и" and "ї" an "і".
    let folded = text.map { character -> String in
        if character == "ё" { return "е" }
        guard let scalar = character.unicodeScalars.first, !(0x0400 ... 0x052F).contains(scalar.value) else { return String(character) }
        return String(character).folding(options: .diacriticInsensitive, locale: nil)
    }.joined()
    return folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
}

// MARK: - The language of a message

/// A message is answered in its own language, whatever language the app is set to.
enum GGSettingsAssistantLanguage {
    /// `previous` is the language of the conversation, or of the app before the first message. It decides about a message
    /// that belongs to no language: a name, a number, a smile.
    /// `preferred`: the languages of the phone.
    static func detect(_ text: String, previous: String, preferred: [String] = []) -> String {
        var cyrillic = 0, latin = 0, arabic = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0400 ... 0x052F: cyrillic += 1
            case 0x0041 ... 0x005A, 0x0061 ... 0x007A: latin += 1
            case 0x0600 ... 0x06FF: arabic += 1
            default: break
            }
        }
        if arabic > max(cyrillic, latin) { return "ar" }
        // "постав VPN Shadowrocket": a foreign name does not change the language of the request.
        if cyrillic >= 3 || (cyrillic > 0 && cyrillic >= latin) { return self.cyrillic(text, likely: [previous] + preferred) }
        guard latin >= 2 else { return previous }
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" }).map(String.init)
        // "vpn", "amoled" or "Spotify" alone says nothing about the language.
        if words.count == 1, !self.english.contains(words[0]) { return previous }
        return "en"
    }

    private static func cyrillic(_ text: String, likely: [String]) -> String {
        let text = text.lowercased()
        var score = 0.0
        for character in text {
            if "іїєґ".contains(character) { score += 2 }
            if "ыэъё".contains(character) { score -= 2 }
        }
        for word in text.split(whereSeparator: { !$0.isLetter && !"'ʼ’".contains($0) }).map(String.init) {
            if self.ukrainian.contains(word) { score += 1.5 }
            if self.russian.contains(word) { score -= 1.5 }
        }
        if abs(score) >= 1 { return score > 0 ? "uk" : "ru" }
        if let likely = likely.first(where: { $0 == "uk" || $0 == "ru" }) { return likely }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = [.ukrainian, .russian]
        recognizer.processString(text)
        return recognizer.dominantLanguage == .russian ? "ru" : "uk"
    }

    private static let english: Set<String> = [
        "hi", "hello", "hey", "thanks", "help", "undo", "play", "pause", "stop", "next", "previous", "settings", "music", "snow", "yes", "no", "ok", "okay", "open", "cancel", "back", "shuffle", "skip"
    ]
    private static let ukrainian: Set<String> = [
        "що", "шо", "щоб", "шоб", "як", "та", "але", "мені", "тільки", "лише", "будь", "ласка", "вимкни", "увімкни", "ввімкни", "прибери", "сховай", "поверни", "постав", "зроби", "хочу", "дякую",
        "привіт", "де", "чому", "коли", "музику", "пісню", "знизу", "панелі", "контакти", "чати", "грозу", "додай", "відкрий", "це", "цей", "теж", "також", "зараз", "треба", "дзвінки", "налаштування", "вибач",
        "покажи", "забери", "допоможи", "голосніше", "тихіше", "яскравіше", "менше", "більше", "анімацію", "повідомлення", "вкладку", "вкладки", "залиш", "нехай", "ні", "так", "запусти"
    ]
    private static let russian: Set<String> = [
        "что", "чтобы", "чтоб", "как", "но", "мне", "только", "пожалуйста", "выключи", "убери", "спрячь", "скрой", "верни", "поставь", "сделай", "спасибо", "привет", "где", "почему", "когда",
        "музыку", "песню", "снизу", "панели", "контакты", "чаты", "звонки", "настройки", "добавь", "открой", "это", "этот", "тоже", "также", "сейчас", "надо", "нужно", "меньше", "больше", "сообщения",
        "анимацию", "оставь", "пусть", "нет", "да", "громче", "тише", "ярче", "помоги", "извини"
    ]
}

// MARK: - What is wanted

/// The change a phrase asks for, wherever its words stand: "контакти забери", "мені ті блискавки вже набридли".
struct GGSettingsAssistantWish: Equatable {
    typealias Operation = GGSettingsAssistantCommand.Operation

    let operation: Operation?
    /// What is left of the phrase once the request itself and the words that say nothing are taken out of it.
    let subject: [String]
    /// The words the request was read from. They tell "змінити номер" from "сховати номер".
    var verbs: [String] = []

    static func isRemoval(_ word: String) -> Bool { return self.starts(word, with: self.removals) }
    static func isReturn(_ word: String) -> Bool { return self.starts(word, with: self.returns) }

    private static func starts(_ word: String, with stems: [String]) -> Bool { return stems.contains(where: word.hasPrefix) }

    /// Beginnings of words: every form of a verb is meant.
    private static let removals = [
        "забер", "забра", "забир", "прибер", "прибра", "прибир", "вимк", "вимик", "виключ", "відключ", "вируб", "схова", "ховай", "прихов", "видал", "викин", "вилуч", "зніми", "знят", "деактив", "погас", "позбу", "скасу", "усун",
        "убер", "убра", "убир", "выключ", "отключ", "выруб", "скрой", "скры", "спряч", "прячь", "удал", "сними", "снять", "деактив", "избав", "отмен",
        "remov", "hide", "disabl", "delet", "deactivat"
    ]
    private static let returns = [
        "увімк", "ввімк", "вмик", "вмк", "включ", "вруб", "активу", "активів", "поверн", "поверт", "верни", "вернут", "верта", "покаж", "показа", "показу", "дода", "запуст", "постав", "збереж", "зберіг", "запамят", "перенес", "пересун", "встанов",
        "актив", "добав", "сохран", "запомин", "перемест", "постави", "установ", "enabl", "show", "restor", "return", "activat", "bring", "add", "save", "keep", "remember", "move", "اظهر", "فعل", "شغل", "اضف"
    ]
    /// "Видалені повідомлення", "вимкнений звук": what is done already and not what to do.
    private static let done = ["видален", "удаленн", "удалён", "удалены", "deleted", "removed", "прихован", "скрыты", "hidden", "вимкнен", "выключенн", "disabled", "збережен", "сохранен", "сохранён", "saved", "скасован", "added", "доданий", "додані"]
    private static let arabicRemovals: Set<String> = ["ازل", "احذف", "اخف", "اخفي", "عطل", "اطفئ", "اوقف"]

    /// Read in the phrase itself, since the word "не" turns the next one around.
    private static let offPhrases: [NSRegularExpression] = [
        #"\bне\s+(?:треба|тре|потріб\w*|потрiб\w*|хочу|хочеться|подоба\w*|цікав\w*|користу\w*|нада|надо|нуж\w*|нрав\w*|хоч\w*|показу\w*|показыва\w*|відображ\w*|отображ\w*|було|буде|был\w*|будет|видно|працю\w*|работа\w*|світи\w*|свети\w*|з\W?явля\w*|появля\w*|миготі\w*|грал\w*|вилаз\w*|спливал\w*|лізл\w*)\b"#,
        #"\b(?:щоб|щоби|шоб|чтоб|чтобы|хай|нехай|пусть)\b.*\bне\b|\b(?:ніхто|никто|nobody|no one)\b|\b(?:більше|больше) не\b"#,
        #"\b(?:набрид\w*|задовба\w*|дістал\w*|достал\w*|заваж\w*|дратує|дратують|бісить|бісять|бесит|бесят|надоел\w*|меша\w*|раздража\w*|відволіка\w*|отвлека\w*|зайв\w*|лишн\w*|непотріб\w*|ненужн\w*)\b"#,
        #"\b(?:turn|switch)\b.*\boff\b|\bget rid of\b|\btake\b.*\b(?:away|off|out)\b|\b(?:do not|dont|don t) (?:want|need|like|show)\b|\bno more\b|\bstop showing\b"#,
        #"^без\s|\sбез\s|\bwithout\b"#
    ].compactMap { try? NSRegularExpression(pattern: $0, options: .caseInsensitive) }
    private static let onPhrases: [NSRegularExpression] = [
        #"\b(?:turn|switch)\b.*\bon\b|\bi (?:want|need)\b|\bput\b"#,
        #"\b(?:хочу|хочеться|потріб\w*|треба|нужн\w*|хочется|щоб|щоби|шоб|чтоб|чтобы|хай|нехай|пусть)\b"#,
        #"\b(?:зроби|зробіть|зробити|сделай|сделать|make)\b"#
    ].compactMap { try? NSRegularExpression(pattern: $0, options: .caseInsensitive) }
    private static let ups = ["більш", "сильніш", "яскравіш", "гучніш", "голосніш", "густіш", "збільш", "підсил", "посил", "підніми", "вищ", "больш", "сильнее", "ярче", "громче", "увелич", "усиль", "выше", "increas", "bigger", "brighter", "louder", "stronger", "higher", "larger", "more"]
    private static let complaints = ["набрид", "задовба", "дістал", "достал", "заваж", "драту", "бісит", "бісят", "бесит", "бесят", "надоел", "меша", "раздража", "відволіка", "отвлека", "зайв", "лишн", "непотріб", "ненужн"]
    private static let downs = ["менш", "слабш", "тихіш", "тьмяніш", "зменш", "послаб", "приглуш", "опусти", "нижч", "меньш", "слабее", "тише", "тусклее", "уменьш", "ослаб", "ниже", "decreas", "smaller", "dimmer", "quieter", "weaker", "lower", "less", "reduc"]

    /// They stand in a request but are not about anything.
    private static let filler: Set<String> = [
        "хто", "кто", "who", "програми", "програму", "застосунок", "застосунку", "приложения", "приложение",
        "я", "ти", "ми", "мене", "мені", "мій", "моя", "моє", "мої", "мою", "моїх", "тебе", "тобі", "твій", "він", "вона", "воно", "вони", "його", "її", "їх", "цей", "ця", "це", "ці", "цю", "цього", "цих", "той", "та", "те", "ті", "ту", "тих", "того", "такий", "така", "таке", "такі", "отой", "оті", "оцей", "оці", "оцю", "оце",
        "і", "й", "а", "але", "чи", "або", "бо", "коли", "якщо", "когда", "если", "when", "if", "скільки", "сколько", "який", "яка", "яке", "какой", "какая", "which", "що", "шо", "щоб", "щоби", "шоб", "як", "де", "то", "от", "ось", "там", "тут", "типу", "знаєш", "розумієш", "короче", "коротше", "ну", "блін", "просто", "взагалі", "зовсім", "вже", "уже", "ще", "теж", "також", "тоже", "дуже", "трохи", "трошки", "троха", "зараз", "тепер", "потім", "будь", "ласка", "пліз", "прошу", "можеш", "можна", "давай", "зроби", "зробити", "зробіть", "роби", "було", "була", "був", "були", "буде", "є", "бути", "стало", "стане", "хай", "нехай",
        "не", "ні", "нема", "немає", "з", "із", "зі", "на", "в", "у", "до", "від", "для", "при", "по", "за", "під", "над", "біля", "якийсь", "якась", "якесь", "якісь", "щось", "шось", "оті", "собі", "себе", "всі", "усі", "весь", "вся", "все", "усе",
        "мне", "меня", "мой", "мои", "тебя", "он", "она", "оно", "они", "его", "ее", "этот", "эта", "это", "эти", "эту", "тот", "те", "и", "но", "или", "что", "чтобы", "чтоб", "как", "где", "вот", "просто", "вообще", "совсем", "уже", "еще", "очень", "немного", "сейчас", "теперь", "потом", "пожалуйста", "можешь", "можно", "сделай", "сделать", "был", "была", "было", "были", "будет", "пусть", "нет", "с", "со", "из", "к", "от", "для", "под", "над", "все", "весь", "всё",
        "хочу", "хочеться", "треба", "потрібно", "потрібен", "потрібна", "потрібні", "хочется", "нужно", "надо", "нужен", "нужна", "нужны", "подобається", "подобаються", "видно", "ніхто", "никто", "nobody", "бачити", "бачив", "бачили", "бачить", "бачать", "видеть", "видел", "see", "seen", "екран", "екрана", "екрані", "экрана", "экране", "screen", "завеликі", "завеликий", "замалі",
        "i", "me", "my", "you", "it", "its", "this", "that", "these", "those", "the", "a", "an", "and", "or", "but", "to", "of", "in", "on", "off", "at", "for", "from", "with", "is", "are", "be", "do", "does", "dont", "don", "t", "not", "no", "please", "can", "could", "would", "want", "need", "like", "make", "turn", "switch", "put", "just", "so", "too", "also", "now", "get", "rid", "take", "away", "out", "stop", "showing", "want", "there", "some", "all",
        "програмі", "програма", "застосунку", "додатку", "телеграмі", "телеграм", "телеграма", "приложении", "app", "telegram", "налаштування", "налаштуваннях", "функцію", "функція", "опцію", "настройку", "настройки", "функцию", "опцию", "setting", "settings", "option", "feature"
    ]

    private static let changes = ["змін", "помін", "замін", "измен", "помен", "замен", "chang", "вибер", "вибра", "обер", "выбер", "выбра", "choos", "pick", "налашту", "настро", "відкри", "откро", "откры", "open", "знайд", "знайти", "найд", "find"]

    static func isFiller(_ word: String) -> Bool { return self.filler.contains(word) }

    static func read(_ input: String) -> Self {
        let phrase = " " + ggAssistantWords(input).joined(separator: " ") + " "
        func has(_ patterns: [NSRegularExpression]) -> Bool {
            let range = NSRange(phrase.startIndex..., in: phrase)
            return patterns.contains { $0.firstMatch(in: phrase, range: range) != nil }
        }
        let words = ggAssistantWords(input)
        var subject: [String] = [], verbs: [String] = [], isRemoval = false, isReturn = false, isUp = false, isDown = false
        var value: String?
        for (index, word) in words.enumerated() {
            if self.starts(word, with: self.done) {
                subject.append(word)
                continue
            }
            if self.starts(word, with: self.changes) {
                verbs.append(word)
                continue
            }
            if self.starts(word, with: self.removals + self.returns + self.ups + self.downs) { verbs.append(word) }
            if self.starts(word, with: self.removals) || self.arabicRemovals.contains(word) {
                // "не ховай", "не вимикай"
                if index > 0, words[index - 1] == "не" { isReturn = true } else { isRemoval = true }
            } else if self.starts(word, with: self.ups) {
                isUp = true
            } else if self.starts(word, with: self.downs) {
                isDown = true
            } else if self.starts(word, with: self.returns) {
                if index > 0, words[index - 1] == "не" { isRemoval = true } else { isReturn = true }
            } else if word.first?.isNumber == true, value == nil, word.allSatisfy(\.isNumber) {
                value = word
            } else if !self.filler.contains(word), !self.starts(word, with: self.complaints), !["процентів", "відсотків", "відсотки", "процентов", "percent"].contains(word) {
                subject.append(word)
            }
        }
        let isOff = has(self.offPhrases)
        // "сніг більше не треба" is not about more snow.
        if isOff, value == nil, phrase.range(of: #"\b(?:більше|больше|more)\b"#, options: .regularExpression) != nil { isUp = false }
        let operation: Operation?
        if let value, !isUp, !isDown || phrase.contains(" до ") { operation = .set(value) }
        else if let value, let amount = Double(value) { operation = .shift(isUp ? amount : -amount) }
        else if isUp != isDown { operation = .step(isUp ? 1 : -1) }
        else if isRemoval || isOff { operation = .toggle(false) }
        else if isReturn || has(self.onPhrases) { operation = .toggle(true) }
        else { operation = nil }
        return Self(operation: operation, subject: subject, verbs: verbs)
    }
}

// MARK: - The tab bar

/// "Забери з нижньої панелі дзвінки і контакти", "залиш внизу тільки чати", "поверни музику на панель".
enum GGSettingsAssistantTabs {
    enum Tab: String, CaseIterable, Codable {
        case contacts, calls, chats, music, settings

        /// Chats and Settings never leave the bar.
        var canBeHidden: Bool { return self != .chats && self != .settings }

        fileprivate var stems: [String] {
            switch self {
            case .contacts: return ["контакт", "contact", "اتصال"]
            case .calls: return ["дзвін", "дзвон", "звонк", "звонок", "виклик", "вызов", "call", "المكالمات", "مكالمات"]
            case .chats: return ["чат", "chat", "діалог", "диалог", "الدردشات"]
            case .music: return ["музик", "музык", "music", "плеєр", "плеер", "الموسيقى", "موسيقى"]
            case .settings: return ["налаштув", "настройк", "setting", "الاعدادات"]
            }
        }
    }

    struct Request: Equatable {
        /// In the order they were named.
        var shown: [Tab] = []
        var hidden: [Tab] = []
        /// Chats and Settings, when they are asked to go.
        var fixed: [Tab] = []
    }

    private static let place = [
        "нижн", "знизу", "внизу", "вниз", "низ", "панел", "вкладк", "вкладок", "таб", "кнопк", "кнопок", "іконк", "іконок", "значк", "снизу", "внизу", "иконк", "иконок",
        "tab", "bottom", "bar", "button", "icon", "السفلي", "شريط"
    ]
    /// Panels that are something else.
    private static let otherPlaces = ["папк", "папок", "форматув", "форматир", "введен", "ввод", "емодз", "эмодз", "стікер", "стикер", "folder", "format", "input", "emoji", "sticker", "повідомл", "сообщен", "message", "підпис", "подпис", "назв", "висот", "высот", "label", "title", "height", "колір", "цвет", "color", "прозор", "акаунт", "аккаунт", "account"]
    private static let questions: Set<String> = ["як", "де", "чи", "чому", "що", "шо", "скільки", "коли", "как", "где", "почему", "что", "how", "where", "why", "what", "is", "are", "do", "does"]
    private static let turns: Set<String> = ["а", "але", "но", "but", "while"]
    private static let only: Set<String> = ["тільки", "лише", "лиш", "только", "only", "just", "одні"]
    private static let except: Set<String> = ["крім", "окрім", "кроме", "except"]
    private static let everything: Set<String> = ["все", "усе", "всі", "усі", "всё", "everything", "all", "решту", "інше", "остальное", "остальные", "решта", "інші", "rest"]
    private static let keeps = ["залиш", "лиши", "остав", "leave", "keep"]
    /// They take something off the screen, unlike "вимкни музику", which stops it.
    private static let clearing = ["забер", "забра", "прибер", "прибра", "схова", "прихов", "видал", "викин", "убер", "убра", "скрой", "скры", "спряч", "удал", "remov", "hide", "delet"]

    /// Whether the phrase is about the tabs and nothing else: "прибери сніг і поверни контакти на панель" is two requests.
    static func isWhole(_ input: String) -> Bool {
        let known = [self.only, self.except, self.everything]
        return GGSettingsAssistantWish.read(input).subject.allSatisfy { word in
            Tab.allCases.contains { $0.stems.contains(where: word.hasPrefix) } || self.place.contains(where: word.hasPrefix) || self.keeps.contains(where: word.hasPrefix)
                || known.contains { $0.contains(word) } || ["меню", "menu", "назад", "back", "again", "знову", "снова"].contains(word)
        }
    }

    /// The tab of the bar that a question is about: "як забрати контакти з панелі?"
    static func asked(_ input: String) -> Tab? {
        let words = ggAssistantWords(input)
        guard words.contains(where: { word in self.place.contains(where: word.hasPrefix) }) else { return nil }
        return Tab.allCases.first { tab in tab.canBeHidden && words.contains { word in tab.stems.contains(where: word.hasPrefix) } }
    }

    /// `previous`: what was done with a tab in the last answer, for "і музику теж". `isHidden`: a tab that is not in the bar
    /// now is brought back without the bar being named.
    static func parse(_ input: String, previous: Bool? = nil, isHidden: (Tab) -> Bool = { _ in false }) -> Request? {
        let words = ggAssistantWords(input)
        func tab(_ word: String) -> Tab? { return Tab.allCases.first { $0.stems.contains(where: word.hasPrefix) } }
        func has(_ stems: [String]) -> Bool { return words.contains { word in stems.contains(where: word.hasPrefix) } }
        let named = words.compactMap(tab)
        guard !named.isEmpty || (has(self.place) && !self.everything.isDisjoint(with: words)), !has(self.otherPlaces),
              !input.contains("?"), !words.isEmpty, !self.questions.contains(words[0]) else { return nil }
        let isPlaced = has(self.place)
        let wish = GGSettingsAssistantWish.read(input)
        let hideable = Tab.allCases.filter(\.canBeHidden)

        if !self.except.isDisjoint(with: words), isPlaced || !self.everything.isDisjoint(with: words), let split = words.firstIndex(where: self.except.contains) {
            let kept = words[split...].compactMap(tab)
            guard !kept.isEmpty, wish.operation == .toggle(false) else { return nil }
            return Request(hidden: hideable.filter { !kept.contains($0) })
        }
        if isPlaced || has(self.keeps), !self.only.isDisjoint(with: words) || (has(self.keeps) && isPlaced), !named.isEmpty, wish.operation != .toggle(false) {
            return Request(shown: named.filter(\.canBeHidden), hidden: hideable.filter { !named.contains($0) })
        }

        // Each tab takes the verb said last, or the first one after it: "контакти забери, а музику поверни".
        var result = Request(), waiting: [Tab] = [], current: Bool?
        func apply(_ tabs: [Tab], _ isShown: Bool) {
            for tab in tabs {
                result.shown.removeAll { $0 == tab }
                result.hidden.removeAll { $0 == tab }
                if !tab.canBeHidden {
                    if !isShown, !result.fixed.contains(tab) { result.fixed.append(tab) }
                } else if isShown { result.shown.append(tab) } else { result.hidden.append(tab) }
            }
        }
        for (index, word) in words.enumerated() {
            let isNegated = index > 0 && words[index - 1] == "не"
            if GGSettingsAssistantWish.isRemoval(word) { current = isNegated }
            else if GGSettingsAssistantWish.isReturn(word) { current = !isNegated }
            else if let tab = tab(word) {
                if let current { apply([tab], current) } else { waiting.append(tab) }
                continue
            } else {
                // "дзвінки забери, а музику поверни": what comes next has a verb of its own.
                if self.turns.contains(word), words[index...].contains(where: { GGSettingsAssistantWish.isRemoval($0) || GGSettingsAssistantWish.isReturn($0) }) { current = nil }
                continue
            }
            if let current, !waiting.isEmpty {
                apply(waiting, current)
                waiting = []
            }
        }
        if !waiting.isEmpty {
            // No verb of its own: "контакти внизу мені не потрібні", or "і музику теж" after another tab.
            let isShown: Bool
            if case let .toggle(value)? = wish.operation { isShown = value } else if let previous, wish.subject.allSatisfy({ tab($0) != nil }) { isShown = previous } else { return nil }
            apply(waiting, isShown)
        }
        if named.isEmpty {
            guard case let .toggle(isShown)? = wish.operation, isShown else { return nil }
            return Request(shown: hideable)
        }
        let isContinued = previous != nil && wish.operation == nil
        let isReturned = result.hidden.isEmpty && !result.shown.isEmpty && result.shown.allSatisfy(isHidden) && wish.subject.allSatisfy { tab($0) != nil } && !named.contains(.music)
        if !isPlaced, !isContinued, !isReturned {
            // Without the bar being named only a tab that can't mean anything else goes: "прибери контакти і дзвінки".
            guard result.shown.isEmpty, has(self.clearing), !named.contains(.music) || named.contains(.contacts) || named.contains(.calls),
                  !named.contains(.chats), !named.contains(.settings), wish.subject.allSatisfy({ tab($0) != nil }) else { return nil }
        }
        // "прибери чати" is about many other things.
        if result.shown.isEmpty, result.hidden.isEmpty, !isPlaced { return nil }
        return result
    }
}

// MARK: - The setting that is meant

extension GGSettingsAssistantCommand {
    /// Asked, and not told: nothing is changed by it.
    static func isQuestion(_ input: String) -> Bool {
        guard !input.contains("?"), !input.contains("؟"), let first = ggAssistantWords(input).first else { return true }
        return ["як", "де", "чи", "чому", "що", "шо", "скільки", "коли", "яка", "який", "яке", "які", "как", "где", "почему", "что", "сколько", "когда", "какая", "какой", "how", "where", "why", "what", "is", "are", "do", "does", "which", "when", "هل", "كيف", "اين", "لماذا"].contains(first)
    }

    /// "Покажи підписи на панелі" brings them back when they are hidden, and is a look at the setting when they are not.
    static func asksToShow(_ input: String) -> Bool {
        return ggAssistantWords(input).first.map { ["покажи", "показуй", "показывай", "show"].contains($0) } == true
    }
}

/// Finds the setting a free phrase is about. Words that no setting knows do not spoil the search, they only make it less sure.
enum GGSettingsAssistantReader {
    struct Setting {
        /// `place` is opened, whatever is asked of it.
        enum Kind { case flag, number, choice, place }
        let id: String
        let kind: Kind
        /// What it is called, in every language and in people's own words.
        let names: [String]
        /// What a setting that hides something hides: turning these off turns the setting on.
        var hides: [String] = []
        /// What is said about it: its hint and the screen it is on.
        let details: [String]

        /// The row «Час» in the list «Сховати в повідомленнях» is turned on to hide the time, though its title does not say so.
        static func titlesNameHidden(id: String, titles: [String]) -> Bool {
            guard id.split(separator: ".").last?.hasPrefix("hide") == true else { return false }
            return !titles.contains { title in
                let plain = ggAssistantWords(title).joined(separator: " ")
                return GGSettingsAssistantReader.hiding.contains(where: plain.hasPrefix)
            }
        }
    }

    struct Match: Equatable {
        let id: String
        let operation: GGSettingsAssistantCommand.Operation
        let score: Double
    }

    struct Reading {
        let matches: [Match]
        /// One setting is clearly ahead: the change is made at once, and it can be taken back.
        let isSure: Bool
    }

    /// "Сховати …", "Без …", "Не …": turned on, such a setting takes away what it names.
    fileprivate static let hiding = ["сховати ", "приховати ", "приховувати ", "ховати ", "без ", "не показувати ", "не надсилати ", "не читати ", "не ", "скрыть ", "скрывать ", "прятать ", "не показывать ", "не отправлять ", "hide ", "no ", "without ", "dont show ", "dont send ", "dont "]

    /// The settings with their words prepared once: a request is compared with thousands of them.
    struct Catalogue {
        fileprivate struct Name {
            let words: [Int]
            let isHiding: Bool
            /// With the verb and the small words: "видаляти параметри відстеження" is turned on by a request to delete them.
            let all: [Int]
            let removes: Bool
        }

        fileprivate struct Entry {
            let id: String
            let kind: Setting.Kind
            let names: [Name]
            let details: Set<Int>
        }

        fileprivate private(set) var words: [String] = []
        fileprivate private(set) var entries: [Entry] = []
        /// A word that many settings share says little about which of them is meant.
        fileprivate private(set) var weights: [Double] = []
        fileprivate private(set) var isInName: [Bool] = []

        init(_ settings: [Setting]) {
            var index: [String: Int] = [:], words: [String] = []
            func number(_ word: String) -> Int {
                if let known = index[word] { return known }
                index[word] = words.count
                words.append(word)
                return words.count - 1
            }
            func name(_ text: String, isHiding: Bool, full: String) -> Name? {
                let all = ggAssistantWords(full), content = GGSettingsAssistantReader.content(text)
                guard !content.isEmpty else { return nil }
                return Name(words: content.map(number), isHiding: isHiding, all: all.map(number), removes: !isHiding && all.first.map(GGSettingsAssistantWish.isRemoval) == true)
            }
            self.entries = settings.map { setting in
                let hidden = Set(setting.hides.map { ggAssistantWords($0) })
                var names: [Name] = []
                for text in setting.names where !hidden.contains(ggAssistantWords(text)) {
                    let plain = ggAssistantWords(text).joined(separator: " ")
                    if setting.kind == .flag, let prefix = GGSettingsAssistantReader.hiding.first(where: plain.hasPrefix) {
                        name(String(plain.dropFirst(prefix.count)), isHiding: true, full: plain).map { names.append($0) }
                    } else {
                        name(plain, isHiding: false, full: plain).map { names.append($0) }
                    }
                }
                for text in setting.hides { name(text, isHiding: true, full: text).map { names.append($0) } }
                return Entry(id: setting.id, kind: setting.kind, names: names, details: Set(setting.details.flatMap { GGSettingsAssistantReader.content($0) }.map(number)))
            }
            self.words = words
            var frequency: [String: Int] = [:], isInName = [Bool](repeating: false, count: words.count)
            for entry in self.entries {
                let own = Set(entry.names.flatMap(\.words))
                for word in own { isInName[word] = true }
                for root in Set(own.map { GGSettingsAssistantReader.root(words[$0]) }) { frequency[root, default: 0] += 1 }
            }
            self.isInName = isInName
            self.weights = words.map { log(1 + Double(settings.count) / Double(max(1, frequency[GGSettingsAssistantReader.root($0)] ?? 1))) }
        }

        /// The known words that are forms of this one, with how alike they are.
        fileprivate func alike(_ word: String) -> [Int: Double] {
            var result: [Int: Double] = [:]
            for (index, known) in self.words.enumerated() {
                let likeness = GGSettingsAssistantReader.likeness(word, known)
                if likeness > 0 { result[index] = likeness }
            }
            return result
        }
    }

    static func read(_ input: String, operation known: GGSettingsAssistantCommand.Operation? = nil, settings: [Setting]) -> Reading? {
        return self.read(input, operation: known, in: Catalogue(settings))
    }

    static func read(_ input: String, operation known: GGSettingsAssistantCommand.Operation? = nil, in catalogue: Catalogue) -> Reading? {
        let wish = GGSettingsAssistantWish.read(input)
        guard !wish.subject.isEmpty, wish.subject.count <= 12 else { return nil }
        let subject = wish.subject.map(catalogue.alike), verbs = wish.verbs.map(catalogue.alike)
        // "Вирівнюй гучність": the verb is the setting's own.
        let isOwnVerb = known == nil && wish.operation == nil && wish.subject[0].count >= 5 && subject[0].keys.contains { catalogue.words[$0].hasSuffix("ти") || catalogue.words[$0].hasSuffix("ть") }
        // "Не зупиняй музику" is "Не зупиняти музику" itself, and not its opposite.
        let said = ggAssistantWords(input), isNegated = isOwnVerb && said.firstIndex(of: wish.subject[0]).map { $0 > 0 && ["не", "dont"].contains(said[$0 - 1]) } == true
        // Without a request it is a question about a setting, or its bare name: the setting is shown.
        let wished = known ?? wish.operation ?? (isOwnVerb ? .toggle(true) : .find)
        // Without a request in it, a phrase with words nobody knows is most likely about something else.
        let unknown = wished == .find || isOwnVerb ? 2.6 : 1.2
        let weights = subject.map { alike -> Double in
            let named = alike.filter { catalogue.isInName[$0.key] }
            guard let nearest = named.max(by: { $0.value < $1.value }) else { return unknown }
            return catalogue.weights[nearest.key]
        }
        let total = weights.reduce(0, +)

        var matches: [Match] = []
        for entry in catalogue.entries {
            var best: (score: Double, name: Catalogue.Name)?
            for name in entry.names {
                var found = 0.0, matched = Set<Int>(), likeness = 0.0
                for (word, alike) in subject.enumerated() {
                    var place: (index: Int, value: Double)?
                    for (index, known) in name.words.enumerated() {
                        guard let value = alike[known] else { continue }
                        let free = matched.contains(index) ? value - 0.5 : value
                        if free > (place?.value ?? 0) { place = (index, free) }
                    }
                    if let place {
                        likeness += alike[name.words[place.index]] ?? 0
                        found += weights[word]
                        matched.insert(place.index)
                    } else if alike.keys.contains(where: entry.details.contains) {
                        found += weights[word] * 0.45
                    }
                }
                guard !matched.isEmpty else { continue }
                let likely = likeness / Double(matched.count)
                // The verb of the request may be a part of the name: "змінити номер", "збільшити шрифт".
                let spoken = name.words.indices.filter { index in !matched.contains(index) && verbs.contains { $0[name.words[index]] != nil } }
                let hasVerb = !spoken.isEmpty || verbs.contains { verb in name.all.contains { verb[$0] != nil } }
                matched.formUnion(spoken)
                let named = name.words.reduce(0.0) { $0 + catalogue.weights[$1] }
                let covered = matched.reduce(0.0) { $0 + catalogue.weights[name.words[$1]] }
                // Named exactly, it is meant whatever kind of a control it is.
                let isExact = matched.count == name.words.count && found >= total * 0.999 && (hasVerb || !self.isStep(wished))
                let score = (0.62 * min(1, found / total) + 0.38 * covered / named) * (isExact ? 1 : self.fitness(wished, entry.kind))
                    + (hasVerb ? 0.07 : 0) + (likely - 0.9) * 0.4
                if score > (best?.score ?? 0) { best = (score, name) }
            }
            guard let best, best.score >= 0.42 else { continue }
            let own: GGSettingsAssistantCommand.Operation = wished == .toggle(false) && best.name.removes ? .toggle(true) : wished
            guard let operation = isNegated ? (entry.kind == .flag ? .toggle(best.name.isHiding) : .find) : self.adapt(own, to: entry.kind, isHiding: best.name.isHiding) else { continue }
            matches.append(Match(id: entry.id, operation: operation, score: best.score))
        }
        matches.sort { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }
        guard let first = matches.first, first.score >= (wished == .find ? 0.66 : 0.5) else { return nil }
        let lead = first.score - (matches.count > 1 ? matches[1].score : 0)
        return Reading(matches: Array(matches.prefix(4).filter { $0.score >= first.score - 0.3 }),
                       isSure: (first.score >= 0.7 && lead >= 0.1) || (first.score >= 0.95 && lead >= 0.04) || (matches.count == 1 && first.score >= 0.6))
    }

    /// "Забери" about a slider is all the way down, "увімкни" can't be said about it without a number.
    private static func adapt(_ operation: GGSettingsAssistantCommand.Operation, to kind: Setting.Kind, isHiding: Bool) -> GGSettingsAssistantCommand.Operation? {
        switch (operation, kind) {
        case (_, .place), (.find, _): return .find
        case let (.toggle(value), .flag): return .toggle(isHiding ? !value : value)
        case let (.toggle(value), .number): return value ? .find : .set("мінімум")
        // One of several looks can't be turned on without saying which.
        case (.toggle(true), .choice): return .find
        case (.set, .number), (.step, .number), (.shift, .number): return operation
        case let (.step(direction), .flag): return .toggle(isHiding ? direction < 0 : direction > 0)
        case (.reset, .flag), (.reset, .number), (.reset, .choice), (.set, .choice): return operation
        default: return nil
        }
    }

    /// "Забери час на стікерах" is a switch before it is a slider, "менші стікери" the other way round.
    private static func fitness(_ operation: GGSettingsAssistantCommand.Operation, _ kind: Setting.Kind) -> Double {
        switch (operation, kind) {
        // What the app can change itself goes before a screen that is only opened.
        case (.find, _): return 1
        case (.step, .place): return 0.7
        case (_, .place): return 0.92
        case (.toggle, .number), (.toggle, .choice): return 0.82
        case (.step, .flag): return 0.7
        default: return 1
        }
    }

    private static func isStep(_ operation: GGSettingsAssistantCommand.Operation) -> Bool {
        if case .step = operation { return true }
        return false
    }

    private static let connecting: Set<String> = ["і", "й", "та", "в", "у", "на", "з", "із", "зі", "до", "для", "під", "від", "при", "по", "за", "над", "и", "с", "из", "к", "от", "при", "под", "во", "the", "a", "an", "of", "in", "on", "to", "for", "and", "or", "with", "at", "when", "свій", "свої", "your"]

    fileprivate static func content(_ text: String) -> [String] {
        let words = ggAssistantWords(text).filter { !self.connecting.contains($0) }
        let telling = words.filter { !GGSettingsAssistantWish.isFiller($0) }
        return telling.isEmpty ? words : telling
    }

    fileprivate static func root(_ word: String) -> String { return String(word.prefix(word.count > 7 ? 6 : max(3, word.count - 2))) }

    /// 1 = the same word, about 0.9 = another form of it or a slip of the finger, 0 = another word.
    fileprivate static func likeness(_ lhs: String, _ rhs: String) -> Double {
        if lhs == rhs { return 1 }
        let left = Array(lhs), right = Array(rhs), shorter = min(left.count, right.count)
        guard shorter >= 3, left[0] == right[0] || (left.count > 1 && right.count > 1 && left[1] == right[1]) else { return 0 }
        let shared = zip(left, right).prefix(while: { $0 == $1 }).count
        var result = 0.0
        if shared >= 3, shorter >= 4 || shared == shorter, shared * 3 >= shorter * 2 {
            result = 0.91
        } else if shorter >= 5 {
            let limit = shorter >= 9 ? 2 : 1
            if abs(left.count - right.count) <= limit, GGSettingsAssistantSpelling.distance(lhs, rhs, limit: limit) <= limit { result = 0.88 }
        }
        // Short words are often one letter apart: "замок" and "замов", "тема" and "темна". What follows their common beginning
        // may only be an ending.
        if result > 0, shorter <= 5, self.bones(left[shared...]) != self.bones(right[shared...]) { return 0 }
        return result
    }

    /// The consonants of a word's end that are not of an ending.
    private static func bones(_ end: ArraySlice<Character>) -> String {
        return String(end.filter { !"аеєиіїоуюяьйыэёхмвтaeiouyesd".contains($0) })
    }
}
