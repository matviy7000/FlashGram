<p align="center">
  <img src="Telegram/Telegram-iOS/FlashGramAppIcon.xcassets/AppIconLLC.appiconset/FlashGram.png" width="96" height="96" alt="FlashGram icon">
</p>

# FlashGram

**English** · [Українська](README.uk.md) · [Русский](README.ru.md)

FlashGram is an unofficial Telegram client for iPhone (iOS 15 and later). It is built on the source code of Telegram iOS 13.5 and [Ghostgram](https://github.com/ichmagmaus111/ghostgram). Everything it adds is under **Settings → FlashGram**. FlashGram is not affiliated with Telegram.

## Features

- **Flash and Reverse-Flash themes** with a living storm: moving clouds and lightning in chats, lists, profiles and players.
- **Music.** Search in YouTube Music, playlists, tracks from Telegram channels and public Spotify playlists, offline files, lyrics, an equalizer and a sleep timer. Songs play at once, without being downloaded first.
- **Formula 1** in its own tab: calendar, timing, standings, 3D cars and circuits, the 22 drivers and a start-light reaction game.
- **Widgets** for the Home Screen and Lock Screen: a turning 3D car of the team you choose, sessions, standings and the music player, which iOS 26 also shows in CarPlay.
- **FlashGram AI**, an assistant whose model runs on the iPhone after a download. It understands plain speech: it finds and changes FlashGram's settings, removes tabs of the bottom bar and brings them back, plays music and opens chats. It answers in the language you write in.
- **Ghost mode and privacy.** Read messages and view stories without marking them, hide "typing", put a passcode or Face ID on chosen chats, keep a secret folder.
- **Messages.** Deleted and edited messages are kept, translation before sending, word replacement, chat export to HTML and JSON.
- **Voice and camera.** Voice presets, transcription on the device, camera masks for calls and video messages, call recording.
- **VPN by subscription** through your own VLESS servers.
- **Signing Manager (AltStore)** signs, installs and renews apps with your Apple ID or your own certificate.
- **Share → FlashGram** in other apps sends a photo, a file, a link or a text to any chat (in builds with the widgets).

The interface is available in English, Ukrainian, Russian and Arabic.

## Get the app without a Mac

There is no App Store version. GitHub can build the app for you:

1. Fork this repository.
2. Create your own API ID and hash at [my.telegram.org](https://my.telegram.org) and add them in **Settings → Secrets and variables → Actions** as `TELEGRAM_API_ID` and `TELEGRAM_API_HASH`.
3. Open **Actions → Build FlashGram → Run workflow**. Turn on `include_widgets` if you want the widgets and **Share → FlashGram**.
4. When the build is done, download `FlashGram.ipa` from **Artifacts** and install it with any sideloading tool, which signs it with your Apple ID.

Step by step, in Ukrainian: [build-system/BUILD-WITHOUT-MAC.md](build-system/BUILD-WITHOUT-MAC.md).

## Build on a Mac

You need the Xcode version from [versions.json](versions.json) with its Metal Toolchain, and Python 3. Bazel is downloaded on the first run.

```sh
git submodule update --init --recursive
cp build-system/flashgram-configuration.example.json build-system/flashgram-configuration.json
```

Put your API ID and hash in `build-system/flashgram-configuration.json`. The bundled test profiles work with the bundle ID `com.local.telegram` and the team ID `C67CF9S4VU`; with your own profiles, set your own.

```sh
build-system/FlashGramBuild.sh            # simulator
build-system/FlashGramBuildRelease.sh 1   # iPhone, build number 1
```

The iPhone build needs a distribution certificate and provisioning profiles in `build-system/flashgram-codesigning/` (or in the folder that `GG_CODESIGN` names) and writes `build-output/ipa/FlashGram.ipa`.

### FlashGram for the Mac

The same app also runs on a Mac with Apple silicon (macOS 12 and later). It is packed from the iPhone build and has no Formula 1 and no Signing Manager:

```sh
export TELEGRAM_API_ID=…  TELEGRAM_API_HASH=…
python3 build-system/Make/FlashGramCloudBuild.py --configuration release_arm64 --override-xcode-version --ipa-output build-output/ipa/FlashGram.ipa
python3 build-system/FlashGramMac.py build-output/ipa/FlashGram.ipa build-output/mac/FlashGram.app --dmg
```

In its window the chat folders form a column at the side, the music takes the whole window, and a two-finger click on a message or a chat opens its menu.

The app runs in the macOS sandbox: its chats and files are in a folder of its own, and it reads other files only when you choose them.

## Where things are

| Folder | What is in it |
| --- | --- |
| [FlashGram](FlashGram) | Everything FlashGram adds: features, settings, translations and the hooks into Telegram's code |
| [Telegram](Telegram) | The app itself, its widgets and its other extensions |
| [submodules](submodules) | Telegram's own modules: chats, calls, media, networking |
| [third-party](third-party) | Libraries by other authors |
| [build-system](build-system) | Build scripts and the example configuration |
| [Tests](Tests), [tools](tools) | Test apps and developer tools |
| [docs](docs) | Developer notes, mostly on Telegram's own code |

`CLAUDE.md` and `AGENTS.md` are notes for AI coding assistants. FlashGram's edits in Telegram's own files are marked `// GHOST:`.

## License and credits

FlashGram is distributed under [GPL-2.0](LICENSE). It is based on [Ghostgram](https://github.com/ichmagmaus111/ghostgram) and [Telegram iOS](https://github.com/TelegramMessenger/Telegram-iOS). The classic alternate icons come from [AyuGram Desktop](https://github.com/AyuGram/AyuGramDesktop). The sources of the Formula 1 data and models are listed in [its README](FlashGram/Features/Formula1/README.md). Third-party components keep their own licenses.
