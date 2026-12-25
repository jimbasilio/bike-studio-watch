# AGENTS.md: install Bike Studio Watch for a rider

You're helping someone put this app on their Apple Watch. Assume they've never opened Xcode. Do everything you can yourself, give them one thing to tap at a time, keep messages short, and wait for them to say it's done. `docs/INSTALL.md` has the same steps written for a person.

## Ground rules

- **Look first, change nothing, then say what you found.** Get a clear **Yes** before you install anything or build to their devices.
- **They sign in themselves.** Never ask for or type an Apple password or code.
- **Keep their details private.** `Local.xcconfig` holds their Team ID. Never commit it or post it anywhere.
- **Say these up front, before any work:** it needs a Mac with Xcode, and with a free Apple account the app stops opening after 7 days until it's installed again. Let them decide if that's worth it.
- **Never tell them to buy a membership.** A free account works. A paid one (US$99/year) only makes it last longer.

## 1. Check what's there (read-only)

```bash
sw_vers -productVersion
xcodebuild -version
security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject
xcrun devicectl list devices
```

- **No Xcode:** have them install it from the Mac App Store and open it once. It's a large download.
- **Xcode asks about its license or extra components:** have them open Xcode and accept.
- Ask which bike they have. On a Peloton they also need Grupetto on the bike: [Bike Studio](https://github.com/jimbasilio/bike-studio) can set that up. Don't change the bike from here.

## 2. Sign in to Xcode

If there's no certificate, have them open **Xcode → Settings → Accounts**, add their Apple account, then choose **Manage Certificates → + → Apple Development**.

The Team ID is the 10 characters after `OU=` in the certificate command above. If they have more than one certificate, list them all (`security find-certificate -a`) and ask which team to use.

## 3. Fill in `Local.xcconfig`

If the file already exists, read it and keep it. Otherwise copy `Local.xcconfig.example` and set `DEVELOPMENT_TEAM` and a `PRODUCT_BUNDLE_IDENTIFIER` that's unique to them, such as `com.theirname.bikestudiowatch`. Keep the same one for every reinstall, or they'll end up with two copies of the app.

## 4. Connect the iPhone and watch

1. Have them plug the iPhone into the Mac, unlock it, and tap **Trust** if it asks. The watch should be unlocked and nearby.
2. Have them turn on **Settings → Privacy & Security → Developer Mode** on the iPhone, then on the watch. Each restarts. The watch's switch appears after Xcode has seen it once.
3. `xcrun devicectl list devices` should list the watch. If there's more than one, ask which.

## 5. Build and install

Tell them this registers their watch with their Apple account and installs the app, and get a **Yes**. Then:

```bash
xcodebuild -project BikeStudioWatch.xcodeproj -scheme BikeStudioWatch \
  -destination 'platform=watchOS,id=<WATCH_ID>' -derivedDataPath build \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration build
xcrun devicectl device install app --device <WATCH_ID> build/Build/Products/Debug-watchos/BikeStudioWatch.app
```

Get `<WATCH_ID>` from `xcodebuild -project BikeStudioWatch.xcodeproj -scheme BikeStudioWatch -showdestinations`.

The watch can be slow to connect. If it fails twice, don't keep trying: run `open BikeStudioWatch.xcodeproj` and have them choose the **BikeStudioWatch** scheme and their watch at the top, then press **Run**. When the app opens on the watch, have them press **Stop** in Xcode.

If they already had a version from before 1.0, the watch now shows two copies. Have them delete the older one; saved rides stay in Fitness.

Ignore the `BikeStudioAppStore` scheme. It's only for uploading to the App Store.

If the iPhone or watch says the developer isn't trusted, have them follow the message, usually **iPhone Settings → General → VPN & Device Management**.

If Xcode says it can't register the name, choose a different `PRODUCT_BUNDLE_IDENTIFIER`.

## 6. First ride

1. On a Peloton, open Grupetto. On another bike, pedal to wake it. Close anything else connected to the bike, such as Zwift.
2. **They shouldn't pair the bike in the watch's Bluetooth settings.** If they already did, have them choose **Forget This Device** there.
3. Open the app on the watch, allow Bluetooth, pick the bike, and tap **Start Ride**. Turn everything on when Apple Health asks.
4. Pedal, and check the numbers move. Then end the ride and choose **Save Ride**, or **Discard Ride** if it was only a test.

Finish by telling them the date it will stop opening if they used a free account, and that they can ask you to install it again. For problems, use `docs/HELP.md`.

## Changing the code

See `docs/DEVELOPERS.md`. Run `./scripts/run-tests.sh` before you commit.
