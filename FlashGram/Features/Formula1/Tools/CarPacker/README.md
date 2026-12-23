# CarPacker

Prepares the 3D cars of the Formula 1 screens on a Mac. It is not part of any app target: its output is committed to
`Telegram/Telegram-iOS/F1Cars/`.

For each team it reads a `.glb`, joins and simplifies the materials, bakes ambient occlusion into the vertices,
packs textures as HEIC, renders the transparent still and the floor shadow, and writes `Formula1Car-<team>.f1car`
(read by `Sources/UI/F1CarModel.swift`, which the tool compiles too).

```sh
swiftc -O -swift-version 5 -o carpacker *.swift ../../Sources/UI/F1CarModel.swift
export F1_ART=<folder with the logo sources, see below>
./carpacker pack <folder of .glb> <out> <cache> [team …]
./carpacker stills <out> [team …]
./carpacker render <out> sheet.png williams,haas hero,side,rear 1200
./carpacker marks marks.png          # every logo that the liveries place
```

`Liveries.swift` paints the 2026 colours and places the sponsors of Williams, Haas and Alpine; `Marks.swift` cuts the
logos from the sources in `F1_ART`; `Repaint.swift` bakes the paint and lays the logos on the body. The other cars keep
their authors' textures.

## Sources and licences

The viewer shows the author and licence of the model on screen and links to its page. All models were adapted as above.

| Team | Model | Author | Licence |
| --- | --- | --- | --- |
| Ferrari | [F1-Ferrari SF26](https://sketchfab.com/3d-models/f1-ferrari-sf26-019a291542eb4a91a01772429fbb847d) | vecarz | CC BY-NC-SA 4.0 (**no commercial use**) |
| Racing Bulls | [Racing Bulls 2026](https://sketchfab.com/3d-models/racing-bulls-2026-arvid-limbland-303e8dc1b861449988c5d7fc0831de79) | ktototam9 | CC BY 4.0 |
| Red Bull | [2026 Redbull RB22](https://sketchfab.com/3d-models/2026-redbull-rb22-0a3d24a58e0549d591a5a48c22eec383) | Dave Love SketchFab | CC BY 4.0 |
| Mercedes | [2026 Mercedes W17](https://sketchfab.com/3d-models/2026-mercedes-w17-b806f1e70aa343219e7158169549b97b) | Dave Love SketchFab | CC BY 4.0 |
| McLaren | [2026 McLaren MCL40](https://sketchfab.com/3d-models/2026-mclaren-mcl40-96214ad5624f42a0861f77008f8d29e7) | Dave Love SketchFab | CC BY 4.0 |
| Aston Martin | [2026 Aston Martin AMR26](https://sketchfab.com/3d-models/2026-aston-martin-amr26-a50d1c7bc086455c9412470d93fc3fc7) | Dave Love SketchFab | CC BY 4.0 |
| Audi | [2026 Audi R26](https://sketchfab.com/3d-models/2026-audi-r26-32bf228264b047669b100b0f1b8769ac) | Dave Love SketchFab | CC BY 4.0 |
| Cadillac | [2026 Cadillac MAC-26](https://sketchfab.com/3d-models/2026-cadillac-mac-26-95bcd37aa7c649779efc33b90b6c023e) | Dave Love SketchFab | CC BY 4.0 |
| Williams | [2026 Williams FW48](https://sketchfab.com/3d-models/2026-williams-fw48-4efa51e6d64a4192a83418f1b715c671) | Dave Love SketchFab | CC BY 4.0 |
| Haas | [2026 Haas VF-26](https://sketchfab.com/3d-models/2026-haas-vf-26-1f41e03886724bc6acd16c92402989bc) | Dave Love SketchFab | CC BY 4.0 |
| Alpine | the FW48 body above in the A526's colours: there was no free model of the A526 | Dave Love SketchFab | CC BY 4.0 |

The logos of the three repainted cars were cut from photographs by Lukas Raich on Wikimedia Commons, CC BY-SA 4.0, so
their logo sheets (`Formula1CarTex-{williams,haas,alpine}-logos.heic`) are under CC BY-SA 4.0 too:

- `alpine.jpg`: "FIA F1 Austria 2026 Nr. 10 Gasly (1)"
- `haas.jpg`: "FIA F1 Austria 2026 Nr. 87 Bearman (1)"
- `williams.jpg`: "FIA F1 Austria 2026 Nr. 23 Albon (1)"

Some of Alpine's come from the textures of [2025 alpine A525](https://sketchfab.com/3d-models/2025-alpine-a525-5f029644bc2d4eaebbec88712ea46dfa)
by Abu Saif, CC BY 4.0 (`alpine-chassis.png`, `alpine-decals.png`), and some of Williams' and Haas' from their own
models' textures (`<team>-decals.png`, `<team>-wings.png`). Team and sponsor names and logos are trademarks of their
owners.
