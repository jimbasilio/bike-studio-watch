# Privacy Policy for Bike Studio Watch

**Effective date:** December 22, 2026 (updated from the December 20, 2026 version: lists every Apple Health data type, Date of Birth, and saved-bike storage)

Bike Studio Watch runs entirely on your Apple Watch. The developer doesn't collect, receive, store, share, or sell any of your data, and there is nothing to collect it with: no servers, no accounts, no analytics, no crash reporting, no advertising, no third-party SDKs, and no network connections of any kind.

## Apple Health (HealthKit)

Apple Health access is requested the first time you start a ride, through Apple's own permission sheet. You can change it at any time in `Settings → Health → Apps → Bike Studio Watch` on the Watch, or in the iPhone **Health** app → your profile picture → **Apps** → **Bike Studio Watch**.

### Data the app reads

| Data type | Why |
| --- | --- |
| Heart Rate | Show live BPM during your ride, share it with your bike (see below), and estimate Effort |
| Active Energy | Show live calories during your ride |
| Cycling Power, Cycling Cadence, Cycling Speed, Cycling Distance | Requested together with the matching write access for the workout the app saves |
| Workout Effort Score (watchOS 11 or later) | Requested together with the matching write access, so the app can update the Effort rating on the ride it just saved |
| **Date of Birth** | Calculates your age on the Watch to estimate your maximum heart rate with the Tanaka formula (208 − 0.7 × age), which is used only to suggest a 1–10 Effort score after the ride. Your date of birth and age are never stored by the app, displayed, or sent anywhere. If you don't allow it, a default maximum heart rate is used. |

### Data the app writes

Each ride you save is written to Apple Health as an **Indoor Cycling** workout with:

- Workout (start, end, duration, and totals)
- Heart Rate
- Active Energy
- Cycling Power
- Cycling Cadence
- Cycling Speed
- Cycling Distance
- Workout Effort Score (watchOS 11 or later, only when you keep or set an Effort rating)

Rides you discard aren't saved. If a ride was saved automatically (for example after a long pause), the Summary screen's **Delete Ride** button removes it from Apple Health. Apple Health data is stored and synced by Apple under [Apple's privacy policy](https://www.apple.com/legal/privacy/), never on any developer server.

## Bluetooth and your bike

- Bluetooth is used only to find and connect directly to a nearby indoor bike: a Peloton running Grupetto, or a standard Bluetooth FTMS / Cycling Power bike. The app receives power, cadence, speed, resistance, and ride start/pause/finish signals from that bike.
- **Heart rate sharing:** during an active, **unpaused** ride, your live heart rate (BPM only) is sent directly over local Bluetooth to the bike you connected, if that bike supports receiving it (currently Grupetto). Sharing stops as soon as the ride is paused or ended, and a heart rate older than 10 seconds is never sent. It goes to no other device or service. What the bike software does with it afterwards is governed by that software.

## Data stored on your Watch

To reconnect to your bike automatically, the app keeps these items in its private storage (`UserDefaults`) on the Watch only:

- The bike's Bluetooth identifier (a random ID assigned by watchOS, not a hardware address)
- The bike's display name
- For a Peloton running Grupetto, the full Grupetto identifier `GRUP-<serial>`, which includes the bike's serial

Tap **Switch Bike → Forget Bike** to erase these at any time; deleting the app also erases them. The app also stores your Auto-Pause, Auto-Save, and Follow Bike Finish preferences, which contain no personal data.

## Analytics and tracking

None. Bike Studio Watch includes no analytics, telemetry, crash-reporting, or advertising code, uses no advertising identifiers, contains no third-party SDKs, and makes no network connections.

## Contact

Questions about this policy? Open an issue at https://github.com/jimbasilio/bike-studio-watch/issues.
