#!/bin/bash
# Daily pipx upgrade for the KidVid yt-dlp. Fail if the wrapper then rejects
# the installed version (missing, Homebrew, unparseable, or still stale).
set -euo pipefail

export PATH="${HOME}/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"

WRAPPER="${KIDVID_YT_DLP_WRAPPER:-$HOME/.local/bin/kidvid-yt-dlp}"
# Fall back to the copy in this repo when not yet installed.
if [[ ! -x "$WRAPPER" ]]; then
  HERE="$(cd "$(dirname "$0")" && pwd)"
  WRAPPER="$HERE/kidvid-yt-dlp"
fi

ts() { date '+%Y-%m-%d %H:%M:%S %Z'; }

echo "$(ts) kidvid-yt-dlp-upgrade: starting"
command -v pipx >/dev/null || { echo "$(ts) pipx not found on PATH=$PATH" >&2; exit 1; }

before="$(pipx list --short 2>/dev/null | awk '$1=="yt-dlp"{print $2; exit}')"
echo "$(ts) before: ${before:-unknown}"

pipx upgrade yt-dlp

after="$(pipx list --short 2>/dev/null | awk '$1=="yt-dlp"{print $2; exit}')"
echo "$(ts) after:  ${after:-unknown}"

[[ -x "$WRAPPER" ]] || { echo "$(ts) wrapper missing: $WRAPPER" >&2; exit 1; }
ver="$("$WRAPPER")"
echo "$(ts) wrapper ok: $ver"
