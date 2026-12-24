# Install it yourself

The app isn't in the App Store yet, so you install it from a Mac. An AI assistant can do most of this for you; see the [README](../README.md#get-it-on-your-watch).

## What you need

- **Apple Watch** with watchOS 10 or newer, and the **iPhone** it's paired with.
- **Mac** with **Xcode**, free from the Mac App Store.
- **Apple account.** A free one works, but the app stops opening after 7 days until you install it again. With a paid Apple Developer membership (US$99/year), it lasts up to a year.

## 1. Get your bike ready

**Peloton:** install [Grupetto](https://github.com/doudar/grupetto) on the bike's tablet, open it, and leave it running while you ride. You need v0.0.70 or newer to see your heart rate on the bike, and v0.0.81 or newer for a class finished in OpenRide to end the ride on your watch. [Bike Studio](https://github.com/jimbasilio/bike-studio) can install it for you.

**Another Bluetooth bike:** pedal for a few seconds to wake it.

Most bikes talk to one device at a time, so close Zwift or any other app connected to it. **Don't** pair the bike in your watch's own Bluetooth settings; the app connects by itself.

## 2. Set up Xcode

1. Open Xcode, go to **Settings → Accounts**, and add your Apple account.
2. Select your account, choose **Manage Certificates**, tap **+**, and add **Apple Development** if there isn't one yet.

## 3. Get the code

In Terminal:

```bash
git clone https://github.com/jimbasilio/bike-studio-watch.git
cd bike-studio-watch
cp Local.xcconfig.example Local.xcconfig
```

Find your Team ID, a 10-character code. This works for free and paid accounts, once you have a certificate:

```bash
security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject
```

It's the part after `OU=`. If you belong to more than one team, check it's the one you want.

Open `Local.xcconfig` in a text editor and fill in both lines:

```
DEVELOPMENT_TEAM = ABCDE12345
PRODUCT_BUNDLE_IDENTIFIER = com.yourname.bikestudiowatch
```

The second line can be any name that's yours, with only letters, numbers, dots and hyphens. It has to be different from ours, because Apple allows each name once. This file stays on your Mac.

## 4. Put it on your watch

1. Turn on **Developer Mode** on your iPhone and your watch: **Settings → Privacy & Security → Developer Mode**. On the watch, the switch appears after Xcode has seen it once.
2. Connect your iPhone to the Mac with a cable. Keep your watch unlocked, on your wrist or charger, and nearby.
3. Run `open BikeStudioWatch.xcodeproj`. At the top of Xcode, choose the **BikeStudioWatch** scheme and your **Apple Watch**, then press **Run**. The first time can take several minutes.
4. When the app opens on your watch, press **Stop** in Xcode, then open it again from the watch's app list. While Xcode is attached, your watch can't go back to the clock properly.

Now [take your first ride](USING.md).
