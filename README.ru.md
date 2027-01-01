<p align="center">
  <img src="Telegram/Telegram-iOS/FlashGramAppIcon.xcassets/AppIconLLC.appiconset/FlashGram.png" width="96" height="96" alt="Иконка FlashGram">
</p>

# FlashGram

[English](README.md) · [Українська](README.uk.md) · **Русский**

FlashGram — неофициальный клиент Telegram для iPhone (iOS 15 и новее). Он сделан на коде Telegram iOS 13.5 и [Ghostgram](https://github.com/ichmagmaus111/ghostgram). Всё, что он добавляет, собрано в меню **Настройки → FlashGram**. FlashGram не связан с Telegram.

## Возможности

- **Темы Flash и Reverse-Flash** с живым штормом: облака и молнии движутся в чатах, списках, профилях и плеерах.
- **Музыка.** Поиск в YouTube Music, плейлисты, треки из каналов Telegram и публичных плейлистов Spotify, файлы офлайн, тексты песен, эквалайзер и таймер сна. Песни играют сразу, без загрузки.
- **Формула 1** в отдельной вкладке: календарь, тайминг, зачёты, 3D-болиды и трассы, 22 пилота и игра на реакцию со стартовыми огнями.
- **Виджеты** для домашнего экрана и экрана блокировки: вращающийся 3D-болид выбранной команды, сессии, зачёты и музыкальный плеер, который iOS 26 показывает и в CarPlay.
- **FlashGram AI** — помощник, модель которого после загрузки работает на самом iPhone. Он понимает обычную речь: находит и меняет настройки FlashGram, убирает и возвращает вкладки нижней панели, включает музыку, открывает чаты. Отвечает на том языке, на котором вы пишете.
- **Режим призрака и приватность.** Читать сообщения и смотреть истории без отметок, скрывать «печатает», ставить код или Face ID на выбранные чаты, держать секретную папку.
- **Сообщения.** Удалённые и изменённые сообщения сохраняются, есть перевод перед отправкой, замена слов, экспорт чатов в HTML и JSON.
- **Голос и камера.** Голосовые пресеты, расшифровка на устройстве, маски для звонков и видеосообщений, запись звонков.
- **VPN по подписке** через свои серверы VLESS.
- **Signing Manager (AltStore)** подписывает, устанавливает и обновляет приложения с твоим Apple ID или своим сертификатом.
- **Поделиться → FlashGram** в других приложениях отправляет фото, файл, ссылку или текст в любой чат (в сборках с виджетами).

Интерфейс доступен на русском, английском, украинском и арабском.

## Как получить приложение без Mac

В App Store его нет. Собрать приложение может GitHub:

1. Сделай форк этого репозитория.
2. Создай свои API ID и хеш на [my.telegram.org](https://my.telegram.org) и добавь их в **Settings → Secrets and variables → Actions** как `TELEGRAM_API_ID` и `TELEGRAM_API_HASH`.
3. Открой **Actions → Build FlashGram → Run workflow**. Если нужны виджеты и **Поделиться → FlashGram**, включи `include_widgets`.
4. После сборки скачай `FlashGram.ipa` из раздела **Artifacts** и установи любым установщиком для сайдлоада: он подпишет файл твоим Apple ID.

Подробно, на украинском: [build-system/BUILD-WITHOUT-MAC.md](build-system/BUILD-WITHOUT-MAC.md).

## Сборка на Mac

Нужны версия Xcode из [versions.json](versions.json) с компонентом Metal Toolchain и Python 3. Bazel скачается при первом запуске.

```sh
git submodule update --init --recursive
cp build-system/flashgram-configuration.example.json build-system/flashgram-configuration.json
```

Впиши свои API ID и хеш в `build-system/flashgram-configuration.json`. Тестовые профили из репозитория работают с Bundle ID `com.local.telegram` и Team ID `C67CF9S4VU`. Для своих профилей укажи свои.

```sh
build-system/FlashGramBuild.sh            # симулятор
build-system/FlashGramBuildRelease.sh 1   # iPhone, номер сборки 1
```

Для сборки на iPhone положи сертификат распространения и профили в `build-system/flashgram-codesigning/` или укажи другую папку в `GG_CODESIGN`. Результат — `build-output/ipa/FlashGram.ipa`.

Без ядра VPN приложение тоже собирается. Чтобы добавить его в локальную сборку, запусти `FlashGram/Features/Vless/Core/build-core.sh` (нужен Go).

### FlashGram для Mac

То же приложение работает и на Mac с процессором Apple (macOS 12 и новее). Оно делается из сборки для iPhone, без Формулы 1 и Signing Manager:

```sh
export TELEGRAM_API_ID=…  TELEGRAM_API_HASH=…
python3 build-system/Make/FlashGramCloudBuild.py --configuration release_arm64 --override-xcode-version --ipa-output build-output/ipa/FlashGram.ipa
python3 build-system/FlashGramMac.py build-output/ipa/FlashGram.ipa build-output/mac/FlashGram.app --dmg
```

В её окне папки чатов стоят столбцом сбоку, музыка занимает всё окно, а щелчок двумя пальцами на сообщении или чате открывает меню действий.

Программа работает в песочнице macOS: её чаты и файлы лежат в собственной папке, а другие файлы она читает, только когда вы их выбрали.

## Что где лежит

| Папка | Что в ней |
| --- | --- |
| [FlashGram](FlashGram) | Всё, что добавляет FlashGram: функции, настройки, переводы и подключение к коду Telegram |
| [Telegram](Telegram) | Само приложение, его виджеты и другие расширения |
| [submodules](submodules) | Модули Telegram: чаты, звонки, медиа, сеть |
| [third-party](third-party) | Библиотеки других авторов |
| [build-system](build-system) | Скрипты сборки и пример конфигурации |
| [Tests](Tests), [tools](tools) | Тестовые приложения и инструменты разработчика |
| [docs](docs) | Заметки для разработчиков, в основном о коде самого Telegram |

`CLAUDE.md` и `AGENTS.md` — заметки для ИИ-помощников. Правки FlashGram в файлах Telegram отмечены `// GHOST:`.

## Источники и лицензия

FlashGram распространяется по лицензии [GPL-2.0](LICENSE) и основан на [Ghostgram](https://github.com/ichmagmaus111/ghostgram) и [Telegram iOS](https://github.com/TelegramMessenger/Telegram-iOS). Классические альтернативные иконки взяты из [AyuGram Desktop](https://github.com/AyuGram/AyuGramDesktop). Источники данных и моделей Формулы 1 перечислены в [её README](FlashGram/Features/Formula1/README.md). Сторонние компоненты сохраняют свои лицензии.
