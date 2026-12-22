#!/bin/bash
# Tests for scripts/usb-sync/kidvid-usb-sync.py. Hermetic: fake idevice_id,
# devicectl and stage-480 are generated in a temp dir; no real device is touched.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/kidvid-usb-sync.py"
PLIST="$HERE/com.davidgeorgehope.kidvid-usb-sync.plist"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { pass=$((pass+1)); echo "ok - $1"; }
bad() { fail=$((fail+1)); echo "NOT OK - $1"; }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }

SILVER=00008120-0014709A26F0E01E
RED=00008110-001C60163CD0201E
DUO=00008160-000C08E60E080036
PRO16=00008140-000E44300EE1401C

mkdir -p "$T/bin" "$T/repo/lists" "$T/repo/scripts" "$T/state" "$T/phone"
printf 'A.mp4\nB.mp4\nC.mp4\n' > "$T/repo/lists/silver.txt"
printf 'A.mp4\n' > "$T/repo/lists/red.txt"
printf 'A.mp4\n' > "$T/repo/lists/yellow.txt"
cp "$HERE/kidvid-usb-devices.json" "$T/config.json"

cat > "$T/bin/idevice_id" <<'EOF'
#!/bin/bash
# fake: prints USB-attached UDIDs from $FAKE_USB (one per line)
[ "${1:-}" = "-l" ] || exit 2
[ -f "$FAKE_USB" ] && cat "$FAKE_USB"
exit 0
EOF

cat > "$T/bin/devicectl" <<'EOF'
#!/bin/bash
# fake devicectl. Records every call. Phone contents in $FAKE_PHONE/<udid>/
echo "$*" >> "$FAKE_CALLS"
args=("$@")
dev=""; json=""; src=""; remove=""
for ((i=0;i<${#args[@]};i++)); do
  case "${args[$i]}" in
    --device) dev="${args[$((i+1))]}" ;;
    --json-output) json="${args[$((i+1))]}" ;;
    --source) src="${args[$((i+1))]}" ;;
    --remove-existing-content) remove="${args[$((i+1))]}" ;;
  esac
done
pd="$FAKE_PHONE/$dev"; mkdir -p "$pd"
if [ -f "$FAKE_LOCKED" ] && grep -qx "$dev" "$FAKE_LOCKED"; then
  echo "ERROR: The device is locked. Unlock it and try again." >&2; exit 1
fi
case "$2 $3" in
  "info apps")
    if [ -f "$pd/.noapp" ]; then echo '{"result":{"apps":[]}}' > "$json"
    else printf '{"result":{"apps":[{"bundleIdentifier":"com.kidvid.ios","version":"%s","bundleVersion":"3"}]}}' "$(cat "$pd/.version" 2>/dev/null || echo 1.2)" > "$json"; fi ;;
  "info files")
    echo "Name   Permissions   Size"
    for f in "$pd"/*.mp4; do
      [ -e "$f" ] || continue
      if [ -s "$f" ]; then sz="10 MB"; else sz="Zero KB"; fi
      printf 'Documents/kidvid/videos/%s    Writable, Readable    %s    9/20/26\n' "$(basename "$f")" "$sz"
    done ;;
  "copy to")
    [ "$remove" = "false" ] || { echo "fake: refusing destructive copy remove=$remove" >&2; exit 3; }
    cp "$src"/kidvid/videos/*.mp4 "$pd"/ 2>/dev/null || true ;;
  "install app")
    rm -f "$pd/.noapp"; echo 9.9 > "$pd/.version" ;;
  "process launch") ;;
  *) echo "fake: unexpected $*" >&2; exit 4 ;;
esac
exit 0
EOF

cat > "$T/bin/stage" <<'EOF'
#!/bin/bash
# fake stage-480.sh STAGE_PARENT SEL
mkdir -p "$1/kidvid/videos"
while read -r n; do [ -n "$n" ] && echo staged > "$1/kidvid/videos/$n"; done < "$2"
EOF
chmod +x "$T/bin/"*

export KIDVID_USB_CONFIG="$T/config.json" KIDVID_USB_STATE_DIR="$T/state" KIDVID_USB_LOG="$T/log"
export KIDVID_USB_REPO="$T/repo" KIDVID_IDEVICE_ID="$T/bin/idevice_id" KIDVID_DEVICECTL="$T/bin/devicectl"
export KIDVID_STAGE_SCRIPT="$T/bin/stage" KIDVID_LIBRARY="$T/lib"
export FAKE_USB="$T/usb" FAKE_PHONE="$T/phone" FAKE_CALLS="$T/calls" FAKE_LOCKED="$T/locked"
mkdir -p "$T/lib"
: > "$FAKE_CALLS"

run() { python3 "$SCRIPT" "$@"; }
usb() { printf '%s\n' "$@" > "$FAKE_USB"; }
phone_has() { ls "$FAKE_PHONE/$1" 2>/dev/null | grep -c '\.mp4$'; }
state_status() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["devices"].get(sys.argv[2].upper(),{}).get("status",""))' "$T/state/state.json" "$1"; }
calls_for() { grep -c -- "--device $1" "$FAKE_CALLS"; }

# 1. config valid, allowlist has silver/red/yellow, no Duo/16 Pro/Android
out=$(run --check-config); rc=$?
check "config validates" test "$rc" = 0
check "silver allowlisted" grep -q "$SILVER" <<<"$out"
check "Duo not allowlisted" bash -c "! grep -q $DUO <<<'$out'"
check "16 Pro not allowlisted" bash -c "! grep -q $PRO16 <<<'$out'"
check "no Android serial in allowlist" bash -c "! grep -qE 'ZT422C8G9P|XT2613|android-' '$HERE/kidvid-usb-devices.json'"

# 2. nothing plugged: no device calls
usb
run --once >/dev/null
check "no USB devices -> no devicectl calls" test ! -s "$FAKE_CALLS"

# 3. unlisted devices (Duo, 16 Pro) ignored entirely
usb "$DUO" "$PRO16"
run --once >/dev/null
check "Duo + 16 Pro on USB -> no devicectl calls" test ! -s "$FAKE_CALLS"
check "ignored Duo logged once" test "$(grep -c "not on the KidVid allowlist" "$KIDVID_USB_LOG")" = 2
run --once >/dev/null
check "ignored Duo not re-logged every pass" test "$(grep -c "not on the KidVid allowlist" "$KIDVID_USB_LOG")" = 2

# 4. dry-run on silver reports but changes nothing
usb "$DUO" "$SILVER"
mkdir -p "$FAKE_PHONE/$SILVER"; echo x > "$FAKE_PHONE/$SILVER/A.mp4"
cp "$T/state/state.json" "$T/state.before" 2>/dev/null || : > "$T/state.before"
run --once --dry-run > "$T/dry.out"
check "dry-run mentions silver missing titles" grep -q "DRY-RUN would copy 2 missing" "$T/dry.out"
check "dry-run copied nothing" test "$(phone_has $SILVER)" = 1
devices_of() { python3 -c 'import json,sys
try: print(json.dumps(json.load(open(sys.argv[1])).get("devices",{}),sort_keys=True))
except Exception: print("{}")' "$1"; }
devices_of "$T/state.before" > "$T/dev.before"; devices_of "$T/state/state.json" > "$T/dev.after"
check "dry-run left device state unchanged" cmp -s "$T/dev.before" "$T/dev.after"
check "dry-run never touched Duo" test "$(calls_for $DUO)" = 0

# 5. real pass tops up silver additively
run --once >/dev/null
check "silver topped up to 3 titles" test "$(phone_has $SILVER)" = 3
check "silver status ok" test "$(state_status $SILVER)" = ok
check "copy was additive (remove-existing-content false)" grep -q -- "--remove-existing-content false" "$FAKE_CALLS"
check "no destructive copy" bash -c "! grep -q -- '--remove-existing-content true' '$FAKE_CALLS'"

# 6. stays plugged: no re-sync
n=$(calls_for $SILVER)
run --once >/dev/null; run --once >/dev/null
check "still plugged -> no further device calls" test "$(calls_for $SILVER)" = "$n"

# 7. library list changes while plugged -> re-sync
printf 'A.mp4\nB.mp4\nC.mp4\nD.mp4\n' > "$T/repo/lists/silver.txt"
run --once >/dev/null
check "list change while plugged -> D added" test -f "$FAKE_PHONE/$SILVER/D.mp4"

# 8. unplug + replug -> acts again (checks phone)
usb "$DUO"
run --once >/dev/null
rm "$FAKE_PHONE/$SILVER/B.mp4"
usb "$DUO" "$SILVER"
run --once >/dev/null
check "replug re-checks and restores missing B" test -f "$FAKE_PHONE/$SILVER/B.mp4"

# 9. locked phone: status locked, retried after locked_retry_sec
usb
run --once >/dev/null
usb "$RED"
echo "$RED" > "$FAKE_LOCKED"
mkdir -p "$FAKE_PHONE/$RED"
export KIDVID_USB_NOW=1000000
run --once >/dev/null
check "locked red -> status locked" test "$(state_status $RED)" = locked
n=$(calls_for $RED)
export KIDVID_USB_NOW=1000030
run --once >/dev/null
check "locked red not retried before retry window" test "$(calls_for $RED)" = "$n"
rm -f "$FAKE_LOCKED"
export KIDVID_USB_NOW=1000070
run --once >/dev/null
check "unlocked red retried and synced" test "$(state_status $RED)" = ok
check "red got its list title" test -f "$FAKE_PHONE/$RED/A.mp4"
unset KIDVID_USB_NOW

# 10. lock contention: concurrent pass skipped
usb
run --once >/dev/null
python3 - "$T/state/pass.lock" <<'EOF' &
import fcntl, sys, time
f = open(sys.argv[1], "w"); fcntl.flock(f, fcntl.LOCK_EX); time.sleep(4)
EOF
holder=$!
sleep 1
usb "$SILVER"
run --once > "$T/lock.out"
check "pass skipped while lock held" grep -q "holds the lock" "$T/lock.out"
wait $holder

# 11. missing app + no signed candidate -> no install, failed
usb
run --once >/dev/null
python3 - "$T/config.json" "$T" <<'EOF'
import json, sys
c = json.load(open(sys.argv[1])); c["install_app_candidates"] = [sys.argv[2] + "/nonexistent/KidVid.app"]
json.dump(c, open(sys.argv[1], "w"))
EOF
usb "$SILVER"; touch "$FAKE_PHONE/$SILVER/.noapp"
: > "$FAKE_CALLS"
run --once >/dev/null
check "missing app, no candidate -> failed" test "$(state_status $SILVER)" = failed
check "missing app -> no install attempted" bash -c "! grep -q 'install app' '$FAKE_CALLS'"
rm -f "$FAKE_PHONE/$SILVER/.noapp"

# 12. installed app is never reinstalled
usb
run --once >/dev/null
: > "$FAKE_CALLS"
usb "$SILVER"
run --once >/dev/null
check "installed app -> no install call" bash -c "! grep -q 'install app' '$FAKE_CALLS'"

# 12b. empty list stores its fingerprint (no repeated checks while plugged)
usb
run --once >/dev/null
: > "$T/repo/lists/silver.txt"
usb "$SILVER"
run --once >/dev/null
check "empty list -> ok" test "$(state_status $SILVER)" = ok
n=$(calls_for $SILVER)
run --once >/dev/null; run --once >/dev/null
check "empty list while plugged -> no repeated device checks" test "$(calls_for $SILVER)" = "$n"
printf 'A.mp4\nB.mp4\nC.mp4\nD.mp4\n' > "$T/repo/lists/silver.txt"
run --once >/dev/null
check "list refilled while plugged -> noticed and synced" test "$(calls_for $SILVER)" -gt "$n"

# 12c. manual push-library-to-ios.sh lock is respected
usb
run --once >/dev/null
mkdir -p "$T/manual"; export KIDVID_IOS_SYNC_STATUS_DIR="$T/manual"
sleep 60 & sleeper=$!
echo $sleeper > "$T/manual/silver.lock"
usb "$SILVER"
: > "$FAKE_CALLS"
run --once >/dev/null
check "manual push running -> busy" test "$(state_status $SILVER)" = busy
check "manual push running -> phone not touched" test ! -s "$FAKE_CALLS"
kill $sleeper; wait $sleeper 2>/dev/null
rm -f "$T/manual/silver.lock"
unset KIDVID_IOS_SYNC_STATUS_DIR

# 12d. devicectl resolves without Xcode on PATH
check "devicectl lookup includes /usr/bin/devicectl" grep -q '"/usr/bin/devicectl"' "$SCRIPT"

# 13. plist
if command -v plutil >/dev/null 2>&1; then
  check "plutil -lint plist" plutil -lint "$PLIST"
else
  python3 -c 'import plistlib,sys; plistlib.load(open(sys.argv[1],"rb"))' "$PLIST" && ok "plist parses (plistlib)" || bad "plist parses"
fi
check "plist logs under ~/Library/Logs" test "$(grep -c '/Library/Logs/kidvid-usb-sync' "$PLIST")" = 2
check "plist logs not in Movies/Desktop/Documents" bash -c "! grep -E 'Standard(Out|Error)Path' -A1 '$PLIST' | grep -qE '/(Movies|Desktop|Documents)/'"
check "plist has no adb" bash -c "! grep -q adb '$PLIST'"
check "script never calls adb" bash -c "! grep -nE '(^|[^a-z])adb ' '$SCRIPT'"

echo "passed=$pass failed=$fail"
test "$fail" = 0
