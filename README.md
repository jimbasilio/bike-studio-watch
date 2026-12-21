# Bike Studio Watch

Standalone watchOS app that connects an Apple Watch directly to an indoor bike over Bluetooth LE — with no iPhone in the middle, no cloud relay, and no extra dongle.

<table>
  <tr>
    <td align="center" width="20%">
      <img src="docs/images/searching.png" alt="Searching for indoor bike" width="160" /><br />
      <sub><b>Searching</b><br />Auto-finds saved bike</sub>
    </td>
    <td align="center" width="20%">
      <img src="docs/images/ready.png" alt="Connected and ready to start ride" width="160" /><br />
      <sub><b>Ready</b><br />Connected · HR + live preview</sub>
    </td>
    <td align="center" width="20%">
      <img src="docs/images/metrics.png" alt="Active ride metrics screen" width="160" /><br />
      <sub><b>Active Ride</b><br />3s watts, kcal, BPM, RPM, RES</sub>
    </td>
    <td align="center" width="20%">
      <img src="docs/images/controls.png" alt="Sweaty-finger ride controls grid" width="160" /><br />
      <sub><b>Controls</b><br />End, Pause, Water Lock</sub>
    </td>
    <td align="center" width="20%">
      <img src="docs/images/summary.png" alt="Post-ride summary screen" width="160" /><br />
      <sub><b>Summary</b><br />Saved to Apple Health</sub>
    </td>
  </tr>
</table>

watchOS does not let third-party apps act as a standard BLE Heart Rate peripheral (`0x180D`), which is why watch-to-bike bridges normally bounce through an iPhone app and drop when the phone locks. Bike Studio Watch flips the direction: the Watch connects outward as a BLE central to the bike's existing GATT server (such as [Grupetto](https://github.com/doudar/grupetto) on a Peloton Bike/Bike+, or any standard Bluetooth FTMS indoor bike).

Works standalone on any supported bike, and pairs cleanly with [Bike Studio](https://github.com/jimbasilio/bike-studio), [Grupetto](https://github.com/doudar/grupetto), and [OpenRide](https://github.com/digitalducktape/OpenRide).

```mermaid
flowchart LR
    Watch["Apple Watch<br/>(Bike Studio Watch)"]
    Bike["Indoor Bike<br/>(Grupetto / FTMS BLE)"]
    Health["Apple Health &amp; Fitness<br/>(Workout + Power + Cadence + HR)"]

    Watch -- "Live HR (BPM)" --> Bike
    Bike -- "Power, Cadence, Speed, Resistance" --> Watch
    Watch -- "Native HKWorkoutSession" --> Health
```

## Features
- **Watch -> Bike live HR:** Runs a native indoor cycling `HKWorkoutSession` and writes live BPM directly to the bike's Heart Rate Input GATT characteristic.
- **Bike -> Watch native Apple Fitness recording:** Subscribes to standard FTMS Indoor Bike Data (`0x1826` / `0x2AD2`, with Cycling Power `0x1818` / `0x2A63` fallback) and saves watts, cadence, speed, distance, active calories, and heart rate directly to Apple Health.
- **Built for real rides:** Big 3-second rolling power readout, live active calories, heart rate, cadence, and resistance on one glanceable screen (with Always-On Display dimming), a dedicated Controls page (Pause/Resume, Water Lock, End), Now Playing page, and automatic **Apple Fitness Effort / Training Load** scoring (`watchOS 11+`, with a `-`/`+` override right on the Ride Saved summary).
- **Hardware controls:** Supports the Apple Watch Ultra Action Button (`StartWorkoutIntent` / `PauseWorkoutIntent`) and watchOS two-button Press to Pause (`pauseOrResumeRequest`).
- **Auto-pause, auto-save & bike-synced finish:** Automatically pauses HealthKit after 15s of zero pedaling (hands-free resume when you pedal), nudges at 3m, and auto-saves forgotten rides at 5m (configurable: Off / 5 / 10 / 15m). When paired with Grupetto + OpenRide (or an FTMS bike sending Machine Status `0x2ADA`), finishing a ride on the bike immediately pauses the Watch and auto-saves after a 15s grace window.
- **Reliable reconnect & battery-friendly idle:** Automatically handles Android BLE MAC rotation (`GRUP-` scan-response matching), keeps scanning across wrist-down dimming with a wall-clock 30s timeout, stops scanning immediately on Digital Crown / Return-to-Clock, and auto-disconnects an idle bike after 5 minutes if no ride is started.

## Compatibility

| Setup | Watch -> Bike HR | Bike -> Watch Metrics | Notes |
| --- | --- | --- | --- |
| **Peloton Bike / Bike+ + [Grupetto](https://github.com/doudar/grupetto)** | Yes | Yes | Full two-way BLE + automatic Android BLE MAC-rotation reconnect |
| **Standard FTMS / Cycling Power bikes** | Bike-dependent | Yes | Reads FTMS (`0x1826` / `0x2AD2`) or Cycling Power (`0x1818` / `0x2A63`) into Apple Health |
| **Apple Watch** | watchOS 10+ | watchOS 10+ | Standalone watch-only app (`WKWatchOnly`); Action Button supported on Apple Watch Ultra |

### Apple Health Metrics Recorded
Every saved ride writes a native **Indoor Cycling** workout to Apple Health with:
- Heart Rate (`BPM`) & Post-Workout Heart Rate recovery
- Active Energy Burned (`kcal`)
- Cycling Power (`W`, with full time-series chart in Apple Fitness)
- Cycling Cadence (`RPM`)
- Cycling Speed & Cycling Distance (`mi` / `km`)

<table>
  <tr>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/fitness-details.png" alt="Apple Fitness Indoor Cycle workout details showing power, cadence, heart rate, distance, and calories" width="320" /><br />
      <sub><b>Apple Fitness — Workout Details</b><br />Time, distance, calories, avg power, cadence &amp; HR</sub>
    </td>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/fitness-charts.png" alt="Apple Fitness Heart Rate, Post-Workout Heart Rate, and Cycling Power charts" width="320" /><br />
      <sub><b>Apple Fitness — Native Graphs</b><br />Heart Rate, recovery HR &amp; Cycling Power</sub>
    </td>
  </tr>
</table>

## GATT Protocol

Bike Studio Watch discovers bikes advertising standard FTMS (`0x1826`) or Cycling Power (`0x1818`), then looks for:

| Service / Characteristic | UUID | Direction | Format |
| --- | --- | --- | --- |
| Fitness Machine / Indoor Bike Data | `0x1826` / `0x2AD2` | Bike -> Watch | Bluetooth SIG FTMS Indoor Bike Data |
| Fitness Machine / Machine Status | `0x1826` / `0x2ADA` | Bike -> Watch | Bluetooth SIG FTMS Stop / Pause / Resume status (optional) |
| Cycling Power / Measurement | `0x1818` / `0x2A63` | Bike -> Watch | Bluetooth SIG Cycling Power (watts fallback) |
| Heart Rate Input Service | `7a4c0001-8c3d-4e5b-9f12-3a6b7c8d9e0f` | Custom primary | Advertised in GATT table (not in 31-byte adv packet) |
| Heart Rate Write Characteristic | `7a4c0002-8c3d-4e5b-9f12-3a6b7c8d9e0f` | Watch -> Bike | `[0x00, uint8_bpm]` (or 1-byte raw BPM), Write / Write Without Response |
| Ride Lifecycle Characteristic | `7a4c0003-8c3d-4e5b-9f12-3a6b7c8d9e0f` | Bike -> Watch | 8-byte LE `[ver=1, state, rideId(u32), seq(u16)]`, Read + Notify |

If the bike does not expose the Heart Rate Input service, Bike Studio Watch still connects and records FTMS watts, cadence, speed, distance, and calories into Apple Health.

## Building & Installing

Requires Xcode with the watchOS 10+ SDK, a paid Apple Developer Team ID (required by Apple for the **HealthKit** entitlement), and [XcodeGen](https://github.com/yonaskolb/XcodeGen) only if you edit `project.yml`.

```bash
cp Local.xcconfig.example Local.xcconfig
# edit Local.xcconfig with your Apple Team ID
xcodegen generate
open BikeStudioWatch.xcodeproj
```

Select your Apple Watch as the run destination and press Run (`Cmd+R`).

> **Tip after deploying from Xcode:** Press **Stop (`Cmd+.`)** in Xcode right after the app finishes installing and launch Bike Studio Watch directly from your Watch icon. Leaving an active Xcode run session attached prevents watchOS from returning to the clock and entering Sleep Focus normally.

### Updating README Screenshots

After changing any watchOS UI, regenerate all five screenshots in `docs/images/` using the watchOS Simulator:

```bash
./scripts/capture-screenshots.sh
```

*(Uses `#if DEBUG`-only `-demoScreen` launch arguments that are compiled out of Release builds.)*

## Privacy & License
- Privacy Policy: [PRIVACY.md](PRIVACY.md) (no data collection, no servers, no third-party SDKs)
- License: [MIT](LICENSE)
