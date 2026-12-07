#!/bin/bash
# Offline checks for the KidVid yt-dlp wrapper. Does not talk to YouTube.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WRAP="$HERE/kidvid-yt-dlp"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/kidvid-yt-dlp-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
fail=0

# Freeze the wrapper's calendar so "fresh" versions never expire with time.
TODAY="2026-12-07"
MAX_AGE=21
eval "$(python3 -c "
from datetime import datetime, timedelta
today = datetime.strptime('$TODAY', '%Y-%m-%d').date()
print('FRESH=%s' % (today - timedelta(days=1)).strftime('%Y.%m.%d'))
print('AT_LIMIT=%s' % (today - timedelta(days=$MAX_AGE)).strftime('%Y.%m.%d'))
print('STALE=%s' % (today - timedelta(days=$MAX_AGE + 1)).strftime('%Y.%m.%d'))
")"
FRESH_REV="${FRESH}.1"
STALE_REV="${STALE}.1"

assert_exit() {
  local want="$1" name="$2"
  shift 2
  local rc=0
  "$@" >"$TMP/out" 2>"$TMP/err" || rc=$?
  if [[ "$rc" -ne "$want" ]]; then
    echo "FAIL $name: exit $rc, wanted $want" >&2
    echo "--- stdout ---"; cat "$TMP/out" >&2
    echo "--- stderr ---"; cat "$TMP/err" >&2
    fail=1
    return
  fi
  echo "ok $name"
}

run_wrap() {
  env KIDVID_YT_DLP_TODAY="$TODAY" KIDVID_YT_DLP_MAX_AGE_DAYS="$MAX_AGE" "$@"
}

make_fake() {
  local path="$1" body="$2"
  mkdir -p "$(dirname "$path")"
  printf '%s\n' "#!/bin/sh" "$body" >"$path"
  chmod 0755 "$path"
}

# Current-looking version should pass and, with args, be exec'd.
make_fake "$TMP/fresh/yt-dlp" "if [ \"\$1\" = \"--version\" ]; then echo \"$FRESH\"; exit 0; fi
echo \"FAKE_RAN \$*\"
exit 0"
assert_exit 0 "fresh version-only" \
  run_wrap env KIDVID_YT_DLP="$TMP/fresh/yt-dlp" \
  "$WRAP"
grep -q "$FRESH" "$TMP/out" || { echo "FAIL fresh stdout missing version"; fail=1; }
grep -q "kidvid-yt-dlp: using" "$TMP/err" || { echo "FAIL fresh stderr missing version line"; fail=1; }

assert_exit 0 "fresh exec args" \
  run_wrap env KIDVID_YT_DLP="$TMP/fresh/yt-dlp" \
  "$WRAP" --skip-download --print title "https://example.com/watch?v=test"
grep -q "FAKE_RAN --skip-download --print title https://example.com/watch?v=test" "$TMP/out" \
  || { echo "FAIL did not exec fake yt-dlp with args"; cat "$TMP/out"; fail=1; }

# Same-day yt-dlp hotfix YYYY.MM.DD.N must parse and pass when still within the cap.
make_fake "$TMP/fresh-rev/yt-dlp" "if [ \"\$1\" = \"--version\" ]; then echo \"$FRESH_REV\"; exit 0; fi
echo \"FAKE_RAN \$*\"
exit 0"
assert_exit 0 "fresh revision version" \
  run_wrap env KIDVID_YT_DLP="$TMP/fresh-rev/yt-dlp" \
  "$WRAP"
grep -q "$FRESH_REV" "$TMP/out" || { echo "FAIL fresh revision stdout missing version"; fail=1; }

# Age exactly at the cap still passes; one day over fails, including with a revision suffix.
make_fake "$TMP/at-limit/yt-dlp" "echo \"$AT_LIMIT\"; exit 0"
assert_exit 0 "age at max days" \
  run_wrap env KIDVID_YT_DLP="$TMP/at-limit/yt-dlp" \
  "$WRAP"

make_fake "$TMP/stale/yt-dlp" "echo \"$STALE\"; exit 0"
assert_exit 1 "stale version" \
  run_wrap env KIDVID_YT_DLP="$TMP/stale/yt-dlp" \
  "$WRAP"
grep -q "is .* days old" "$TMP/err" || { echo "FAIL stale message"; cat "$TMP/err"; fail=1; }

make_fake "$TMP/stale-rev/yt-dlp" "echo \"$STALE_REV\"; exit 0"
assert_exit 1 "stale revision version" \
  run_wrap env KIDVID_YT_DLP="$TMP/stale-rev/yt-dlp" \
  "$WRAP"
grep -q "is .* days old" "$TMP/err" || { echo "FAIL stale revision message"; cat "$TMP/err"; fail=1; }

# Unparseable version, including a non-numeric revision suffix.
make_fake "$TMP/badver/yt-dlp" 'echo "not-a-date"; exit 0'
assert_exit 1 "unparseable version" \
  run_wrap env KIDVID_YT_DLP="$TMP/badver/yt-dlp" \
  "$WRAP"
grep -q "unparseable" "$TMP/err" || { echo "FAIL unparseable message"; cat "$TMP/err"; fail=1; }

make_fake "$TMP/badrev/yt-dlp" "echo \"${FRESH}.foo\"; exit 0"
assert_exit 1 "non-numeric revision" \
  run_wrap env KIDVID_YT_DLP="$TMP/badrev/yt-dlp" \
  "$WRAP"
grep -q "unparseable" "$TMP/err" || { echo "FAIL non-numeric revision message"; cat "$TMP/err"; fail=1; }

# Missing binary.
assert_exit 1 "missing binary" \
  env KIDVID_YT_DLP="$TMP/no-such-yt-dlp" "$WRAP"
grep -q "missing executable" "$TMP/err" || { echo "FAIL missing message"; cat "$TMP/err"; fail=1; }

# Homebrew path must be refused even if the fake version is fresh.
if [[ -x /opt/homebrew/bin/yt-dlp ]]; then
  assert_exit 1 "refuse real Homebrew binary" \
    run_wrap env KIDVID_YT_DLP="/opt/homebrew/bin/yt-dlp" KIDVID_YT_DLP_MAX_AGE_DAYS=3650 \
    "$WRAP"
  grep -q "refusing Homebrew" "$TMP/err" || { echo "FAIL brew refuse message"; cat "$TMP/err"; fail=1; }
else
  echo "ok refuse Homebrew (skipped: no /opt/homebrew/bin/yt-dlp on this host)"
fi

if [[ "$fail" -ne 0 ]]; then
  echo "test-kidvid-yt-dlp: FAILED" >&2
  exit 1
fi
echo "test-kidvid-yt-dlp: all passed"
