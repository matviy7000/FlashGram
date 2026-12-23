# TrackPacker

Measures the circuits for the 3D maps of the Formula 1 screens. It is not part of any app target: its output is committed
as `Telegram/Telegram-iOS/F1Artwork/Formula1Tracks.json` and read by `Sources/Core/F1TrackLine.swift`.

The lines are the cars' own positions, so a car on the live map is on the road, and the road has its real heights. For
each circuit the scripts take four quick laps and one trip through the pits from [OpenF1](https://openf1.org), join and
smooth them, and write one closed line with a point about every ten metres.

```sh
python3 -I fetch.py                    # one race per circuit into raw/, slowly: the service allows 30 requests a minute
python3 -I more.py                     # circuits whose last race has gaps in the positions
python3 -I lines.py Formula1Tracks.json
```

`{"tracks": [{"id", "key", "line": [x, y, z, …], "pit": [x, y, z, …]}]}`: `id` is the outline of `F1CircuitGeometry`,
`key` is OpenF1's circuit, and coordinates are decimetres, east, north and up. The look of a circuit (grass, sand or
town, day or night) is in `Sources/UI/F1TrackModel.swift`; stands, trees and houses are invented.
