# KidVid one-shot Pixel deploy

LaunchAgent `com.kidvid.pixel-deploy` on the Mac mini installs a staged
APK and refreshes the Magisk `kidvid_lock` module when the kids' Pixel
is reachable and idle.

Idle rule (hard): the screen is off (`mWakefulness` Dozing/Asleep, `Display State=OFF` or legacy `mScreenState=OFF`; never Awake) and
KidVid is not in a started / PLAYING media state. A MediaPlayer that is
only constructed and released in `state:idle` does not count as playing.
A playing video is never interrupted.

The watcher prefers that quiet state whenever it happens (including
right away, not only overnight). It uses Android commandlinetools `adb`
37+, retries connects because a dozing Pixel can take a few tries, and
runs `adb install -r` only for an APK whose `versionCode` is at least 13
and newer than what is on the device. The previously staged 1.1
(`versionCode` 2) is refused so it cannot replace live `1.7.3-auth`.

After a successful install it restores KidVid as the default HOME app, launches `MainActivity`, and re-enters lock task (because `adb install -r` kills the process and ends the kiosk session; `BootReceiver` only runs at boot). Then it updates `/data/adb/modules/kidvid_lock`
`service.sh` + `volume_policy.sh`, restarts the volume loop (no reboot),
checks that the new version is present and that STREAM_MUSIC matches the
shared policy, reports via the hetzner-event-poke webhook as job
`kidvid-pixel-deploy`, and disarms itself (`launchctl bootout` plus a
`disarmed` stamp). If the phone never becomes reachable and idle, it
expires after 7 days, reports failure, and disarms.

Install (once) on the mini, after the newer APK is staged:

    mkdir -p ~/.config/kidvid-pixel-deploy
    cp scripts/pixel-deploy/com.kidvid.pixel-deploy.plist ~/Library/LaunchAgents/
    launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.kidvid.pixel-deploy.plist

## Which phone (phones.txt)

The target is chosen by hardware serial from `phones.txt` (first reachable
wins). Since Nov 30, 2026 that is the **moto g 2026** `ZT422C8G9P`, which
is **not rooted** and is reached over Android wireless debugging (random TLS
port, found with `adb mdns services` as `adb-<serial>-…_adb-tls-connect`).
The retired rooted Pixel 6a (`pixel_ip:5555`) is only used if `phones.txt`
is missing.

On a non-rooted phone the same script also provisions it, idempotently:

- installs KidVid if it is missing, then `dpm set-device-owner
  com.kidvid/.KidVidDeviceAdmin` (only when the phone has 0 accounts and 1
  user; otherwise it fails with the reason and never wipes)
- grants `WRITE_SECURE_SETTINGS` so `BootReceiver` turns wireless debugging
  back on after a reboot
- OTA off (`ota_disable_automatic_update 1`, `com.motorola.ccc.ota`
  disabled), KidVid on the Doze allowlist, long-press power = power menu
- keyguard off with `cmd lock_settings set-disabled true` (no `su`)
- skips the Magisk `kidvid_lock` module; KidVid's in-app VolumeController
  enforces the parent volume policy, and the PIN screen's Power off opens
  the system power menu for 60 s (hold power, tap Power off) because there
  is no root for `reboot -p`

First provision of a new phone (parent-approved, so no idle wait):

    KIDVID_DEPLOY_STATE=~/.config/kidvid-phone-deploy-<serial> KIDVID_DEPLOY_FORCE=1 \
        bash scripts/pixel-deploy/kidvid-pixel-deploy.sh
