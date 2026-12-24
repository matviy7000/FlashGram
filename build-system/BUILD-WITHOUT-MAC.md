# Збірка FlashGram у GitHub Actions

Workflow **Build FlashGram** запускається вручну й збирає `FlashGram.ipa` для iPhone на GitHub. Для встановлення підпиши завантажений IPA своїм профілем Apple. [Файл workflow](../.github/workflows/build.yml)

## Налаштування репозиторію

1. Додай файли FlashGram до GitHub-репозиторію разом із підмодулями. Файл `.github/workflows/build.yml` має бути в основній гілці, щоб GitHub показав кнопку ручного запуску. [Ручний запуск workflow](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow)
2. Створи власний застосунок Telegram API на [my.telegram.org](https://my.telegram.org).
3. У **Settings → Secrets and variables → Actions** додай секрети `TELEGRAM_API_ID` і `TELEGRAM_API_HASH`.
4. Відкрий **Actions → Build FlashGram → Run workflow** і вибери гілку збірки. Для першої перевірки залиш `debug_arm64` і `xcode-27`. Workflow вибирає версію Xcode з `versions.json`. [Образ `xcode-27`](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md)
5. Після успішної збірки завантаж `FlashGram.ipa` з розділу **Artifacts**. GitHub зберігає файл 7 днів.

Workflow додає API-дані зі секретів до тимчасового конфігу й збирає пакет із Bundle ID `com.local.telegram`. IPA включає модулі VPN і локального інсталятора Signing Manager.

## Встановлення й поновлення

Підпиши `FlashGram.ipa` у своєму інсталяторі для сайдлоаду й встанови його на iPhone. Для наступного оновлення поверх використовуй той самий Bundle ID і ту саму команду Apple. Якщо інсталятор підтримує **Refresh**, підпис можна поновлювати через нього.

### Підписання на Mac

`FlashGramResign.py` готує підписаний IPA на Mac із Command Line Tools. Він вибирає сертифікат із ключем і профілі для пристрою, підписує застосунок із розширеннями та перевіряє результат. Оригінальний IPA лишається без змін.

```sh
python3 build-system/FlashGramResign.py FlashGram.ipa FlashGram-signed.ipa \
  --device DEVICE_UDID --profile Development.mobileprovision
```

`--profile` можна повторити для розширень або опустити, щоб узяти профілі з папок Xcode. `--bundle-id` задає інший зареєстрований ідентифікатор.

## Перевірка збірки в Xcode Cloud

`FlashGram_Xcode.xcodeproj` містить лише схему **FlashGram Compile** для Xcode Cloud. Вона запускає ту саму збірку Bazel і перевіряє, чи код компілюється. IPA для встановлення вона не створює.

1. Відкрий `FlashGram_Xcode.xcodeproj` у повному Xcode, створи workflow у розділі **Xcode Cloud** і дай йому доступ до репозиторію. Вибери версію Xcode з `versions.json`.
2. Вибери **Build → iOS → FlashGram Compile** і гілку `main`.
3. Додай у середовище workflow `TELEGRAM_API_ID` і `TELEGRAM_API_HASH`.

Команди для локальної збірки є в [README](../README.uk.md).
