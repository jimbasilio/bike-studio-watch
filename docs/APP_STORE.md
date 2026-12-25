# App Store release

Everything to paste into [App Store Connect](https://appstoreconnect.apple.com), plus how to upload a build.

## App information

| Field | Value |
| --- | --- |
| Platform | iOS (watch-only apps are listed there) |
| Name | Bike Studio Watch |
| Subtitle | Indoor rides on your wrist |
| Bundle ID | The `PRODUCT_BUNDLE_IDENTIFIER` from `Base.xcconfig`, without `.watchkitapp` |
| SKU | bike-studio-watch |
| Category | Health & Fitness |
| Price | Free |
| Copyright | 2026 Jim Basilio |
| Privacy Policy URL | https://github.com/jimbasilio/bike-studio-watch/blob/main/PRIVACY.md |
| Support URL | https://github.com/jimbasilio/bike-studio-watch/blob/main/docs/HELP.md |

Keep other companies' names out of the name, subtitle, keywords and screenshots.

## Keywords

```text
indoor cycling,cadence,power,watts,heart rate,ftms,bluetooth,trainer,workout,fitness,resistance
```

## Description

```text
See your indoor ride on your Apple Watch. Bike Studio Watch connects to your Bluetooth indoor bike and shows your heart rate, power, cadence, resistance, calories and time while you ride.

A COMPATIBLE BIKE IS REQUIRED
Works with indoor bikes that support the Bluetooth Fitness Machine (FTMS) or Cycling Power standards. What you see depends on what your bike sends.

KEEPS UP WITH YOU
Stop pedaling and your ride pauses. Start again and it picks up where you left off.

SAVED TO APPLE HEALTH
With your permission, the app reads your heart rate and active energy from Apple Health, and saves each ride there as an Indoor Cycle workout with power, cadence, speed and distance when your bike reports them. Your rides appear in the Fitness app and count toward your rings. Your date of birth, if you share it, is used only on your watch to suggest an effort rating.

PRIVATE
No account, no ads, no tracking and no internet connection. During a ride, your live heart rate is sent over Bluetooth to your bike if the bike supports it. It goes nowhere else.

COMPATIBILITY NOTE
Peloton Bike and Bike+ work only when Grupetto, a separate open-source app, is installed and running on the bike.

Bike Studio Watch is free, open source and independent. It is not affiliated with or endorsed by Peloton Interactive, Inc. or Apple Inc.
```

## Screenshots

Upload the four JPEGs in [`docs/images/app-store/`](images/app-store/) under the **Apple Watch** tab (410 × 502). To make them again, run `./scripts/capture-screenshots.sh --app-store`.

## Privacy and other questions

- **App Privacy:** Data Not Collected. Health data stays on the watch and in Apple Health, and heart rate goes only to the rider's own bike.
- **Encryption:** already answered in the build. The app has no encryption of its own.
- **Age rating:** there's nothing mature in the app. Answer yes to health or wellness topics, because it shows heart rate and effort. That makes it 9+.
- **Content rights:** the app has no third-party content.
- **Regulated medical device:** no. Apple asks because the app is in Health & Fitness.
- **Countries:** everywhere except mainland China, which asks for extra filings.
- **EU trader status:** this one is your decision. Apple shows a trader's contact details on the store page.

## Notes for App Review

Put the video link in the first line, then paste this in:

```text
Demo video on a physical Apple Watch and bike: <VIDEO LINK>

This watch-only app needs a Bluetooth indoor bike that supports the Fitness Machine Service (FTMS) or Cycling Power Service. Without a bike it can search, but a ride can't be started, so the video shows a complete ride. There is no login.

To test with a bike:
1. Pedal to wake the bike, and close other apps connected to it.
2. Open Bike Studio Watch, allow Bluetooth, and choose the bike.
3. Tap Start Ride and allow Apple Health access.
4. Pedal. Heart rate, power, cadence and resistance update live.
5. Stop pedaling for 15 seconds. The ride pauses. Pedal to resume.
6. Swipe right, tap End, then Save Ride. The workout appears in the Fitness app.

Apple Health: used to run the workout session, show heart rate and active energy, and save the ride. Date of birth is used only on the watch to estimate maximum heart rate for the effort suggestion.

Bluetooth: used only to talk to the bike. If the bike supports it, live heart rate is sent to the bike's screen during an active ride. The app makes no internet connections.

Peloton: the app contains no Peloton software and uses no Peloton account or service. It connects over Bluetooth to Grupetto, a separate open-source app the rider has installed on their own bike. The app does not install or change anything on the bike.
```

## The review video

Apple [requires a video](https://developer.apple.com/help/app-review/before-submitting-for-review/complete-review/) for apps that need hardware. It has to show the app on a real watch connecting to a real bike, and it can't be a screen recording. About a minute filmed on a phone is enough, and your face doesn't need to be in it.

Before filming, tap **Switch Bike → Forget Bike** so the video shows the first connection.

1. Show the bike and the watch on your wrist in the same shot.
2. Open the app and pick the bike.
3. Tap **Start Ride** and pedal. Hold the watch steady so the changing numbers are readable.
4. Stop pedaling until the ride pauses, about 15 seconds.
5. Swipe right, tap **End**, then **Save Ride**, and show the summary.

Upload it somewhere that gives you an unlisted link, and check that the link opens without signing in. Then replace the `[ADD VIDEO LINK BEFORE SUBMITTING]` placeholder in the review notes. You can also attach the file under **App Review Information**.

## Upload a build

1. Set `DEVELOPMENT_TEAM` in `Local.xcconfig` to a team with a paid membership. If you upgraded a free account, the Team ID stays the same, and Xcode may still call it a Personal Team.
2. For every upload, raise `CURRENT_PROJECT_VERSION` in `project.yml` and run `xcodegen generate`.
3. In Xcode, choose the **BikeStudioAppStore** scheme and **Any iOS Device**, then **Product → Archive**.
4. Choose **Distribute App → App Store Connect**.
5. Install the build from TestFlight and do a real ride before you submit it.

The version in App Store Connect has to match `MARKETING_VERSION` exactly (`1.0.0`, not `1.0`).

### From the command line

This makes a signed `.ipa` without uploading it. If the export succeeds, your team and app IDs are set up correctly.

```bash
xcodebuild -project BikeStudioWatch.xcodeproj -scheme BikeStudioAppStore -configuration Release \
  -destination 'generic/platform=iOS' -archivePath build/BikeStudioWatch.xcarchive \
  -allowProvisioningUpdates archive
```

Save this as `build/ExportOptions.plist`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>app-store-connect</string>
    <key>destination</key>
    <string>export</string>
    <key>signingStyle</key>
    <string>automatic</string>
</dict>
</plist>
```

```bash
xcodebuild -exportArchive -archivePath build/BikeStudioWatch.xcarchive \
  -exportOptionsPlist build/ExportOptions.plist -exportPath build/export -allowProvisioningUpdates
```
