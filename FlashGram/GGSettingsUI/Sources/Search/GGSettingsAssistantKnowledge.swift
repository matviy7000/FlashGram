import Foundation

/// What «FlashGram AI» knows about every function: how people call it in their own words. The names of the menu are added to
/// this when it reads a request. A line is `id = words; words` for what is turned on and off, and `id - words; words` for what
/// a setting hides or stops: "забери час на стікерах" turns such a setting on.
///
/// A new row of the menu gets its line here; without one only its title is known.
enum GGSettingsAssistantKnowledge {
    static let nicknames: [String: [String]] = parse(flashGram, "=")
    static let hiddenThings: [String: [String]] = parse(flashGram, "-")

    private static func parse(_ text: String, _ mark: Character) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for line in text.split(separator: "\n") {
            guard let space = line.firstIndex(of: " "), let sign = line[space...].dropFirst().first, sign == mark else { continue }
            let phrases = line[space...].dropFirst(3).split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            result[String(line[..<space]), default: []] += phrases
        }
        return result
    }

    /// A place of Telegram's own settings. The assistant does not change them itself: it opens the very screen.
    struct TelegramPlace {
        let id: String
        let titles: [String: String]
        let names: [String]

        var link: String { return "tg://settings/" + self.id }

        func title(in language: String) -> String { return self.titles[language] ?? self.titles["en"] ?? self.id }
    }

    static let telegram: [TelegramPlace] = telegramPlaces.split(separator: "\n").compactMap { line in
        let parts = line.components(separatedBy: " | ")
        guard parts.count == 5 else { return nil }
        let names = parts[4].split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return TelegramPlace(id: parts[0], titles: ["uk": parts[1], "ru": parts[2], "en": parts[3]], names: Array(parts[1 ... 3]) + names)
    }

    // MARK: - FlashGram

    private static let flashGram = """
    appearance.snow.enabled = сніг; снігопад; сніжинки; сніг на екрані; снежинки; снегопад; snowflakes; snowfall
    appearance.snow.style = що падає; вид сніжинок; серця замість снігу; що сиплеться зверху; вид снега; what falls
    appearance.snow.intensity = кількість снігу; густота снігу; густий сніг; количество снега; amount of snow
    appearance.snow.hideInChats - сніг у чатах; снег в чатах; snow in chats
    appearance.theme.flashVariant = тема флеша; кольорова тема; зворотний флеш; reverse flash; червона тема; жовта тема; тема флэша; flash theme
    appearance.theme.flashDesign = дизайн флеша; фон з блискавками; дизайн флэша; flash design
    appearance.theme.flashAnimations = анімації флеша; всі анімації; рух на фоні; анимации флэша; flash animations
    appearance.theme.livingStorm = жива буря; хмари рухаються; рухомі хмари; рух хмар; живая буря; движение облаков; living storm; moving clouds
    appearance.theme.stormCity = місто; силует міста; будинки на фоні; хмарочоси; город на фоне; небоскребы; city; skyline; buildings
    appearance.theme.splash = заставка; спалах при запуску; логотип при запуску; заставка при запуске; splash; launch animation
    appearance.theme.stormIntensity = блискавки; яскравість блискавок; сила грози; молнии; яркость молний; lightning
    appearance.theme.chatListTransparency = прозорість списку чатів; прозорий список; прозрачность списка чатов; chat list transparency
    appearance.theme.amoled = чорна тема; чорний фон; справжній чорний; амолед; черная тема; черный фон; black theme; true black
    appearance.theme.amoledKeyboard = чорна клавіатура; темна клавіатура; черная клавиатура; темная клавиатура; black keyboard; dark keyboard
    appearance.theme.hideSeparators - розділювачі; лінії між чатами; лінії в списку чатів; разделители; линии между чатами; separators; lines between chats
    appearance.theme.nameSaturation = яскравість імен; колір імен; насиченість імен; яркость имен; name colors
    appearance.bubbles.incomingRadius = кути вхідних бульбашок; заокруглення вхідних повідомлень; углы входящих сообщений; incoming bubble corners
    appearance.bubbles.outgoingRadius = кути моїх бульбашок; заокруглення вихідних повідомлень; углы исходящих сообщений; outgoing bubble corners
    appearance.bubbles.padding = відступ у бульбашках; відступ тексту в повідомленнях; отступ в сообщениях; bubble padding
    appearance.bubbles.width = ширина повідомлень; ширина бульбашок; ширші повідомлення; ширина сообщений; message width; bubble width
    appearance.bubbles.backgroundOpacity = прозорість повідомлень; прозорість бульбашок; прозорі повідомлення; прозрачность сообщений; bubble transparency
    appearance.bubbles.outlineOpacity = обводка повідомлень; рамка бульбашок; контур повідомлень; обводка сообщений; bubble outline
    appearance.bubbles.hideTails - хвостики бульбашок; хвостики повідомлень; хвостики; хвостики сообщений; bubble tails
    appearance.checkmarks.unreadSameAsRead = однаковий колір галочок; одинаковый цвет галочек; same color of checkmarks
    appearance.checkmarks.inChatList = кольорові галочки у списку чатів; цвет галочек в списке чатов; colored checkmarks in the chat list
    appearance.checkmarks.readColor = колір галочок; колір прочитаних галочок; цвет галочек; checkmark color
    appearance.checkmarks.unreadColor = колір непрочитаних галочок; колір доставлених галочок; цвет непрочитанных галочек; delivered checkmark color
    appearance.stickers.size = розмір стікерів; великі стікери; маленькі стікери; размер стикеров; большие стикеры; sticker size; big stickers; великі наліпки; гігантські стікери; гігантські наліпки; розмір наліпок; огромные стикеры; huge stickers
    appearance.stickers.hideTime - час на стікерах; время на стикерах; time on stickers
    appearance.messages.hideTime - час повідомлень; час біля повідомлень; время сообщений; message time
    appearance.messages.hideViewCounts - лічильник переглядів; кількість переглядів; просмотры постов; view count; views
    appearance.messages.hideChannelComments - коментарі в каналах; кнопка коментарів; комментарии в каналах; channel comments
    appearance.messages.hideEdited - позначка змінено; слово змінено; напис редаговано; пометка изменено; edited label
    appearance.messages.hideReactions = приховувати реакції; сховати реакції; скрыть реакции; hide reactions
    appearance.messages.hideFormatting = без форматування; вимкнути жирний текст; без форматирования; no formatting
    appearance.messages.tripleTapDelete = видаляти потрійним натисканням; потрійний тап; удалять тройным нажатием; triple tap
    appearance.messages.secondsInTime = секунди в часі; точний час повідомлень; секунды во времени; seconds in time
    appearance.messages.exactLastSeen = точний час був у мережі; коли людина була онлайн; точное время захода; exact last seen
    appearance.messages.wideChannelPosts = широкі пости; пости на всю ширину; широкие посты; wide posts
    appearance.messages.authorOnline = хто онлайн у групі; кружечок онлайн біля автора; онлайн автора; online dot in groups
    appearance.messages.colorSwatches = зразки кольорів; колір за кодом; образцы цветов; color swatches
    appearance.messages.noSelectionBlur - розмиття при виборі повідомлення; розмиття фону меню; размытие при выборе сообщения; blur behind the message menu
    appearance.chatTopBar.hideAvatar - аватарка в чаті зверху; фото в шапці чату; аватарка в шапке чата; avatar in the chat header
    appearance.chatTopBar.hideBackButton - кнопка назад; стрілка назад; кнопка назад в чате; back button
    appearance.chatTopBar.hidePinned - закріплені повідомлення зверху; закріп у чаті; закрепленные сообщения; pinned messages bar
    appearance.chatTopBar.hideTitle - імʼя в шапці чату; назва чату зверху; имя в шапке чата; chat title
    appearance.edges.style = затемнення країв; розмиття країв; затемнение краев; edge shading
    appearance.edges.intensity = сила затемнення країв; сила затемнения краев; edge intensity
    appearance.edges.size = висота затемнення країв; ширина затемнення; высота затемнения краев; edge height
    appearance.edges.hideInChatList - затемнення країв у списку чатів; затемнение в списке чатов; edges in the chat list
    appearance.chatBackground.enabled = відео на фоні чату; гіфка на фоні чату; живі шпалери; анімований фон чату; видео на фоне чата; гифка на фоне; animated chat background; video wallpaper
    appearance.chatBackground.opacity = прозорість фону чату; яскравість відео на фоні; прозрачность фона чата; chat background opacity
    appearance.profileBackground.enabled = відео на фоні профілю; гіфка в профілі; анімований фон профілю; видео на фоне профиля; animated profile background
    appearance.profileBackground.opacity = прозорість фону профілю; прозрачность фона профиля; profile background opacity
    appearance.profile.showId = айді в профілі; id користувача; номер id; показувати айді; айди в профиле; user id
    appearance.profile.showDataCenter = дата-центр у профілі; dc користувача; датацентр; дата-центр; data center
    appearance.profile.showDates = дати в профілі; коли створено групу; даты в профиле; dates in the profile
    appearance.profile.hideDescription - опис у профілі; біо в профілі; описание в профиле; bio in profiles
    appearance.profile.hideShareButton - кнопка поділитися в профілі; кнопка поделиться в профиле; share button in profiles
    appearance.profile.hideStarRating - рівень зірок; рейтинг зірок; рейтинг звезд; star rating
    appearance.font.add = додати шрифт; свій шрифт; змінити шрифт; інший шрифт; добавить шрифт; поменять шрифт; change font; custom font
    ghostMode.group = режим привида; привид; невидимка; режим невидимки; інкогніто; режим призрака; ghost mode; incognito; invisible mode
    ghostMode.syncReads = прочитане на всіх пристроях; однаково прочитане на телефоні і компʼютері; на компʼютері досі непрочитані; синхронізувати прочитане; прочитанное на всех устройствах; синхронизация прочитанного; sync read messages; same read state on phone and mac
    ghostMode.hideReadReceipts - статус прочитання; галочки прочитання; прочитані повідомлення; що я прочитав; що я прочитала; читати непомітно; статус прочтения; что я прочитал; read receipts
    ghostMode.hideStoryViews - перегляди історій; що я дивився історії; що я дивилась сторіс; просмотры историй; story views
    ghostMode.hideOnline - онлайн; мій онлайн; що я онлайн; що я в мережі; статус у мережі; моя активність; мой онлайн; что я в сети; online status; that i am online
    ghostMode.hideTyping - що я друкую; що я пишу; статус друкує; набір тексту; что я печатаю; статус печатает; that i am typing; typing status
    ghostMode.readOnAction = читати коли відповідаю; позначати прочитаним при відповіді; читать при ответе; read when i reply
    ghostMode.alwaysOnline = завжди онлайн; вічний онлайн; постійно в мережі; всегда онлайн; always online
    ghostMode.confirmCalls = питати перед дзвінком; підтверджувати дзвінки; випадкові дзвінки; спрашивать перед звонком; confirm calls; перепитуй перед дзвінком; перепитуй перш ніж набирати; переспрашивай перед звонком; ask me before calling
    ghostMode.warnBeforeStories = питати перед переглядом історії; попереджати перед історіями; предупреждать перед историями; warn before stories
    ghostMode.hidePhoneInSettings - мій номер; номер телефону; мій номер телефону; номер; мой номер; номер телефона; my phone number; phone number
    ghostMode.hideBlockedMessages - повідомлення заблокованих; заблоковані люди в групах; сообщения заблокированных; messages of blocked users
    ghostMode.readLocally = прочитати все локально; зняти непрочитані; позначити все прочитаним у себе; прочитать все у себя; mark all read locally
    ghostMode.readOnServer = прочитати все на сервері; отправить прочтение; mark all read on the server
    sendDelay.isEnabled = затримка надсилання; затримка відправки; відправляти із затримкою; задержка отправки; send delay
    sendDelay.seconds = скільки секунд затримки; час затримки надсилання; секунды задержки; delay seconds
    interface.chatList.compact = компактний список чатів; менший список чатів; вузькі чати; компактный список; compact chat list
    interface.chatList.previewLines = кількість рядків у списку чатів; рядки повідомлення; количество строк; message lines
    interface.chatList.rowScale = висота чатів у списку; менші чати; більші чати; высота чатов; chat row height; мало чатів на екрані; мало чатів влазить; більше чатів на екрані; мало чатов на экране; fit more chats
    interface.chatList.avatarScale = розмір аватарок; великі аватарки; маленькі аватарки; размер аватарок; avatar size
    interface.chatList.senderAvatars = аватарки в групах; хто написав у групі; аватар отправителя; sender avatars
    interface.chatList.swipeActions = свайпи в списку чатів; що робить свайп; дії свайпу; свайпы в списке чатов; swipe actions
    interface.chatList.hideStories - історії над чатами; історії зверху; історії в чатах; сторіс; історії; кружечки історій зверху; истории сверху; истории над чатами; истории; сторис; stories; stories above the chats
    interface.chatList.hideStoryRings - кільця навколо аватарок; кільця навколо аватарів; кільця історій; обводка аватарок; кольца вокруг аватарок; кольца историй; story rings; rings around avatars
    interface.chatList.disableStoryCameraSwipe - камера історій від свайпу; відкривання камери свайпом; камера по свайпу; story camera swipe
    interface.avatars.storyRingColor = колір кілець історій; цвет колец историй; story ring color
    interface.chatList.hidePreview - текст повідомлень у списку чатів; превʼю повідомлень; превʼю чатів; текст чатів; текст сообщений в списке чатов; превью чатов; chat previews; message previews
    interface.chatList.hidePreview = антипідглядання; захист від підглядання; антиподглядывание; anti peek
    interface.chatList.hideEmojiStatus - емодзі біля імені; емодзі-статуси; преміум значки біля імен; эмодзи возле имени; эмодзи-статусы; emoji statuses
    interface.chatList.hideSearchField - поле пошуку; рядок пошуку; пошук зверху; строка поиска; поле поиска; search field; search bar
    interface.chatList.searchById = пошук за айді; шукати за id; поиск по айди; search by id
    interface.chatList.hideConnectionText - напис зʼєднання; напис оновлення; слово підключення зверху; надпись соединение; connecting text
    interface.chatList.hideProxySponsor - спонсор проксі; реклама проксі; канал спонсора; спонсор прокси; proxy sponsor
    interface.avatars.corners = форма аватарок; квадратні аватарки; круглі аватарки; форма аватарок квадратные; avatar shape; square avatars
    interface.avatars.roundInForums = круглі аватарки у форумах; круглые аватарки в форумах; round forum avatars
    interface.folders.hideAllChats - папка усі чати; вкладка усі чати; папка все чаты; вкладка все чаты; all chats folder; all chats tab
    interface.folders.allChatsTitle = назва папки усі чати; перейменувати усі чати; название папки все чаты; all chats name
    interface.folders.compactTabs = менші папки; компактні папки; компактные папки; compact folders
    interface.folders.atBottom = папки вниз; папки знизу; вкладки папок знизу; папки снизу; папки вниз экрана; folders at the bottom
    interface.folders.atSide = папки збоку; папки ліворуч; стовпчик папок; папки зліва від чатів; папки сбоку; папки слева; столбец папок; folders on the side; folder column
    interface.folders.barHeightOffset = висота папок; висота рядка папок; высота папок; folder bar height
    interface.folders.rememberLast = відкривати останню папку; памʼятати папку; открывать последнюю папку; remember last folder
    interface.tabBar.organizer = порядок вкладок; переставити кнопки; переставити кнопки знизу; переставити вкладки; поміняти кнопки місцями; перейменувати вкладку; порядок кнопок знизу; поменять местами вкладки; reorder tabs; rename tab
    interface.tabBar.hideTitles - підписи на нижній панелі; підписи під кнопками; назви під кнопками; назви вкладок; підписи вкладок; підписи знизу; назви на нижній панелі; подписи на нижней панели; названия вкладок; подписи под кнопками; tab titles; tab labels; labels in the bottom bar
    interface.tabBar.wide = ширша нижня панель; широка нижня панель; ширша панель; панель на всю ширину; широкая нижняя панель; wide tab bar; wider bar; wider bottom bar
    interface.tabBar.hide - нижня панель; нижнє меню; панель знизу; панель вкладок; нижняя панель; нижнее меню; bottom bar; tab bar
    interface.tabBar.heightOffset = висота нижньої панелі; вища нижня панель; нижча нижня панель; высота нижней панели; tab bar height
    interface.tabBar.bottomOffset = підняти нижню панель; відступ нижньої панелі знизу; поднять нижнюю панель; lift the tab bar
    interface.inputBar.editor = редактор поля введення; пересунути кнопки поля вводу; рухати поле введення; редактор поля ввода; move the input bar
    interface.inputBar.characterCounter = скільки символів; кількість символів; лічильник букв; счетчик символов; character count
    interface.inputBar.formattingToolbar = панель форматування; кнопки жирний курсив; панель форматирования; formatting toolbar
    interface.inputBar.autoFormatting = автоматичне форматування; завжди писати жирним; автоформатирование; auto formatting
    interface.inputBar.autoFormattingStyle = стиль автоформату; писати курсивом; моноширинний шрифт повідомлень; стиль автоформата; auto formatting style
    interface.inputBar.emojiTabFirst = спочатку емодзі; відкривати емодзі а не стікери; сначала эмодзи; emoji first
    interface.inputBar.standardEmojiFirst = звичайні емодзі першими; стандартные эмодзи первыми; standard emoji first
    interface.inputBar.calculator = калькулятор; рахувати в чаті; калькулятор в чате; calculator
    interface.typingAnimation.enabled = анімація набору; анімація друку; ефект друкування; букви що вилітають; анимация набора; typing animation
    interface.typingAnimation.preset = ефект анімації набору; вид анімації друку; вид анимации набора; typing effect
    interface.typingAnimation.speed = швидкість анімації набору; скорость анимации набора; typing speed
    interface.typingAnimation.intensity = сила анімації набору; сила анимации набора; typing animation intensity
    interface.typingAnimation.glow = світіння тексту при наборі; свечение при наборе; typing glow
    interface.bindButtons.enabled = кнопки швидкого доступу; плаваючі кнопки; швидкі кнопки; кнопки быстрого доступа; quick buttons
    interface.bindButtons.layout = розташування швидких кнопок; розмір швидких кнопок; расположение быстрых кнопок; quick button layout
    interface.customReactions.enabled = свої реакції; власний набір реакцій; свои реакции; custom reactions
    interface.customReactions.list = вибрати реакції; змінити реакції; які реакції показувати; выбрать реакции; choose reactions
    interface.customReactions.appendStandard = стандартні реакції після своїх; стандартные реакции после своих; add standard reactions
    interface.iconPacks = набори іконок; інші значки; змінити іконки; поміняти іконки; наборы иконок; поменять иконки; icon packs
    interface.islandBadge.enabled = бейдж під островом; малюнок біля камери; значок під вирізом; бейдж под островом; dynamic island badge
    interface.islandBadge.selection = вибрати бейдж; який бейдж; выбрать бейдж; choose badge
    interface.settingsTab.items = пункти налаштувань; сховати пункти в налаштуваннях; переставити налаштування; пункты настроек; settings items
    interface.settingsTab.shortcuts = ярлики в налаштуваннях; додати чат у налаштування; ярлыки в настройках; settings shortcuts
    security.chatLock.enabled = код на чати; замок на чати; закрити чати паролем; пароль на чаты; chat password; lock on chats; сховати переписку; переписку ніхто не має побачити; спрятать переписку; hide a conversation
    security.chatLock.choose = які чати під паролем; вибрати чати для пароля; выбрать чаты для пароля; choose locked chats
    security.chatLock.autolock = автоблокування чатів; автоблокировка чатов; chat autolock
    security.secretFolder.open = секретна папка; прихована папка; сховати чат у секретну папку; секретная папка; secret folder
    security.accountSwitchAuth = face id при зміні акаунта; пароль при перемиканні акаунта; face id при смене аккаунта; face id for accounts
    security.screenshotPrivacy = захист від скріншотів; ховати чат на скріншотах; заборонити скріншоти; защита от скриншотов; screenshot protection
    security.screenshotPrivacyChatList = захист списку чатів від скріншотів; список чатов на скриншотах; hide the chat list on screenshots
    security.passcode.lockOnLaunch = питати пароль при кожному запуску; блокувати при запуску; пароль при каждом запуске; lock on launch
    security.passcode.lockNow = заблокуй; заблокувати зараз; заблокуй програму; заблокировать сейчас; lock now
    security.passcode.moreAutolockOptions = більше часу автоблокування; больше вариантов автоблокировки; more autolock options
    security.accounts.headerButton = кнопка акаунтів; кнопка акаунтів у чатах; перемикач акаунтів зверху; кнопка аккаунтов; accounts button
    security.accounts.copySettings = скопіювати налаштування з іншого акаунта; копировать настройки аккаунта; copy settings from an account
    antiDelete.enabled = антивидалення; видалені повідомлення; бачити видалені повідомлення; удаленные сообщения; антиудаление; deleted messages; anti delete
    antiDelete.keepOwn = мої видалені повідомлення; зберігати те що видалив я; мои удаленные сообщения; my deleted messages
    antiDelete.keepSelfDestructing = зникаючі фото; самознищувані повідомлення; одноразові фото; исчезающие фото; одноразовые фото; self destructing media
    antiDelete.secretChats = видалене в секретних чатах; удаленное в секретных чатах; deleted in secret chats
    antiDelete.keepMedia = фото видалених повідомлень; медіа видалених; фото удаленных сообщений; media of deleted messages
    antiDelete.prefetchVoiceAndVideo = завантажувати голосові заздалегідь; автозавантаження кружечків; загружать голосовые заранее; prefetch voice messages
    antiDelete.transparency = прозорість видалених повідомлень; прозрачность удаленных; deleted message transparency
    antiDelete.editHistory = редаговані повідомлення; історія редагування; що було до зміни; отредактированные сообщения; история правок; edited messages; edit history
    antiDelete.editHistoryInline = старий текст під повідомленням; показувати старі версії; старый текст под сообщением; old versions under the message
    antiDelete.localEdit = змінити чуже повідомлення у себе; локальна зміна; изменить чужое сообщение у себя; edit locally
    antiDelete.autoClear = автоочищення видалених; коли чистити видалені; автоочистка удаленных; auto clear deleted
    bookmarks.enabled = закладки; закладки на повідомлення; bookmarks
    calls.record = запис дзвінків; запис розмов; записувати дзвінки; запись звонков; call recording
    calls.recordOwnVoice = записувати свій голос у дзвінку; мій голос у записі; записывать свой голос; record my voice
    calls.silentMute = тихе вимкнення мікрофона; вимкнути мікрофон непомітно; тихое отключение микрофона; silent mute
    calls.statsOverlay = статистика дзвінка; якість звʼязку в дзвінку; статистика звонка; call stats
    calls.disableRating - оцінка дзвінка; вікно оцінити дзвінок; оценка звонка; call rating
    calls.forceTcp = дзвінки через tcp; звонки через tcp; calls over tcp
    calls.soundboardVolume = гучність звуків у дзвінку; громкость звуков в звонке; soundboard volume
    calls.soundboardDuck = приглушувати мікрофон під звуки; приглушать микрофон; duck the microphone
    cameraMasks.masks.enabled = маски; маски в кружечках; ефекти обличчя; маски в кружках; face masks; masks in round videos
    cameraMasks.calls.masks = маски у відеодзвінках; маски в видеозвонках; masks in video calls
    cameraMasks.anonymous.active = анонімний режим; сховати обличчя; розмити обличчя; анонимный режим; скрыть лицо; anonymous mode; hide my face
    cameraMasks.virtualCamera.enabled = відео замість камери; віртуальна камера; видео вместо камеры; virtual camera
    cameraMasks.virtualCamera.loop = повторювати відео камери; повторять видео; loop the camera video
    cameraMasks.roundVideo.resolution = якість кружечків; роздільність кружечків; качество кружков; round video quality
    cameraMasks.roundVideo.bitrate = бітрейт кружечків; битрейт кружков; round video bitrate
    cameraMasks.roundVideo.frameRate = 60 кадрів у кружечках; кількість кадрів кружечків; кадры в кружках; round video fps
    cameraMasks.roundVideo.stabilization = стабілізація кружечків; трусяться кружечки; стабилизация кружков; round video stabilization
    cameraMasks.roundVideo.rearCamera = кружечки на задню камеру; задня камера в кружечках; кружки на заднюю камеру; rear camera first
    cameraMasks.roundVideo.zoomSlider = повзунок зуму; зум у кружечках; ползунок зума; zoom slider
    cameraMasks.roundVideo.countdown = відлік перед кружечком; таймер перед записом кружечка; отсчет перед кружком; countdown before recording
    cameraMasks.roundVideo.viewOnce = кружечки на один перегляд; одноразові кружечки; кружки на один просмотр; view once round videos
    cameraMasks.roundVideo.sendAsVideo = надсилати кружечки звичайним відео; отправлять кружки обычным видео; send round videos as video
    cameraMasks.roundVideo.saveToGallery = зберігати кружечки в галерею; сохранять кружки в галерею; save round videos
    cameraMasks.roundVideo.normalize = вирівняти гучність кружечків; тихі кружечки; выровнять громкость кружков; normalize loudness
    cameraMasks.roundVideo.mute = кружечки без звуку; кружки без звука; mute round videos
    cameraMasks.roundVideo.watermark = водяний знак на кружечках; водяной знак на кружках; watermark on round videos
    cameraMasks.roundVideo.galleryAsRound = відео з галереї кружечком; видео из галереи кружком; gallery video as round
    cameraMasks.roundVideo.flipAnimation = анімація зміни камери; переворот камери; анимация смены камеры; camera flip animation
    cameraMasks.gallery.hideCamera - камера в галереї; камера у виборі фото; камера в галерее; camera in the gallery
    cameraMasks.gallery.noLivePreview - живе превʼю камери; живое превью камеры; live camera preview
    cameraMasks.photoWatermark.enabled = водяний знак на фото; підпис на фотографіях; водяной знак на фото; watermark on photos
    chats.hideChannelButton - кнопка під каналом; кнопка вимкнути звук у каналі; кнопка под каналом; button under a channel
    chats.hideGreeting - вітальний стікер; стікер привітання; приветственный стикер; greeting sticker
    chats.hideRecordButton - кнопка запису; кнопка мікрофона; кнопка голосових; кнопка записи; кнопка микрофона; record button; microphone button
    chats.keywordFilter = фільтр слів; ховати повідомлення зі словами; блокувати рекламу за словами; фильтр по словам; keyword filter
    chats.noDeleteEffect - ефект видалення; анімація видалення; ефект таноса; розсипання повідомлень; эффект удаления; эффект таноса; delete effect; thanos effect
    chats.noNext - перехід до наступного каналу; потягнути для наступного каналу; переход к следующему каналу; pull to next channel
    chats.unlimitedSearch = історія пошуку без обмежень; история поиска без лимита; unlimited search history
    downloads.photoQuality = якість фото; надсилати фото без стиснення; качество фото; photo quality
    downloads.largePhotos = великі фото; фото у високій якості; большие фото; high quality photos
    downloads.uploadBoost = швидше надсилання файлів; прискорити вивантаження; ускорить отправку; faster uploads
    downloads.downloadBoost = швидше завантаження; прискорити завантаження; ускорить загрузку; faster downloads; відео довго вантажиться; відео повільно вантажиться; видео долго грузится; videos load slowly
    downloads.statusInChat = прогрес завантаження в чаті; прогресс загрузки в чате; download progress in the chat
    downloads.statusInChatList = прогрес завантаження у списку чатів; прогресс загрузки в списке; download progress in the chat list
    subtitles.enabled = субтитри; субтитри до відео; субтитры; субтитры к видео; subtitles
    subtitles.translate = переклад субтитрів; перевод субтитров; translate subtitles
    subtitles.language = мова субтитрів; язык субтитров; subtitle language
    sending.anonymousStickers = анонімні стікери; стікери без автора; анонимные стикеры; anonymous stickers
    sending.antiCaps = антикапс; прибирати великі букви; не писати капсом; антикапс убирать заглавные; anti caps
    sending.autoQuote = відповідати цитатою; автоматична цитата; отвечать цитатой; reply with a quote
    sending.cleanLinks = чистити посилання; прибирати трекери з посилань; чистить ссылки; clean links; remove tracking
    sending.hideSendAs - кнопка надіслати як; вибір від чийого імені; кнопка отправить как; send as button
    sending.hyperlink = підміна посилань; приховане посилання в тексті; подмена ссылок; hyperlink
    sending.keepCaption = залишати підпис бота; подпись бота; keep the bot caption
    sending.sendOnReturn = надсилати ентером; enter надсилає; відправляти клавішею return; отправлять энтером; send with return; enter sends
    sending.withoutVia - напис за допомогою; через кого надіслано; надпись через бота; via bot label
    sending.wordReplacement = автозаміна; заміняти слова; скорочення слів; автозамена; word replacement; text shortcuts
    sending.rules = правила автозаміни; додати автозаміну; правила замены; replacement rules
    sending.replyTemplates = шаблони відповідей; заготовки повідомлень; швидкі відповіді; шаблоны ответов; reply templates; quick replies
    translation.beforeSending = перекладати мої повідомлення; переклад перед надсиланням; писати іншою мовою; переводить мои сообщения; translate before sending; пиши за мене англійською; писати іншою мовою; пиши за меня на английском; write in another language for me
    translation.beforeSendingLanguage = якою мовою надсилати; мова перекладу моїх повідомлень; язык перевода; language to send in
    translation.beforeSendingPreview = показувати переклад перед надсиланням; показывать перевод; preview the translation
    translation.photo = переклад тексту на фото; перекласти фото; перевод текста на фото; translate photos
    translation.quickButton = кнопка перекладу; швидкий переклад; кнопка перевода; translate button
    translation.service = сервіс перекладу; гугл перекладач; чим перекладати; сервис перевода; translation service
    translation.telegramSettings = переклад чатів; перевод чатов; translate chats
    messages.profile = профіль налаштувань; готові налаштування; профиль настроек; settings profile
    notifications.pinned = сповіщення про закріплені; уведомления о закрепленных; pinned message notifications
    notifications.mentions = сповіщення про згадки; згадки й відповіді; уведомления об упоминаниях; mention notifications
    notifications.exceptions = винятки сповіщень; исключения уведомлений; notification exceptions
    voice.morph.enabled = зміна голосу; змінювач голосу; інший голос; изменение голоса; voice changer
    voice.morph.preset = який голос; голос робота; голос дівчини; низький голос; выбрать голос; choose a voice; говорити як інша людина; говорить как другой человек; sound like someone else
    voice.morph.voiceMessages = змінений голос у голосових; измененный голос в голосовых; changed voice in voice messages
    voice.morph.roundVideos = змінений голос у кружечках; измененный голос в кружках; changed voice in round videos
    voice.morph.calls = змінений голос у дзвінках; измененный голос в звонках; changed voice in calls
    voice.eq.enabled = еквалайзер; більше басів; налаштувати звук; эквалайзер; басы; equalizer; bass
    voice.eq.preset = пресет еквалайзера; режим звуку; пресет эквалайзера; equalizer preset
    voice.keepMusic = музика під час запису голосового; не зупиняти музику під час запису голосового; не зупиняти музику; музыка при записи голосового; keep music while recording
    voice.builtInMicrophone = мікрофон телефону; записувати на телефон а не навушники; встроенный микрофон; built in microphone
    voice.disableAutoplay - автовідтворення голосових; наступне голосове саме грає; автовоспроизведение голосовых; voice autoplay
    voice.wordBubbles = слова бульбашками; слова голосового; слова-пузыри; word bubbles
    voice.autoTranscribe.enabled = розшифровка голосових; голосові в текст; автоматично перекладати голосове в текст; расшифровка голосовых; голосовые в текст; voice to text; transcribe voice messages
    voice.autoTranscribe.translate = перекладати розшифровку; переводить расшифровку; translate the transcript
    regDate.show = дата реєстрації акаунта; коли створено акаунт; вік акаунта; дата регистрации; registration date; account age
    fakeGifts.isEnabled = фейкові подарунки; несправжні подарунки; фейковые подарки; fake gifts
    fakeGifts.localStars = фейкові зірки; намалювати зірки; фейковые звезды; fake stars
    vless.enabled = впн; vpn; обхід блокувань; обход блокировок
    chatExport.chat = експорт чату; зберегти переписку; завантажити переписку; скачать переписку; экспорт чата; export chat; save a chat
    chatExport.account = експорт акаунта; зберегти всі чати; резервна копія чатів; экспорт аккаунта; export account; backup
    menu.export = експорт налаштувань; зберегти налаштування; резервна копія налаштувань; сохранить настройки; export settings
    menu.import = імпорт налаштувань; відновити налаштування з файлу; импорт настроек; import settings
    menu.reset = скинути всі налаштування; повернути все до стандартного; заводські налаштування; сбросить все настройки; reset all settings
    menu.language = мова флешграму; мова меню flashgram; язык flashgram; flashgram language
    music.themeStyle = тема музики; вигляд плеєра; плеєр як у спотіфай; тема музыки; вид плеера; player theme
    music.playlistLayoutMode = вигляд плейлистів; плейлисти сіткою; плейлисти списком; вид плейлистов; playlist layout
    extras.hidePremiumOffers - пропозиції преміум; реклама преміуму; предложения premium; premium offers; premium ads
    extras.hideRepostToStory - репост в історію; кнопка в історію; репост в историю; repost to story
    extras.sessionDetails = айпі у пристроях; ip сеансів; айпи устройств; ip of sessions
    extras.qrLoginAlways = вхід за qr кодом; вход по qr; qr login
    extras.extraMuteDurations = вимкнути звук на інший час; більше варіантів тиші; больше вариантов отключения звука; more mute durations
    extras.extraCacheOptions = більше варіантів кешу; больше вариантов кеша; more cache options
    extras.moreBrowsers = інші браузери; відкривати посилання в хромі; другие браузеры; more browsers; open links in chrome
    extras.youTubePictureInPicture = ютуб у маленькому вікні; картинка в картинці; ютуб в маленьком окне; youtube picture in picture
    extras.systemShareSheet = системне меню поділитися; системное меню поделиться; system share sheet
    extras.noRecordTooltip - підказка запису; підказка утримуйте для запису; подсказка записи; record tooltip
    extras.searchPartialWords = шукати частину слова; пошук за частиною слова; искать часть слова; search partial words
    extras.bioLinks = посилання в описі; натискні посилання в біо; ссылки в описании; links in bio
    extras.archiveInChatMenu = кнопка архівувати в чаті; кнопка архивировать; archive in the chat menu
    extras.logoutReason = чому викинуло з акаунта; почему выкинуло из аккаунта; logout reason
    extras.hideAccountInNotifications - назва акаунта в сповіщеннях; имя аккаунта в уведомлениях; account name in notifications
    ghostMode.hideReadReceipts - що я читав їхні повідомлення; чи прочитав я повідомлення; читал ли я сообщения
    ghostMode.hideOnline - коли я онлайн; коли я в телеграмі; когда я онлайн; when i am online
    ghostMode.confirmCalls = випадково дзвоню; випадково набираю людей; випадково дзвонить; случайно звоню; accidental calls
    appearance.theme.flashAnimations = миготіння на екрані; миготить екран; все миготить; забагато анімації; забагато миготить; все блимає; мигает экран; too much motion
    voice.morph.preset = звучати як робот; говорити чужим голосом; звучать как робот; sound like a robot
    security.chatLock.enabled = щоб ніхто не читав мої чати; дитина лізе в чати; чтобы никто не читал мои чаты; keep others out of my chats
    antiDelete.enabled = що він видалив; людина видалила повідомлення; хто видалив повідомлення; что он удалил; what was deleted
    interface.chatList.hidePreview = підглядають у телефон; підглядають через плече; подсматривают в телефон; someone reads over my shoulder
    voice.autoTranscribe.enabled = не можу слухати голосові; читати голосові замість слухати; не могу слушать голосовые; read voice messages
    translation.quickButton = пишуть іноземною мовою; не розумію мову повідомлення; пишут на другом языке; foreign language messages
    downloads.downloadBoost = повільно завантажується; довго вантажиться; медленно грузит; slow downloads
    chats.keywordFilter - реклама в каналах; рекламні пости; спам у каналах; реклама; ads in channels
    """

    // MARK: - Telegram

    /// `id | українською | по-русски | in English | how people ask`
    private static let telegramPlaces = """
    notifications | Сповіщення та звуки | Уведомления и звуки | Notifications and Sounds | сповіщення; увімкнути сповіщення; вимкнути сповіщення; уведомления; notifications; не приходять сповіщення; немає звуку повідомлень; не приходят уведомления; notifications do not come
    notifications/private-chats | Сповіщення особистих чатів | Уведомления личных чатов | Private chat notifications | сповіщення від людей; сповіщення повідомлень; уведомления от людей; message notifications
    notifications/private-chats/sound | Звук повідомлень | Звук сообщений | Message sound | звук сповіщення; рінгтон повідомлень; мелодія сповіщення; звук уведомления; notification sound; message tone
    notifications/groups | Сповіщення груп | Уведомления групп | Group notifications | вимкнути звук груп; тиша в групах; сповіщення з груп; уведомления из групп; mute groups
    notifications/channels | Сповіщення каналів | Уведомления каналов | Channel notifications | вимкнути звук каналів; сповіщення з каналів; уведомления из каналов; mute channels
    notifications/stories | Сповіщення про історії | Уведомления об историях | Story notifications | сповіщення історій; уведомления историй
    notifications/reactions | Сповіщення про реакції | Уведомления о реакциях | Reaction notifications | сповіщення реакцій; хто поставив реакцію; уведомления реакций
    notifications/in-app-sounds | Звуки в застосунку | Звуки в приложении | In-app sounds | звуки всередині телеграма; звук при надсиланні; звуки внутри приложения; app sounds
    notifications/in-app-vibrate | Вібрація в застосунку | Вибрация в приложении | In-app vibration | вібрація сповіщень; вибрация уведомлений; notification vibration
    notifications/in-app-preview | Банер сповіщення в застосунку | Баннер в приложении | In-app preview | спливаюче повідомлення; банер зверху; всплывающее сообщение; popup notification
    notifications/lock-screen-names | Імена на заблокованому екрані | Имена на экране блокировки | Names on the lock screen | сховати імена на заблокованому екрані; хто пише на екрані блокування; скрыть имена на блокировке; lock screen names
    notifications/new-contacts | Сповіщення про нові контакти | Новые контакты | New contacts | хто приєднався до телеграма; контакт зареєструвався; кто присоединился; contact joined
    notifications/count-unread-messages | Лічильник непрочитаних | Счётчик непрочитанных | Unread counter | цифра на іконці; кількість на значку; бейдж на іконці програми; цифра на иконке; badge counter; app badge
    notifications/reset | Скинути сповіщення | Сбросить уведомления | Reset notifications | скинути налаштування сповіщень; сбросить настройки уведомлений
    privacy | Приватність і безпека | Конфиденциальность | Privacy and Security | приватність; конфіденційність; безпека; конфиденциальность; privacy; security
    privacy/last-seen | Хто бачить час у мережі | Кто видит время захода | Last seen | час у мережі; хто бачить коли я був; сховати останній вхід; время захода; последний вход; last seen
    privacy/phone-number | Хто бачить номер телефону | Кто видит номер телефона | Phone number privacy | хто бачить мій номер; сховати номер від людей; кто видит мой номер; who can see my number
    privacy/profile-photos | Хто бачить фото профілю | Кто видит фото профиля | Profile photo privacy | хто бачить мою аватарку; сховати моє фото; кто видит мою аватарку; who can see my photo
    privacy/bio | Хто бачить біо | Кто видит описание | Bio privacy | хто бачить мій опис; кто видит мое описание
    privacy/birthday | Хто бачить день народження | Кто видит день рождения | Birthday privacy | хто бачить день народження; кто видит день рождения
    privacy/forwards | Пересилання повідомлень | Пересылка сообщений | Forwarded messages | посилання на мене при пересиланні; хто може пересилати; ссылка при пересылке; forwards privacy
    privacy/calls | Хто може дзвонити | Кто может звонить | Who can call me | заборонити дзвінки; хто може мені дзвонити; запретить звонки; block calls; дзвонять незнайомці; звонят незнакомцы; spam calls
    privacy/voice | Хто може надсилати голосові | Кто может отправлять голосовые | Voice message privacy | заборонити голосові; запретить голосовые; block voice messages
    privacy/messages | Хто може писати | Кто может писать | Who can message me | хто може мені писати; заборонити писати незнайомцям; запретить писать незнакомцам; paid messages; незнайомці пишуть; спам в особисті; незнакомцы пишут; strangers write to me
    privacy/invites | Хто додає в групи | Кто добавляет в группы | Group invites | хто може додавати мене в групи; заборонити додавати в групи; запретить добавлять в группы; who can add me to groups; мене додають у групи; кидають у групи; меня добавляют в группы; added to groups
    privacy/gifts | Подарунки в профілі | Подарки в профиле | Gifts privacy | хто може дарувати подарунки; кто может дарить подарки
    privacy/blocked | Заблоковані | Заблокированные | Blocked users | чорний список; розблокувати людину; заблокувати людину; черный список; разблокировать; blocked list; unblock
    privacy/passcode | Код-пароль | Код-пароль | Passcode | пароль; пароль на телеграм; код на вхід; face id; фейс айді; пароль на приложение; passcode; app lock; щоб ніхто не зайшов у телеграм; беруть мій телефон; чтобы никто не зашел; keep others out
    privacy/2sv | Хмарний пароль | Облачный пароль | Two-Step Verification | двоетапна перевірка; двофакторка; пароль акаунта; двухэтапная аутентификация; two factor; 2fa; cloud password
    privacy/active-websites | Активні сайти | Активные сайты | Active websites | де я увійшов через телеграм; вошедшие сайты; connected websites
    privacy/auto-delete | Автовидалення повідомлень | Автоудаление сообщений | Auto-delete messages | автоматично видаляти повідомлення; самознищення повідомлень; автоудаление; auto delete timer
    privacy/self-destruct | Видалення акаунта за неактивності | Удаление аккаунта при неактивности | Delete account if away | коли видалиться акаунт; когда удалится аккаунт; self destruct account
    privacy/archive-and-mute | Архівувати незнайомців | Архивировать незнакомцев | Archive and mute | повідомлення від незнайомих в архів; спам від незнайомців; сообщения от незнакомых в архив; archive unknown
    privacy/data-settings | Дані та контакти | Данные и контакты | Data settings | синхронізація контактів; видалити контакти; синхронизация контактов; sync contacts
    privacy/data-settings/sync-contacts | Синхронізація контактів | Синхронизация контактов | Sync contacts | контакти телефону в телеграмі; контакты телефона
    privacy/data-settings/link-previews | Превʼю посилань у секретних чатах | Превью ссылок | Link previews | превʼю посилань; превью ссылок; link previews
    privacy/saved-music | Хто бачить мою музику | Кто видит мою музыку | Saved music privacy | музика в профілі; музыка в профиле
    data | Дані та сховище | Данные и память | Data and Storage | памʼять; дані; память; data and storage
    data/storage | Використання памʼяті | Использование памяти | Storage usage | скільки займає телеграм; кеш; займає місце; сколько занимает; storage usage; cache; закінчилась памʼять; мало місця; закончилась память; мало места; no space left
    data/storage/clear-cache | Очистити кеш | Очистить кеш | Clear cache | очистити кеш; звільнити місце; місце на телефоні; видалити кеш; очистить кэш; освободить место; clear cache; free up space
    data/storage/auto-remove | Автовидалення кешу | Автоудаление кэша | Auto-remove cached media | скільки зберігати медіа; сколько хранить медиа; keep media
    data/storage/max-cache | Максимальний розмір кешу | Максимальный размер кэша | Maximum cache size | ліміт кешу; лимит кэша
    data/usage | Використання трафіку | Использование трафика | Data usage | скільки інтернету витратив; трафік; сколько интернета; трафик; network usage; зʼїдає інтернет; багато трафіку; ест интернет; too much data
    data/auto-download/mobile | Автозавантаження через мобільну мережу | Автозагрузка через сеть | Auto-download on cellular | автозавантаження; завантажувати фото автоматично; завантаження фото; автозагрузка; auto download
    data/auto-download/wifi | Автозавантаження через Wi-Fi | Автозагрузка через Wi-Fi | Auto-download on Wi-Fi | автозавантаження вайфай; автозагрузка вайфай
    data/save-to-photos/chats | Зберігати у «Фото» | Сохранять в «Фото» | Save to Photos | зберігати фото в галерею; автоматично зберігати фото; сохранять фото в галерею; save photos to gallery
    data/proxy | Проксі | Прокси | Proxy | проксі; додати проксі; прокси; proxy; телеграм не підключається; заблокували телеграм; не подключается; telegram is blocked
    data/raise-to-listen | Піднести, щоб слухати | Поднести, чтобы слушать | Raise to listen | слухати голосове біля вуха; слушать у уха; raise to listen
    data/pause-music | Пауза музики під час запису | Пауза музыки при записи | Pause music while recording | музика зупиняється при записі; музыка останавливается
    data/show-18-content | Вміст 18+ | Контент 18+ | Sensitive content | вісімнадцять плюс; 18+; контент для дорослих; контент для взрослых; adult content
    appearance | Вигляд Telegram | Оформление Telegram | Appearance | оформлення телеграм; вигляд; оформление; appearance
    appearance/themes | Теми чатів | Темы чатов | Chat themes | тема чату; кольори чату; світла тема; денна тема; світлу тему; тема чатов; светлая тема; дневная тема; light theme; chat theme
    appearance/night-mode | Нічний режим | Ночной режим | Night mode | темна тема; нічна тема; темний режим; темну тему; темная тема; ночная тема; dark mode; dark theme; болять очі; сліпить очі; занадто яскраво; слепит глаза; too bright
    appearance/auto-night-mode | Автоматична нічна тема | Автоматическая ночная тема | Auto-night mode | темна тема вночі; автоматична тема; автоматическая тема; auto night
    appearance/wallpapers | Шпалери чатів | Обои чатов | Chat wallpapers | шпалери; фон чату; змінити фон чатів; обои; фон чата; wallpaper; chat background
    appearance/text-size | Розмір тексту | Размер текста | Text size | шрифт більший; збільшити шрифт; великі букви; дрібний текст; розмір шрифту; більший текст; размер шрифта; увеличить шрифт; font size; bigger text; дрібні букви; букви дрібні; нічого не бачу; погано видно текст; мелкие буквы; плохо видно текст; text is too small
    appearance/message-corners | Кути повідомлень | Углы сообщений | Message corners | заокруглення повідомлень; кути бульбашок; скругление сообщений; message corners
    appearance/animations | Анімації інтерфейсу | Анимации интерфейса | Animations | анімації телеграма; зменшити рух; анимации интерфейса; reduce motion
    appearance/app-icon | Іконка застосунку | Иконка приложения | App icon | змінити іконку; значок програми; іконка на робочому столі; поменять иконку; app icon; change icon
    appearance/stickers-and-emoji | Стікери та емодзі | Стикеры и эмодзи | Stickers and Emoji | мої стікери; набори стікерів; видалити стікери; мои стикеры; sticker packs
    appearance/stickers-and-emoji/emoji/quick-reaction | Швидка реакція | Быстрая реакция | Quick reaction | реакція подвійним дотиком; подвійний тап; серце при подвійному натисканні; быстрая реакция; double tap reaction
    appearance/stickers-and-emoji/large-emoji | Великі емодзі | Большие эмодзи | Large emoji | великі смайли; большие смайлы; big emoji
    appearance/stickers-and-emoji/suggest-by-emoji | Підказки стікерів | Подсказки стикеров | Suggest stickers | пропонувати стікери; подсказывать стикеры
    appearance/tap-for-next-media | Дотик для наступного медіа | Нажатие для следующего медиа | Tap for next media | гортати фото дотиком; листать фото нажатием
    appearance/send-with-cmd-enter | Надсилати через ⌘ Enter | Отправка через ⌘ Enter | Send with ⌘ Enter | надсилати командою ентер; отправка cmd enter; send with command enter
    power-saving | Енергозбереження | Энергосбережение | Power Saving | економія батареї; заряд; менше витрачати батарею; экономия батареи; battery saving; power saving; телефон швидко сідає; батарея швидко сідає; телефон гріється; телеграм гальмує; телефон лагає; садится батарея; телефон греется; телеграм тормозит; battery drains; phone gets hot
    power-saving/videos | Автовідтворення відео | Автовоспроизведение видео | Autoplay videos | відео самі грають; автоплей відео; видео сами играют; autoplay videos
    power-saving/gifs | Автовідтворення GIF | Автовоспроизведение GIF | Autoplay GIFs | гіфки самі грають; гифки сами играют; autoplay gifs
    folders | Папки з чатами | Папки с чатами | Chat Folders | папки; створити папку; нова папка; папки чатов; создать папку; chat folders; create folder
    folders/show-tags | Теги папок | Теги папок | Folder tags | мітки папок; кольорові теги; метки папок; folder tags
    language | Мова Telegram | Язык Telegram | Telegram language | мова телеграма; поміняти мову; українська мова; постав українську; змінити мову; язык телеграма; поменять язык; change language
    language/show-button | Кнопка «Перекласти» | Кнопка «Перевести» | Show Translate button | кнопка перекласти в телеграмі; кнопка перевести в телеграме
    language/translate-chats | Перекладати цілі чати | Переводить чаты целиком | Translate entire chats | переклад цілого чату; перевод всего чата
    devices | Пристрої | Устройства | Devices | мої пристрої; активні сеанси; де відкритий мій телеграм; сеанси; активные сеансы; устройства; active sessions; devices; хтось у моєму акаунті; хтось сидить у моєму акаунті; мене зламали; чужий пристрій; кто-то в моем аккаунте; меня взломали; hacked; someone is in my account
    devices/link-desktop | Підключити пристрій | Подключить устройство | Link a device | увійти на компʼютері; сканувати qr; підключити ноутбук; войти на компьютере; link desktop; scan qr
    devices/terminate-sessions | Завершити інші сеанси | Завершить другие сеансы | Terminate other sessions | вийти на всіх пристроях; вийди з усіх пристроїв; вийти з усіх пристроїв; вибити всіх; выйти на всех устройствах; log out everywhere
    devices/auto-terminate | Автозавершення сеансів | Автозавершение сеансов | Terminate old sessions | закривати старі сеанси; закрывать старые сеансы
    edit | Редагування профілю | Изменение профиля | Edit profile | змінити профіль; моє імʼя; изменить профиль; edit profile
    edit/first-name | Імʼя | Имя | Name | змінити імʼя; поміняти імʼя; изменить имя; change my name
    edit/username | Імʼя користувача | Имя пользователя | Username | юзернейм; нік; змінити нік; юзернейм поменять; ник; username
    edit/bio | Про себе | О себе | Bio | змінити опис; біо; изменить описание; bio
    edit/birthday | День народження | День рождения | Birthday | дата народження; поставити день народження; дата рождения; birthday
    edit/change-number | Змінити номер | Сменить номер | Change number | поміняти номер телефону; змінити номер телефону; новий номер; поменять номер; change phone number
    edit/add-account | Додати акаунт | Добавить аккаунт | Add account | другий акаунт; ще один акаунт; новий акаунт; второй аккаунт; second account; add account
    edit/log-out | Вийти з акаунта | Выйти из аккаунта | Log out | вийти з телеграма; вийти з акаунту; выйти из телеграма; log out; sign out
    edit/your-color | Мій колір | Мой цвет | Your color | колір мого імені; цвет моего имени; my name color
    profile-photo | Фото профілю | Фото профиля | Profile photo | змінити аватарку; поставити фото; нова ава; поменять аватарку; change photo; avatar
    emoji-status | Емодзі-статус | Эмодзи-статус | Emoji status | статус біля імені; поставити статус; статус возле имени; emoji status
    qr-code | QR-код | QR-код | QR code | мій qr код; поділитися профілем; мой qr код; my qr code
    my-profile | Мій профіль | Мой профиль | My profile | мій профіль; мой профиль; my profile
    my-profile/gifts | Мої подарунки | Мои подарки | My gifts | подарунки; подарки; gifts
    my-profile/archived-posts | Архів історій | Архив историй | Story archive | старі історії; мої історії; старые истории; story archive
    stars | Зірки Telegram | Звёзды Telegram | Telegram Stars | мої зірки; купити зірки; баланс зірок; мои звезды; купить звезды; buy stars
    premium | Telegram Premium | Telegram Premium | Telegram Premium | преміум; купити преміум; премиум; premium
    business | Telegram Business | Telegram Business | Telegram Business | бізнес; години роботи; автовідповідь; бизнес; автоответчик; business; away message
    send-gift | Надіслати подарунок | Отправить подарок | Send a gift | подарувати подарунок; подарить подарок; send a gift
    calls | Дзвінки | Звонки | Calls | останні дзвінки; історія дзвінків; последние звонки; recent calls
    faq | Питання й відповіді | Вопросы о Telegram | Telegram FAQ | довідка телеграм; справка телеграм; faq
    ask-question | Поставити запитання | Задать вопрос | Ask a question | підтримка телеграма; написати в підтримку; поддержка; support
    delete-account | Видалення акаунта | Удаление аккаунта | Delete account | видалити акаунт; удалить аккаунт; delete my account
    """
}
