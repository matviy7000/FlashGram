# CarSpinner

Films the 3D cars turning on a stand for the Garage widget. It is not part of any app target: its output is committed to
`Telegram/WidgetKitWidget/F1Spin/`.

```sh
swiftc -O -swift-version 5 -o carspinner *.swift ../../Sources/UI/F1CarModel.swift
./carspinner ../../../../../Telegram/Telegram-iOS/F1Cars ../../../../../Telegram/WidgetKitWidget/F1Spin [team …]
./carspinner sheet <F1Cars> sheet.png ferrari      # six frames to look at
```

## Why fonts

WidgetKit draws a widget once and never runs it again, but it keeps the clocks in it going. A film is therefore made of
clocks: the end of the text of each is a picture of the car. Everything used is public API; the idea is from
Bryce Bostwick's [WidgetAnimation](https://github.com/brycebostwick/WidgetAnimation).

- 600 pictures are one turn: 60 a second for 10 seconds.
- The clocks are stopwatches with tenths of a second (`Text(.currentDate, format: .stopwatch(…))`, iOS 18; before it the
  car stands still). Six of them start 1/60 s apart. `Sources/Artwork/F1SpinningCar.swift` stacks them, so the last one to
  change is on top.
- Each of the six has two fonts, `F1Spin-<team>-<phase>a` with the pictures of the even tenths and `…b` with the odd ones.
  `F1Spin-BlinkTenths` is a solid block in odd tenths and lets the second stack through.
- The storm of the music widget is an older film of whole seconds, `Text(date, style: .timer)`: twelve clocks 1/12 s apart,
  120 pictures and `F1Spin-Blink`. The same way to 60 would need 120 clocks, more than a phone should draw.
- SwiftUI writes the fonts of a film into every stored widget, 8 to 9 MB here. An extension may take 30 MB of memory: do not
  let them grow. `quality` is chosen for that, and so that the edges keep the colour of the widget.
- Pictures are JPEG in an `sbix` table. The digits themselves are empty glyphs, and a `ccmp` rule replaces only the end
  of the text, so if a system ever ignores the rule, the widget shows its still picture and not garbage.
- The pictures are opaque and end in the widget's own background colour, `f1Ground` in `F1WidgetViews.swift`.

The `.jpg` is the still under the film, the `.heic` is transparent for tinted and clear Home Screens. The models, their
authors and licences are those of [CarPacker](../CarPacker/README.md).
