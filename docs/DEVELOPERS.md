# For developers

## Architecture

Bike Studio Watch is a watch-only app (`WKWatchOnly`). watchOS doesn't let third-party apps act as a standard Bluetooth heart rate sensor (`0x180D`), so the Watch acts as a **BLE central** and connects out to the bike's existing GATT server: Grupetto on a Peloton, or any FTMS / Cycling Power bike.

```mermaid
flowchart LR
    subgraph Watch["Apple Watch: Bike Studio Watch"]
        BLE["BikeBleBridge (BLE central)"]
        WM["WorkoutManager (HKWorkoutSession)"]
        UI["ContentView (SwiftUI)"]
    end
    Bike["Indoor bike (Grupetto / FTMS / Cycling Power)"]
    Health["Apple Health and Fitness"]

    Bike -- "Power, cadence, speed, resistance, ride lifecycle" --> BLE
    BLE -- "Live HR (BPM) while riding" --> Bike
    BLE -- "Telemetry" --> WM
    WM -- "Workout, samples, Effort" --> Health
    BLE --> UI
    WM --> UI
```

| File | Role |
| --- | --- |
| `BikeBleBridge.swift` | Scanning, saved-bike reconnect, GATT subscriptions, HR writes |
| `BikeIdentity.swift` | `GRUP-<serial>` matching across Android BLE address rotation |
| `FTMSParser.swift` / `LiveTelemetry.swift` | FTMS / Cycling Power / lifecycle parsing; fresh-data merging and 3 s power |
| `WorkoutManager.swift` | HealthKit authorization, workout session/builder, samples, Effort |
| `RideAutoStateEngine.swift` | Auto-pause, auto-save, bike-finish follow |
| `EffortEstimator.swift` | 1–10 Effort estimate (Tanaka max HR, power fallback) |
| `WorkoutIntents.swift` | Action Button start / pause / resume intents |

## Bluetooth GATT

The Watch scans for FTMS (`0x1826`) or Cycling Power (`0x1818`), then uses:

| Service / Characteristic | UUID | Direction | Format |
| --- | --- | --- | --- |
| Fitness Machine → Indoor Bike Data | `0x1826` / `0x2AD2` | Bike → Watch | Bluetooth SIG FTMS Indoor Bike Data |
| Fitness Machine → Machine Status | `0x1826` / `0x2ADA` | Bike → Watch | FTMS stop / pause / start-resume events (optional) |
| Cycling Power → Measurement | `0x1818` / `0x2A63` | Bike → Watch | Bluetooth SIG Cycling Power (fallback) |
| Heart Rate Input service (custom, Grupetto) | `7A4C0001-8C3D-4E5B-9F12-3A6B7C8D9E0F` | n/a | In the GATT table, not the advertisement |
| Heart Rate Input → Write | `7A4C0002-8C3D-4E5B-9F12-3A6B7C8D9E0F` | Watch → Bike | `[0x00, uint8 bpm]`, Write or Write Without Response, every ≤3 s while riding and not paused; BPM older than 10 s is never sent |
| Ride Lifecycle (custom, Grupetto) | `7A4C0003-8C3D-4E5B-9F12-3A6B7C8D9E0F` | Bike → Watch | 8 bytes LE `[version=1, state, rideId u32, seq u16]`; state 0 idle, 1 active, 2 paused, 3 finished, 4 discarded. Read + Notify |

Grupetto is recognized by `GRUP-<serial>` in its scan-response manufacturer data (`0xFFFF`), which lets the Watch find the same Peloton again after Android rotates its Bluetooth address. Bikes without the custom service still connect and record normally.

## Unit tests

```bash
./scripts/run-tests.sh
```

This compiles the pure-Swift logic suites with `swiftc` and runs them on macOS. You don't need a simulator or signing.

## Project generation (XcodeGen)

`BikeStudioWatch.xcodeproj` is committed and generated from `project.yml`. Regenerate it with [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`) **only** when you add, remove, or rename source files or edit `project.yml`:

```bash
xcodegen generate
```

Commit `project.yml` and the regenerated project together. CI fails if their `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` disagree. Signing comes from `Base.xcconfig` (committed defaults), which optionally includes your gitignored `Local.xcconfig`. Keep `DEVELOPMENT_TEAM` and `PRODUCT_BUNDLE_IDENTIFIER` out of `project.yml` `settings`, or they'll override `Local.xcconfig`. The one exception is the watch target's `$(inherited).watchkitapp`, which builds on your value. A clean checkout with no `Local.xcconfig` still builds for the Simulator, and that's exactly what CI builds.

There are two targets. **BikeStudioWatch** is the app, and the scheme to run on a watch or simulator. **BikeStudioAppStore** is an empty iPhone container that the App Store requires around a watch-only app; use its scheme only to archive for upload.

`PrivacyInfo.xcprivacy` declares the app's use of `UserDefaults`. If you start using another of Apple's [required reason APIs](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype), add it there.

## Screenshots

```bash
./scripts/capture-screenshots.sh
```

This builds a Debug Simulator app and captures all **9** demo screens: `searching`, `ready`, `picker`, `timeout`, `metrics`, `disconnected`, `controls`, `end`, `summary`. That's **18 PNGs** in total:

- **49mm Apple Watch Ultra** → `docs/images/<screen>.png` (the README shows `ready`, `metrics`, `controls`, `summary`)
- **41mm Apple Watch** → `docs/images/41mm/<screen>.png` (compact-screen layout check)

The script reuses existing Ultra (49mm) and 41mm simulators on the newest watchOS runtime. If one is missing, it creates a temporary one and always deletes it when it exits. Screens are staged with the `-demoScreen <name>` launch argument, which is `#if DEBUG` only and compiled out of Release builds. `docs/images/fitness-*.png` are real iPhone captures and aren't touched.

`./scripts/capture-screenshots.sh --app-store` makes the four App Store listing images in `docs/images/app-store/`, using `-demoBikeName` to show a generic bike name.

## Releases

Versions follow [SemVer](https://semver.org).

1. Bump `MARKETING_VERSION` (and `CURRENT_PROJECT_VERSION`) in `project.yml`, run `xcodegen generate`, and merge to `main`.
2. Tag the merge commit `vX.Y.Z` (or `vX.Y.Z-beta.1` for a pre-release) and push the tag.
3. `.github/workflows/release.yml` checks that the tag matches both version files and is on `main` or `release/*`, runs the tests and a Simulator build, then publishes a source-only GitHub Release with auto-generated notes.

Watch apps can't be side-loaded from a release, so users still follow the [install steps](INSTALL.md).

To put a version in the App Store, follow [App Store release](APP_STORE.md).

## Keeping the docs simple

Keep `README.md` to about one page that shows what the app does and gets someone started. Details belong in the pages in `docs/`. Keep `AGENTS.md` and `docs/INSTALL.md` in step with each other.
