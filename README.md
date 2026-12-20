# Bike Studio Watch

Standalone watchOS app that connects an Apple Watch directly to an indoor bike over Bluetooth LE, with no iPhone in the middle, no cloud relay, and no extra dongle.

watchOS does not let third-party apps act as a standard BLE Heart Rate peripheral (`0x180D`), which is why watch-to-bike bridges normally bounce through an iPhone app and drop when the phone locks. Bike Studio Watch flips the direction: the Watch connects outward as a BLE central to the bike's existing GATT server (such as [Grupetto](https://github.com/doudar/grupetto) on a Peloton Bike/Bike+, or any standard Bluetooth FTMS indoor bike).

Works standalone on any supported bike, and pairs cleanly with [Bike Studio](https://github.com/jimbasilio/bike-studio), [Grupetto](https://github.com/doudar/grupetto), and [OpenRide](https://github.com/digitalducktape/OpenRide).

## Features
- **Watch -> Bike live HR:** Runs a native indoor cycling `HKWorkoutSession` and writes live BPM directly to the bike's Heart Rate Input GATT characteristic.
- **Bike -> Watch native Apple Fitness recording:** Subscribes to standard FTMS Indoor Bike Data (`0x1826` / `0x2AD2`, with Cycling Power `0x1818` / `0x2A63` fallback) and saves watts, cadence, speed, distance, active calories, and heart rate directly to Apple Health.
- **Built for real rides:** Big 3-second rolling power readout, live active calories, heart rate, cadence, and resistance on one glanceable screen, plus a dedicated Controls page (Pause/Resume, Water Lock, End) and Now Playing page.
- **Hardware controls:** Supports the Apple Watch Ultra Action Button (`StartWorkoutIntent` / `PauseWorkoutIntent`) and watchOS two-button Press to Pause (`pauseOrResumeRequest`).
- **Reliable reconnect:** Automatically handles Android BLE MAC rotation (`GRUP-` scan-response matching) and idle sleep without needing to re-pair.

## GATT Protocol

Bike Studio Watch discovers bikes advertising standard FTMS (`0x1826`) or Cycling Power (`0x1818`), then looks for:

| Service / Characteristic | UUID | Direction | Format |
| --- | --- | --- | --- |
| Fitness Machine / Indoor Bike Data | `0x1826` / `0x2AD2` | Bike -> Watch | Bluetooth SIG FTMS Indoor Bike Data |
| Cycling Power / Measurement | `0x1818` / `0x2A63` | Bike -> Watch | Bluetooth SIG Cycling Power (watts fallback) |
| Heart Rate Input Service | `7a4c0001-8c3d-4e5b-9f12-3a6b7c8d9e0f` | Custom primary | Advertised in GATT table (not in 31-byte adv packet) |
| Heart Rate Write Characteristic | `7a4c0002-8c3d-4e5b-9f12-3a6b7c8d9e0f` | Watch -> Bike | `[0x00, uint8_bpm]` (or 1-byte raw BPM), Write / Write Without Response |

If the bike does not expose the Heart Rate Input service, Bike Studio Watch still connects and records FTMS watts, cadence, speed, distance, and calories into Apple Health.

## Building & Installing

Requires Xcode with the watchOS 10+ SDK (and [XcodeGen](https://github.com/yonaskolb/XcodeGen) only if you edit `project.yml`).

```bash
cp Local.xcconfig.example Local.xcconfig
# edit Local.xcconfig with your Apple Team ID
xcodegen generate
open BikeStudioWatch.xcodeproj
```

Select your Apple Watch as the run destination and press Run (`Cmd+R`). A free Apple ID works for personal testing (7-day signing window).

## Privacy & License
- Privacy Policy: [PRIVACY.md](PRIVACY.md) (no data collection, no servers, no third-party SDKs)
- License: [MIT](LICENSE)
