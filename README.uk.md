<p align="center">
  <img src="Telegram/Telegram-iOS/FlashGramAppIcon.xcassets/AppIconLLC.appiconset/FlashGram.png" width="96" height="96" alt="Іконка FlashGram">
</p>

# FlashGram

[English](README.md) · **Українська** · [Русский](README.ru.md)

FlashGram — неофіційний клієнт Telegram для iPhone (iOS 15 і новіші). Він зроблений на коді Telegram iOS 13.5 і [Ghostgram](https://github.com/ichmagmaus111/ghostgram). Усе, що він додає, зібрано в меню **Налаштування → FlashGram**. FlashGram не пов’язаний із Telegram.

## Можливості

- **Теми Flash і Reverse-Flash** із живим штормом: хмари й блискавки рухаються в чатах, списках, профілях і плеєрах.
- **Музика.** Пошук у YouTube Music, плейлисти, треки з каналів Telegram і публічних плейлистів Spotify, файли офлайн, тексти пісень, еквалайзер і таймер сну. Пісні грають одразу, без завантаження.
- **Формула 1** в окремій вкладці: календар, таймінг, заліки, 3D-боліди й траси, 22 пілоти та гра на реакцію зі стартовими вогнями.
- **Віджети** для початкового й заблокованого екранів: 3D-болід вибраної команди, що обертається, сесії, заліки й музичний плеєр, який iOS 26 показує також у CarPlay.
- **FlashGram AI** — помічник, модель якого після завантаження працює на самому iPhone. Він розуміє звичайну мову: знаходить і змінює налаштування FlashGram, прибирає й повертає вкладки нижньої панелі, вмикає музику, відкриває чати. Відповідає тією мовою, якою ви пишете.
- **Режим привида й приватність.** Читати повідомлення й дивитися історії без позначок, ховати «друкує», ставити код або Face ID на вибрані чати, мати секретну папку.
- **Повідомлення.** Видалені й змінені повідомлення зберігаються, є переклад перед надсиланням, заміна слів, експорт чатів у HTML і JSON.
- **Голос і камера.** Голосові пресети, розшифрування на пристрої, маски для дзвінків і відеоповідомлень, запис дзвінків.
- **VPN за підпискою** через власні сервери VLESS.
- **Signing Manager (AltStore)** підписує, встановлює й поновлює програми з твоїм Apple ID або власним сертифікатом.
- **Поширити → FlashGram** в інших програмах надсилає фото, файл, посилання чи текст у будь-який чат (у збірках із віджетами).

Інтерфейс доступний українською, англійською, російською й арабською.

## Як отримати програму без Mac

В App Store її немає. Зібрати програму може GitHub:

1. Зроби форк цього репозиторію.
2. Створи власні API ID і хеш на [my.telegram.org](https://my.telegram.org) і додай їх у **Settings → Secrets and variables → Actions** як `TELEGRAM_API_ID` і `TELEGRAM_API_HASH`.
3. Відкрий **Actions → Build FlashGram → Run workflow**. Якщо потрібні віджети й **Поширити → FlashGram**, увімкни `include_widgets`.
4. Після збірки завантаж `FlashGram.ipa` з розділу **Artifacts** і встанови будь-яким інсталятором для сайдлоаду: він підпише файл твоїм Apple ID.

Детально, крок за кроком: [build-system/BUILD-WITHOUT-MAC.md](build-system/BUILD-WITHOUT-MAC.md).

## Збірка на Mac

Потрібні версія Xcode з [versions.json](versions.json) із компонентом Metal Toolchain та Python 3. Bazel завантажиться під час першого запуску.

```sh
git submodule update --init --recursive
cp build-system/flashgram-configuration.example.json build-system/flashgram-configuration.json
```

Впиши свої API ID і хеш у `build-system/flashgram-configuration.json`. Тестові профілі з репозиторію працюють із Bundle ID `com.local.telegram` і Team ID `C67CF9S4VU`. Для власних профілів укажи свої.

```sh
build-system/FlashGramBuild.sh            # симулятор
build-system/FlashGramBuildRelease.sh 1   # iPhone, номер збірки 1
```

Для збірки на iPhone поклади сертифікат розповсюдження й профілі в `build-system/flashgram-codesigning/` або вкажи іншу папку в `GG_CODESIGN`. Результат — `build-output/ipa/FlashGram.ipa`.

### FlashGram для Mac

Та сама програма працює й на Mac із процесором Apple (macOS 12 і новіші). Вона робиться зі збірки для iPhone, без Формули 1 і Signing Manager:

```sh
export TELEGRAM_API_ID=…  TELEGRAM_API_HASH=…
python3 build-system/Make/FlashGramCloudBuild.py --configuration release_arm64 --override-xcode-version --ipa-output build-output/ipa/FlashGram.ipa
python3 build-system/FlashGramMac.py build-output/ipa/FlashGram.ipa build-output/mac/FlashGram.app --dmg
```

У її вікні папки чатів стоять стовпчиком збоку, музика займає все вікно, а клацання двома пальцями на повідомленні чи чаті відкриває меню дій.

Програма працює в пісочниці macOS: її чати й файли лежать у власній теці, а інші файли вона читає, лише коли ви їх вибрали.

## Що де лежить

| Папка | Що в ній |
| --- | --- |
| [FlashGram](FlashGram) | Усе, що додає FlashGram: функції, налаштування, переклади й під’єднання до коду Telegram |
| [Telegram](Telegram) | Сама програма, її віджети й інші розширення |
| [submodules](submodules) | Модулі Telegram: чати, дзвінки, медіа, мережа |
| [third-party](third-party) | Бібліотеки інших авторів |
| [build-system](build-system) | Скрипти збірки й приклад конфігурації |
| [Tests](Tests), [tools](tools) | Тестові програми й інструменти розробника |
| [docs](docs) | Нотатки для розробників, переважно про код самого Telegram |

`CLAUDE.md` і `AGENTS.md` — нотатки для ШІ-помічників. Правки FlashGram у файлах Telegram позначені `// GHOST:`.

## Джерела й ліцензія

FlashGram поширюється за ліцензією [GPL-2.0](LICENSE) і базується на [Ghostgram](https://github.com/ichmagmaus111/ghostgram) та [Telegram iOS](https://github.com/TelegramMessenger/Telegram-iOS). Класичні альтернативні іконки походять з [AyuGram Desktop](https://github.com/AyuGram/AyuGramDesktop). Джерела даних і моделей Формули 1 перелічено в [її README](FlashGram/Features/Formula1/README.md). Сторонні компоненти зберігають свої ліцензії.
