# Formula 1 in FlashGram

An independent fan module, with an original racing interface. Open Formula 1 in the main tab bar directly after Profile. Its five sections are Overview, Timing, Season, Standings (including the searchable directory) and For me. The FlashGram button at the left of the racing navigation returns to the previously selected main tab. The main app remains compatible with iOS 15; newer system features are availability-gated.

## Data and privacy

- Jolpica F1, `https://api.jolpi.ca/ergast/f1/`: seasons, events, standings, drivers, constructors, circuits, race/sprint/qualifying classification and career season participation. The adapter handles nested pagination, numeric strings, missing fields and separate identity scopes.
- OpenF1, `https://api.openf1.org/v1/`: historical timing from 2023, session matching, positions, lap/sector times, intervals, tyre stints, pit stops, weather, race control, grid, classification, radio availability, sampled location and telemetry. Coordinates are approximate and are identified as such. Archived championship totals are not presented as values known before their timestamp.
- Open-Meteo forecast, CC BY 4.0: forecasts for upcoming sessions within its supported window, with attribution.
- Motorsport.com public RSS: personal headline reader with links to the publisher, or a user-configured HTTPS RSS/Atom source. No article body or official photography is republished.
- Circuit outlines use the MIT-licensed [F1 circuits data set](https://github.com/bacinger/f1-circuits) at revision `fda4a2f74728fa033c81ba8d3b628966a4a095d2`. Lengths and altitude describe the supplied layout and may differ from historical configurations. The license is bundled with the app.
- The 3D circuits are measured from OpenF1's car positions by [Tools/TrackPacker](Tools/TrackPacker/README.md); the scenery around them is invented. The timing map loads the positions of all cars a minute ahead of the playback and smooths them, so they are close to the real ones but not exact.
- Driver and constructor imagery uses freely licensed Wikimedia Commons thumbnails and linked file-level attribution. Profile introductions come from Wikipedia, with the article linked. The racing cards use original generated helmeted-driver and car illustrations in team colors. The 3D cars and their rendered stills are adapted Creative Commons models; authors, licences and the tool that prepares them are in [Tools/CarPacker](Tools/CarPacker/README.md). The Garage widget shows the same cars on film, made by [Tools/CarSpinner](Tools/CarSpinner/README.md). The 22 drivers' figures are drawn by [Tools/DriverPainter](Tools/DriverPainter/README.md). The real photographs are separately credited in profiles. The Formula 1 tab mark is supplied by the app owner. Team radio is fetched only after an explicit playback tap.
- Requests go through the existing `GGNetwork` transport and its proxy/host policies. The cache uses ETag, shared in-flight requests, a request budget and limited disk storage. No provider password is stored in the app. Fan data is local and scoped by account, and is removed on logout. A widget snapshot contains only public sporting information allowed by the current spoiler policy. The shared group snapshot may represent the last Formula 1 account opened.

Documentation: [Jolpica](https://github.com/jolpica/jolpica-f1), [Jolpica limits](https://github.com/jolpica/jolpica-f1/blob/main/docs/rate_limits.md), [OpenF1 data](https://openf1.org/docs/), [OpenF1 authentication](https://openf1.org/auth.html), [Open-Meteo terms](https://open-meteo.com/en/terms), [Motorsport RSS](https://www.motorsport.com/rss/), [Formula 1 IP guidelines](https://www.formula1.com/en/information/guidelines.4EOKE9RRqevL4niTK9kWyt). A live account is subject to the provider's authorization and redistribution terms.

## Live gateway

The app reads historical data without a gateway. A live OpenF1 subscription needs server-side credentials. The included Python gateway runs locally with no dependencies for REST timing and replay.

```sh
cd FlashGram/Features/Formula1/Gateway
F1_REPLAY_FILE="$PWD/replay.example.json" python3 server.py
```

The example file contains explicitly synthetic test events for session key 9159. Serve the gateway through an HTTPS reverse proxy (the app validates HTTPS and an explicit hostname). In the module's settings enter the externally accessible base HTTPS URL. Select the historical session and the test replay action. Do not use test data as actual results. The real mode uses the variables in `.env.example`, with the OpenF1 username/password supplied in the server's protected configuration.

REST paths:

- `GET /health` and `GET /v1/f1/capabilities`
- `GET /v1/f1/seasons/{year}/sessions`
- `GET /v1/f1/sessions/{sessionKey}/events?after={sequence}&limit={n}`
- `GET /v1/f1/sessions/{sessionKey}/snapshot`, `results`, `analysis`

The versioned event envelope includes ID, timestamp, revision, sequence and payload. One poll loop is shared by clients of a session. Duplicate source records are suppressed, revised records retain identity, the event log is bounded, and consumers resynchronize on gaps. Client and gateway use cursor-based REST rather than a separate MQTT/WebSocket implementation. The historical client reduces the same event types with a common display clock. Position traces, lap/gap graphs, a battle, tyre and pit data, replay, sampling of telemetry and the 0–120 second TV delay are available, subject to the inputs the provider actually exposes.

### Optional APNs

The server can also run the neutral background alert scheduler. Install `requirements-push.txt` on the server and set the APNs team, key ID, private key path, app topic, environment and a strong registration secret. Use a protected path for the subscription SQLite file. In a push-capable signed app, enter the registration key in the module's settings (stored in Keychain) and opt in to a particular session. Requests use the protected POST endpoint `/v1/f1/push/register`; token rotation and opt-out use the same registration UUID. Neutral notifications contain a deep link and do not include results. The replay profile cannot send pushes. No real APNs credentials are included. Live Activities are updated locally when the app is displaying a real feed; ActivityKit push updates require additional provisioned integration.

## Widgets, signing and building

The usual FlashGram sideload package intentionally excludes extensions and keeps private storage. The new optional `include_widgets` CI input builds the existing Telegram WidgetKit extension, seven F1 configurations, the countdown/live activity and, on iOS 17+, the music widget (`Telegram/WidgetKitWidget/MusicWidget.swift`), which iOS 26 also shows in CarPlay. It includes only the widget extension in the sideload IPA and declares the shared App Group. The package updater synchronizes the app and extension build versions. A signing account must be able to provision the widget bundle ID and shared App Group; the app's existing private-storage path is preserved on sideload builds. If the signing account cannot provision the extension, use the usual extension-free package. Standard signed builds retain the existing Telegram widgets and extensions.

On iOS 16.2+ the module includes a countdown and foreground Live Activity; iOS 26.1+ uses AlarmKit with permission for one-time session alarms, with ordinary local notifications available on older systems. EventKit, app shortcuts (iOS 16+), and widget links use the actual application routes. Shortcuts and Live Activities depend on system availability and signed packaging. The quiz widget opens the quiz in the app.

The vendored Watch app is a synchronized snapshot of a separate source repository, which was not available in the workspace. There is no native visionOS target. The iOS screens use adaptive SwiftUI layouts with a native Display navigation entry.

## Tests

- `python3 FlashGram/Strings/generate.py` and `python3 FlashGram/Strings/check.py`
- `python3 -m unittest discover -s FlashGram/Features/Formula1/Gateway -p 'test_*.py'`
- `python3 -m unittest discover -s build-system/Make/tests -p 'test_flashgram_cloud_build.py'`
- `swiftc -warnings-as-errors -typecheck FlashGram/Features/Formula1/Sources/Core/*.swift`
- Bazel host target `//FlashGram/Features/Formula1:GGFormula1CoreTests` for the Foundation XCTest suite on macOS with full Xcode.
- Full app build: existing `Build FlashGram` workflow with `include_widgets: true` for the provisionable extension package. For the ordinary IPA, keep the default `false`.

The actual API smoke test on 20 December 2026 decoded 24 events, 21 driver standings, 20 classified race results and matched 120 OpenF1 sessions for 2025. Seven Foundation regression methods ran through a local assertion harness because the installed Command Line Tools do not include XCTest. The gateway tests (3) and cloud packaging tests (7) pass locally. The UI and repository were typechecked with host SwiftUI and transport/system stubs as an additional check; this cannot replace an actual iOS compilation.

## Coverage and remaining verification

Historical calendar/results and session matching were exercised with real API responses. The timeline reducer, event corrections, replay/seek/delay, spoiler projection, prediction scoring, quiz persistence logic, widget redaction and deep link validation were exercised in host tests. The local gateway replay contract and optional widget packaging were exercised in Python tests.

Live authenticated OpenF1, installed widgets, AlarmKit, EventKit, APNs delivery, ActivityKit, App Intents metadata and device-specific camera/display behavior require the relevant iOS SDK, provisioning or authorized live account. Test on an actual device or simulator with full Xcode. Detailed circuit layouts, portraits, official Driver of the Day and higher-granularity historical career/technical details are shown only when a confirmed source exists; this implementation provides geographic maps and the actual available data. The live projection follows provider championship observations; the independent full-distance championship simulator is clearly an estimate. More comprehensive season predictions, interactive widget quiz answers, live ActivityKit push, Watch/Vision targets, and full system integration and visual recordings remain to be verified or extended. The Mac in this workspace has Command Line Tools only, no iOS SDK or simulator, so visual frames and iOS integration tests could not be produced locally.
