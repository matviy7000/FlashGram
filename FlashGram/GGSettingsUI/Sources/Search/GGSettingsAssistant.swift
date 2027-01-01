import Foundation
import Display
import GGCore

private let ggSettingsAssistantAliases: [String: [String]] = [
    "appearance.theme.flashVariant": ["FlashGram style", "тема", "тему", "оформлення", "стиль флеша", "зворотній флеш", "reverse flash", "theme", "тема оформления"],
    "appearance.theme.flashDesign": ["дизайн флеша", "оформлення флеша", "режим флеша", "flash design"],
    "appearance.theme.chatListTransparency": ["прозорість чатів", "прозорість списку чатів", "прозорий фон чатів", "прозрачность списка чатов", "chat list transparency"],
    "appearance.theme.flashAnimations": ["анімації флеша", "всі ефекти флеша", "переходи між екранами флеша", "анимации флеша", "эффекты флеша", "переходы флеша", "flash effects", "speed force effects", "flash transitions"],
    "appearance.theme.stormIntensity": ["блискавки", "блискавок", "гроза", "грозу", "блискавки на фоні", "фонова гроза", "яскравість блискавок", "інтенсивність блискавок", "густина блискавок", "сила шторму", "lightning intensity", "storm lightning intensity", "молнии", "яркость молний", "интенсивность молний"],
    "appearance.theme.livingStorm": ["жива буря", "живу бурю", "рухомі хмари", "хмари рухаються", "рух хмар", "блискавки в хмарах", "динамічна тема", "живая буря", "движущиеся облака", "молнии в облаках", "living storm", "moving clouds"],
    "appearance.theme.stormCity": ["місто", "будинки", "панорама", "місто під блискавками", "місто на фоні", "будинки на фоні", "будинки під грозою", "силует міста", "силуэт города", "city skyline"],
    "music.themeStyle": ["стиль музики", "тема музики", "тему музики", "музичну тему", "оформлення музики", "оформлення плеєра", "вигляд плеєра", "плеєр", "music theme", "player style"],
    "music.playlistLayoutMode": ["вигляд плейлистів", "розкладка плейлистів", "плейлисти", "макет плейлистов", "playlist layout"],
    "appearance.theme.splash": ["заставка", "заставку", "лого при запуску", "логотип при відкритті програми", "спалах при запуску", "логотип при запуске", "вспышка при открытии", "startup logo", "app opening animation", "splash screen"],
    GGFlashState.voiceBolt.key: ["ефект голосових", "заряд голосового", "блискавка при відправці голосового", "ефект відправлення голосових", "эффект голосовых", "разряд при отправке голосового", "молния при отправке голосового", "voice send effect", "voice message bolt", "lightning when sending voice messages"],
    GGFlashState.recordingRing.key: ["кільце запису голосового", "ефект навколо мікрофона", "пульсація мікрофона", "іскри мікрофона", "кольцо записи голосового", "эффект вокруг микрофона", "пульсация микрофона", "recording ring", "microphone glow", "microphone pulse"],
    GGFlashState.roundVideoRing.key: ["ефект навколо кружечків", "ефект навколо кружочків", "ефект навколо відеокружечків", "підсвітка кружечків", "світіння навколо кружечків", "рамка відеокружечків", "эффект вокруг кружочков", "эффект вокруг кружков", "подсветка кружочков", "обводка кружков", "effect around round videos", "effect around video messages", "round video ring", "round video glow"],
    GGFlashState.reactionSparks.key: ["іскри реакцій", "іскри від реакцій", "ефект коли ставлю реакцію", "блискавка на реакції", "искры реакций", "эффект при реакции", "молния на реакциях", "reaction sparks", "reacting effect", "reaction lightning"],
    GGFlashState.actionHaptics.key: ["вібрація", "вібрація дій", "вибрация", "тактильні ефекти", "вібрація при натисканні", "вибрация действий", "тактильный отклик", "вибрация при нажатии", "haptics", "tap vibration", "haptic feedback"],
    "cameraMasks.roundVideo.flipAnimation": ["анімація перемикання камери в кружечках", "переворот камери в кружечках", "ефект зміни камери", "анимация переключения камеры в кружках", "поворот камеры в кружочке", "round video camera transition", "camera switch animation"],
    "interface.typingAnimation.enabled": ["ефект коли пишу", "анімація введення тексту", "ефект набору повідомлення", "анимация набора сообщения", "эффект при вводе текста", "typing effect", "text input animation"],
    "interface.typingAnimation.preset": ["стиль анімації набору", "пресет ефекту набору", "стиль анимации набора", "тип эффекта ввода", "typing animation style", "typing effect preset"],
    "interface.typingAnimation.speed": ["швидкість анімації набору", "скорость анимации ввода", "typing animation speed"],
    "interface.typingAnimation.intensity": ["сила ефекту набору", "сила анимации ввода", "typing animation intensity"],
    "interface.typingAnimation.scale": ["масштаб анімації набору", "масштаб анимации ввода", "typing animation scale"],
    "interface.typingAnimation.offset": ["зміщення анімації набору", "смещение анимации ввода", "typing animation offset"],
    "interface.typingAnimation.glow": ["світіння анімації набору", "свечение анимации ввода", "typing animation glow"],
    "appearance.snow.enabled": ["сніг", "ефект снігу", "падаючий сніг", "снег", "падающий снег", "snow", "falling snow"],
    "appearance.snow.style": ["стиль снігопаду", "тип частинок снігопаду", "стиль снегопада", "falling particles style"],
    "appearance.snow.intensity": ["кількість снігу", "інтенсивність снігопаду", "плотность снега", "snow intensity"],
    "appearance.chatBackground.enabled": ["анімація шпалер чату", "живі шпалери чату", "анимированный фон чата", "видеообои чата", "animated chat wallpaper", "chat video wallpaper"],
    "appearance.chatBackground.opacity": ["прозорість живих шпалер чату", "прозрачность видеообоев чата", "animated chat wallpaper opacity"],
    "appearance.profileBackground.enabled": ["відеофон профілю", "анімація фону профілю", "анимированный фон профиля", "animated profile wallpaper", "profile video wallpaper"],
    "appearance.profileBackground.opacity": ["прозорість відеофону профілю", "прозрачность видеообоев профиля", "animated profile wallpaper opacity"],
    "interface.chatList.hidePreview": ["антипідглядання", "приховати текст чатів", "превʼю в списку чатів", "скрытие текста чатов", "hide chat previews"],
    "interface.folders.hideAllChats": ["папка усі чати", "папка все чаты", "all chats folder"],
    "voice.morph.enabled": ["змінювач голосу", "зміна голосу", "voice changer"],
    "antiDelete.enabled": ["антивидалення", "анти видалення", "антиделіт", "зберігати видалені повідомлення", "збереження видалених повідомлень", "антиудаление", "anti delete"],
    "antiDelete.keepOwn": ["мої видалені повідомлення", "зберігати мої видалені повідомлення"],
    "ghostMode.group": ["привид", "невидимка", "режим привида", "режим привид", "режим невидимки", "гост режим", "ghost mode", "режим призрака"],
    "ghostMode.hideReadReceipts": ["приховати прочитання", "приховати прочитане", "сховати статус прочитання", "приховати галочки прочитання", "hide read receipts"],
    "ghostMode.hideOnline": ["приховати онлайн", "приховати мій онлайн", "приховати статус онлайн", "приховати мою активність", "hide online"],
    "ghostMode.hideTyping": ["приховати набір тексту", "приховати що я пишу", "приховати індикатор набору", "hide typing"],
    "ghostMode.hidePhoneInSettings": ["приховати номер", "приховати мій номер", "приховати номер телефону", "hide phone number in settings"]
]

private func ggSettingsAssistantSupports(_ operation: GGSettingsAssistantCommand.Operation, row: GGMenuRow?) -> Bool {
    if operation == .find {
        return true
    }
    guard let row else {
        return false
    }
    switch (operation, row.kind) {
    case (.toggle, .toggle), (.toggle, .expandableGroup), (.set, .slider), (.step, .slider), (.shift, .slider),
         (.set, .choice), (.set, .discreteChoice), (.set, .cards),
         (.reset, .toggle), (.reset, .expandableGroup), (.reset, .slider), (.reset, .choice), (.reset, .discreteChoice), (.reset, .cards):
        return true
    case let (.set(value), .toggle), let (.set(value), .expandableGroup):
        return GGSettingsAssistantCommand.boolean(value) != nil
    default:
        return false
    }
}

/// The option of a choice that the words name.
private func ggSettingsAssistantOption(_ value: String, rowId: String, options: [(value: String, title: () -> String)]) -> String? {
    let languageCodes = GGSettingsAssistantCommand.alternateLanguages(for: value, current: GGLocalization.shared.languageCode)
    let candidates = options.map { option in
        var labels = [option.title(), option.value]
        for language in languageCodes {
            labels.append(GGLocalization.shared.withLookupLanguage(language, option.title))
        }
        if rowId == "appearance.theme.flashVariant" {
            switch option.value {
            case "reverseFlash":
                labels += ["зворотний флеш", "зворотній флеш", "зворотнього флеша", "зворотного флеша", "обратный флеш", "reverse flash"]
            case "flash":
                labels += ["флеш", "флэш"]
            case "off":
                labels += ["класика", "класична тема", "классика", "classic"]
            default:
                break
            }
        }
        if rowId == "music.themeStyle" {
            switch option.value {
            case "followFlash": labels += ["як в основній темі", "основна тема", "як у програмі", "як у FlashGram", "тема програми"]
            case "flashGram": labels += ["флешграм", "флеш", "флеша"]
            case "reverseFlash": labels += ["зворотний флеш", "зворотній флеш", "зворотнього флеша"]
            case "appleMusic": labels += ["епл мюзік", "епл мьюзік", "апл мюзік"]
            case "spotify": labels += ["спотіфай", "спотіфая", "спотифай"]
            case "deezer": labels += ["дізер", "дізера"]
            case "youtubeMusic": labels += ["ютуб мюзік", "ютуб музика", "youtube"]
            case "soundCloud": labels += ["саундклауд", "саундклауда"]
            default: break
            }
        } else if rowId == "music.playlistLayoutMode" {
            labels += option.value == "grid" ? ["сіткою", "плиткою"] : ["списком", "переліком"]
        }
        return GGSettingsAssistantModel.Candidate(id: option.value, labels: labels)
    }
    let matches = GGSettingsAssistantModel.rank(value, in: candidates)
    guard GGSettingsAssistantModel.isConfident(matches), let first = matches.first else {
        return nil
    }
    return first.id
}

/// What the setting holds now; nil for a row that holds nothing (a button, a screen).
func ggSettingsAssistantValue(_ row: GGMenuRow, menu: GGMenuContext) -> GGSettingsAssistantMessage.Value? {
    switch row.kind {
    case let .toggle(binding), let .expandableGroup(binding, _):
        return .flag(binding.value(in: menu))
    case let .slider(binding, _, _, _):
        return .number(binding.value(in: menu))
    case let .choice(binding, _), let .discreteChoice(binding, _):
        return .choice(binding.value(in: menu))
    case let .cards(binding, _):
        return .choice(binding.value(in: menu))
    default:
        return nil
    }
}

func ggSettingsAssistantTitle(_ value: GGSettingsAssistantMessage.Value, row: GGMenuRow) -> String? {
    switch (value, row.kind) {
    case let (.flag(flag), .toggle), let (.flag(flag), .expandableGroup):
        return flag ? GGStrings.Menu.Settings.valueOn : GGStrings.Menu.Settings.valueOff
    case let (.number(number), .slider(_, _, _, format)):
        return format(number)
    case let (.choice(choice), .choice(_, options)), let (.choice(choice), .discreteChoice(_, options)):
        return options.first(where: { $0.value == choice })?.title()
    case let (.choice(choice), .cards(_, options)):
        return options.first(where: { $0.value == choice })?.title()
    default:
        return nil
    }
}

/// A press of the card's plus or minus, and a plain "збільш": a tenth of the way, on the slider's own steps.
func ggSettingsAssistantNudge(range: ClosedRange<Double>, step: Double) -> Double {
    return max(step, ((range.upperBound - range.lowerBound) / 10 / step).rounded() * step)
}

/// The value the words ask for, or nil when the setting can't hold it.
private func ggSettingsAssistantTarget(_ operation: GGSettingsAssistantCommand.Operation, row: GGMenuRow, menu: GGMenuContext) -> GGSettingsAssistantMessage.Value? {
    switch (operation, row.kind) {
    case let (.toggle(value), .toggle), let (.toggle(value), .expandableGroup):
        return .flag(value)
    case let (.set(text), .toggle), let (.set(text), .expandableGroup):
        return GGSettingsAssistantCommand.boolean(text).map { .flag($0) }
    case let (.set(value), .choice(_, options)), let (.set(value), .discreteChoice(_, options)):
        return ggSettingsAssistantOption(value, rowId: row.id, options: options.map { ($0.value, $0.title) }).map { .choice($0) }
    case let (.set(value), .cards(_, options)):
        return ggSettingsAssistantOption(value, rowId: row.id, options: options.map { ($0.value, $0.title) }).map { .choice($0) }
    case let (_, .slider(binding, range, step, _)):
        let current = binding.value(in: menu), span = range.upperBound - range.lowerBound
        // A slider of parts of one is shown in percent.
        let isFraction = range.upperBound <= 3
        let value: Double
        switch operation {
        case let .set(text):
            if let extreme = GGSettingsAssistantCommand.extreme(text) {
                value = range.lowerBound + span * extreme
            } else {
                guard let number = GGSettingsAssistantCommand.number(text) else { return nil }
                let isPercent = isFraction && text.range(of: #"%|відсот|процент|percent"#, options: [.regularExpression, .caseInsensitive]) != nil
                if !isPercent, range.contains(number) {
                    value = number
                } else if isFraction, range.contains(number / 100) {
                    value = number / 100
                } else {
                    return nil
                }
            }
        case let .step(direction):
            value = current + ggSettingsAssistantNudge(range: range, step: step) * Double(direction)
        case let .shift(amount):
            if isFraction, abs(amount) > range.upperBound {
                value = current + amount / 100
            } else {
                value = current + (abs(amount) > span ? amount / 100 * span : amount)
            }
        default:
            return nil
        }
        if value == current { return .number(current) }
        let snapped = range.lowerBound + ((value - range.lowerBound) / step).rounded() * step
        return .number(min(range.upperBound, max(range.lowerBound, snapped)))
    default:
        return nil
    }
}

private func ggSettingsAssistantStore(_ value: GGSettingsAssistantMessage.Value, row: GGMenuRow, menu: GGMenuContext) -> Bool {
    func store<T: GGSettingValue & Equatable>(_ value: T, _ binding: GGMenuBinding<T>) -> Bool {
        if binding.value(in: menu) != value { binding.set(value, in: menu) }
        return binding.value(in: menu) == value
    }
    switch (value, row.kind) {
    case let (.flag(flag), .toggle(binding)), let (.flag(flag), .expandableGroup(binding, _)):
        return store(flag, binding)
    case let (.number(number), .slider(binding, range, _, _)):
        let _ = store(min(range.upperBound, max(range.lowerBound, number)), binding)
        return true
    case let (.choice(choice), .choice(binding, options)), let (.choice(choice), .discreteChoice(binding, options)):
        return options.contains(where: { $0.value == choice }) && store(choice, binding)
    case let (.choice(choice), .cards(binding, options)):
        return options.contains(where: { $0.value == choice }) && store(choice, binding)
    default:
        return false
    }
}

enum GGSettingsAssistantResolution {
    case matched(GGMenuSearchEntry, GGSettingsAssistantCommand.Operation)
    case clarify([GGMenuSearchEntry])
    case unavailable
}

private let ggAssistantTranslatedLabelsLock = NSLock()
private var ggAssistantTranslatedLabelsCache: [String: [String: [String]]] = [:]

private func ggSettingsAssistantTranslatedLabels(for language: String, menu: GGMenuContext) -> [String: [String]] {
    let key = "\(menu.accountID.rawValue)|\(GGMenuStorage.shared.revision)|\(GGSettingsStore.shared.currentRevision)|\(language)"
    ggAssistantTranslatedLabelsLock.lock()
    if let cached = ggAssistantTranslatedLabelsCache[key] {
        ggAssistantTranslatedLabelsLock.unlock()
        return cached
    }
    ggAssistantTranslatedLabelsLock.unlock()

    var labelsById: [String: [String]] = [:]
    for entry in ggMenuSearchIndex(menuContext: menu, labelsIn: language) {
        labelsById[entry.id] = [entry.title] + entry.keywords
    }

    ggAssistantTranslatedLabelsLock.lock()
    if ggAssistantTranslatedLabelsCache.count >= 16 {
        ggAssistantTranslatedLabelsCache.removeAll(keepingCapacity: true)
    }
    ggAssistantTranslatedLabelsCache[key] = labelsById
    ggAssistantTranslatedLabelsLock.unlock()
    return labelsById
}

func ggSettingsAssistantLocalCandidates(_ input: String, menu: GGMenuContext) -> [(entry: GGMenuSearchEntry, description: String)] {
    let entries = ggMenuSearchIndex(menuContext: menu)
    let byId = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let languages = GGSettingsAssistantCommand.alternateLanguages(for: input, current: GGLocalization.shared.languageCode)
    var translated: [String: [String]] = [:]
    for language in languages {
        for (id, labels) in ggSettingsAssistantTranslatedLabels(for: language, menu: menu) {
            translated[id, default: []].append(contentsOf: labels)
        }
    }
    let candidates = entries.map { entry in
        let labels = [entry.title, (entry.path + [entry.title]).joined(separator: " ")]
            + (translated[entry.id] ?? []) + entry.keywords + (ggSettingsAssistantAliases[entry.id] ?? [])
        return GGSettingsAssistantModel.Candidate(id: entry.id, labels: labels)
    }
    let subject = GGSettingsAssistantCommand.parse(input)?.subject ?? input
    let ranked = GGSettingsAssistantModel.rankForLookup(subject, in: candidates)
    return ranked.prefix(6).compactMap { match in
        guard let entry = byId[match.id] else { return nil }
        // What it is called and how people speak of it.
        let words = ((GGSettingsAssistantKnowledge.nicknames[entry.id] ?? []) + (GGSettingsAssistantKnowledge.hiddenThings[entry.id] ?? []) + (ggSettingsAssistantAliases[entry.id] ?? [])).prefix(3).joined(separator: ", ")
        let description = "\(entry.title.prefix(60)): \(words.prefix(110))"
        return (entry, description)
    }
}

func ggSettingsAssistantLocation(_ entry: GGMenuSearchEntry, menu: GGMenuContext) -> String {
    let location = ([GGStrings.Menu.title] + entry.path + [entry.title]).joined(separator: " › ")
    guard let rowId = entry.focusRowId, let row = GGMenuStorage.shared.rowsById[rowId], row.isEnabled?(menu) != false,
          let value = ggSettingsAssistantValue(row, menu: menu), let title = ggSettingsAssistantTitle(value, row: row) else {
        return location
    }
    return location + "\n" + title
}

func ggSettingsAssistantAllows(_ operation: GGSettingsAssistantCommand.Operation, entry: GGMenuSearchEntry, menu: GGMenuContext) -> Bool {
    let row = entry.focusRowId.flatMap { GGMenuStorage.shared.rowsById[$0] }
    return ggSettingsAssistantSupports(operation, row: row)
        && (operation == .find || row?.isEnabled?(menu) != false)
}

func ggSettingsAssistantResolve(_ command: GGSettingsAssistantCommand, menu: GGMenuContext) -> GGSettingsAssistantResolution {
    let storage = GGMenuStorage.shared
    let entries = ggMenuSearchIndex(menuContext: menu)
    if let enabled = command.stormToggle() {
        guard let entry = entries.first(where: { $0.id == "appearance.theme.stormIntensity" }),
              let row = storage.rowsById[entry.id], row.isEnabled?(menu) != false,
              case let .slider(binding, _, _, _) = row.kind else { return .unavailable }
        let current = binding.value(in: menu)
        let intensity: Double = enabled ? (current > 0 ? current : 100) : 0
        return .matched(entry, .set(String(intensity)))
    }
    let editable = entries.filter { entry in
        let row = entry.focusRowId.flatMap { storage.rowsById[$0] }
        return ggSettingsAssistantSupports(command.operation, row: row)
            && (command.operation == .find || row?.isEnabled?(menu) != false)
    }
    if let inverted = command.invertedToggle() {
        if let target = editable.first(where: { $0.focusRowId == inverted.rowId }) {
            return .matched(target, .toggle(inverted.value))
        }
        return .unavailable
    }
    let alternateLanguages = GGSettingsAssistantCommand.alternateLanguages(for: command.subject, current: GGLocalization.shared.languageCode)
    let editableIds = Set(editable.map(\.id))
    var alternateLabels: [String: [String]] = [:]
    for language in alternateLanguages {
        for entry in ggMenuSearchIndex(menuContext: menu, labelsIn: language) where editableIds.contains(entry.id) {
            alternateLabels[entry.id, default: []].append(contentsOf: [entry.title] + entry.keywords)
        }
    }
    let candidates = editable.map { entry in
        var labels = [entry.title]
        labels.append(contentsOf: ggSettingsAssistantAliases[entry.id] ?? [])
        labels.append(contentsOf: alternateLabels[entry.id] ?? [])
        labels.append(contentsOf: entry.keywords)
        labels.append((entry.path + [entry.title]).joined(separator: " "))
        return GGSettingsAssistantModel.Candidate(id: entry.id, labels: labels)
    }
    let matches = GGSettingsAssistantModel.rank(command.subject, in: candidates)
    let results = matches.prefix(4).compactMap { match in
        editable.first(where: { $0.id == match.id })
    }
    guard let first = results.first else {
        return .unavailable
    }

    let explicitNames = [first.title] + (ggSettingsAssistantAliases[first.id] ?? []) + (alternateLabels[first.id] ?? [])
    if GGSettingsAssistantModel.canApply(command, matches: matches, aliases: explicitNames) {
        return .matched(first, command.operation)
    }
    return .clarify(Array(results))
}

/// "постав тему музики спотіфай", "музика як спотіфай": the name of a choice and one of its options, with nothing between.
func ggSettingsAssistantNamedOption(_ command: GGSettingsAssistantCommand, menu: GGMenuContext) -> (GGMenuSearchEntry, GGSettingsAssistantCommand.Operation)? {
    let words = command.subject.split(separator: " ").map(String.init)
    guard (2 ... 8).contains(words.count) else { return nil }
    let joints: Set<String> = ["як", "в", "у", "на", "стиль", "стилі", "как", "like", "as", "to"]
    for index in (1 ..< words.count).reversed() {
        var name = Array(words[..<index]), option = Array(words[index...])
        while let first = option.first, joints.contains(first) { option.removeFirst() }
        while name.count > 1, let last = name.last, joints.contains(last) { name.removeLast() }
        guard !option.isEmpty else { continue }
        let operation = GGSettingsAssistantCommand.Operation.set(option.joined(separator: " "))
        let entries: [GGMenuSearchEntry]
        switch ggSettingsAssistantResolve(GGSettingsAssistantCommand(subject: name.joined(separator: " "), operation: operation), menu: menu) {
        case let .matched(entry, _): entries = [entry]
        case let .clarify(options): entries = options
        case .unavailable: entries = []
        }
        let able = entries.filter { entry in
            guard let row = entry.focusRowId.flatMap({ GGMenuStorage.shared.rowsById[$0] }), case .choice? = ggSettingsAssistantValue(row, menu: menu) else { return false }
            return ggSettingsAssistantTarget(operation, row: row, menu: menu) != nil
        }
        if able.count == 1 { return (able[0], operation) }
    }
    return nil
}

struct GGSettingsAssistantFound {
    enum Target {
        case setting(GGMenuSearchEntry)
        /// Opened, not changed.
        case telegram(GGSettingsAssistantKnowledge.TelegramPlace)
    }

    struct Match {
        let target: Target
        let operation: GGSettingsAssistantCommand.Operation
    }

    let matches: [Match]
    let isSure: Bool
}

private var ggAssistantCatalogue: (key: String, value: GGSettingsAssistantReader.Catalogue)?

/// Main thread. Every language's names of the settings are in it at once.
private func ggSettingsAssistantCatalogue(_ entries: [GGMenuSearchEntry], menu: GGMenuContext) -> GGSettingsAssistantReader.Catalogue {
    let key = "\(menu.accountID.rawValue)|\(GGMenuStorage.shared.revision)|\(GGSettingsStore.shared.currentRevision)|\(GGLocalization.shared.languageCode)"
    if let ggAssistantCatalogue, ggAssistantCatalogue.key == key { return ggAssistantCatalogue.value }
    var names: [String: [String]] = [:], details: [String: [String]] = [:]
    for language in Set(["uk", "ru", "en", GGLocalization.shared.languageCode]) {
        for entry in ggMenuSearchIndex(menuContext: menu, labelsIn: language) {
            names[entry.id, default: []].append(entry.title)
            details[entry.id, default: []] += entry.keywords + entry.path
        }
    }
    // A row that opens a screen of its own is in the index by the screen's name, and in the handbook by the row's.
    var openers: [String: String] = [:]
    for row in GGMenuStorage.shared.rowsById.values {
        if case let .tab(tabId) = row.kind { openers["tab." + tabId.rawValue] = row.id }
    }
    let settings = entries.compactMap { entry -> GGSettingsAssistantReader.Setting? in
        if entry.focusRowId == nil {
            return GGSettingsAssistantReader.Setting(
                id: entry.id, kind: .place,
                names: (names[entry.id] ?? []) + (openers[entry.id].flatMap { GGSettingsAssistantKnowledge.nicknames[$0] } ?? []),
                details: details[entry.id] ?? []
            )
        }
        // The tabs of the bar have a reader of their own.
        guard !entry.id.hasPrefix("interface.tabBar.tab."), let row = entry.focusRowId.flatMap({ GGMenuStorage.shared.rowsById[$0] }), row.isEnabled?(menu) != false else { return nil }
        let kind: GGSettingsAssistantReader.Setting.Kind
        switch row.kind {
        case .toggle, .expandableGroup: kind = .flag
        case .slider: kind = .number
        case .choice, .discreteChoice, .cards: kind = .choice
        // A button or a screen: it is shown, and the person presses it.
        case .action, .tab, .expandableList: kind = .place
        default: return nil
        }
        let titles = names[entry.id] ?? [], nameHidden = kind == .flag && GGSettingsAssistantReader.Setting.titlesNameHidden(id: entry.id, titles: titles)
        return GGSettingsAssistantReader.Setting(
            id: entry.id, kind: kind,
            names: (nameHidden ? [] : titles) + (ggSettingsAssistantAliases[entry.id] ?? []) + (GGSettingsAssistantKnowledge.nicknames[entry.id] ?? []),
            hides: (nameHidden ? titles : []) + (GGSettingsAssistantKnowledge.hiddenThings[entry.id] ?? []), details: details[entry.id] ?? []
        )
    }
    let places = GGSettingsAssistantKnowledge.telegram.map { GGSettingsAssistantReader.Setting(id: "tg." + $0.id, kind: .place, names: $0.names, details: []) }
    let catalogue = GGSettingsAssistantReader.Catalogue(settings + places)
    ggAssistantCatalogue = (key, catalogue)
    return catalogue
}

/// What a free phrase is about: a setting of FlashGram or a place in Telegram's own.
func ggSettingsAssistantRead(_ input: String, operation: GGSettingsAssistantCommand.Operation? = nil, menu: GGMenuContext) -> GGSettingsAssistantFound? {
    let entries = ggMenuSearchIndex(menuContext: menu)
    guard let reading = GGSettingsAssistantReader.read(input, operation: operation, in: ggSettingsAssistantCatalogue(entries, menu: menu)) else { return nil }
    var matches: [GGSettingsAssistantFound.Match] = []
    for match in reading.matches {
        if let entry = entries.first(where: { $0.id == match.id }) {
            matches.append(GGSettingsAssistantFound.Match(target: .setting(entry), operation: match.operation))
        } else if let place = GGSettingsAssistantKnowledge.telegram.first(where: { "tg." + $0.id == match.id }) {
            matches.append(GGSettingsAssistantFound.Match(target: .telegram(place), operation: .find))
        }
    }
    return matches.isEmpty ? nil : GGSettingsAssistantFound(matches: matches, isSure: reading.isSure)
}

enum GGSettingsAssistantEdit {
    case operation(GGSettingsAssistantCommand.Operation)
    /// Exactly this value: a control of a card, or a change taken back.
    case value(GGSettingsAssistantMessage.Value)
}

struct GGSettingsAssistantOutcome {
    let isDone: Bool
    let text: String
    let note: String?
    /// Nil when the setting was so already.
    let change: GGSettingsAssistantMessage.Change?
}

/// `completed` may come later, after the menu's code was entered, or never. The outcome is said in `language`.
func ggSettingsAssistantPerform(_ edit: GGSettingsAssistantEdit, entry: GGMenuSearchEntry, menu: GGMenuContext, language: String, completed: @escaping (GGSettingsAssistantOutcome) -> Void) {
    let invalid = GGLocalization.shared.withLookupLanguage(language) { GGStrings.Menu.Assistant.invalidValue }
    let failure = GGSettingsAssistantOutcome(isDone: false, text: invalid, note: invalid, change: nil)
    guard let rowId = entry.focusRowId else {
        completed(failure)
        return
    }
    ggMenuWithAccess(.action(rowId: rowId), path: ggMenuScreenPathIds(entry.target), context: menu.context, perform: {
        guard menu.handle.controller != nil else {
            return nil
        }
        let freshMenu = GGMenuContext(
            context: menu.context,
            presentationData: menu.context.sharedContext.currentPresentationData.with { $0 },
            accountPeer: menu.accountPeer,
            drafts: [:],
            handle: menu.handle
        )
        guard ggMenuSearchIndex(menuContext: freshMenu).contains(where: { $0.focusRowId == rowId }),
              let row = GGMenuStorage.shared.rowsById[rowId],
              row.isEnabled?(freshMenu) != false,
              let before = ggSettingsAssistantValue(row, menu: freshMenu) else {
            completed(failure)
            return nil
        }
        switch edit {
        case .operation(.reset):
            row.anyBindings.first?.reset(freshMenu)
        case let .operation(operation):
            guard let value = ggSettingsAssistantTarget(operation, row: row, menu: freshMenu), ggSettingsAssistantStore(value, row: row, menu: freshMenu) else {
                completed(failure)
                return nil
            }
        case let .value(value):
            guard ggSettingsAssistantStore(value, row: row, menu: freshMenu) else {
                completed(failure)
                return nil
            }
        }
        let outcome = GGLocalization.shared.withLookupLanguage(language) { () -> GGSettingsAssistantOutcome? in
            guard let after = ggSettingsAssistantValue(row, menu: freshMenu), let title = ggSettingsAssistantTitle(after, row: row) else { return nil }
            let note = after == before ? GGStrings.Menu.Assistant.already : GGStrings.Menu.Assistant.done
            var lines = [note, GGStrings.Menu.Assistant.result(setting: row.title(), value: title)]
            if row.anyBindings.first?.isPendingRestart(freshMenu) == true { lines.append(GGStrings.Core.requiresRestartFooter) }
            return GGSettingsAssistantOutcome(
                isDone: true,
                text: lines.joined(separator: "\n"),
                note: note,
                change: after == before ? nil : .init(rowId: rowId, before: before, after: after)
            )
        }
        completed(outcome ?? failure)
        return nil
    })
}

func ggPresentSettingsAssistant(menu: GGMenuContext) {
    menu.push(GGSettingsAssistantChatController(menu: menu))
}
