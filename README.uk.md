# FlashGram

[English](README.md) · **Українська** · [Русский](README.ru.md)

FlashGram — неофіційний клієнт Telegram для iOS на основі Telegram iOS 13.5 і [Ghostgram](https://github.com/ichmagmaus111/ghostgram). Налаштування клієнта зібрані в меню **Налаштування → FlashGram**.

[Recovery status · Стан відновлення](RECOVERY.md)

## Можливості

- **Теми Flash і Reverse-Flash** з анімованими блискавками, оформленням чатів і регульованими ефектами.
- **Музика** з пошуком у YouTube Music, локальними плейлистами, вибором треків із каналів Telegram і публічних плейлистів Spotify та вбудованими плеєрами для підтримуваних посилань.
- **Чати й приватність** із захищеною папкою, Face ID або кодом для вибраних чатів і приховуванням прев’ю повідомлень.
- **Голос і камера** з голосовими пресетами та масками для підтримуваних дзвінків і відеоповідомлень.
- **Signing Manager** у меню **FlashGram → Ще** для імпорту, перевірки структури й підготовки IPA до підписання.

Інтерфейс доступний українською, англійською, російською й арабською.

## Збірка

Для локальної збірки потрібні macOS, версія Xcode з [versions.json](versions.json) та компонент Metal Toolchain. Після клонування виконай ці команди в кореневій папці проєкту.

```sh
git submodule update --init --recursive
cp build-system/flashgram-configuration.example.json build-system/flashgram-configuration.json
```

Додай свій API ID і хеш із [my.telegram.org](https://my.telegram.org) у локальну конфігурацію. Тестові профілі з репозиторію використовують Bundle ID `com.local.telegram` і Team ID `C67CF9S4VU`. Для власних профілів укажи відповідні ідентифікатори.

```sh
build-system/FlashGramBuild.sh
```

Для збірки на iPhone з власним сертифікатом і профілями розмісти їх у `build-system/flashgram-codesigning/` або передай шлях через `GG_CODESIGN`. Виконай `build-system/FlashGramBuildRelease.sh 1`. Файл з’явиться в `build-output/ipa/FlashGram.ipa`.

Пакет для перепідпису можна також зібрати через [GitHub Actions](build-system/BUILD-WITHOUT-MAC.md).

## Джерела й ліцензія

Власний код клієнта розміщений у [FlashGram](FlashGram). Проєкт поширюється за ліцензією [GPL-2.0](LICENSE) та базується на [Ghostgram](https://github.com/ichmagmaus111/ghostgram) і [Telegram iOS](https://github.com/TelegramMessenger/Telegram-iOS). Класичні альтернативні іконки походять з [AyuGram Desktop](https://github.com/AyuGram/AyuGramDesktop). Сторонні компоненти зберігають свої ліцензії.
