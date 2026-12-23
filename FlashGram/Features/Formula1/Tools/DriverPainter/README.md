# DriverPainter

Draws the 22 drivers' figures of 2026 for the racing cards. It is not part of any app target: its output is committed to
`Telegram/Telegram-iOS/F1Artwork/F1Driver-<id>.heic`.

```sh
swiftc -O -swift-version 5 -o painter *.swift
F1_LOGOS=<logos> F1_PICTURES=<pictures> ./painter <pictures> <out> [driver id …]
```

- `<pictures>`: the app's own team figures, `Formula1Driver<name>.png`. They give the body, the light and the pose, and
  `Marks.swift` lifts from them the logos they already carry.
- `<logos>`: the other partners' logos, `raw/<name>.png`; the names are in `Marks.swift`. They are not in the repository.
- `<out>`: a transparent PNG per driver. The app takes them as HEIC with alpha.

## How a figure is made

| File | What it does |
| --- | --- |
| `Suits.swift` | The drivers: team, pose, turn, and what is printed where on the suit |
| `Cloth.swift` | Dyes a plain suit in a team's colours, keeping its folds and light |
| `Figure.swift` | Puts the prints and the helmet on a figure |
| `Helmet.swift` | The helmet as a solid: shell, visor, vents and hinges of three makers, lit by SceneKit |
| `Lids.swift`, `Marks.swift` | The paint of each driver's helmet |
| `Print.swift`, `Ads.swift`, `Flags.swift` | Words, logos and flags ready to print |
| `Sketch.swift`, `View.swift` | Drawing on the unrolled shell, and the camera |

A helmet sits on the collar: the collar shows, and nothing of a neck or a balaclava does. Two drivers of a team stand in
different poses.

## Sources

The figures are the app's generated illustrations; nobody's photograph is used, and no face is shown. The helmets are
painted in code after published photographs of the 2026 helmets, looked at for the colours and the layout only.

The marks come from Wikimedia Commons, `@iconify-json/logos` (CC0) and Simple Icons (CC0). Those licences cover the
drawings, not the names: the logos, team names and helmet designs belong to their owners, and the app is not connected
with them.
