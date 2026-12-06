<p align="center">
  <img src="Telegram/Telegram-iOS/FlashGramAppIcon.xcassets/AppIconLLC.appiconset/FlashGram.png" width="96" height="96" alt="FlashGram icon">
</p>

# FlashGram

**English** · [Українська](README.uk.md) · [Русский](README.ru.md)

FlashGram is an unofficial Telegram client for iOS built on Telegram iOS 13.5 and [Ghostgram](https://github.com/ichmagmaus111/ghostgram). Its settings are under **Settings → FlashGram**.

[Recovery status · Стан відновлення](RECOVERY.md)

## Features

- **Flash and Reverse-Flash themes** with animated lightning, themed chat lists and controls, and adjustable effects.
- **Music** with YouTube Music search, local playlists, track selection from Telegram channels and public Spotify playlists, and embedded players for supported service links.
- **Chats and privacy** with a protected folder, Face ID or passcode for selected chats, and an option to hide message previews.
- **Voice and camera** with voice presets and camera masks for supported calls and video messages.
- **Signing Manager** in **FlashGram → More** for importing, inspecting, and preparing IPA files for signing.

FlashGram supports English, Ukrainian, Russian, and Arabic.

## Build on macOS

Clone the repository, then run the commands from its root. Install the Xcode version specified in [versions.json](versions.json) and its Metal Toolchain.

```sh
git submodule update --init --recursive
cp build-system/flashgram-configuration.example.json build-system/flashgram-configuration.json
```

Fill in your Telegram API ID and hash from [my.telegram.org](https://my.telegram.org) in the local configuration. For the bundled test profiles, pair `com.local.telegram` with team ID `C67CF9S4VU`. Set your own team ID and bundle ID when using your own profiles.

```sh
build-system/FlashGramBuild.sh
```

For an iPhone build with your own distribution certificate and provisioning profiles, place them under `build-system/flashgram-codesigning/` or point `GG_CODESIGN` to their location. Run the release build script.

```sh
build-system/FlashGramBuildRelease.sh 1
```

The release script writes `build-output/ipa/FlashGram.ipa`. The GitHub Actions workflow also produces a package for re-signing. See the [GitHub Actions build guide](build-system/BUILD-WITHOUT-MAC.md).

## Source layout

- [FlashGram](FlashGram) contains the client features, settings, hooks, and localization sources.
- [Telegram](Telegram) and [submodules](submodules) contain the iOS app targets and client modules.
- [build-system](build-system) contains the build scripts, example configuration, and build tools.

## License and credits

FlashGram is distributed under [GPL-2.0](LICENSE). It is based on [Ghostgram](https://github.com/ichmagmaus111/ghostgram) and [Telegram iOS](https://github.com/TelegramMessenger/Telegram-iOS). The classic alternate icon artwork comes from [AyuGram Desktop](https://github.com/AyuGram/AyuGramDesktop). Third-party components retain their respective licenses.
