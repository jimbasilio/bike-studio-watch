# Fix a problem

| Symptom | Fix |
| --- | --- |
| **Bike not found / stuck on Searching** | Only one device can connect to the bike at a time. Close or disconnect Zwift, the Peloton app, and any phone, iPad, or tablet app using the bike. On a Peloton, confirm **Grupetto is open and broadcasting**. Pedal to wake the bike, then tap **Scan Again**. |
| **Bike shows in the Watch's Bluetooth settings / won't connect in the app** | **Don't** pair the bike in the Watch's `Settings → Bluetooth`. If you already did, tap the bike there and **Forget This Device**, then connect from inside Bike Studio Watch. |
| **Bluetooth or Health permission denied / ride won't start** | **Bluetooth:** on the Watch, `Settings → Privacy & Security → Bluetooth → Bike Studio Watch` → on. **Health:** on the Watch, `Settings → Health → Apps → Bike Studio Watch` → turn on all categories (**Workouts** is required). On iPhone: **Health** app → your profile picture → **Apps** → **Bike Studio Watch**. |
| **Dashes instead of numbers, no heart rate on the bike, or connecting to the wrong saved bike** | A dash means your bike doesn't send that value (or briefly stopped sending it). Your heart rate on the bike screen needs **Grupetto v0.0.70+**; standard bikes can't receive it, and sharing pauses whenever the ride is paused. To start over with a different bike: on the Ready screen tap the **list** button (**Switch Bike**) → **Forget Bike**, then pick again. |
| **"Search Paused" or "No Bikes Found"** | The Watch stops searching after 30 seconds to save battery. Wake the bike and tap **Scan Again**. |
| **Xcode: "Failed to register bundle identifier"** | Set your own `PRODUCT_BUNDLE_IDENTIFIER` in `Local.xcconfig` (see [Install it yourself](INSTALL.md)). |
| **The app won't open anymore** | With a free Apple account, it stops opening after 7 days. [Install it again](INSTALL.md) from your Mac. Your saved rides stay in Fitness. |
| **Two copies of the app on the watch** | Version 1.0 uses a new app ID, so it installs next to an older copy. Delete the older one and connect to your bike again. Your saved rides stay in Fitness. |
| **Watch won't go back to the clock after installing** | Press **Stop** (`Cmd+.`) in Xcode and reopen the app from the Watch. |

Still stuck? [Open an issue](https://github.com/jimbasilio/bike-studio-watch/issues).
