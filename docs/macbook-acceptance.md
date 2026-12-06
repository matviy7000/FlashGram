# Перевірка попередніх змін Telegram на MacBook

Цей чекліст охоплює музику/плеєр/офлайн, Whisper, переклад, приватність,
шаблони, оформлення, локальну бібліотеку та Certificate Manager. **Це план перевірки, не звіт
про успішні iOS-тести.** Збірка, native suites, робота на iPhone та перегляд
записаних кадрів — окремі результати. Правила репозиторію: [CLAUDE.md](../CLAUDE.md)
і [AGENTS.md](../AGENTS.md).

## 1. Підготовка

- [ ] На Mac перенесено **весь поточний робочий стан**, включно з untracked
  файлами. Самого `git pull` недостатньо: нові функції ще не закомічені.
  Не скидати чужі зміни та не передавати приватні configuration/codesigning файли.
- [ ] Apple Silicon Mac, native arm64 Python 3.9+, повний Xcode з установленими
  SDK, Command Line Tools і прийнятою ліцензією. Актуальні pins — у
  `versions.json` (на момент написання: Xcode 27.1, Bazel 9.2.0).
- [ ] Установлено simulator runtime **iOS 26.5** і device type **iPhone 17**:
  окремі iOS suites закріплені саме за ними. Новіший runtime не є автоматичною
  заміною. Не змінювати runners навмання, щоб приховати помилку середовища.
- [ ] `ffmpeg` і `ffprobe` доступні у PATH для synthetic audio fixtures та відео;
  Python Pillow — для `tools/animation_sheet.py`. Audio fixture `--check`
  перевіряє CLI-декодер/файли, **не** відтворення застосунком.
- [ ] У Python є `cryptography` для PKCS#12 та CMS fixture `--check` (fixtures створені
  версією 50.0.0). Сім відкритих synthetic keys/certificates — **не Apple
  credentials**. Перевірка читає їх без регенерації, мережі чи системного Keychain;
  вона не замінює native `SecPKCS12Import` або challenge sign/verify.
- [ ] Приватний build configuration gitignored або поза репозиторієм,
  `bundle_id = com.local.telegram`, власні справжні Telegram `api_id`/`api_hash`.
  Не використовувати upstream appstore configuration як особистий config,
  не вигадувати credentials і не вставляти їх у звіт.
- [ ] Для local codesigning існують `profiles/` і `certs/`, матеріали справжні.
  Наявність директорій сама по собі нічого не доводить. Підроблені профілі з
  довгою датою expiry не є Apple provisioning.
- [ ] Погоджено окремий симулятор для UI та тестові Telegram accounts A/B.
  Агент не перевстановлює, не стирає й не замінює застосунок на особистому або
  спільному симуляторі без явного дозволу. Runtime-перевірки logout/removal
  виконувати лише на тестових даних.

## 2. Автоматичний запуск

Із кореня репозиторію, зі своїми gitignored configuration та local матеріалами:

```sh
python3 build-system/Make/MacBookAcceptance.py \
  --configurationPath build-system/flashgram-configuration.json \
  --codesigningInformationPath build-system/flashgram-codesigning \
  --buildNumber 10001
```

`10001` — приклад; для ручного встановлення вибрати новий build number, більший
за встановлений. Runner не встановлює Telegram або застосунок на iPhone;
Bazel iOS runners встановлюють **test bundles на симулятори**. Повна збірка
виконується останньою, щоб отримати свіжий `Telegram.ipa` після тестів.

Якщо simulator build не потребує ваших device certificates, можна замінити
`--codesigningInformationPath …` на `--xcodeManagedCodesigning`. Це лише режим
конфігурації для simulator checks: він **не доводить** можливість підписати
Telegram на Personal Team або встановити його на iPhone. Цей шлях resolver
повертає порожній `aps-environment`; device capabilities треба перевіряти окремо.

Підтримано також `--gitCodesigningRepository`, `--gitCodesigningType development`
та, за потреби, `--gitCodesigningUseCurrent`. Пароль репозиторію має бути лише
в локальній environment variable `TELEGRAM_CODESIGNING_GIT_PASSWORD`, не в команді
або логах. `--gitCodesigningUseCurrent` не завантажує нові профілі.

`--overrideXcodeVersion` додавати лише свідомо для іншої версії Xcode і зазначити
це у звіті: він обходить перевірку pin, а не виправляє SDK/runtime compatibility.
Runner не змінює code signing materials і не створює commit/push; Make.py
створює свої звичайні generated configuration/build/cache файли.

### Що запускається

| Етап | Реальне покриття / обмеження |
| --- | --- |
| Python build/runner tests, strings tests, strict localization check | Статичні guards та orchestration; не Swift compilation |
| Postbox import guard, audio, PKCS#12, CMS, developer-certificate та Apple trust-assets fixtures `--check`, `git diff --check` | Межі імпортів, CLI/Python synthetic assets, незалежні CMS oracles та offline перевірка embedded public Apple CA/WWDR DER, whitespace; не Swift/`SecTrust`/revocation |
| `//FlashGram/Features/SigningManager:GGSigningCoreTests` | ZIPFoundation/Apple decompression, inventory, entitlements/preflight/workspace/storage, Mach-O hashes, незалежна public Security CMS binding та pure pinned-Apple-CA result gate; не виконаний `SecTrust`/revocation і не повна перевірка IPA |
| `//Tests/AllTests:AllTests` | Зареєстровані host suites: settings, shared values, музика, player ownership/shutdown, Whisper models тощо; **не всі iOS-тести репозиторію** |
| `//FlashGram/Features/SigningManager:GGSigningMaterialsTests` | Native Security на synthetic PKCS#12, key/certificate challenge, injected atomic Keychain client, protected profile store/recovery, обидві view models, одноразові Files/export tokens, UIKit presentation у test-process window. Не справжній Files provider, Apple trust/provisioning/signing чи користувацький Keychain |
| `//FlashGram/Features/Music:GGMusicTests` | Реальна бібліотека, scan/download/copy і library-generation cancellation |
| `//submodules/MediaPlayer:UniversalMediaPlayerTests` | Реальний app decoder/renderer та player lifecycle; synthetic audio |
| `//FlashGram/Features/Voice:GGVoiceTranscriptionTests` | Postbox transcript codec/attribute merge; **не реальне розпізнавання Whisper** |
| `//FlashGram/Features/Messages:GGMessagesComposerTests` | Вставлення шаблонів у справжній composer |
| `//FlashGram/Features/Interface:GGBadgePackageTests` | Package round-trip, malformed input та UIKit image decoding |
| `//submodules/Postbox:PostboxTests` | Media references/attribute invalidation у реальному Postbox |
| Повний `Make.py build`, `debug_sim_arm64` | Увесь Telegram, у тому числі Whisper C/C++ bridge та feature integration; не device signing |

Runner продовжує після невдалого етапу, зберігає його failure й повертає ненульовий
exit code. Ctrl+C позначає решту як `not_run`. У приватній scratch-директорії
поза репозиторієм будуть `summary.json`, поетапні `.log` та, після успішної
збірки, `artifacts/Telegram.ipa`. Перед UI перевіркою:

- [ ] Кожен обов'язковий етап завершився; у логах справді виконані test cases,
  немає build-only результату, нуля тестів або пропущеної обов'язкової перевірки.
- [ ] У signing suite виконані deflate regressions для empty/full final chunk,
  truncated/non-final EOF/trailing payload та shared metadata budgets.
  `SigningFixtureError.stalled` — **провал**, не успішний rejection.
- [ ] У `signing-core` виконані `GGSigningCoreTests`, `GGSigningProfilePreflightTests`,
  `GGSigningOriginalPreflightTests`, `GGSigningOriginalWorkspaceTests`,
  `GGSigningMachOSectionTests`, `GGSigningCodeDirectoryIntegrityTests` та
   `GGSigningMachOHashIntegrityTests`, `GGSigningCMSBindingTests` та
   `GGSigningCMSGrammarTests`, `GGSigningAppleCertificateTrustTests`, без skipped/zero-test
  результату. Workspace cases включають real deflate, точні bytes/hashes/permissions,
  XML/DER/all-slice preservation, Unicode spelling, aliases, budgets/disk overflow,
  cancellation, lease reentry/expiry, CRC/final-hash tampering, symlinks і cleanup/recovery.
  Storage cases включають existing/dangling export destinations, hash-failure cleanup,
  source symlinks, replaced app-owned root, private directory permissions та точні
  boundary/overflow значення copy reserve. Це написані, **ще не виконані Swift-тести**.
  Mach-O section cases включають 32/64-bit command width, truncated tables,
  section/segment/slice containment, VM overflow, zero-fill exceptions та
  relocation ranges, включно з 32-bit VM end, який помилково вміщується в UInt64.
  Equivalent ZSign audit inputs мають fail closed; це не verifier.
  CodeDirectory cases включають незалежні SHA-1/SHA-256/truncated/SHA-384 `abc`
  vectors і golden serialized directory, усі підтримані versions, 4/16 KiB та
  unpaged hashing, exact partial pages, special-slot presence/raw-byte tampering,
  truncation/offset/string/table/coverage gates, cancellation та cumulative budgets.
  Це **лише hash-integrity core**, ще не скомпільований і не виконаний на Apple host.
  Caller-provided range core не доводить whole-Mach-O coverage. Окремий читач
  `GGSigningMachOHashIntegrity` сам визначає LC_CODE_SIGNATURE boundary, перевіряє
  всі fat32/fat64 slices і primary/alternate directories, exact embedded slots,
  duplicate/overlap/misplacement/zero-padding, CPU/subtype correspondence, encryption
  gates та cumulative budgets. Однаковий CPU з різними subtypes дозволений;
  duplicate CPU/subtype — ні. Усі ці Swift cases **ще не виконані**.
  Hashes не автентифікують metadata CodeDirectory без CMS; ad-hoc і невалідний CMS
  fixture навмисне можуть дати hash evidence. Немає UI integration/verified статусу,
   Apple trust/revocation, resource-seal interpretation чи повної
   executable/entitlement/alternate-directory policy. Читач не є full verifier.
- [ ] Окремий `signing-cms-fixtures-python-only` виконав `generate_cms.py --check`
  без regeneration: 15 controls, 21 signed negative cases, 43 hash-pinned public
  blobs. Python незалежно декодує DER/X509 та перевіряє RSA/ECDSA підписи; ephemeral
  private keys не збережені. Це **не виконання Swift/Security**.
- [ ] Окремий `signing-apple-trust-assets-python-only` перевірив п'ять embedded
  public Apple CA/WWDR DER: SHA-256 pins, CA basic constraints/key usage, self-issued
  roots, WWDR-to-root підписи, issuer pairing, pinned дати й Apple WWDR marker.
  Це offline asset integrity; **не `SecTrust`, OCSP/CRL, Apple developer
  certificate/team чи provisioning**.
- [ ] Native CMS suites реально виконали RSA/SHA256 та EC P-256/384/521 controls,
  thin/fat hash→CMS шлях і всі signed negatives з exact error gates. Перевірити
  primary exact-byte SHA256 binding, full-digest v2 для кожного alternate,
  optional v1 XML у hashType order, metadata rewrite/transplant, later-slice failure,
  signer ambiguity та exact same certificate DER між slices. DER/SET order,
  duplicate certificates/attributes, BER/length/suffix/unsupported grammar,
  XML entities/duplicate keys/base64 pad bits, size/node/cumulative-work budgets і
  cancellation мають свої regressions. CMS candidates — не authenticated chain;
  signingTime — не TSA timestamp і не змінює expiry/trust time. Ці Swift suites
  **написані, але ще не скомпільовані й не виконані**; CMS binding не закриває
  Apple anchor/purpose/Team ID/profile eligibility, revocation, resource rules,
  executable/entitlement/package policy та не публікує UI `verified`.
- [ ] `GGSigningAppleCertificateTrustTests` реально виконані: pinned assets,
  exact all-slice signer DER, chain count/leaf/intermediate/anchor/issuer pairing,
  positive+future revocation, leaf/CA expiry, 60-second deadline, invalid clocks,
  budgets/cancellation та main-thread/worker gate. Це pure result gate; жоден
  case не доводить позитивний `SecTrust`, OCSP/CRL, Apple-issued certificate,
  authenticated profile membership чи IPA validity. Positive trust path лишається
  неперевіреним до Mac з `.allowed` network та реальним developer leaf.
- [ ] У `signing-materials-ios` виконані `GGSigningMaterialsTests`,
  `GGSigningMaterialsViewModelTests`, `GGSigningLibraryViewModelTests` та
  `GGSigningControllerTests` та `GGSigningImportPickerTests`; немає skipped/zero-test результату. Особливо:
  password retry без add, committed removal + failed refresh/cleanup,
  preflight усього recovery set, no-I/O-before-Add, stale Files/export callbacks,
  import cancellation без delegate callback (UI reenabling publication),
  відкладений Files result до завершення sheet dismissal, invalid/multiple/remote
  selection, owner dismissal під full-screen/export overlay і navigation container dismissal.
  Ці тести написані на Windows, **ще не скомпільовані й не виконані на iOS**.
- [ ] Відсутність runtime, certificates, SDK або інструмента записана як blocker,
  не як успішний чи «непотрібний» тест.
- [ ] Взято IPA саме цього успішного build: `artifacts/Telegram.ipa` або свіжий
  `bazel-bin/Telegram/Telegram.ipa`. Не брати `Telegram_archive-root` чи перший
  файл, знайдений у `bazel-out`: вони можуть містити іншу/стару конфігурацію.

Логи **UNREDACTED**: Make/Bazel можуть вивести paths, identifiers і build defines.
Не завантажувати всю директорію чи IPA автоматично. Для передачі спочатку
переглянути й видалити `api_hash`, tokens, passwords, private-key materials,
UDIDs, account identifiers та особистий контент. `summary.json` не містить
команд/значень config, але теж потребує перегляду.

## 3. Музика та shared player

Використати власний тестовий канал із кількома короткими аудіофайлами та два
тестові accounts A/B. Для offline regression — WAV, OGG/Opus, AAC/M4A та round
MP4; додатково довший трек для seek/background. Не використовувати захищений
контент чи приватні повідомлення як публічні fixtures.

| ID | Дія | Очікуваний результат |
| --- | --- | --- |
| M1 | Відкрити нижню кнопку «Музика», пусту бібліотеку, створити/перейменувати playlist, пошук | Окремий tab без зламаних стандартних tabs; стан збережений після restart |
| M2 | Add Channel → scan → вибрати 1–2 треки → Import Selected | Початковий selection порожній; лише вибрані metadata імпортовані; audio download не починається сам |
| M3 | Повторити scan/import, Cancel/Back, network failure → retry; канал із protected content | Без дублікатів, прихованого success і stale callback; protected content не копіюється |
| M4 | Download Selected: погодитися/скасувати; offline/low disk/network failure; повторна спроба | Лише підтверджені файли, точні progress/failure, немає partial файлів із статусом Offline |
| M5 | Завантажити, **на iPhone увімкнути airplane mode**, перезапустити й програти кожен формат до кінця | Файл справді читається offline; не залежить від Telegram stream/cache; правильні duration, звук, EOF |
| M6 | Play/Pause, Previous/Next, seek на початок/середину/кінець, shuffle, repeat off/one/all | UI відповідає shared MediaManager; queue order/EOF/repeat працюють; немає подвійного звуку |
| M7 | Музика → voice/round message → музика; повторно швидкі Play/Pause/Next | Одна узгоджена audio session; старий player не керує новим і не зупиняє його late callback |
| M8 | Locked screen, background, Control Center/headset controls; interruption/route change | Відтворення і metadata відповідають стану; resume/pause без зависання чи audio-session витоку |
| M9 | Під час download/picker/confirmation/playback: A → B; змінити/видалити playlist; Back → повернутися | Account-scoped music files; старе підтвердження не застосовується до нової library generation/account |
| M10 | Remove Offline/Remove Selected/Delete Playlist під час playback і Cancel confirmation | Видалення лише після дозволу; reader shutdown/read leases завершені; чужа queue/files не пошкоджені |
| M11 | Прибрати тестовий account під час активної операції | Старі callbacks не відновлюють бібліотеку/файли; account B незмінний |
| M12 | Spotify/Apple Music/SoundCloud/YouTube Music link; Cancel consent, invalid host, offline | Чесний embed/preview notice, згода перед third-party відкриттям; не обіцяти повний catalogue playback |

**M12 не закриває вимогу повного зовнішнього playback.** Поточний
`GGMusicServices.swift` використовує official embeds/previews, а не завершену
API/catalogue/full-playback інтеграцію. Цю вимогу залишити відкритою незалежно
від успішних тестів локальної музики.

## 4. Whisper та переклад

| ID | Дія | Очікуваний результат |
| --- | --- | --- |
| W1 | Розпізнавання без моделі: відхилити download prompt | Немає неявного download або Premium вимоги для локального voice/round Whisper |
| W2 | Підтвердити download; перевірити failure/network interruption/relaunch | Модель small multilingual Q5_1 поза IPA; bytes/hash перевірені; partial не стає ready |
| W3 | На iPhone з готовою моделлю й локальним media, airplane mode: український/англійський voice та round video | Реальне локальне розпізнавання, auto language; немає cloud fallback. Занотувати duration, wall time, пам'ять/thermal state |
| W4 | Silence/corrupt audio, cancel, Back, reuse іншої bubble, A → B, паралельні requests | Явні errors/cancel; stale transcript не вставляється в інше повідомлення; owner cancellation scoped |
| W5 | Word bubbles, tap-to-seek, quote; emoji/UTF-16; Original ↔ translation; повторне відкриття | Timings належать оригіналу, немає seek по translated ranges; codec зберігає текст/derived attributes коректно |
| W6 | Вхідний/вихідний переклад на account без Business/Premium; unsupported language/network failure; змінити draft під час запиту | Передбачені free paths працюють; error не маскується; старий результат не перезаписує новий draft і не надсилає його |

Для W3 підготувати consented короткі записи з відомим текстом і порівняти
transcript вручну. Synthetic tones і codec tests не вимірюють точність Whisper.
Gallery subtitles зараз залишаються окремим Apple Speech/Telegram Premium
шляхом: успіх voice/round Whisper не доводить безкоштовні gallery subtitles.

## 5. Приватність, шаблони та оформлення

| ID | Дія | Очікуваний результат |
| --- | --- | --- |
| P1 | Profiles Standard/Private/Work на A; вручну змінити toggle; restart; перейти B | Preset застосовує реальні account settings; manual overrides не відновлюються самі; B незмінний |
| P2 | Із другого тестового account перевірити read receipts/story views/typing/online та exceptions/read-on-action | Реальні мережеві ефекти відповідають switches; опис «приховано» не вважати доказом приватності |
| P3 | Delay-send: cancel/зміна draft; blocked messages; protected folder/chat, autolock, account-switch auth | Передбачена політика без непогодженої відправки або обходу auth; тестовий контент не відкривається після lock |
| P4 | Privacy → Traces → Diagnostics; змінити ghost mode, exceptions, A/B | Лише switches/лічильники, без message text, chat/contact names або секретів у UI/settings/logs |
| P5 | Panic button: знайти entry point і перевірити погоджену дію лише на тестових даних | Вимога не закрита: у поточному source review entry point/реалізацію не підтверджено; не підміняти звичайним lock |
| T1 | Створити/редагувати/видалити template; account без Business; restart | Локальні шаблони, bounds/errors, без Business/Premium dependency |
| T2 | Вставити template у порожній/nonempty rich-text draft, у selection, з emoji/entities; Cancel; A/B | Правильні UTF-16 offsets/entities/selection; не знищує чужий draft і не надсилає автоматично |
| A1 | Welcome/Settings/композер/головна іконка; 12 AyuGram alternatives, переключення й reset | Telegram branding/default icon збережені; усі alternatives показуються й працюють |
| A2 | Mask import/studio/gallery: valid/malformed assets, cancel, повторне відкриття | Без decoder crash/path escape; результат лише після підтвердження; попередні assets незмінні |
| A3 | Badge package import/export/studio; malformed images/names, cancellation | Package round-trip; захищений decoding; Telegram badge/default не втрачений |
| A4 | Light/Dark, українська/англійська, арабська RTL, великий Dynamic Type, VoiceOver, Reduce Motion | Без clipping/overlap/raw localization keys; controls доступні й не залежать лише від кольору |

Panic button, full external playback та gallery subtitles не можна позначати
готовими, якщо вони відсутні або працюють тільки через інший механізм.

## 6. Signing Manager: локальна бібліотека, inventory та materials

Для import використовувати дозволений IPA власного тестового застосунку,
варіант із extension/framework та unsigned/synthetic fixtures. Зберегти SHA-256
original до/після операцій; malformed файли тримати лише в test scratch.
Для Certificate Manager почати з public synthetic fixtures у
`FlashGram/Features/SigningManager/IOSTests/Fixtures/`; справжні матеріали
використовувати лише свої, після дозволу на запис/видалення в app-owned Keychain.
Не переносити `.p12`, passwords/private keys, profile bytes чи Apple credentials
у screenshots/logs/репозиторій. Самі PKCS#12/password файли застосунок не зберігає;
Swift String/Data не гарантують zeroization пам'яті.

| ID | Дія | Очікуваний результат |
| --- | --- | --- |
| S1 | Settings → окрема кнопка Signing Manager; додатковий menu entry; кожен розділ і Back/Done | Навігація працює, Telegram UI збережений; empty/loading/error не маскуються |
| S2 | Files/local/iCloud IPA → confirmation → Cancel/swipe dismiss/Done; missing/offline URL; знову import → Add to Library | До Add зберігається лише URL і показується filename: немає coordinated read, copy, unpack, metadata/icon parsing чи staging. Лише після Add починаються I/O/inventory/commit; cancellation чистить власний staging, original незмінний |
| S3 | Valid IPA, nested appex/framework/dylib, encrypted Mach-O, missing/Assets.car-only icon | Bundle inventory/metadata відповідають файлу; fallback icon допустимий; encryption warning; не вигаданий signer |
| S4 | Missing/expired embedded profile; різні TeamIdentifier та ApplicationIdentifierPrefix | Profile metadata позначені unverified; Team ID ≠ prefix; imported signature лише Unsigned/Unknown, installation Unknown, lastSigning відсутній |
| S5 | Duplicate import; restart; швидкі повторні Add/Done; background під час аналізу | Без overwrite/двох workers/stale UI; interrupted analysis не комітиться; committed entry після restart існує |
| S6 | Malformed ZIP/CMS/Mach-O, truncated deflate, CRC mismatch, aliases/traversal/link, ZIP64/encrypted/split ZIP, oversized archive/file/metadata | Явний bounded failure без freeze/crash; нічого не витягнуто за library root; лише власний staging очищений |
| S7 | Low disk/import/export cancellation, unavailable iCloud file | Явна помилка, original/source незмінний; немає часткового success чи недостовірного progress |
| S8 | Export Original у Files/local/iCloud; cancel picker; повторити; hash compare; закрити менеджер під picker і швидко відкрити знову | Окрема копія з тим самим SHA-256; це **original, не newly signed IPA**. Binding nil/background не видаляє джерело, яке Files ще копіює; лише matching delegate/dismantle callback звільняє конкретний Export.id один раз. Новий екран не показує старий export; stale callback не прибирає новий |
| S9 | Remove → Cancel/Confirm; інший entry; A → B | Лише підтверджений entry видалений, source IPA незмінний; signing library app-owned, спільна між Telegram accounts |
| S10 | Developer Profile/Resign/History/Settings | Apple account auth/2FA/provisioning, resign, history/install чесно unavailable; жодних fake account/quota/success records. Manual Certificate Manager і локальні date-only reminders не замінюють Apple login чи signing |
| S11 | Certificate Manager → `.p12`/`.pfx` → password → checking → review; wrong password → retry; Cancel/swipe dismiss/background | Один sheet без dismiss/re-present race. До explicit Import ключ лише в пам'яті, Keychain add відсутній. Помилка generic/redacted; cancel/close відкидає late результат і прибирає password/prepared identity |
| S12 | Synthetic RSA/EC, empty password, certificate-only/weak/mismatched key, damaged/oversized container | Лише підтримуваний private key з challenge-verified correspondence переходить у review. Це **не Apple trust, revocation, CMS verification чи signing eligibility** |
| S13 | Explicit Import certificate; duplicate; restart; device lock/unlock; failure/retry | Scoped atomic generic-password JSON record, WhenUnlockedThisDeviceOnly, synchronization false; не plaintext password/PKCS#12 file. Duplicate не замінює ключ; locked Keychain не чиститься. Реальний системний Keychain потребує окремої consented device перевірки |
| S14 | Review/import `.mobileprovision`: matching/unrelated certificate; certificate видалений між review та Import | Original CMS bytes, fingerprint/hash correspondence повторно перевірені при commit; невідповідний profile не записаний. `cmsVerified = false`, Team ID ≠ App Identifier Prefix; certificate removal не видаляє profile автоматично |
| S15 | Certificate/profile details: known/unknown dates, >3 дні, 1–3 дні, <24 години/expired | Зелене/жовте/червоне expiry з текстом, не лише кольором; public certificate dates на iOS 18+, раніше Unknown. Expiry — не signature validity і не install/signing result; clock refresh та Dynamic Type перевірити окремо |
| S16 | Remove certificate/profile → Cancel/Confirm; failure; A/B; unavailable survivor при refresh | Лише explicit confirmed removal; інші rows/source bytes незмінні. Atomic removal залишається committed при failed refresh/cleanup; показано known survivors і reload error, повторні destructive actions заблоковані до reload. Refresh не повторює remove |
| S17 | Restart із test-owned abandoned UUID staging; unknown name/UUID regular file/link; cleanup failure | Recovery спочатку перевіряє **весь** staging set; unknown/link не допускає жодного deletion. Known abandoned work прибирається; cleanup після committed rename не повертає видалений row у library |
| S18 | Full-screen picker/overlay, details push/pop, whole-manager dismissal, background/re-entry, late picker callback з минулого екрана; Cancel/swipe імпортного picker без delegate result | Overlay/navigation не закривають owner models. Completed owner dismissal закриває їх один раз, у тому числі під overlay; cancelled interactive dismissal не закриває. Files result потребує matching одноразового selection token; старий/повторний callback не починає I/O чи review нового екрана. Імпортний native picker відкриває URL **in place, asCopy: false**; result приймається лише після sheet dismissal, Cancel/swipe повертає доступність import buttons. Не має бути двох sheet одночасно |
| S19 | Native `GGSigningProfilePreflightTests`: exact app/appex selections, profile metadata, Boolean/string/array grants, wildcard boundaries, nested order, hostile inventory | Це negative metadata gate: немає first-profile fallback, union grants, stripping чи автоматичного переписування identity/groups; unsupported shapes блокують preflight. Навіть без blockers потрібні original reinspection та незалежна cryptographic verification |
| S20 | Native `GGSigningOriginalPreflightTests`: hash-checked original, XML/DER, усі Mach-O slices, tampering, budgets/cancellation, unsupported formats | SHA-256/size перевірено **до** розбору приватної копії; bounded ZIP/CRC/inventory повторено. Existing values збережені точно, включно з Unicode bytes та array order; єдиний дозволений downgrade — explicit `get-task-allow: true → false`. Original/metadata не записуються; temporary copy чиститься після success/failure/cancel. Це не signature verification, signing result чи install |
| S21 | Native `GGSigningOriginalWorkspaceTests`: та сама приватна копія → exact per-bundle gate → bounded unpack → callback → cleanup | Повне дерево має original file bytes/SHA-256 і порядок nested targets; executable targets позначені без archive-supplied permissions. 0700 directories/code, 0600 resources; original і committed metadata незмінні. Callback не викликається при incompatible/encrypted/tampered/aliased/budget/cancel failure. Lease одноразова, після callback expired; cleanup failure не повертає completed preparation |
| S22 | Native storage/workspace symlink, failed-export і disk-space regressions | Існуючий файл чи dangling link при failed exclusive export не видаляється/не truncate; hash-failed власна копія прибирається. Source links, replaced app-owned root і extraction ancestor/final links відхиляються; сторонні target bytes незмінні. ENOENT cleanup — no-op, dangling cleanup link — error. Overflow/недостатній reserve не створює export і не комітить import |
| S23 | Settings → Expiry Reminders; initial off, explicit opt-in → grant/deny/error; iOS Settings → revoke/allow → Refresh | Немає permission prompt до opt-in; persisted лише Boolean. Denied/error opt-in не зберігається, повторний prompt лише після нового explicit opt-in. Збережена згода окрема від поточного OS permission; немає автоматичного renew/sign/install |
| S24 | Native planner/request regressions: known/unknown/past dates, 3/2/1/0, fractional expiry, DST, duplicate IDs, malformed request | UTC Gregorian absolute intervals по 86 400 s, round-up до секунди; unknown/past/missed не replay. Invalid IDs/kinds/dates/milestones відхиляються. Certificate dates на старих iOS Unknown; profile CMS unverified. План не доводить delivery/trust/signature validity |
| S25 | Native injected reminders: opt-out під permission/add; material reload під permission grant/deny/error; off→on під старим callback | Один serial reconciler; лише новий toggle змінює permission intent, матеріали змінюють schedule revision. Пізній результат не повертає opt-out; uninterruptible add drain-иться і прибирається. Latest snapshot визначає дати/IDs |
| S26 | Native material-event integration: review/cancel, explicit import/remove, close, failed mutation/refresh | Review не emits commit; лише success mutation emits upsert/remove до generation guard. Confirmed removal не губиться після close/failed refresh. Close/failed load не emits empty snapshot; complete snapshot emits лише після successful load |
| S27 | Native injected cleanup/capacity: shared queue 64, own limit 32, foreign queue growth, dropped add, failed pending/delivered removal, unknown snapshot | Earliest deadlines first, foreign identifiers ніколи не видаляються. Incomplete store зберігає existing reminders; confirmed removal scoped. Failed cleanup не показує Off/Scheduled, actual remaining pending count відомий; tombstone retained до retry. Shared queue checks не є atomic reservation |
| S28 | Лише з дозволу користувача: реальні permission/delivery, opt-out/remove/restart, Telegram push поруч; Light/Dark/Dynamic Type/Reduce Motion | Generic title/body без material/account names, userInfo, badge, categories/thread replacement. Telegram delegate/notification categories не змінюються. OS може затримати/приглушити alerts; pending request ≠ delivery. Не міняти дату пристрою заради тесту; майбутні test-owned dates задавати тільки в окремому native fixture |

Inventory budget 32 MiB спільний для metadata inputs усіх bundles/slices;
serialized metadata має окремий 4 MiB limit. Це **не** виміряний peak RSS:
на iPhone додатково виміряти memory/CPU/time під hostile та near-limit IPA,
особливо Foundation plist decoding. Успіх малих synthetic fixtures не доводить
безпеку максимально дозволених архівів.

Expiry UI і локальний p12/private-key matching вже написані, але native/runtime
acceptance ще відсутній. Injected IPA/model tests не декодують реальний IPA і не
доводять поведінку Files/iCloud; UIKit tests не показують SwiftUI transition frames
чи interactive dismissal жестом. Нові binding/delegate regressions перевіряють
збереження exact request до `onDismiss`, обидва порядки `onDismiss`/`dismantle`,
перевагу Cancel над пізнім provider result і відсутність запису SwiftUI bindings
із `dismantle`; вони ще не скомпільовані й не виконані на iOS.
S2/S8/S11/S18 потребують реального provider/UI.

**Expiry reminders написані, але native/runtime acceptance ще відсутній.**
`GGSigningExpiryPlanTests` входять у `signing-core`; `GGSigningExpiryRemindersTests`
та event assertions `GGSigningMaterialsViewModelTests` — у `signing-materials-ios`.
Injected client не торкається реального notification center й не доводить системні
permission/delivery, ordering removal completion або shared-queue behavior iOS.
Після fake removal повторно читається queue: підтвердження actual system behavior
і відсутності конфлікту з Telegram потребує S28. Застосунок змінює лише власний
namespace `com.local.telegram.gg.signing.expiry.v1.`; persisted preference —
`com.local.telegram.gg.signing.expiry-reminders-enabled.v1`. Reminders app-owned,
не account-scoped; scheduling refresh лише при відкритті/foreground цього менеджера,
material events чи explicit Refresh. Немає background renewal або signed-output expiry.

**Original entitlement preflight написаний, але native suite ще не запущено.**
`GGSigningStorage.preflightOriginal` створює лише app-owned staging copy,
повторно розбирає original IPA та звіряє весь inventory із committed metadata.
Значення entitlement-ів існують лише в пам'яті. Saved inventory лишається
key-only; звичайний Import/Export Original не підмінений цією суворішою policy.
Source globs і runner coverage перевіряються Python-тестом; це не compilation.

Прийнята narrow policy: UTF-8 XML plist з Boolean/string/string-array,
без duplicate keys, arbitrary DTD/entity expansion, comments/CDATA чи unknown
types. Binary/UTF-16 entitlement payload відхиляється без guessing. DER — лише
version-1 wrapper `0x70`, dictionary `0xb0`, sequence entries, UTF8String,
canonical Boolean і string-array; BER/nonminimal lengths, unknown versions/tags,
duplicate keys та trailing bytes відхиляються. Якщо XML і DER присутні — їхні
typed values повинні точно збігатися. DER-only читається окремо (порожній XML
key inventory не дозволяє пропустити existing values). Усі slices одного binary
повинні мати однакові values і presence XML/DER/signature; framework/dylib навіть
з explicit empty entitlement slot відхиляється. Інші законні Apple formats можуть
бути unsupported; synthetic decoder tests не доводять Apple interoperability.

**Original workspace теж лише підготовка, не signing pipeline.**
`GGSigningStorage.withOriginalWorkspace` тримає одну hash-checked копію в одному
synchronous worker job: reinspection → compatibility gate → extraction → final archive
hash → callback → lease invalidation/cleanup. На диску резервується весь expanded tree,
а directory-prefix/manifest records обмежені inventory budget. Classic store/deflate,
implicit directory aliases та component UTF-8 length понад 255 bytes відхиляються
до створення Contents; суворіша policy не змінює Import/Export Original.

URL-и не можна виносити за callback за контрактом. Lease, `lstat` і exclusive final-file
creation **не є process sandbox** або захистом від concurrent filesystem attacker;
OS-owned ancestors можуть мати законні platform links. Майбутній signer повинен бути
окремо перевірений; callback mutation не дає signing/export/install result. Cleanup
failure лишає UUID staging для recovery; помилка callback зберігається навіть при
невдалому deferred cleanup. Peak RSS, disk allocation overhead і hostile-input
CPU/time потрібно виміряти окремо — records/input budget їх не доводить.

S19–S22 не мають UI entry point чи production signing backend. На Mac виконати
реальний `signing-core` stage/full build, зафіксувати counts/skips і memory/CPU
hostile fixtures; перед майбутнім signing повторити gate в тому самому worker job
на тих самих original bytes. Negative preflight result не є дозволом підпису.

**Відкритий production backend:** free Apple Developer auth/2FA та Personal Team
provisioning; license/provenance gates SideStore/SideSign/ADI/Unicorn; ізольований
signer і незалежна повна cryptographic verification; production integration
per-bundle preflight/reinspection та справжнє nested signing; sequential Resign All, history filters,
signed-output expiry integration (локальні imported-material date-only reminders
вже написані, але не runtime-verified); installation/update/self-refresh.
Не підміняти їх manual import, Apple OAuth, inventory parser або exit-code signer.
Потрібні окремі device capability перевірки Telegram/App Groups/Communication
Notifications. Free-account limits не обходити; без універсального installed-app
list, обіцянок безперервного background execution чи automatic install.
Embedded profile/CodeResources/LC_CODE_SIGNATURE і key correspondence не доводять
signature validity, Apple trust/revocation або встановлення.

Host-only ZSign audit завершено: 4 controls пройшли, 10 дефектів/обмежень
відтворено на pinned unmodified subset у WSL. Evidence, source/log hashes,
відмінності від попередніх incomplete runs і точні обмеження — у
[`tools/signing_backend_audit/README.md`](../tools/signing_backend_audit/README.md).
Це **не** native acceptance чи допуск backend: C++ probe не підключений до app,
реальні signing/Apple trust/full verifier/installation ним не перевіряються.

## 7. Візуальна перевірка за записаними кадрами

**Перед записом** для кожного шляху записати очікування: які елементи рухаються
разом, напрямок, орієнтовна тривалість, чи має бути overshoot і скільки разів,
що ніколи не повинно з'явитися. Для native push/sheet орієнтир — системний
transition на цьому OS (приблизно кілька десятих секунди); це не виміряна
тривалість нашого коду. Якщо окрема spring не задана, не приймати самостійні
коливання контенту як задум.

Обов'язкові записи: Music tab/playlist/import/select/player-state changes,
Whisper prompt/word UI, template insertion/profile changes, masks/badges,
Signing Manager open/close з обох entry points, review add/cancel, details
push/pop, removal і export sheets. Для кожного — open/close, Light/Dark,
empty/filled/optional content; normal speed, Reduce Motion окремо.
Certificate Manager додатково: password → checking → review, bad-password retry,
cancel/background, import/remove, certificate/profile details з expiry і long names.
Reminders додатково: toggle → progress → status, denied/error → retry, системний
permission sheet та Settings return; status/button rows не мають стрибати, overlap
чи rewrap під час native navigation/permission presentation. Expected — системний
transition, не власна spring; жодного відставання icon/text/buttons контейнера.
Для native import picker: Files → completed dismissal → confirmation/password;
review не має починати з'являтися під Files, cancellation повертає кнопки в ready.
Один sheet має залишатися на місці між цими станами; не має бути проміжного
dismiss/re-present, flash або самостійного руху rows/buttons усередині контейнера.

Очікування: rows/icon/text/buttons одного moving container не відстають один
від одного; tab bar/player не перекривають list; sheet/background не блимають;
немає clipped edges, щілин, duplicate layers чи text rewrap mid-flight.

Встановлює build користувач або агент на **явно дозволений** simulator, із
свіжого IPA; не стирати data container/login. UI керування — XcodeBuildMCP або
користувач, якщо MCP відсутній. Passive recording дозволений окремо від install:

```sh
U='<погоджений simulator UDID>'
OUT=$(mktemp -d -t telegram-animation)
xcrun simctl io "$U" recordVideo --codec=h264 --force "$OUT/anim.mp4" > "$OUT/rec.log" 2>&1 &
REC=$!
```

Після `Recording started` у `rec.log` виконати один gesture, залишити трохи
still time до/після, потім у тій самій shell session:

```sh
kill -INT "$REC"
wait "$REC"
python3 tools/animation_sheet.py "$OUT/anim.mp4" "$OUT/sheet" \
  --tile-width 300 --columns 6 --rows 4
```

За потреби звузити `--start`/`--end` і `--crop`; geometry у points, `--scale`
має відповідати simulator. Для moving groups додати textured `--track`
regions із last/rest frame (для close — `--track-reference first`). Tracks
вимірюють vertical offsets; для horizontal push перевіряти самі frame sheets.

- [ ] Відкрито **всі** `sheet-NN.png`, `motion.png`, з tracks — `tracks.png`;
  переглянуто кожен flagged jump/gap та кілька кадрів до/після.
- [ ] Togetherness, overshoot, clipping, z-order та settle порівняні з початковим
  очікуванням. Gap, що повторюється в тому самому місці, перевірений повторним
  real-speed recording; device frame pacing оцінюється на пристрої.
- [ ] Час взято з frame timestamps **ffprobe**, не з index або ffmpeg decode time;
  немає resampling до 30 fps. Не використовувати MCP `record_sim_video`.
- [ ] Findings мають конкретні refs: `#23–#31 (t=0.512–0.645): …` і назву
  recording/sheet. Один screenshot, опис «плавно» чи green build не є доказом.

## 8. Device build і короткий звіт

Simulator IPA — **не для фізичного iPhone**. Device build виконувати окремим
повним Make.py build із `debug_arm64`/`release_arm64`, справжніми per-bundle
profiles/certificates та перевіркою entitlements усіх extensions. Для Personal
Team окремо перевірити App Group initialization, Communication Notifications,
push і сумісність capabilities; не видаляти їх мовчки заради успішного install.
Installation/update і строк життя free provisioning не доводяться simulator
build або Signing Manager inventory.

Формат звіту без секретів:

```text
Source: HEAD + переданий uncommitted snapshot; build number
Environment: Mac arch, Xcode/SDK, simulator device/OS, physical device/OS
Commands: кожен етап passed/failed/not_run, фактичні test counts/skips
Manual/native cases: M1–M12, W1–W6, P1–P5, T1–T2, A1–A4, S1–S28 — результат/блокер
Visual: filename + #frames + timestamps + expected/observed
Device: playback/Whisper/memory/thermal; device build/install окремо
Open: external full playback, panic button, signing backend, інші провали
```

Для розбору помилки передати очищений `summary.json` і релевантний фрагмент
конкретного `.log`, не credentials чи весь build archive. Commit коду, якщо він
погоджений користувачем, не є доказом runtime acceptance. Завершення — тільки після native logs, ручних результатів і frame
evidence; відкриті вимоги залишаються відкритими.
