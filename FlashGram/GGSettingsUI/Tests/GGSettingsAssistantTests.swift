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
            ("вимкни заставку", true),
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

    func testAmountsExtremesAndResets() {
        let examples: [(String, String, GGSettingsAssistantCommand.Operation)] = [
            ("збільш блискавки на 20%", "блискавки", .shift(20)),
            ("зменши інтенсивність блискавок на 15", "інтенсивність блискавок", .shift(-15)),
            ("постав блискавки на максимум", "блискавки", .set("максимум")),
            ("блискавки на максимум", "блискавки", .set("максимум")),
            ("зменши блискавки на половину", "блискавки", .set("половину")), ("зменши блискавки до 40", "блискавки", .set("40")), ("підніми прозорість чатів на десять відсотків", "прозорість чатів", .shift(10)),
            ("скинь блискавки", "блискавки", .reset),
            ("скинь прозорість чатів до стандартних", "прозорість чатів", .reset),
            ("reset storm lightning", "storm lightning", .reset),
            ("Привіт, вимкни сніг", "сніг", .toggle(false)),
            ("ок, а ще вимкни сніг", "сніг", .toggle(false))
        ]
        for (input, subject, operation) in examples {
            XCTAssertEqual(GGSettingsAssistantCommand.parse(input), .init(subject: subject, operation: operation), input)
        }
        XCTAssertEqual(GGSettingsAssistantCommand.extreme("максимум"), 1)
        XCTAssertEqual(GGSettingsAssistantCommand.extreme("Мінімум"), 0)
        XCTAssertEqual(GGSettingsAssistantCommand.extreme("half"), 0.5)
        XCTAssertNil(GGSettingsAssistantCommand.extreme("spotify"))
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Чому блискавки на максимум?")?.operation, .find)
    }

    func testSeveralThingsInOneMessage() {
        let off = GGSettingsAssistantCommand.Operation.toggle(false), on = GGSettingsAssistantCommand.Operation.toggle(true)
        XCTAssertEqual(GGSettingsAssistantPlan.make("вимкни сніг, блискавки і місто на фоні"), .steps([
            .edit(.init(subject: "сніг", operation: off)), .edit(.init(subject: "блискавки", operation: off)), .edit(.init(subject: "місто на фоні", operation: off))
        ], isGuess: true))
        XCTAssertEqual(GGSettingsAssistantPlan.make("вимкни сніг і увімкни вібрацію"), .steps([
            .edit(.init(subject: "сніг", operation: off)), .edit(.init(subject: "вібрацію", operation: on))
        ], isGuess: false))
        XCTAssertEqual(GGSettingsAssistantPlan.make("вимкни сніг, увімкни музику і відкрий формулу 1"), .steps([
            .edit(.init(subject: "сніг", operation: off)), .talk(.music(.play)), .talk(.open(.formula1))
        ], isGuess: false))
        XCTAssertEqual(GGSettingsAssistantPlan.make("дякую, а тепер увімкни сніг"), .steps([.edit(.init(subject: "сніг", operation: on))], isGuess: false))
        XCTAssertEqual(GGSettingsAssistantPlan.make("вимкни сніг і скажи коли гонка"), .steps([.edit(.init(subject: "сніг", operation: off)), .talk(.ask(.nextRace))], isGuess: false))
        XCTAssertEqual(GGSettingsAssistantPlan.make("коли гонка і кваліфікація?"), .talk(.ask(.nextRace)))
        XCTAssertEqual(GGSettingsAssistantPlan.make("выключи снег и молнии"), .steps([
            .edit(.init(subject: "снег", operation: off)), .edit(.init(subject: "молнии", operation: off))
        ], isGuess: true))
        XCTAssertEqual(GGSettingsAssistantPlan.make("напиши Олені що куплю хліб і молоко"), .talk(.chat(name: "Олені", draft: "куплю хліб і молоко")))
        for input in ["не вимикай сніг і блискавки", "сніг і блискавки", "постав блискавки на 50% і прозорість", "чому вимкнено сніг і блискавки?", "вимкни сніг", "Привіт, вимкни сніг"] {
            XCTAssertEqual(GGSettingsAssistantPlan.make(input), .setting, input)
        }
    }

    func testNamesInAnyCase() {
        for (name, title) in [("Олегом", "Олег Коваль"), ("Олені", "Олена"), ("мамою", "Мама ❤️"), ("Іваном", "Іван Петренко"), ("Аню", "Аня"), ("Марією", "Марія"), ("John", "John Smith"), ("Ол", "Олег"), ("Тарасом Шевченком", "Тарас Шевченко")] {
            XCTAssertTrue(GGSettingsAssistantNames.similarity(name, to: title) > 0.6, "\(name) → \(title)")
        }
        for (name, title) in [("Аню", "Андрій"), ("Саша", "Олександр"), ("Олегом", "Ольга"), ("Іваном", "Ігор"), ("Тарасом Шевченком", "Тарас Коваль")] {
            XCTAssertEqual(GGSettingsAssistantNames.similarity(name, to: title), 0, "\(name) → \(title)")
        }
        XCTAssertTrue(GGSettingsAssistantNames.similarity("Олег", to: "Олег") > GGSettingsAssistantNames.similarity("Олег", to: "Олегович"))
        XCTAssertEqual(GGSettingsAssistantNames.queries("Олегом"), ["олегом", "олего", "олег", "оле"])
        XCTAssertEqual(GGSettingsAssistantNames.queries("Аню"), ["аню", "ан"])
    }

    func testSlipsOfTheFinger() {
        XCTAssertEqual(GGSettingsAssistantSpelling.distance("блискавки", "блисквки", limit: 2), 1)
        XCTAssertEqual(GGSettingsAssistantSpelling.distance("вимкни", "вимнки", limit: 2), 1)
        XCTAssertEqual(GGSettingsAssistantSpelling.distance("сніг", "блискавки", limit: 2), 3)
        XCTAssertEqual(GGSettingsAssistantSpelling.distance("", "ab", limit: 2), 2)
        XCTAssertEqual(GGSettingsAssistantCommand.mended("вимкнии сніг"), "вимкни сніг")
        XCTAssertEqual(GGSettingsAssistantCommand.mended("збілш блискавки"), "збільш блискавки")
        XCTAssertEqual(GGSettingsAssistantCommand.parse(GGSettingsAssistantCommand.mended("dbvryb cysu"))?.operation, .toggle(false))
        // On and off are one letter apart here: it is not for the assistant to choose.
        XCTAssertEqual(GGSettingsAssistantCommand.mended("вімкни сніг"), "вімкни сніг")
        XCTAssertEqual(GGSettingsAssistantCommand.mended("turn off snow"), "turn off snow")
        XCTAssertEqual(GGSettingsAssistantCommand.mended("тема"), "тема")

        let candidates: [GGSettingsAssistantModel.Candidate] = [
            .init(id: "storm", labels: ["Інтенсивність блискавок", "яскравість блискавок"]),
            .init(id: "city", labels: ["Силует міста"])
        ]
        let matches = GGSettingsAssistantModel.rank("інтесивність блисквок", in: candidates)
        XCTAssertEqual(matches.first?.id, "storm")
        XCTAssertTrue(GGSettingsAssistantModel.isConfident(matches))
    }

    func testTalkBesidesSettings() {
        let examples: [(String, GGSettingsAssistantTalk?)] = [
            ("Привіт!", .greeting), ("Hello", .greeting), ("Дякую", .thanks), ("супер, дякую", .thanks),
            ("поверни як було", .undo), ("Скасуй", .undo), ("undo that", .undo), ("що ти вмієш?", .help), ("допоможи", .help),
            ("увімкни музику", .music(.play)), ("включи музыку", .music(.play)), ("play music", .music(.play)), ("постав мою музику", .music(.play)),
            ("вимкни музику", .music(.pause)), ("постав на паузу", .music(.pause)), ("пауза", .music(.pause)), ("pause", .music(.pause)),
            ("наступна пісня", .music(.next)), ("перемкни трек", nil), ("пропусти цю пісню", .music(.next)), ("next song", .music(.next)), ("поверни попередню пісню", .music(.previous)),
            ("увімкни музику вперемішку", .music(.shuffle)), ("увімкни щось", .music(.shuffle)),
            ("увімкни пісню Shape of You", .music(.named("shape of you"))), ("постав плейлист «Дорога»", .music(.named("дорога"))),
            ("відкрий чат з Олегом", .chat(name: "Олегом", draft: nil)), ("будь ласка, відкрий чат з Мама", .chat(name: "Мама", draft: nil)), ("open chat with John Smith", .chat(name: "John Smith", draft: nil)),
            ("напиши Олені що я запізнюсь", .chat(name: "Олені", draft: "я запізнюсь")), ("Напиши мамі: Буду о 8", .chat(name: "мамі", draft: "Буду о 8")),
            ("напиши до Олега", .chat(name: "Олега", draft: nil)), ("напиши Олені Коваль привіт", .chat(name: "Олені Коваль", draft: "привіт")), ("напиши код", nil),
            ("коли наступна гонка?", .ask(.nextRace)), ("коли гран-прі?", .ask(.nextRace)), ("when is the next race", .ask(.nextRace)),
            ("хто лідирує у формулі 1?", .ask(.championship)), ("хто чемпіон ф1", .ask(.championship)),
            ("відкрий формулу 1", .open(.formula1)), ("формула 1", .open(.formula1)), ("покажи розклад гонок", .open(.season)), ("відкрий траси", .open(.circuits)),
            ("покажи таблицю", .open(.standings)), ("відкрий стартові вогні", .open(.startLights)), ("відкрий контакти", .open(.contacts)), ("контакти", .open(.contacts)), ("відкрий збережені", .open(.savedMessages)),
            ("відкрий музику", .open(.music)), ("відкрий налаштування telegram", .open(.telegramSettings)), ("відкрий сповіщення", .open(.notifications)),
            ("відкрий контатки", .open(.contacts)), ("покажи енергозбережння", .open(.powerSaving)),
            // These belong to the menu.
            ("вимкни сніг", nil), ("музика", nil), ("папки", nil), ("сповіщення", nil), ("постав блискавки на 60%", nil), ("зроби плейлисти списком", nil), ("постав плейлисти сіткою", nil),
            ("увімкни музику в машині", nil), ("покажи сніг", nil), ("вимкни тему", nil), ("де знайти антивидалення", nil), ("напиши", nil), ("далі", nil)
        ]
        for (input, expected) in examples {
            XCTAssertEqual(GGSettingsAssistantTalk.parse(input), expected, input)
        }
        for place in GGSettingsAssistantTalk.Place.allCases where place != .music && place != .settings {
            XCTAssertNotNil(place.link.flatMap(URL.init(string:)), place.rawValue)
        }
    }

    func testStateQuestions() {
        for (input, subject) in [
            ("Чи увімкнений сніг?", "сніг"), ("чи увімкнено в мене режим привида?", "режим привида"), ("режим привида увімкнено?", "режим привида"), ("шо там з блискавками?", "блискавками"),
            ("яка зараз прозорість чатів?", "прозорість чатів"), ("Включён ли режим призрака?", "режим призрака"), ("Is ghost mode on?", "ghost mode"), ("هل وضع الشبح مفعّل؟", "وضع الشبح")
        ] {
            XCTAssertEqual(GGSettingsAssistantCommand.stateSubject(input), subject, input)
        }
        for input in ["Де увімкнути сніг?", "зроби щоб сніг був увімкнений", "вимкни сніг", "як увімкнути сніг?", "блискавки"] {
            XCTAssertNil(GGSettingsAssistantCommand.stateSubject(input), input)
        }
        XCTAssertTrue(GGSettingsAssistantCommand.isRefusal("не вимикай сніг"))
        for input in ["не показуй сніг", "не працює сніг", "вимкни сніг"] { XCTAssertFalse(GGSettingsAssistantCommand.isRefusal(input), input) }
    }

    func testMoreWaysToSayIt() {
        for input in ["верни все як було", "поверни все", "скасуй останні зміни", "зроби все як було", "отмени последние изменения", "верни всё обратно"] {
            XCTAssertEqual(GGSettingsAssistantTalk.parse(input), .undo, input)
        }
        for input in ["поверни сніг", "зроби", "поверни музику"] { XCTAssertTrue(GGSettingsAssistantTalk.parse(input) != .undo, input) }
        XCTAssertEqual(GGSettingsAssistantCommand.parse("зроби анімацію набору швидше"), .init(subject: "швидкість анімацію набору", operation: .step(1)))
        XCTAssertEqual(GGSettingsAssistantCommand.parse("make typing animation slower")?.operation, .step(-1))
        XCTAssertEqual(GGSettingsAssistantCommand.parse("постав тему класика"), .init(subject: "FlashGram style", operation: .set("off")))
        XCTAssertEqual(GGSettingsAssistantCommand.parse("البرق إلى الحد الأقصى"), .init(subject: "البرق", operation: .set("الحد الأقصى")))
        XCTAssertEqual(GGSettingsAssistantCommand.extreme("الحد الأقصى"), 1)
        XCTAssertEqual(GGSettingsAssistantTalk.parse("الأغنية التالية"), .music(.next))
        XCTAssertEqual(GGSettingsAssistantTalk.parse("متى السباق القادم؟"), .ask(.nextRace))
        XCTAssertEqual(GGSettingsAssistantTalk.parse("من يتصدر الفورمولا 1؟"), .ask(.championship))
        XCTAssertEqual(GGSettingsAssistantCommand.parse("Чи увімкнений сніг?")?.subject, "сніг")
    }

    func testTheLastRequestIsWhatIsTakenBack() throws {
        func change(_ id: String) -> GGSettingsAssistantMessage.Change { return .init(rowId: id, before: .flag(true), after: .flag(false)) }
        var messages = [
            GGSettingsAssistantMessage("a", isUser: true), GGSettingsAssistantMessage("one", change: change("one")),
            GGSettingsAssistantMessage("b", isUser: true), GGSettingsAssistantMessage("two", change: change("two")), GGSettingsAssistantMessage("three", change: change("three"))
        ]
        var latest = GGSettingsAssistantMessage.latestChanges(in: messages)
        XCTAssertEqual(latest.map(\.text), ["three", "two"])
        messages += [GGSettingsAssistantMessage("undo", isUser: true), GGSettingsAssistantMessage("back", undone: latest.map(\.id))]
        latest = GGSettingsAssistantMessage.latestChanges(in: messages)
        XCTAssertEqual(latest.map(\.text), ["one"])
        // A transcript written by an older version has none of the new fields.
        let old = Data(#"[{"id":"6F0C1A3E-0B6B-4C55-9F5C-0B0C5B0C5B0C","date":0,"isUser":false,"text":"x"}]"#.utf8)
        XCTAssertNil(try JSONDecoder().decode([GGSettingsAssistantMessage].self, from: old).first?.change)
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

    // MARK: Free speech

    func testAnswersInTheLanguageOfTheMessage() {
        let messages: [(String, String, String)] = [
            ("забери з нижньої панелі дзвінки і контакти", "en", "uk"), ("убери снизу звонки", "en", "ru"), ("turn off snow", "uk", "en"),
            ("Привіт", "en", "uk"), ("контакты", "uk", "ru"), ("увімкни Shape of You", "en", "uk"), ("включи музыку", "uk", "ru"), ("أخف جهات الاتصال", "en", "ar"),
            // Nothing in them tells a language: the conversation goes on in its own.
            ("vpn", "uk", "uk"), ("50%", "ru", "ru"), ("👍", "uk", "uk")
        ]
        for (text, previous, expected) in messages {
            XCTAssertEqual(GGSettingsAssistantLanguage.detect(text, previous: previous), expected, text)
        }
        XCTAssertEqual(GGSettingsAssistantLanguage.detect("темна тема", previous: "en", preferred: ["en", "uk"]), "uk")
    }

    func testTabsOfTheBar() {
        typealias Tabs = GGSettingsAssistantTabs
        let requests: [(String, Tabs.Request?)] = [
            ("забери з нижньої панелі дзвінки і контакти", .init(hidden: [.calls, .contacts])),
            ("забери з нижньої панелі, типу, дзвінки і контакти. Такі, знаєш, там є кнопки", .init(hidden: [.calls, .contacts])),
            ("контакти внизу мені не потрібні", .init(hidden: [.contacts])),
            ("дзвінки забери, а музику поверни на панель", .init(shown: [.music], hidden: [.calls])),
            ("залиш внизу тільки чати і налаштування", .init(hidden: [.contacts, .calls, .music])),
            ("прибери все крім чатів з нижньої панелі", .init(hidden: [.contacts, .calls, .music])),
            ("поверни контакти на нижню панель", .init(shown: [.contacts])),
            ("убери снизу звонки и контакты", .init(hidden: [.calls, .contacts])),
            ("remove calls and contacts from the bottom bar", .init(hidden: [.calls, .contacts])),
            ("забери чати з панелі", .init(fixed: [.chats])),
            // Other things with the same words.
            ("покажи контакти", nil), ("вимкни музику", nil), ("прибери папку усі чати", nil), ("прибери підписи на нижній панелі", nil),
            ("як забрати контакти з панелі?", nil), ("сховай нижню панель", nil)
        ]
        for (text, expected) in requests { XCTAssertEqual(Tabs.parse(text), expected, text) }
        XCTAssertEqual(Tabs.parse("і музику теж", previous: false), .init(hidden: [.music]))
        XCTAssertEqual(Tabs.parse("поверни контакти", isHidden: { $0 == .contacts }), .init(shown: [.contacts]))
        XCTAssertNil(Tabs.parse("поверни контакти"))
        XCTAssertEqual(Tabs.asked("як забрати контакти з панелі?"), .contacts)
    }

    func testMixedRequestsAreAllDone() {
        XCTAssertEqual(GGSettingsAssistantPlan.make("прибери сніг і поверни контакти на нижню панель"), .steps([
            .edit(.init(subject: "сніг", operation: .toggle(false))), .tabs(.init(shown: [.contacts]))
        ], isGuess: false))
    }

    func testReaderFindsTheSettingThatIsMeant() {
        typealias Reader = GGSettingsAssistantReader
        func setting(_ id: String, _ kind: Reader.Setting.Kind, _ names: [String]) -> Reader.Setting {
            return .init(id: id, kind: kind, names: names + (GGSettingsAssistantKnowledge.nicknames[id] ?? []), hides: GGSettingsAssistantKnowledge.hiddenThings[id] ?? [], details: [])
        }
        let settings = [
            setting("appearance.snow.enabled", .flag, ["Снігопад", "Снегопад", "Snowfall", "сніг", "снег", "snow"]),
            setting("appearance.stickers.size", .number, ["Розмір стікерів", "Размер стикеров", "Sticker size"]),
            setting("appearance.stickers.hideTime", .flag, ["Без часу на стікерах", "Без времени на стикерах", "No time on stickers"]),
            setting("interface.chatList.hideStories", .flag, ["Сховати історії над списком", "Скрыть истории над списком", "Hide stories above the list"]),
            setting("interface.tabBar.hideTitles", .flag, ["Без підписів", "Без подписей", "No labels"]),
            setting("ghostMode.hideOnline", .flag, ["Не надсилати «у мережі»", "Не отправлять «в сети»", "Don't send “online”"]),
            setting("antiDelete.enabled", .flag, ["Зберігати видалені повідомлення", "Сохранять удалённые сообщения", "Keep deleted messages"])
        ]
        let requests: [(String, String, GGSettingsAssistantCommand.Operation)] = [
            ("сніг більше не треба", "appearance.snow.enabled", .toggle(false)), ("мені той сніг уже набрид", "appearance.snow.enabled", .toggle(false)),
            ("хочу щоб падав сніг", "appearance.snow.enabled", .toggle(true)), ("get rid of the snow", "appearance.snow.enabled", .toggle(false)),
            // These hide what is named, so the request is turned around.
            ("прибери історії над чатами", "interface.chatList.hideStories", .toggle(true)), ("поверни історії зверху", "interface.chatList.hideStories", .toggle(false)),
            ("забери підписи під кнопками", "interface.tabBar.hideTitles", .toggle(true)), ("покажи підписи на нижній панелі", "interface.tabBar.hideTitles", .toggle(false)),
            ("сховай що я онлайн", "ghostMode.hideOnline", .toggle(true)), ("нехай усі бачать що я онлайн", "ghostMode.hideOnline", .toggle(false)),
            ("забери час на стікерах", "appearance.stickers.hideTime", .toggle(true)), ("збільш стікери", "appearance.stickers.size", .step(1)),
            // "Видалені" is not a request to delete.
            ("хочу бачити видалені повідомлення", "antiDelete.enabled", .toggle(true))
        ]
        for (text, id, operation) in requests {
            let reading = Reader.read(text, settings: settings)
            XCTAssertEqual(reading?.matches.first?.id, id, text)
            XCTAssertEqual(reading?.matches.first?.operation, operation, text)
            XCTAssertEqual(reading?.isSure, true, text)
        }
        for text in ["яка сьогодні погода", "розкажи анекдот", "напиши вірш"] { XCTAssertNil(Reader.read(text, settings: settings), text) }
    }

    func testHandbookIsComplete() {
        XCTAssertGreaterThan(GGSettingsAssistantKnowledge.nicknames.count + GGSettingsAssistantKnowledge.hiddenThings.count, 250)
        for (id, phrases) in GGSettingsAssistantKnowledge.nicknames.merging(GGSettingsAssistantKnowledge.hiddenThings, uniquingKeysWith: +) {
            XCTAssertFalse(phrases.isEmpty, id)
            XCTAssertFalse(phrases.contains(where: { $0.contains(" | ") }), id)
        }
        let places = GGSettingsAssistantKnowledge.telegram
        XCTAssertGreaterThan(places.count, 90)
        XCTAssertEqual(Set(places.map(\.id)).count, places.count)
        for place in places {
            for language in ["uk", "ru", "en"] { XCTAssertFalse(place.title(in: language).isEmpty, place.id) }
            XCTAssertNotNil(URL(string: place.link), place.id)
        }
    }

    func testReaderOpensTelegramPlacesAndReadsNegation() {
        typealias Reader = GGSettingsAssistantReader
        var settings = GGSettingsAssistantKnowledge.telegram.map { Reader.Setting(id: "tg." + $0.id, kind: .place, names: $0.names, details: []) }
        settings.append(Reader.Setting(id: "voice.keepMusic", kind: .flag, names: ["Не зупиняти музику", "Не останавливать музыку", "Keep music playing"], hides: [], details: []))
        let catalogue = Reader.Catalogue(settings)
        for (text, id) in [("постав темну тему", "tg.appearance/night-mode"), ("як змінити номер телефону?", "tg.edit/change-number"), ("телефон швидко сідає через телеграм", "tg.power-saving"),
                           ("хтось сидить у моєму акаунті", "tg.devices"), ("букви занадто дрібні нічого не бачу", "tg.appearance/text-size")] {
            let reading = Reader.read(text, in: catalogue)
            XCTAssertEqual(reading?.matches.first?.id, id, text)
            XCTAssertEqual(reading?.matches.first?.operation, .find, text)
        }
        XCTAssertEqual(Reader.read("не зупиняй музику", in: catalogue)?.matches.first, Reader.read("не зупиняй музику", in: catalogue)?.matches.first(where: { $0.id == "voice.keepMusic" }))
        XCTAssertNotEqual(Reader.read("не зупиняй музику", in: catalogue)?.matches.first?.operation, .toggle(false))
        XCTAssertNil(Reader.read("хто президент", in: catalogue))
    }
}
