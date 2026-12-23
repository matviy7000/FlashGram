# CarSpinner

Films the 3D cars turning on a stand for the Garage widget. It is not part of any app target: its output is committed to
`Telegram/WidgetKitWidget/F1Spin/`.

```sh
swiftc -O -swift-version 5 -o carspinner *.swift ../../Sources/UI/F1CarModel.swift
./carspinner ../../../../../Telegram/Telegram-iOS/F1Cars ../../../../../Telegram/WidgetKitWidget/F1Spin [team …]
./carspinner sheet <F1Cars> sheet.png ferrari      # six frames to look at
```

## Why fonts

WidgetKit draws a widget once and never runs it again, but it keeps a `Text(date, style: .timer)` counting. A film is
therefore made of clocks: the last digit of each is a picture of the car. Everything used is public API; the idea is from
Bryce Bostwick's [WidgetAnimation](https://github.com/brycebostwick/WidgetAnimation).

- 120 pictures are one turn: 12 a second for 10 seconds.
- For each twelfth of a second there are two fonts, `F1Spin-<team>-<phase>a` with the pictures of the even seconds and
  `…b` with the odd ones. `Sources/Artwork/F1SpinningCar.swift` stacks clocks that start 1/12 s apart, so the last one
  to change is on top. `F1Spin-Blink` is a solid block in odd seconds and lets the second stack through.
- Pictures are JPEG in an `sbix` table. The digits themselves are empty glyphs, and a `ccmp` rule replaces only the last
  one, so if a system ever ignores the rule, the widget shows its still picture and not garbage.
- The pictures are opaque and end in the widget's own background colour, `f1Ground` in `F1WidgetViews.swift`.

The `.jpg` is the still under the film, the `.heic` is transparent for tinted and clear Home Screens. The models, their
authors and licences are those of [CarPacker](../CarPacker/README.md).
