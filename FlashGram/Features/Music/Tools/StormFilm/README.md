# StormFilm

Films the living storm of the Flash and Reverse Flash themes for the music widget (`Telegram/WidgetKitWidget/MusicWidget.swift`).
It is not part of any app target: its output is committed to `Telegram/WidgetKitWidget/F1Spin/` (`F1Spin-storm_flash…`,
`F1Spin-storm_reverse…`).

The pictures are those of the app: `GGLivingStormArt` in `submodules/Display` draws the clouds and the lightning, `main.swift`
says when each of them is seen. Ten seconds, twelve pictures a second, and the last one is followed by the first. How a film
plays in a widget, and the fonts it is packed into: [CarSpinner](../../../Formula1/Tools/CarSpinner/README.md).

It uses UIKit, so it is compiled for Mac Catalyst, with GGCore and SwiftSignalKit as modules:

```sh
swiftc -O -swift-version 5 -target arm64-apple-ios18.0-macabi … -o stormfilm main.swift \
  ../../../Formula1/Tools/CarSpinner/Font.swift ../../../../../submodules/Display/Source/GGLivingStormArt.swift -lGGCore -lSwiftSignalKit
./stormfilm ../../../../../Telegram/Telegram-iOS ../../../../../Telegram/WidgetKitWidget/F1Spin
./stormfilm sheet ../../../../../Telegram/Telegram-iOS sheet.png reverse      # eight frames to look at
```

Lightning never strikes twice within a second and a half: quick flashing is dangerous for some people.
