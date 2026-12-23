# Bike Studio Watch

Bike Studio Watch turns your Apple Watch into a standalone cycling computer and heart rate monitor for your indoor bike: it shows live power, cadence, and heart rate on your wrist and can send your heart rate back to the bike's screen. Every ride is saved as a full Indoor Cycle workout in Apple Fitness and Apple Health, with no iPhone app needed.

> [!IMPORTANT]
> **Not on the App Store yet.** You build it from source on a Mac with Xcode and a paid Apple Developer account. See [Install on Your Watch](#install-on-your-watch).

<table>
  <tr>
    <td align="center" width="20%">
      <img src="docs/images/searching.png" alt="Searching for your bike" width="160" /><br />
      <sub><b>Searching</b><br />Finds nearby bikes</sub>
    </td>
    <td align="center" width="20%">
      <img src="docs/images/ready.png" alt="Bike connected and ready to start a ride" width="160" /><br />
      <sub><b>Ready</b><br />Connected, live preview</sub>
    </td>
    <td align="center" width="20%">
      <img src="docs/images/metrics.png" alt="Live ride metrics screen" width="160" /><br />
      <sub><b>Ride</b><br />Heart rate, calories, RPM, W, RES</sub>
    </td>
    <td align="center" width="20%">
      <img src="docs/images/controls.png" alt="Ride controls with End, Pause, and Lock" width="160" /><br />
      <sub><b>Controls</b><br />End, Pause, Water Lock</sub>
    </td>
    <td align="center" width="20%">
      <img src="docs/images/summary.png" alt="Ride saved summary with effort rating" width="160" /><br />
      <sub><b>Summary</b><br />Saved to Apple Fitness</sub>
    </td>
  </tr>
</table>

## Will It Work With My Bike?

| Your setup | Supported? | Bike metrics on Watch | Watch heart rate on bike screen |
| --- | --- | --- | --- |
| **Stock Peloton Bike / Bike+** | **No** (not on its own) | No | No |
| **Peloton + [Grupetto](https://github.com/doudar/grupetto)** | **Yes** (Grupetto required on the tablet) | Yes | Yes, with Grupetto **v0.0.70 or later** |
| **[Bike Studio](https://github.com/jimbasilio/bike-studio)** on the Peloton tablet | Optional | n/a | n/a |
| **[OpenRide](https://github.com/digitalducktape/OpenRide)** on the Peloton tablet | Optional | n/a | n/a |
| **Standard Bluetooth smart bikes** (e.g. Wahoo KICKR Bike, Stages, Schwinn IC4 / Bowflex C6, Concept2 BikeErg, Keiser M3i with a Bluetooth converter) | **Yes** | Yes | **No** |

- **Stock Peloton:** the Peloton software doesn't share ride data with other Bluetooth devices. [Grupetto](https://github.com/doudar/grupetto), a free app for the Peloton tablet, adds that, and the Watch connects to Grupetto.
- **Bike Studio** (a launcher and updater for the tablet) and **OpenRide** (classes and an on-screen display) are nice companions but not required. With OpenRide plus Grupetto **v0.0.81 or later**, finishing a class on the bike also ends the ride on your Watch.
- **Standard bikes:** anything that works with apps like Zwift over Bluetooth should send power and cadence (plus speed and resistance when the bike provides them). Showing your Watch heart rate *on the bike* needs a special heart-rate input that only Grupetto has today.

## What You'll Need

- **Apple Watch** running **watchOS 10 or later**. The post-ride Effort score needs watchOS 11 or later.
- **iPhone** paired with that Watch, for installing the app and viewing rides in the Fitness app.
- **Mac** with **Xcode** (free from the Mac App Store). You don't need any other tools to install.
- **Paid Apple Developer Program membership** (US$99/year). The project is set up and tested only with a paid team, which provides the Health (HealthKit) permission the app is signed with. Free "Personal Team" signing isn't supported; even where it works, apps signed that way stop opening after 7 days until you reinstall them from Xcode.
- **Developer Mode** turned on for the **iPhone** (`Settings → Privacy & Security → Developer Mode`) and the **Apple Watch** (`Settings → Privacy & Security → Developer Mode` on the Watch). On the Watch, the switch appears after Xcode first sees it.

## Set Up Your Bike

### Peloton (with Grupetto)

1. Install [Grupetto](https://github.com/doudar/grupetto) on the Peloton tablet (v0.0.70 or later to see your Watch heart rate on the bike).
2. Open Grupetto and make sure it's running and broadcasting. Leave it open (or running in the background) while you ride.
3. Close or disconnect anything else that might grab the bike first, such as the Peloton app on a phone or tablet, or Zwift.
4. Optional: add [Bike Studio](https://github.com/jimbasilio/bike-studio) and/or [OpenRide](https://github.com/digitalducktape/OpenRide). They work alongside Grupetto but aren't needed.

### Standard Bluetooth indoor bikes (FTMS / Cycling Power)

1. Wake the bike by pedaling for a few seconds. Most bikes only show up while awake.
2. Disconnect it from any other app or device (Zwift, the maker's app, a phone or tablet). Most bikes accept **only one connection at a time**.
3. **Don't** pair the bike in the Watch's `Settings → Bluetooth`. Bike Studio Watch connects to it directly.

## Install on Your Watch

The Xcode project is already in the repository, so there's nothing to generate. You only add your own signing details.

1. **Get the code** (Terminal):

   ```bash
   git clone https://github.com/jimbasilio/bike-studio-watch.git
   cd bike-studio-watch
   cp Local.xcconfig.example Local.xcconfig
   ```

2. **Edit `Local.xcconfig`** (any text editor) and replace both values:

   ```
   DEVELOPMENT_TEAM = ABCDE12345
   PRODUCT_BUNDLE_IDENTIFIER = com.yourname.bikestudiowatch
   ```

   - **Team ID:** 10 characters, shown at [developer.apple.com/account](https://developer.apple.com/account) → **Membership details**.
   - **Bundle ID:** any reverse-DNS name that's yours (letters, numbers, dots, hyphens). It must differ from `io.github.jimbasilio.bikestudiowatch`. Bundle IDs are unique across all Apple developers, so Xcode can't sign that one under your team.
   - `Local.xcconfig` is gitignored, so your details never get committed.

3. **Open the project:** `open BikeStudioWatch.xcodeproj`. In `Xcode → Settings → Accounts`, sign in with your Apple Developer account.
4. **Connect your devices:** unlock your iPhone, connect it to the Mac with a cable (or put both on the same Wi-Fi), and keep the Watch on your wrist, unlocked, and on its charger or nearby.
5. **Run it:** at the top of Xcode, choose the **BikeStudioWatch** scheme and your **Apple Watch** as the destination, then press **Run** (`Cmd+R`). The first install to a Watch can take several minutes.

> [!TIP]
> As soon as the app opens on your Watch, press **Stop** (`Cmd+.`) in Xcode, then open Bike Studio Watch from the Watch's app list. That disconnects the app from the Xcode debugger so it runs normally. While Xcode stays attached, the Watch can't return to the clock or enter Sleep Focus properly.

## Your First Ride

1. **Open Bike Studio Watch** and tap **Allow** when it asks to use **Bluetooth**.
2. **Pick your bike** from the list. A Peloton shows as something like `Grupetto · 4F2A` (the last 4 characters of its serial); other bikes show their own name. The Watch remembers it and reconnects automatically next time.
3. **Tap Start Ride.** On your very first ride, a one-line note explains why the app uses Apple Health, then Apple's Health sheet appears. Turn everything on and tap **Allow**. That includes **Date of Birth**, which is used only on your Watch to estimate your maximum heart rate (Tanaka formula: 208 − 0.7 × age) for the post-ride Effort score.
4. **Ride on the Metrics screen:** front-and-center live heart rate (HR) with a pulsing heart, active calories, elapsed time, and a strip with cadence (RPM), live power (W), and resistance (RES, when your bike reports it). Distance is shown when you end the ride and on the Summary.
5. **Swipe right for Controls** (**End**, **Pause**/**Resume**, **Lock**, and the bike connection status, or **Reconnect** if the bike drops). **Swipe left for Now Playing** to control your music.
6. **Water Lock:** tap **Lock** on Controls. The app switches back to Metrics first, then locks the screen against sweat. To unlock, **press and hold the Digital Crown**.
7. **Apple Watch Ultra Action Button (optional):** in the Watch's `Settings → Action Button`, choose **Workout → Bike Studio Watch**. Press the Action Button to open the app, connect to your saved bike, and start riding; press it again during the ride to pause or resume. You can also **Press to Pause**: press the **Action Button and side button together** (other Apple Watch models: **Digital Crown and side button**).
8. **End & Save:** swipe right to Controls → **End** → **Save Ride**. To throw the ride away instead, choose **Discard Ride…** and confirm **Discard Ride**.
9. **Review Summary & Effort:** check your totals, adjust the 1–10 Effort rating with `−` / `+` (or tap the number and turn the Digital Crown), then tap **✓** (Done). That saves your Effort to Apple Fitness and takes you back to Ready.

**Good to know:** if you stop pedaling for 15 seconds, the ride auto-pauses, and it resumes when you pedal again. A ride left paused is auto-saved after 5 minutes. Change both with the **gear** button on the Ready screen. Use the **list** button there to **Switch Bike**.

## Your Ride in Apple Fitness

Open the **Fitness** app on your iPhone and tap your **Indoor Cycle** workout. These screenshots are **examples**: what you see depends on what your bike sends. A bike that doesn't report speed, for example, won't have a distance figure.

<table>
  <tr>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/fitness-details.png" alt="Apple Fitness Indoor Cycle workout details: time, distance, calories, average power, cadence, and heart rate" width="320" /><br />
      <sub><b>Workout Details</b><br />Time, distance, calories, avg power, cadence &amp; heart rate</sub>
    </td>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/fitness-charts.png" alt="Apple Fitness Heart Rate, Post-Workout Heart Rate, and Power charts" width="320" /><br />
      <sub><b>Charts</b><br />Heart rate, post-workout heart rate &amp; power</sub>
    </td>
  </tr>
</table>

- **Power Zones:** you get the full **Power** chart and average watts, but no colored power zones. As the note under the chart says, Apple only computes Power Zones for rides recorded in **Apple's own Workout app**, not for workouts saved by other apps.
- **Post-Workout Heart Rate** (recovery) is added by Apple Watch and Health automatically after you end the ride. Keep wearing your Watch for a few minutes afterwards.
- **Effort** (watchOS 11 or later) appears with the workout and counts toward **Training Load** in Fitness.

## Troubleshooting

| Symptom | Fix |
| --- | --- |
| **Bike not found / stuck on Searching** | Only one device can connect to the bike at a time. Close or disconnect Zwift, the Peloton app, and any phone, iPad, or tablet app using the bike. On a Peloton, confirm **Grupetto is open and broadcasting**. Pedal to wake the bike, then tap **Scan Again**. |
| **Bike shows in the Watch's Bluetooth settings / won't connect in the app** | **Don't** pair the bike in the Watch's `Settings → Bluetooth`. If you already did, tap the bike there and **Forget This Device**, then connect from inside Bike Studio Watch. |
| **Bluetooth or Health permission denied / ride won't start** | **Bluetooth:** on the Watch, `Settings → Privacy & Security → Bluetooth → Bike Studio Watch` → on. **Health:** on the Watch, `Settings → Health → Apps → Bike Studio Watch` → turn on all categories (**Workouts** is required). On iPhone: **Health** app → your profile picture → **Apps** → **Bike Studio Watch**. |
| **Dashes instead of numbers, no heart rate on the bike, or connecting to the wrong saved bike** | A dash means your bike doesn't send that value (or briefly stopped sending it). Your heart rate on the bike screen needs **Grupetto v0.0.70+**; standard bikes can't receive it, and sharing pauses whenever the ride is paused. To start over with a different bike: on the Ready screen tap the **list** button (**Switch Bike**) → **Forget Bike**, then pick again. |
| **"Search Paused" or "No Bikes Found"** | The Watch stops searching after 30 seconds to save battery. Wake the bike and tap **Scan Again**. |
| **Xcode: "Failed to register bundle identifier"** | Set your own `PRODUCT_BUNDLE_IDENTIFIER` in `Local.xcconfig` (see [Install on Your Watch](#install-on-your-watch)). |
| **Watch won't go back to the clock after installing** | Press **Stop** (`Cmd+.`) in Xcode and reopen the app from the Watch. |

## Privacy

Everything happens on your Watch. There are no servers, accounts, analytics, ads, or tracking, and the app makes no internet connections at all.

- **Apple Health:** your rides are saved to Apple Health on your own devices. **Date of Birth** is read only to calculate an estimated maximum heart rate for the Effort score, and never leaves your Watch.
- **Your bike:** to reconnect automatically, the Watch remembers your bike's Bluetooth ID, its name, and (for Peloton/Grupetto) its `GRUP-` serial. **Switch Bike → Forget Bike** erases them.
- **Heart rate sharing:** during a ride, your live heart rate goes **only** to the bike you connected, over local Bluetooth, and stops whenever the ride is paused or ended.

Full details: [PRIVACY.md](PRIVACY.md).

## For Developers

### Architecture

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

### Bluetooth GATT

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

### Unit tests

```bash
./scripts/run-tests.sh
```

This compiles the pure-Swift logic suites with `swiftc` and runs them on macOS. You don't need a simulator or signing.

### Project generation (XcodeGen)

`BikeStudioWatch.xcodeproj` is committed and generated from `project.yml`. Regenerate it with [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`) **only** when you add, remove, or rename source files or edit `project.yml`:

```bash
xcodegen generate
```

Commit `project.yml` and the regenerated project together. CI fails if their `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` disagree. Signing comes from `Base.xcconfig` (committed defaults), which optionally includes your gitignored `Local.xcconfig`. Keep `DEVELOPMENT_TEAM` and `PRODUCT_BUNDLE_IDENTIFIER` out of `project.yml` `settings`, or they'll override `Local.xcconfig`. A clean checkout with no `Local.xcconfig` still builds for the Simulator, and that's exactly what CI builds.

### Screenshots

```bash
./scripts/capture-screenshots.sh
```

This builds a Debug Simulator app and captures all **9** demo screens: `searching`, `ready`, `picker`, `timeout`, `metrics`, `disconnected`, `controls`, `end`, `summary`. That's **18 PNGs** in total:

- **49mm Apple Watch Ultra** → `docs/images/<screen>.png` (the README shows `searching`, `ready`, `metrics`, `controls`, `summary`)
- **41mm Apple Watch** → `docs/images/41mm/<screen>.png` (compact-screen layout check)

The script reuses existing Ultra (49mm) and 41mm simulators on the newest watchOS runtime. If one is missing, it creates a temporary one and always deletes it when it exits. Screens are staged with the `-demoScreen <name>` launch argument, which is `#if DEBUG` only and compiled out of Release builds. `docs/images/fitness-*.png` are real iPhone captures and aren't touched.

### Releases

Versions follow [SemVer](https://semver.org).

1. Bump `MARKETING_VERSION` (and `CURRENT_PROJECT_VERSION`) in `project.yml`, run `xcodegen generate`, and merge to `main`.
2. Tag the merge commit `vX.Y.Z` (or `vX.Y.Z-beta.1` for a pre-release) and push the tag.
3. `.github/workflows/release.yml` checks that the tag matches both version files and is on `main` or `release/*`, runs the tests and a Simulator build, then publishes a source-only GitHub Release with auto-generated notes.

Watch apps can't be side-loaded from a release, so users still follow [Install on Your Watch](#install-on-your-watch).

## License

[MIT](LICENSE)
