import Foundation
import Display
import GGCore

private let ggSettingsAssistantAliases: [String: [String]] = [
    "appearance.theme.flashVariant": ["FlashGram style", "тема", "тему", "оформлення", "стиль флеша", "зворотній флеш", "reverse flash", "theme", "тема оформления"],
    "appearance.theme.flashDesign": ["дизайн флеша", "оформлення флеша", "режим флеша", "flash design"],
    "appearance.theme.chatListTransparency": ["прозорість чатів", "прозорість списку чатів", "прозорий фон чатів", "прозрачность списка чатов", "chat list transparency"],
    "appearance.theme.flashAnimations": ["анімації флеша", "всі ефекти флеша", "переходи між екранами флеша", "анимации флеша", "эффекты флеша", "переходы флеша", "flash effects", "speed force effects", "flash transitions"],
    "appearance.theme.stormIntensity": ["блискавки", "блискавок", "гроза", "грозу", "блискавки на фоні", "фонова гроза", "яскравість блискавок", "інтенсивність блискавок", "густина блискавок", "сила шторму", "lightning intensity", "storm lightning intensity", "молнии", "яркость молний", "интенсивность молний"],
    "appearance.theme.stormCity": ["місто", "будинки", "панорама", "місто під блискавками", "місто на фоні", "будинки на фоні", "будинки під грозою", "силует міста", "силуэт города", "city skyline"],
    "music.themeStyle": ["стиль музики", "тема музики", "тему музики", "музичну тему", "оформлення музики", "оформлення плеєра", "вигляд плеєра", "плеєр", "music theme", "player style"],
    "music.playlistLayoutMode": ["вигляд плейлистів", "розкладка плейлистів", "плейлисти", "макет плейлистов", "playlist layout"],
    "appearance.theme.splash": ["заставка", "заставку", "лого при запуску", "логотип при відкритті програми", "спалах при запуску", "логотип при запуске", "вспышка при открытии", "startup logo", "app opening animation", "splash screen"],
    GGFlashState.voiceBolt.key: ["ефект голосових", "заряд голосового", "блискавка при відправці голосового", "ефект відправлення голосових", "эффект голосовых", "разряд при отправке голосового", "молния при отправке голосового", "voice send effect", "voice message bolt", "lightning when sending voice messages"],
    GGFlashState.recordingRing.key: ["кільце запису голосового", "ефект навколо мікрофона", "пульсація мікрофона", "іскри мікрофона", "кольцо записи голосового", "эффект вокруг микрофона", "пульсация микрофона", "recording ring", "microphone glow", "microphone pulse"],
    GGFlashState.roundVideoRing.key: ["ефект навколо кружечків", "ефект навколо кружочків", "ефект навколо відеокружечків", "підсвітка кружечків", "світіння навколо кружечків", "рамка відеокружечків", "эффект вокруг кружочков", "эффект вокруг кружков", "подсветка кружочков", "обводка кружков", "effect around round videos", "effect around video messages", "round video ring", "round video glow"],
    GGFlashState.reactionSparks.key: ["іскри реакцій", "іскри від реакцій", "ефект коли ставлю реакцію", "блискавка на реакції", "искры реакций", "эффект при реакции", "молния на реакциях", "reaction sparks", "reacting effect", "reaction lightning"],
    GGFlashState.actionHaptics.key: ["вібрація дій", "тактильні ефекти", "вібрація при натисканні", "вибрация действий", "тактильный отклик", "вибрация при нажатии", "haptics", "tap vibration", "haptic feedback"],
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
    case (.toggle, .toggle), (.toggle, .expandableGroup), (.set, .slider), (.step, .slider),
         (.set, .choice), (.set, .discreteChoice), (.set, .cards):
        return true
    case let (.set(value), .toggle), let (.set(value), .expandableGroup):
        return GGSettingsAssistantCommand.boolean(value) != nil
    default:
        return false
    }
}

private func ggSettingsAssistantSetChoice(_ value: String, rowId: String, binding: GGMenuBinding<String>, options: [(value: String, title: () -> String)], menu: GGMenuContext) -> String? {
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
    if binding.value(in: menu) != first.id {
        binding.set(first.id, in: menu)
    }
    guard binding.value(in: menu) == first.id else { return nil }
    return options.first(where: { $0.value == first.id })?.title()
}

private func ggSettingsAssistantApply(_ operation: GGSettingsAssistantCommand.Operation, row: GGMenuRow, menu: GGMenuContext) -> String? {
    switch (operation, row.kind) {
    case let (.toggle(value), .toggle(binding)), let (.toggle(value), .expandableGroup(binding, _)):
        if binding.value(in: menu) != value {
            binding.set(value, in: menu)
        }
        guard binding.value(in: menu) == value else { return nil }
        return value ? GGStrings.Menu.Settings.valueOn : GGStrings.Menu.Settings.valueOff
    case let (.set(text), .toggle), let (.set(text), .expandableGroup):
        guard let value = GGSettingsAssistantCommand.boolean(text) else { return nil }
        return ggSettingsAssistantApply(.toggle(value), row: row, menu: menu)
    case let (.set(value), .choice(binding, options)), let (.set(value), .discreteChoice(binding, options)):
        return ggSettingsAssistantSetChoice(value, rowId: row.id, binding: binding, options: options.map { ($0.value, $0.title) }, menu: menu)
    case let (.set(value), .cards(binding, options)):
        return ggSettingsAssistantSetChoice(value, rowId: row.id, binding: binding, options: options.map { ($0.value, $0.title) }, menu: menu)
    case let (_, .slider(binding, range, step, format)):
        let current = binding.value(in: menu)
        let value: Double
        switch operation {
        case let .set(text):
            guard let number = GGSettingsAssistantCommand.number(text), range.contains(number) else {
                return nil
            }
            if number == current {
                return format(current)
            }
            value = number
        case let .step(direction):
            value = current + step * Double(direction)
        default:
            return nil
        }
        let snapped = range.lowerBound + ((value - range.lowerBound) / step).rounded() * step
        let next = min(range.upperBound, max(range.lowerBound, snapped))
        if next != current {
            binding.set(next, in: menu)
        }
        return format(binding.value(in: menu))
    default:
        return nil
    }
}

enum GGSettingsAssistantResolution {
    case matched(GGMenuSearchEntry, GGSettingsAssistantCommand.Operation)
    case clarify([GGMenuSearchEntry])
    case unavailable
}

private func ggSettingsAssistantCapabilities(_ row: GGMenuRow?, menu: GGMenuContext) -> String {
    guard let row, row.isEnabled?(menu) != false else { return "find" }
    switch row.kind {
    case let .toggle(binding), let .expandableGroup(binding, _):
        return "find/on/off; current: \(binding.value(in: menu) ? "on" : "off")"
    case let .slider(binding, bounds, step, _):
        return "find/set/up/down; range: \(bounds.lowerBound)...\(bounds.upperBound); step: \(step); current: \(binding.value(in: menu))"
    case let .choice(binding, options), let .discreteChoice(binding, options):
        let labels = options.prefix(5).map { $0.title() }.joined(separator: ", ")
        let value = binding.value(in: menu)
        let current = options.first(where: { $0.value == value })?.title() ?? ""
        return "find/set; options: \(labels); current: \(current)"
    case let .cards(binding, options):
        let labels = options.prefix(5).map { $0.title() }.joined(separator: ", ")
        let value = binding.value(in: menu)
        let current = options.first(where: { $0.value == value })?.title() ?? ""
        return "find/set; options: \(labels); current: \(current)"
    default:
        return "find"
    }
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
        let row = entry.focusRowId.flatMap { GGMenuStorage.shared.rowsById[$0] }
        let path = (entry.path + [entry.title]).joined(separator: " › ")
        let variants = (ggSettingsAssistantAliases[entry.id] ?? []).prefix(2).joined(separator: ", ")
        let capabilities = ggSettingsAssistantCapabilities(row, menu: menu)
        let description = "\(path.prefix(96)) [\(capabilities.prefix(100))] \(variants.prefix(44))"
        return (entry, description)
    }
}

func ggSettingsAssistantLocation(_ entry: GGMenuSearchEntry, menu: GGMenuContext) -> String {
    let path = [GGStrings.Menu.title] + entry.path + [entry.title]
    guard let rowId = entry.focusRowId, let row = GGMenuStorage.shared.rowsById[rowId], row.isEnabled?(menu) != false else {
        return path.joined(separator: " › ")
    }
    let value: String?
    switch row.kind {
    case let .toggle(binding), let .expandableGroup(binding, _):
        value = binding.value(in: menu) ? GGStrings.Menu.Settings.valueOn : GGStrings.Menu.Settings.valueOff
    case let .slider(binding, _, _, format):
        value = format(binding.value(in: menu))
    case let .choice(binding, options), let .discreteChoice(binding, options):
        let selected = binding.value(in: menu)
        value = options.first(where: { $0.value == selected })?.title()
    case let .cards(binding, options):
        let selected = binding.value(in: menu)
        value = options.first(where: { $0.value == selected })?.title()
    default:
        value = nil
    }
    let location = path.joined(separator: " › ")
    return value.map { location + "\n" + $0 } ?? location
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

func ggSettingsAssistantPerform(_ operation: GGSettingsAssistantCommand.Operation, entry: GGMenuSearchEntry, menu: GGMenuContext, completed: @escaping (String, String?) -> Void) {
    guard let rowId = entry.focusRowId, operation != .find else {
        completed(GGStrings.Menu.Assistant.invalidValue, nil)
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
              let result = ggSettingsAssistantApply(operation, row: row, menu: freshMenu) else {
            completed(GGStrings.Menu.Assistant.invalidValue, nil)
            return nil
        }
        var text = GGStrings.Menu.Assistant.result(setting: row.title(), value: result)
        if row.anyBindings.first?.isPendingRestart(freshMenu) == true {
            text += "\n" + GGStrings.Core.requiresRestartFooter
        }
        completed(text, entry.id)
        return nil
    })
}

func ggPresentSettingsAssistant(menu: GGMenuContext) {
    menu.push(GGSettingsAssistantChatController(menu: menu))
}
