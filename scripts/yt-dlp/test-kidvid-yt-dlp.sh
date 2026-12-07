#!/bin/bash
# Offline checks for the KidVid yt-dlp wrapper. Does not talk to YouTube.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WRAP="$HERE/kidvid-yt-dlp"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/kidvid-yt-dlp-test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
fail=0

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

make_fake() {
  local path="$1" body="$2"
  mkdir -p "$(dirname "$path")"
  printf '%s\n' "#!/bin/sh" "$body" >"$path"
  chmod 0755 "$path"
}

# Current-looking version should pass and, with args, be exec'd.
make_fake "$TMP/fresh/yt-dlp" 'if [ "$1" = "--version" ]; then echo "2026.12.06"; exit 0; fi
echo "FAKE_RAN $*"
exit 0'
assert_exit 0 "fresh version-only" \
  env KIDVID_YT_DLP="$TMP/fresh/yt-dlp" KIDVID_YT_DLP_MAX_AGE_DAYS=21 \
  "$WRAP"
grep -q "2026.12.06" "$TMP/out" || { echo "FAIL fresh stdout missing version"; fail=1; }
grep -q "kidvid-yt-dlp: using" "$TMP/err" || { echo "FAIL fresh stderr missing version line"; fail=1; }

assert_exit 0 "fresh exec args" \
  env KIDVID_YT_DLP="$TMP/fresh/yt-dlp" KIDVID_YT_DLP_MAX_AGE_DAYS=21 \
  "$WRAP" --skip-download --print title "https://example.com/watch?v=test"
grep -q "FAKE_RAN --skip-download --print title https://example.com/watch?v=test" "$TMP/out" \
  || { echo "FAIL did not exec fake yt-dlp with args"; cat "$TMP/out"; fail=1; }

# March 2026 Homebrew-era version must fail against a 21-day cap.
make_fake "$TMP/stale/yt-dlp" 'echo "2026.03.17"; exit 0'
assert_exit 1 "stale version" \
  env KIDVID_YT_DLP="$TMP/stale/yt-dlp" KIDVID_YT_DLP_MAX_AGE_DAYS=21 \
  "$WRAP"
grep -q "is .* days old" "$TMP/err" || { echo "FAIL stale message"; cat "$TMP/err"; fail=1; }

# Unparseable version.
make_fake "$TMP/badver/yt-dlp" 'echo "not-a-date"; exit 0'
assert_exit 1 "unparseable version" \
  env KIDVID_YT_DLP="$TMP/badver/yt-dlp" KIDVID_YT_DLP_MAX_AGE_DAYS=21 \
  "$WRAP"
grep -q "unparseable" "$TMP/err" || { echo "FAIL unparseable message"; cat "$TMP/err"; fail=1; }

# Missing binary.
assert_exit 1 "missing binary" \
  env KIDVID_YT_DLP="$TMP/no-such-yt-dlp" "$WRAP"
grep -q "missing executable" "$TMP/err" || { echo "FAIL missing message"; cat "$TMP/err"; fail=1; }

# Homebrew path must be refused even if the fake version is fresh.
if [[ -x /opt/homebrew/bin/yt-dlp ]]; then
  assert_exit 1 "refuse real Homebrew binary" \
    env KIDVID_YT_DLP="/opt/homebrew/bin/yt-dlp" KIDVID_YT_DLP_MAX_AGE_DAYS=3650 \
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
