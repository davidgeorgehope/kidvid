#!/bin/bash
# Install/refresh the KidVid USB auto-sync LaunchAgent on the Mac mini.
# Copies this directory's script + config to ~/Library/Application Support/kidvid-usb-sync
# (runtime lives outside any git checkout so branch switches can't break it),
# installs the plist into ~/Library/LaunchAgents, and (re)bootstraps the agent.
# Lists (lists/*.txt) and stage-480.sh are read from the KidVid checkout.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
LABEL=com.davidgeorgehope.kidvid-usb-sync
DEST="$HOME/Library/Application Support/kidvid-usb-sync"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
REPO="${KIDVID_USB_REPO:-$HOME/workspace/kidvid}"

[ -f "$REPO/scripts/stage-480.sh" ] || { echo "missing $REPO/scripts/stage-480.sh" >&2; exit 1; }
plutil -lint "$HERE/$LABEL.plist"
mkdir -p "$DEST" "$HOME/Library/Logs"
install -m 755 "$HERE/kidvid-usb-sync.py" "$DEST/kidvid-usb-sync.py"
install -m 644 "$HERE/kidvid-usb-devices.json" "$DEST/kidvid-usb-devices.json"
KIDVID_USB_REPO="$REPO" python3 "$DEST/kidvid-usb-sync.py" --check-config
install -m 644 "$HERE/$LABEL.plist" "$PLIST"
plutil -lint "$PLIST"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
for i in 1 2 3 4 5 6 7 8 9 10; do
  launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || break
  sleep 1
done
launchctl bootstrap "gui/$(id -u)" "$PLIST"
launchctl print "gui/$(id -u)/$LABEL" | grep -E "state|last exit|run interval|program" || true
