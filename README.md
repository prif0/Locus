# Locus

Free and open-source iPhone location teleport. Tap the map, search a place, or drive a route — Locus injects coordinates through Apple’s **developer location service** into `locationd`, so Maps and other apps see the spoofed GPS (not just a Wi‑Fi lookup that outdoor GPS will overwrite).

<p align="center">
  <img src="docs/screenshots/map.png" alt="Locus map with spoof pin" width="180" />
  <img src="docs/screenshots/spoofing.png" alt="Locus spoofing in 3D" width="180" />
  <img src="docs/screenshots/route.png" alt="Locus route on map" width="180" />
</p>

## Features

- One-tap teleport (map pin or place search)
- Schedule an arrival time or follow a route at walking, running, cycling or driving speed
- Walk/Drive routing on real roads & footpaths (MapKit)
- Draw a path or import / export GPX
- Background keep-alive + live status bar + drop alerts
- Favorites & recents
- First-run setup walkthrough
- Fully on-device — no analytics, nothing uploaded

## Install

See [SETUP.md](SETUP.md) for full steps. Use the unsigned build instructions below for this fork.

Bundle ID: `com.chrismack.locus`

### LiveContainer

File pickers often don’t work inside LiveContainer. Use one of these:

1. Long-press **Locus** → **Settings** → enable **Fix File Picker**, then try Import again.
2. Share the pairing file **into LiveContainer → Locus**.
3. Copy the RPPairing plist contents → in Locus use **Paste RPPairing from clipboard** (setup or Settings).

## How it works

Locus uses the MIT-licensed [idevice](https://github.com/jkcoxson/idevice) FFI to talk to Apple’s DVT location simulation over an on-device developer tunnel (the same class of mechanism Xcode uses).

**iOS 27:** Settings → **Pair on this iPhone** advertises `_remotepairing-pairable-host._tcp`. Confirm the 6-digit code under Settings › Privacy & Security › Developer Mode › Pair with Host — no computer.

**iOS 18–26:** import an **RPPairing** file once from [idevice_pair](https://github.com/jkcoxson/idevice_pair/releases).

Also install **[LocalDevVPN](https://apps.apple.com/us/app/localdevvpn/id6755608044)** (loopback tunnel, default `10.7.0.1`), then sideload Locus.

Start a teleport on Wi‑Fi first; the session can keep working on cellular afterward.

## License

MIT. `Vendor/idevice` contains the idevice FFI (MIT). Locus is an independent open-source project and is not affiliated with Mirage / Wapixel.

Based on [Ernarsan/Locus](https://github.com/Ernarsan/Locus) and [ChrisMack32/Locus](https://github.com/ChrisMack32/Locus).

## Locus Pro 2.0

In Routes, add intermediate pins in order, build the road route, and save it under a name. Load a saved trip and tap Follow route to replay it. Swipe to delete. Saved paths stay on the device in a protected file. Stop pins are waypoints, with no timed layover.

Depart later holds the start until the selected time while the app can run. This is an in-memory schedule, not a system wake alarm. Simulate traffic varies pace mathematically, without a live traffic feed. It adds 25% to the default duration and respects a chosen arrival time.

## Scheduled routes

Open Routes. Select a start and end and build a road route, or use a drawn path or GPX track. Choose **Arrive at**, set the local date and time, then tap **Follow route**. Locus advances by the same fraction of the total distance as the time elapsed. Tap **Arrive at** on the map during a trip and save a new time to adjust the remaining speed without restarting. Locus stays at the destination on arrival. **End Route** holds the current position. **Stop** ends spoofing.

A separate countdown must finish after the planned arrival. When iOS suspends Locus or the tunnel drops, movement catches up to the schedule once execution and connectivity return. The exact arrival time cannot be guaranteed during an interruption.

## Duration and recovery

Drop a pin, then open the timer. Choose **Unlimited** for no deadline or **Countdown** for a preset or a **Custom** duration from 5 seconds through 24 hours. You can also enter coordinates manually. Teleport and routes use the same background location session. Pause freezes only the countdown. Stop cancels movement and retries, then requests your real location.

Allow location access for background use and notifications for expiry reminders. Locus requests background location updates during a session and retains the existing audio support for timed sessions and pairing. These features use battery. [iOS can still suspend or terminate apps](https://developer.apple.com/documentation/corelocation/handling-location-updates-in-the-background), including while locked. Unlimited means no scheduled stop. It cannot survive a force-quit as a running process.

Locus refreshes a stationary position every eight seconds and retries a failed developer connection after 2, 4, 8, 16 and then 30 seconds, using the last successful position. It also checks on return to the foreground. If LocalDevVPN itself stops, tap **Connect LocalDevVPN** to enable it again. Locus cannot silently start another app’s VPN or approve pairing for you.

A countdown uses an absolute deadline. If iOS suspends the process, clearing can be delayed until Locus runs again. Reopen Locus, reconnect the tunnel and use **Retry** in the timer if necessary. Check Maps to confirm the result. After termination, timed sessions can restore their saved point and deadline. Unlimited sessions and route progress are not relaunched automatically.

## Build and sign

Push to main or master, or manually run **Build iOS IPA** under Actions. Download **Locus-Unsigned-ipa** within 14 days and extract the ZIP. The IPA is unsigned. Use a trusted signer with a valid Apple certificate, its private key and a matching provisioning profile covering the app ID and device. See [Apple’s provisioning guide](https://developer.apple.com/help/account/provisioning-profiles/create-an-ad-hoc-provisioning-profile/). Keep these files and pairing records out of Git. Sign with the same identity and bundle ID for updates. Enable Developer Mode when required.

For a local build, run `xcodegen generate` on macOS with Xcode 26 or later. The simulator runs controller tests with device-only services unavailable. The arm64 archive links the original idevice library. The iOS 27 pairing flow is retained. Verify iOS 27.2 on a physical device with the intended certificate by pairing, teleporting, locking the screen, interrupting and restoring LocalDevVPN, and confirming both Stop and a custom countdown clear the location. Developer service behavior can change between iOS releases.
