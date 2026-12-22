# KidVid

A dedicated offline kids video player. YouTube Shorts-style swipe interface, designed for children (including autistic kids) who love replaying segments — without escaping into other apps.

**iOS (first cut):** native SwiftUI app in [`ios/`](ios/) — open `ios/KidVid.xcodeproj` on a Mac. Same sync API as Android (`https://files.signal.observer`). See [ios/README.md](ios/README.md) for Xcode / sideload, Guided Access lockdown, and cloning the Android library onto an iPhone.

## The Hardware

Originally built on a spare Moto phone; also targets **Fire HD 10 Plus (Fire OS / Android 9)** and modern Pixels with the **same APK** (`minSdk 21`).

- **Phone (example)**: Moto G Pure (Android 11)
- **Tablet (example)**: Fire HD 10 Plus
- **Storage**: micro SD and/or internal / app-specific dirs
- WiFi ADB when set up on the device

## Features

### Gesture Controls
| Gesture | Action |
|---------|--------|
| Swipe up | Next video |
| Swipe down | Previous video |
| **Hard / long press** (not in exit corner) | **Back 10 seconds** (repetitive replay) |
| Film button (top-right) | Video picker + sync |
| Seek bar (bottom) | Scrub |

### Kid-Friendly Design
- Fullscreen immersive UI
- Auto-plays on boot (when boot receiver can run)
- **Soft lockdown by default** (works without Device Owner)
- Optional **Device Owner hard mode** for true lock-task
- Works completely offline
- No ads, no algorithms, no rabbit holes

### Parent delete (from the phone / Fire app)
Junk that slipped into the library (e.g. a Shorts face-gag) can be removed without a computer:

1. Open the video picker (film button).
2. **Press and hold** a thumbnail for **~5 seconds** (a normal tap still just plays).
3. Enter parent PIN **`123456`**.
4. On success the file is deleted from the device, removed from the **shared library** (`DELETE /videos/<filename>?parent=1`), and teed as a pending delete so other devices drop it on next sync.

Wrong PIN or Cancel leaves the library unchanged. Lock-task / sticky lockdown behavior is untouched.

### Multi-device sync (shared library + acks)

Pixel, Fire, and multiple iPhones all pull from **one shared library**. Clients **do not** delete server files after download (that starved other devices). Instead:

1. Each install has a stable `device` id (e.g. `pixel-…`, `iphone-yellow`, or a generated UUID in prefs).
2. `GET /videos?device=<id>` lists only files that device has not yet acked.
3. After download or local size-match → `PUT /acked/<name>?device=<id>`.
4. Library stays on the server **permanently** (acks only hide it from that device’s list). Parent PIN / CoS `DELETE ?parent=1` is what removes it.

See [`video-server/README.md`](video-server/README.md) for endpoints and ingest notes.

### Remote delete (CoS / scripts — no adb)
Tee a **pending delete** and/or remove from the shared library. On the next sync the app removes the local file and clears the marker:

```bash
# Remove from shared library (also tees pending deletes for known devices):
curl -X DELETE "https://files.signal.observer/videos/SOME_FILE.mp4?parent=1"

# Or tee a durable pending delete without removing the library file yet:
curl -X PUT "https://files.signal.observer/deletes/SOME_FILE.mp4?device=phone"
curl -X PUT "https://files.signal.observer/deletes/SOME_FILE.mp4?device=fire"
# Or all known devices (omit ?device=):
curl -X PUT "https://files.signal.observer/deletes/SOME_FILE.mp4"

# Inspect / clear markers:
curl -s "https://files.signal.observer/deletes?device=phone"
curl -X DELETE "https://files.signal.observer/deletes/SOME_FILE.mp4?device=phone"
```

Requires the KidVid server build that serves `deletes.json` + `acks.json` (see `video-server/`). Deploy that to Hetzner behind `files.signal.observer` for production.
## Lockdown (Fire HD vs phone)

Kids must not casually leave KidVid into Home / Recents / Docs-like apps. Reality on Fire OS:

| Mode | Needs factory reset? | What it does |
|------|----------------------|--------------|
| **Soft (default)** | No | Screen-pin (`startLockTask`), immersive UI, swallows Back, **sticky bring-to-front** if the app loses focus, re-pins on resume |
| **Hard (Device Owner)** | Usually yes on Fire | Allowlists only KidVid for lock-task, disables Home/Recents/status bar/keyguard features when APIs allow, prefers KidVid as HOME |

Soft pin alone is escapable on Fire (Amazon launcher + unpin gestures). Sticky relaunch is the practical defense without Device Owner. Hard mode is optional when you can afford a wipe.

### Parent exit (deliberate)

While KidVid is running:

1. **7 quick taps** in the **top-left corner**, or
2. **Long-press** the **top-left corner**

That calls `stopLockTask`, disables sticky return, shows “Parent exit”, and finishes the activity.

### Optional Fire ADB harden (out of band)

Disable Amazon clutter packages the kid escapes into (Docs, store, etc.). Does not require Device Owner:

```bash
chmod +x scripts/fire-harden.sh
./scripts/fire-harden.sh
# or: ./scripts/fire-harden.sh <serial>
```

Re-enable with `adb shell pm enable <package>`.

### Optional Device Owner hard mode

Fire makes `dpm set-device-owner` painful (often requires **no accounts** and a **factory reset**). Only do this if soft mode is not enough.

```bash
# After install, with no Google/Amazon accounts (or post-reset):
adb shell dpm set-device-owner com.kidvid/.KidVidDeviceAdmin
adb shell am start -n com.kidvid/.MainActivity
```

Clear Device Owner later (unpins hard mode):

```bash
adb shell dpm remove-active-admin com.kidvid/.KidVidDeviceAdmin
```

When Device Owner is active, KidVid sets lock-task packages/features, tries to disable keyguard/status bar, and registers itself as the preferred HOME activity.

## Building the APK

```bash
cd app
bash build.sh
```

Output: `app/kidvid.apk`

### Build Requirements
- Android SDK (`platforms;android-30`, build-tools with `aapt2`/`d8`/`apksigner`)
- Java (`javac`)
- No Gradle — raw aapt2/javac/d8
- `ANDROID_HOME` / `ANDROID_SDK_ROOT`, or a common SDK path (`~/android-sdk`, Homebrew commandlinetools, etc.)

### Signing
Debug keystore: `app/debug.keystore`
- Keystore password: `android`
- Key alias: `androiddebugkey`
- Key password: `android`

## iOS app (SwiftUI)

```bash
open ios/KidVid.xcodeproj   # macOS + Xcode 15+, iOS 17+
```

- Sync / parent-delete / picker / player mirror the Android spirit against the same HTTP API.
- On-device library path: `Documents/kidvid/videos/` (Finder file sharing enabled).
- Kid lockdown: use **Guided Access** or supervised Single App Mode (see [ios/README.md](ios/README.md)).
- Next step: run `ios/scripts/clone-from-android.sh` intent flow to seed the iPhone from the Android library.

## The CLI Tool

Located in `kidvid-cli/` — manages content on the phone over WiFi.

```bash
kidvid-cli/kidvid search "sesame street"
kidvid-cli/kidvid add <internet-archive-url>
kidvid-cli/kidvid sync
kidvid-cli/kidvid list
kidvid-cli/kidvid status
kidvid-cli/kidvid launch
kidvid-cli/kidvid reboot
kidvid-cli/kidvid connect
```

Requires ADB over WiFi set up on the device.

## Content

### Currently Loaded (20 videos)
- WordWorld (Marianne's favorite!)
- Popeye (6)
- Superman (2)
- Betty Boop (2)
- Casper, Woody Woodpecker, Mighty Mouse
- Steamboat Willie, Disney shorts, Silly Symphonies
- Jetsons

### Where to Get More
- **Internet Archive** — thousands of public domain cartoons
- Search: `kidvid search "sesame street"` or `kidvid search "looney tunes"`
- Add: `kidvid add <url>`
- Sync: `kidvid sync`

### Recommended Content for Kids
- WordWorld (educational, letters made of letters!)
- Sesame Street (vintage 80s)
- Mr Rogers' Neighborhood
- Fraggle Rock
- The Muppets
- Looney Tunes / Merrie Melodies (pre-1964 = public domain)
- Popeye, Betty Boop, Superman (public domain)

## WiFi ADB Setup

```bash
adb connect 192.168.87.32:5555
# Or:
kidvid-cli/kidvid connect
kidvid-cli/kidvid status
```

## The Story

Built for David's daughter Marianne (and Ellie), who have autism and love replaying the same segments. Hard-press rewind and the picker/sync flow keep entertainment offline and contained. A spare phone or Fire tablet + public domain cartoons = a dedicated, safer player with zero ads or algorithms.

## License

MIT — do whatever you want with it.

## Phone library (one copy)

The master library lives on Google Drive at `gdrive:KidVid/720`. Hetzner
(`files.signal.observer`) is the distribution point: `video-server/sync-from-drive.sh`
copies new `*.mp4` / `*.jpg` into the shared library (`$KIDVID_DIR`, flat) every 15
minutes, and ingest scripts call it immediately after a Drive upload.

Ingest (YouTube via `scripts/yt-dlp/kidvid-yt-dlp`, DVD rip, or `scripts/publish-to-drive.sh FILE...`) writes to Drive,
then Hetzner pulls. Do not scp into the legacy `phone/` / `fire/` queues.

`scripts/push-library-to-ios.sh <phone>` still calls `scripts/stage-480.sh` for a
USB iOS push. 480p copies are never stored as a second library: titles are encoded
into a temp stage (deleted after the push) and cached in `~/Library/Caches/kidvid-480`
(keyed by source mtime, capped at 5 GB). If a title is not on the mini,
`stage-480.sh` fetches it from Drive into `~/Library/Caches/kidvid-720`.

The local Mac mini copy at `~/Movies/KidVid_720` is no longer the master and may be
absent. The mini's `kidvid-server.py` (`~/kidvid-videos`) is a leftover local server
and is not the production library.

## Mac mini USB/adb device-watcher (disabled Nov 20, 2026)

The Mac mini LaunchAgent `com.kidvid.device-watcher` (ran `scripts/device-watcher.sh`,
polling `adb devices` every 8s to push APKs to known Android devices on USB attach)
is disabled. The Pixel is rooted and gets the library over the network now, so the
watcher was redundant, and its always-running `adb` server was showing up in the
mini's shutdown-stall reports.

- Plist moved (not deleted) to `~/Library/LaunchAgents/disabled/com.kidvid.device-watcher.plist`.
- Re-enable: `mv ~/Library/LaunchAgents/disabled/com.kidvid.device-watcher.plist ~/Library/LaunchAgents/ && launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.kidvid.device-watcher.plist`

## Mac mini USB auto-sync LaunchAgent

`scripts/usb-sync/` installs and tops up KidVid on allowlisted KidVid iPhones
when they are plugged into the Mac mini over USB.

- Trigger: LaunchAgent `com.davidgeorgehope.kidvid-usb-sync` runs
  `kidvid-usb-sync.py --once` every 15 s (`StartInterval`). Each pass lists
  USB-attached iOS devices with `idevice_id -l` (USB only, so Wi-Fi paired
  devices are never seen) and exits. No `adb`, no resident daemon.
- Allowlist: `kidvid-usb-devices.json` maps UDID to label, list, `auto_install`
  and `sync`. Silver, Red and Yellow are listed (from the old device-watcher
  allowlist and `push-library-to-ios.sh`). Any other USB device, including
  David's iPhone Duo, is ignored and logged once. Android is never handled.
- Install: if `com.kidvid.ios` is missing and `auto_install` is on, installs the
  newest non-expired signed `KidVid.app` from `install_app_candidates` with
  `devicectl device install app`. An installed app is never replaced or
  downgraded.
- Sync: additive top-up. Titles in `lists/<label>.txt` missing from
  `Documents/kidvid/videos` are staged at 480p by `scripts/stage-480.sh` and
  copied with `devicectl device copy to --remove-existing-content false`.
  Nothing on the phone is deleted. (`push-library-to-ios.sh` replaces the whole
  Documents folder, so it stays a manual tool.)
- Debounce: a device is handled once per attach. It is handled again after
  unplug and replug, when its list or source files change, or when a locked
  (retry 60 s) or failed (retry 15 min) attempt is due. Passes are serialized
  with an `flock` lock.
- Logs: `~/Library/Logs/kidvid-usb-sync.log` plus launchd stdout/stderr
  `~/Library/Logs/kidvid-usb-sync.{out,err}.log`.
- Runtime copy: `~/Library/Application Support/kidvid-usb-sync/`, installed by
  `scripts/usb-sync/install-launchagent.sh`.
- Manual: `kidvid-usb-sync.py --once --dry-run`, `--status`, `--forget UDID`.
- Tests: `bash scripts/usb-sync/test-kidvid-usb-sync.sh`.
