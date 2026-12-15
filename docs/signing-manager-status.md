# Signing Manager: поточний стан і продовження на macOS

## Гілка відновлення на Telegram 13.5

`build-system/FlashGramResign.py` готує окремий підписаний IPA на Mac з Apple Command Line Tools. Він вибирає локальний сертифікат із ключем і придатні профілі Apple для цільового пристрою й усіх розширень, зберігає підтримувані entitlements, підписує вкладений код від внутрішніх компонентів до застосунку й запускає `codesign --verify`. При поновленні віддає перевагу команді попереднього підпису, якщо в ній є придатний комплект матеріалів. Вихідний IPA записується лише після перевірки, вхідний лишається доступним для наступного поновлення. [Apple про вкладені підписи](https://developer.apple.com/library/archive/documentation/Security/Conceptual/CodeSigningGuide/Procedures/Procedures.html)

```sh
python3 build-system/FlashGramResign.py Original.ipa Renewed.ipa \
  --device DEVICE_UDID --profile Development.mobileprovision
```

`--profile` можна повторити для окремих розширень або опустити, щоб використати профілі з локальних папок Xcode. Для встановленої програми використовуй її поточний Bundle ID і ту саму команду. `--bundle-id` підходить для нового зареєстрованого ідентифікатора та відповідного набору профілів. Поновлення використовує нові чинні профілі, які вже є в Xcode або передані локальними файлами. [Apple про профілі й реєстрацію пристроїв](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles)

У sideload-збірці Signing Manager імпортує файл сполучення в Keychain і передає підписаний IPA інсталятору підключеного пристрою. Дія «Встановити застосунок» стає доступною для імпортованого IPA з профілями, чинними за їхніми метаданими, та підписаними незашифрованими виконуваними файлами. Остаточну придатність до запуску й встановлення перевіряє iOS. Журнал на екрані показує успішні відповіді інсталятора за поточний сеанс. Для інсталяції потрібні підтверджене сполучення пристрою, Developer Mode і з’єднання з локальним тунелем розробника. [Apple про Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)

`Make.py build --sideload` із конфігурацією `debug_arm64` або `release_arm64` готує `GGDeviceInstaller.framework` із зафіксованого пакета iDevice й вкладає його до застосунку перед підписом. Залежність перевіряється за SHA-256. [Реліз iDevice 0.1.68](https://github.com/jkcoxson/idevice/releases/tag/v0.1.68)

На iPhone Signing Manager приймає Apple Development `.p12` і профілі для цільового UDID. Він підбирає комплект під основний застосунок і розширення, перевіряє походження профілів та сертифіката, підписує вкладені виконувані файли, перебудовує `CodeResources` і звіряє хеші та CMS після запису. Копію можна експортувати або передати інсталятору. Для поновлення підпису використовується новіший комплект профілів. Груповий запуск обробляє прострочені підписи та підписи зі строком до 48 годин. Бібліотека зберігає оригінал IPA й до 20 останніх записів підпису кожного застосунку.

На macOS нативний запис Mach-O перевірено на синтетичних бінарниках. `codesign --verify --strict` прийняв ad-hoc контроль для CodeDirectory і прочитав усі дозволи. Сертифікат із синтетичного тесту підпису не має довіри Apple. Для наскрізної перевірки потрібні справжні профілі Apple та сполучений iPhone.

У sideload-збірці в списку є «FlashGram на цьому iPhone». Менеджер пакує встановлений застосунок на запит, зберігає ідентичність підпису й використовує новіші профілі для його Bundle ID та розширень. Результат можна встановити поверх поточної копії або зберегти у «Файли». Для встановлення потрібен файл сполучення цього iPhone.

Пункт облікового запису Apple ID виконує локальний вхід через SRP-6a та двофакторну автентифікацію (код із довіреного пристрою або SMS) з одноразовими заголовками Anisette v3 (за замовчуванням публічні сервери SideStore `https://new.ani.sidestore.io` з можливістю перемикання на пресети або власний URL сервера Anisette v3 у налаштуваннях; пароль ніколи не зберігається і не передається на сервер Anisette). Оркестратор провіжнингу автоматично перевіряє або випускає сертифікат `IOS_DEVELOPMENT` (із діалогом відклику старого сертифіката при ліміті `7460`/`7461`), реєструє цільовий UDID пристрою, створює або оновлює App ID та App Groups для основного бандла й розширень і зберігає завантажені `.mobileprovision` та пару ключ/сертифікат у локальне сховище матеріалів перед підписом. Ручний імпорт `.p12`, `.mobileprovision` і `.rppairing` також залишається повністю доступним.

Опція автоматичного поновлення повторно підписує збережені копії та поточний встановлений FlashGram зі строком до 48 годин: за наявності активної сесії Apple ID та увімкненого автопровіжнингу вона попередньо завантажує свіжі профілі з порталу Apple, а інакше використовує свіжіші імпортовані профілі. Перевірка запускається після імпорту матеріалів, при поверненні до застосунку або коли iOS виділяє час для фонового завдання й відкриває доступ до захищених ключів. Поновлені копії з’являються в бібліотеці й журналі. Встановлення копії запускається окремо з Signing Manager. [Фонові завдання iOS](https://developer.apple.com/documentation/backgroundtasks/bgprocessingtask)

Історичний стан від 2026-11-18 наведено нижче.

## Що вже написано

- Signing Manager UI: registration/menu, library/details, original export/removal,
  Settings, Certificate Manager, expiry planner/reconciler, localization `en/uk/ru/ar`.
- Імпорт матеріалів: bounded coordinated reads, PKCS#12 у пам'яті, перевірка
  certificate/private-key correspondence, protected profiles, injected Keychain.
- IPA pipeline: original preservation, bounded ZIP inventory, entitlements/profile
  compatibility, workspace/reinspection, nested/signing підготовка.
- Hash/CMS: CodeDirectory/Mach-O hash cores, fat inventory, detached CMS binding,
  DER/hash-agility, same-signer-DER policy.
- Certificate policy: unauthenticated leaf purpose/Team ID/date gates.
- Apple trust: embedded SHA-256-pinned roots/WWDR G3/G6, public `SecTrust`,
  anchors-only, BasicX509 + revocation, positive response required, 60-second
  evidence deadline, exact chain/leaf/intermediate/anchor/issuer pairing.
- Music/player/Voice/Messages/Interface features: написані раніше, native
  acceptance ще не виконана.

## Що перевірено на Windows (CLI/Python only)

- `python -m unittest discover -s build-system/Make/tests` — 98 tests, OK, 1 skip.
- `python -m unittest discover -s FlashGram/Strings/tests` — 17 tests, OK.
- `python FlashGram/Strings/check.py --strict` — 0 errors, 0 warnings.
- `python build-system/Make/PostboxImportCheck.py` — OK.
- Apple trust assets checker — 5 public certificates, 3 anchors, 2 WWDR, OK.
- CMS fixtures — 15 controls, 21 signed negative cases, 43 blobs, OK.
- Developer-certificate fixtures — 7 controls, 22 signed negatives, 29 blobs, OK.
- PKCS#12 fixtures — 7, OK; audio fixtures — 4, OK.
- `git diff --check` — OK; whitespace у нових файлах — OK.

Ці перевірки **не** компілюють Swift і не виконують `SecTrust`, revocation,
provisioning, signing, installation чи UI.

## Перший запуск на Mac

```sh
python3 build-system/Make/MacBookAcceptance.py \
  --configurationPath build-system/flashgram-configuration.json \
  --xcodeManagedCodesigning --buildNumber 10001
```

Очікувані нові етапи:

- `signing-apple-trust-assets-python-only` — offline перевірка embedded DER;
- `signing-core` — разом із `GGSigningAppleCertificateTrustTests`.

Якщо Swift не компілюється, виправляти спершу trust/CMS bridging та availability,
а не послаблювати перевірки. `SigningFixtureError.stalled` — провал, не rejection.

## Що ще не доведено

- Компіляція `GGSigningCoreTests`, `GGSigningAppleCertificateTrustTests`,
  `GGSigningMaterialsTests` та інших native suites.
- Позитивний `SecTrust`/OCSP/CRL path із реальним Apple-issued developer leaf.
- Authenticated per-bundle profile CMS, membership SAME signer DER.
- Resource seals, nested/executable/entitlement/package policy, independent full
  IPA verification.
- Free Apple account auth/2FA/Personal Team provisioning.
- Nested signer, repack/export, serial jobs/history/`Resign All`.
- Installation/update/self-refresh, device/runtime/visual acceptance.
- Повний зовнішній music playback, Whisper accuracy, gallery subtitles.

## Порядок продовження

1. Mac: native compile + `signing-core`; виправити підтверджені compile defects.
2. Позитивний trust path із реальним developer leaf; переконатися, що WWDR
   generation справді G3/G6, інакше додати pinned generation, не fallback.
3. Authenticated profile CMS → resource seals → nested/executable/entitlement/
   package policy → independent full verifier.
4. Production auth/2FA/provisioning → signer → verification → repack/export →
   serial jobs/history/`Resign All` → expiry reminders.
5. Окремо installation/update/self-refresh; не змішувати з signing success.
6. Потім panic/full music/gallery Whisper та фінальний build/UI/visual acceptance.

## Важливі межі

- Trust evidence не є authenticated profile, whole-IPA validity, signing success
  чи installation success.
- Відсутність revocation/невідомий WWDR generation/мережа без explicit
  `.allowed` — fail closed.
- CMS candidates не стають anchors; `signingTime` не є TSA timestamp.
- Не називати написаний, але не виконаний native код «працюючим».
