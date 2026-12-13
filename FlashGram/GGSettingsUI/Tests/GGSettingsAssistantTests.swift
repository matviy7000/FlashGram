import XCTest
import Foundation

final class GGSettingsAssistantTests: XCTestCase {
    func testAssistantOverviewAndReadOnlyQuestions() {
        XCTAssertTrue(GGSettingsAssistantCommand.asksForOverview("А можеш, будь ласка, показати меню?"))
        XCTAssertTrue(GGSettingsAssistantCommand.asksForOverview("А можеш, будь ласка, покажи меню?"))
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Як увімкнути анімацію блискавок?")?.operation, .find)
        XCTAssertTrue(GGSettingsAssistantCommand.isReadOnlyRequest("Як увімкнути анімацію блискавок?"))
        XCTAssertTrue(GGSettingsAssistantCommand.isReadOnlyRequest("Не вимикай блискавки"))
        XCTAssertFalse(GGSettingsAssistantCommand.isReadOnlyRequest("Вимкни блискавки"))
    }

    func testColloquialLookupReturnsCandidatesWithoutAuthorizingEdits() {
        let candidates: [GGSettingsAssistantModel.Candidate] = [
            .init(id: "lightning", labels: ["Інтенсивність блискавок", "блискавки"]),
            .init(id: "city", labels: ["Силует міста", "будинки під грозою"]),
            .init(id: "sound", labels: ["Гучність звуку"])
        ]
        let input = "хочу блискавки сильніші десь там на фоні"
        XCTAssertTrue(GGSettingsAssistantModel.rank(input, in: candidates).isEmpty)
        XCTAssertEqual(GGSettingsAssistantModel.rankForLookup(input, in: candidates).first?.id, "lightning")
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Можна, будь ласка, вистав яскравість на 60%.")?.operation, .set("60%"))
    }

    func testUkrainianCommands() {
        XCTAssertEqual(
            GGSettingsAssistantCommand.parse("Будь ласка, вимкни ефект голосових"),
            GGSettingsAssistantCommand(subject: "ефект голосових", operation: .toggle(false))
        )
        XCTAssertEqual(
            GGSettingsAssistantCommand.parse("Вистав інтенсивність блискавок на 35%"),
            GGSettingsAssistantCommand(subject: "інтенсивність блискавок", operation: .set("35%"))
        )
        XCTAssertEqual(
            GGSettingsAssistantCommand.parse("зміни тему на зворотний флеш"),
            GGSettingsAssistantCommand(subject: "FlashGram style", operation: .set("reverseFlash"))
        )
        XCTAssertEqual(
            GGSettingsAssistantCommand.parse("приглуши блискавки"),
            GGSettingsAssistantCommand(subject: "блискавки", operation: .step(-1))
        )
        XCTAssertEqual(
            GGSettingsAssistantCommand.parse("Можеш виключити ефект навколо кружечків"),
            GGSettingsAssistantCommand(subject: "ефект навколо кружечків", operation: .toggle(false))
        )
    }

    func testFlashThemeCommands() {
        XCTAssertEqual(
            GGSettingsAssistantCommand.parse("Перемкни на зворотнього флеша!"),
            GGSettingsAssistantCommand(subject: "FlashGram style", operation: .set("reverseFlash"))
        )
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Увімкни FlashGram")?.operation, .set("flash"))
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Поверни стандартну тему")?.operation, .set("off"))
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Де ввімкнути зворотній флеш?")?.operation, .find)
    }

    func testColloquialAdjustments() {
        XCTAssertEqual(
            GGSettingsAssistantCommand.parse("Мені треба зробити блискавки яскравішими!"),
            GGSettingsAssistantCommand(subject: "блискавки", operation: .step(1))
        )
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Зроби гучність тихіше")?.operation, .step(-1))
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Як зробити блискавки яскравішими?")?.operation, .find)
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Я хочу перемкнути на зворотнього флеша")?.operation, .set("reverseFlash"))
    }

    func testSpokenUkrainianSettingsCommands() {
        let examples: [(String, String, GGSettingsAssistantCommand.Operation)] = [
            ("Ввімкни антивидалення, будь ласка!", "антивидалення", .toggle(true)),
            ("Зроби шоб сніг не працював", "сніг", .toggle(false)),
            ("Ну дивись, я хочу, шоб блискавки не світилися", "блискавки", .toggle(false)),
            ("Щоб блискавки не світилися", "блискавки", .toggle(false)),
            ("Вистав грозу на сімдесят відсотків", "грозу", .set("сімдесят відсотків")),
            ("Зменш блискавки до 35%", "блискавки", .set("35%")),
            ("Блискавки 60,5%", "блискавки", .set("60,5%")),
            ("Хочу блискавки сильніші", "блискавки", .step(1)),
            ("Зроби плеєр як у Spotify", "плеєр", .set("spotify")),
            ("Зроби плейлисти списком", "плейлисти", .set("списком")),
            ("Режим привида = вимкнено", "режим привида", .set("вимкнено"))
        ]
        for (input, subject, operation) in examples {
            XCTAssertEqual(GGSettingsAssistantCommand.parse(input), .init(subject: subject, operation: operation), input)
        }
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Зроби, шоб не було видно що я онлайн")?.invertedToggle()?.rowId, "ghostMode.hideOnline")
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Зроби, шоб не було видно що я онлайн")?.invertedToggle()?.value, true)
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Чи ввімкнено антивидалення?")?.operation, .find)
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Чи ввімкнено антивидалення?")?.subject, "антивидалення")
        XCTAssertNil(GGSettingsAssistantIntentModel.inferEdit("Чи ввімкнено антивидалення?"))
    }

    func testCompoundEditsPreserveOrderAndRequireExplicitCommands() {
        let expected: [GGSettingsAssistantCommand] = [
            .init(subject: "сніг", operation: .toggle(false)),
            .init(subject: "блискавки", operation: .set("60%")),
            .init(subject: "FlashGram style", operation: .set("reverseFlash"))
        ]
        XCTAssertEqual(GGSettingsAssistantCommand.editSequence("Будь ласка, вимкни сніг, а потім вистав блискавки на 60% і перемкни на зворотнього флеша"), expected)
        XCTAssertEqual(GGSettingsAssistantCommand.editSequence("Вимкни сніг\nВистав блискавки на 60%"), Array(expected.prefix(2)))
        XCTAssertNil(GGSettingsAssistantCommand.editSequence("Покажи сніг і увімкни блискавки"))
        XCTAssertNil(GGSettingsAssistantCommand.editSequence("Не вимикай сніг і зменши блискавки"))
    }

    func testOtherLanguagesAndNonCommands() {
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Can you turn on vibration")?.operation, .toggle(true))
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Turn the recording ring off.")?.operation, .toggle(false))
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Please   switch vibration on.")?.subject, "vibration")
        XCTAssertEqual(GGSettingsAssistantCommand.parse("выключи анимации")?.operation, .toggle(false))
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Установить яркость молний на 35 процентов")?.operation, .set("35 процентов"))
        XCTAssertEqual(GGSettingsAssistantCommand.parse("فعّل الإشعارات")?.operation, .toggle(true))
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Вібрація")?.operation, .find)
        XCTAssertEqual(GGSettingsAssistantCommand.parse("не вимикай вібрацію")?.operation, .find)
        XCTAssertEqual(GGSettingsAssistantCommand.parse("постав розмір")?.operation, .find)
        XCTAssertNil(GGSettingsAssistantCommand.parse("  \n"))
    }

    func testCrossLanguageCatalog() {
        XCTAssertEqual(GGSettingsAssistantCommand.alternateLanguages(for: "voice effects", current: "uk"), ["en"])
        XCTAssertEqual(GGSettingsAssistantCommand.alternateLanguages(for: "ефекти голосових", current: "en"), ["uk", "ru"])
        XCTAssertEqual(GGSettingsAssistantCommand.alternateLanguages(for: "Тема Flash", current: "uk"), ["ru", "en"])

        let catalog: [GGSettingsAssistantModel.Candidate] = [
            .init(id: "voice", labels: ["Розряд при надсиланні голосового", "Voice send effect", "Эффект отправки голосовых"]),
            .init(id: "animation", labels: ["Анімація блискавок", "Lightning animation", "Анимация молний"]),
            .init(id: "haptics", labels: ["Тактильні ефекти", "Action haptics", "Тактильные эффекты"])
        ]
        for (input, target) in [("turn the voice send effect off", "voice"), ("отключить анимацию молний", "animation"), ("включи action haptics", "haptics")] {
            let command = GGSettingsAssistantCommand.parse(input)!
            let matches = GGSettingsAssistantModel.rank(command.subject, in: catalog)
            XCTAssertEqual(matches.first?.id, target, input)
            XCTAssertTrue(GGSettingsAssistantModel.isConfident(matches), input)
        }
    }

    func testValues() {
        XCTAssertEqual(GGSettingsAssistantCommand.number("35%"), 35)
        XCTAssertEqual(GGSettingsAssistantCommand.number("2,5"), 2.5)
        XCTAssertEqual(GGSettingsAssistantCommand.number("75 відсотків"), 75)
        XCTAssertEqual(GGSettingsAssistantCommand.number("сімдесят відсотків"), 70)
        XCTAssertEqual(GGSettingsAssistantCommand.number("дев’яносто п’ять відсотків"), 95)
        XCTAssertNil(GGSettingsAssistantCommand.number("nan"))
        XCTAssertNil(GGSettingsAssistantCommand.number("35% і 50%"))
    }

    func testVisibilityCommandsApplyTheInverseOfHideSwitches() {
        let ukrainian = GGSettingsAssistantCommand.parse("Вимкни превʼю чатів")?.invertedToggle()
        XCTAssertEqual(ukrainian?.rowId, "interface.chatList.hidePreview")
        XCTAssertEqual(ukrainian?.value, true)
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Turn chat previews on")?.invertedToggle()?.value, false)
        let russian = GGSettingsAssistantCommand.parse("Отключи папку «Все чаты»")?.invertedToggle()
        XCTAssertEqual(russian?.rowId, "interface.folders.hideAllChats")
        XCTAssertEqual(russian?.value, true)
        XCTAssertNil(GGSettingsAssistantCommand.parse("Вимкни антипідглядання")?.invertedToggle())
    }

    func testAliasesAndWordEndings() {
        let candidates: [GGSettingsAssistantModel.Candidate] = [
            .init(id: "storm", labels: ["Інтенсивність шторму", "блискавки", "сила блискавок"]),
            .init(id: "city", labels: ["Силует міста", "місто під блискавками"]),
            .init(id: "voice", labels: ["Розряд при надсиланні голосового", "ефект голосових"]),
            .init(id: "reaction", labels: ["Іскри при реакції"]),
            .init(id: "theme", labels: ["Оформлення FlashGram", "тема"])
        ]
        XCTAssertEqual(GGSettingsAssistantModel.rank("блискавки", in: candidates).first?.id, "storm")
        let voice = GGSettingsAssistantModel.rank("ефекти голосових", in: candidates)
        XCTAssertEqual(voice.first?.id, "voice")
        XCTAssertTrue(GGSettingsAssistantModel.isConfident(voice))
        XCTAssertEqual(GGSettingsAssistantModel.rank("тему", in: candidates).first?.id, "theme")
        XCTAssertTrue(GGSettingsAssistantModel.rank("погода в празі", in: candidates).isEmpty)
    }

    func testAmbiguousNamesRequireSelection() {
        let candidates: [GGSettingsAssistantModel.Candidate] = [
            .init(id: "chat", labels: ["Ефекти повідомлень"]),
            .init(id: "call", labels: ["Ефекти дзвінків"])
        ]
        let matches = GGSettingsAssistantModel.rank("ефекти", in: candidates)
        XCTAssertEqual(matches.count, 2)
        XCTAssertFalse(GGSettingsAssistantModel.isConfident(matches))
    }

    func testSingleWordEditsRequireAnExplicitAlias() {
        let candidates: [GGSettingsAssistantModel.Candidate] = [
            .init(id: "telephone", labels: ["Телефон", "Ефект телефону"]),
            .init(id: "splash", labels: ["Лого при запуску", "заставка"])
        ]
        for (input, expected) in [
            ("выключи телефон", false),
            ("вимкни ефект телефону", true),
            ("вимкни заставку", false),
            ("вимкни заставка", true),
            ("відкрий телефон", true)
        ] {
            let command = GGSettingsAssistantCommand.parse(input)!
            let matches = GGSettingsAssistantModel.rank(command.subject, in: candidates)
            let aliases = matches.first?.id == "splash" ? ["заставка"] : []
            XCTAssertEqual(GGSettingsAssistantModel.canApply(command, matches: matches, aliases: aliases), expected, input)
        }
    }

    func testHistoryExpiresOnDiskAndIsIsolatedByAccount() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = GGSettingsAssistantHistory(directory: directory)
        let start = Date()
        let recent = GGSettingsAssistantMessage("Turn on a setting", isUser: true, date: start.addingTimeInterval(1))
        let alternate = GGSettingsAssistantMessage("Other account", date: start.addingTimeInterval(60))
        history.append(GGSettingsAssistantMessage("Expires first", date: start), for: 1, now: start)
        history.append(recent, for: 1, now: start.addingTimeInterval(1))
        history.append(alternate, for: 2, now: start.addingTimeInterval(60))

        let reopened = GGSettingsAssistantHistory(directory: directory)
        let boundary = start.addingTimeInterval(GGSettingsAssistantHistory.retention)
        XCTAssertEqual(reopened.messages(for: 1, now: boundary), [recent])
        let data = try Data(contentsOf: directory.appendingPathComponent("1.json"))
        XCTAssertEqual(try JSONDecoder().decode([GGSettingsAssistantMessage].self, from: data), [recent])
        XCTAssertEqual(reopened.messages(for: 1, now: boundary.addingTimeInterval(1)), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("1.json").path))
        XCTAssertEqual(reopened.messages(for: 2, now: boundary), [alternate])
    }

    func testFollowUpCarriesAValueButDoesNotNameASetting() {
        XCTAssertEqual(GGSettingsAssistantCommand.followUp("на 40%"), .set("40%"))
        XCTAssertEqual(GGSettingsAssistantCommand.followUp("to Reverse Flash"), .set("reverse flash"))
        XCTAssertEqual(GGSettingsAssistantCommand.followUp("12,5"), .set("12,5"))
        XCTAssertEqual(GGSettingsAssistantCommand.followUp("тепер вимкни його"), .toggle(false))
        XCTAssertEqual(GGSettingsAssistantCommand.followUp("ще тихіше"), .step(-1))
        XCTAssertNil(GGSettingsAssistantCommand.followUp("чи вимкнено?"))
        XCTAssertNil(GGSettingsAssistantCommand.followUp("tell me more"))
    }

    func testClarificationDoesNotAcceptANegatedOrApproximateLabel() {
        XCTAssertTrue(GGSettingsAssistantCommand.selectsClarification("Режим привида.", labelled: "Режим привида"))
        XCTAssertFalse(GGSettingsAssistantCommand.selectsClarification("не режим привида", labelled: "Режим привида"))
        XCTAssertFalse(GGSettingsAssistantCommand.selectsClarification("Режим привида?", labelled: "Режим привида"))
        XCTAssertFalse(GGSettingsAssistantCommand.selectsClarification("режим", labelled: "Режим привида"))
    }

    func testTrainedClassifierRecognizesConversationalEditsInAllThreeLanguages() {
        let cases: [(String, String, GGSettingsAssistantCommand.Operation)] = [
            ("погаси іскри реакцій", "іскри реакцій", .toggle(false)),
            ("выруби эффект голосовых", "эффект голосовых", .toggle(false)),
            ("dial down storm lightning", "storm lightning", .step(-1))
        ]
        for (input, subject, operation) in cases {
            XCTAssertEqual(GGSettingsAssistantIntentModel.inferEdit(input), .init(subject: subject, operation: operation))
        }
        XCTAssertEqual(GGSettingsAssistantIntentModel.classify("здраствуйте").intent, .greeting)
        XCTAssertEqual(GGSettingsAssistantIntentModel.classify("what can you do?").intent, .help)
        XCTAssertNil(GGSettingsAssistantIntentModel.inferEdit("не вимикай вібрацію"))
        XCTAssertNil(GGSettingsAssistantIntentModel.inferEdit("coffee shop"))
    }

    func testAnimationCommandsDistinguishStormAndInvertedEffects() {
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Вимкни блискавки на задньому фоні")?.stormToggle(), false)
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Turn the background lightning on")?.stormToggle(), true)
        XCTAssertNil(GGSettingsAssistantCommand.parse("Вимкни блискавку при відправці голосового")?.stormToggle())
        let deletion = GGSettingsAssistantCommand.parse("Отключи эффект удаления сообщений")?.invertedToggle()
        XCTAssertEqual(deletion?.rowId, "chats.noDeleteEffect")
        XCTAssertEqual(deletion?.value, true)
        let stories = GGSettingsAssistantCommand.parse("Turn story rings on")?.invertedToggle()
        XCTAssertEqual(stories?.rowId, "interface.chatList.hideStoryRings")
        XCTAssertEqual(stories?.value, false)
    }
}
