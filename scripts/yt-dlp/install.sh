#!/bin/bash
# Install the KidVid yt-dlp wrapper onto this Mac, load the daily pipx
# upgrade LaunchAgent, and (by default) remove a Homebrew yt-dlp keg so
# PATH=/opt/homebrew/bin cannot silently pick a stale copy.
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:${HOME}/.local/bin:$PATH"

HERE="$(cd "$(dirname "$0")" && pwd)"
BIN_DIR="${HOME}/.local/bin"
LIBEXEC_DIR="${HOME}/.local/libexec"
LAUNCH_DIR="${HOME}/Library/LaunchAgents"
LABEL="com.kidvid.yt-dlp-upgrade"
PLIST="$LAUNCH_DIR/${LABEL}.plist"
LOG_DIR="${HOME}/Library/Logs"
UNINSTALL_BREW="${KIDVID_UNINSTALL_BREW_YT_DLP:-1}"

die() { echo "kidvid-yt-dlp-install: $*" >&2; exit 1; }

[[ -x "$HERE/kidvid-yt-dlp" ]] || die "missing $HERE/kidvid-yt-dlp"
[[ -x "$HERE/upgrade.sh" ]] || die "missing $HERE/upgrade.sh"
command -v pipx >/dev/null || die "pipx not found"
[[ -x "${HOME}/.local/bin/yt-dlp" ]] || die "pipx yt-dlp not at $HOME/.local/bin/yt-dlp (pipx install yt-dlp)"

mkdir -p "$BIN_DIR" "$LIBEXEC_DIR" "$LAUNCH_DIR" "$LOG_DIR"

install -m 0755 "$HERE/kidvid-yt-dlp" "$BIN_DIR/kidvid-yt-dlp"
install -m 0755 "$HERE/upgrade.sh" "$LIBEXEC_DIR/kidvid-yt-dlp-upgrade.sh"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>${LIBEXEC_DIR}/kidvid-yt-dlp-upgrade.sh</string>
  </array>
  <key>StartCalendarInterval</key>
  <dict>
    <key>Hour</key>
    <integer>4</integer>
    <key>Minute</key>
    <integer>30</integer>
  </dict>
  <key>StandardOutPath</key>
  <string>${LOG_DIR}/kidvid-yt-dlp-upgrade.log</string>
  <key>StandardErrorPath</key>
  <string>${LOG_DIR}/kidvid-yt-dlp-upgrade.log</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>${HOME}/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin</string>
    <key>HOME</key>
    <string>${HOME}</string>
  </dict>
</dict>
</plist>
EOF

uid="$(id -u)"
domain="gui/${uid}"
if launchctl print "${domain}/${LABEL}" >/dev/null 2>&1; then
  launchctl bootout "${domain}" "$PLIST" 2>/dev/null || launchctl unload "$PLIST" 2>/dev/null || true
fi
if ! launchctl bootstrap "${domain}" "$PLIST" 2>/dev/null; then
  launchctl load "$PLIST"
fi
launchctl print "${domain}/${LABEL}" >/dev/null || die "LaunchAgent ${LABEL} did not load"

if [[ "$UNINSTALL_BREW" == "1" ]]; then
  # A --HEAD keg can leave /opt/homebrew/bin/yt-dlp even when
  # `brew list --formula yt-dlp` no longer reports the package.
  export HOMEBREW_NO_AUTO_UPDATE=1
  brew_prefix=""
  if command -v brew >/dev/null; then
    brew_prefix="$(brew --prefix 2>/dev/null || true)"
  fi
  cellar="${brew_prefix:-/opt/homebrew}/Cellar/yt-dlp"
  prefix_bin="${brew_prefix:-/opt/homebrew}/bin/yt-dlp"
  if command -v brew >/dev/null && { brew list --formula yt-dlp >/dev/null 2>&1 || [[ -d "$cellar" ]]; }; then
    echo "kidvid-yt-dlp-install: uninstalling Homebrew yt-dlp (HEAD/stale kegs)"
    brew uninstall --force yt-dlp
  fi
  if [[ -e "$prefix_bin" || -L "$prefix_bin" ]]; then
    echo "kidvid-yt-dlp-install: removing leftover $prefix_bin"
    ls -la "$prefix_bin" >&2
    rm -f "$prefix_bin"
  fi
  if [[ -e "$prefix_bin" || -L "$prefix_bin" ]]; then
    die "Homebrew yt-dlp still present at $prefix_bin after uninstall"
  fi
fi

echo "kidvid-yt-dlp-install: installed $BIN_DIR/kidvid-yt-dlp"
echo "kidvid-yt-dlp-install: daily upgrade 04:30 local via $PLIST"
"$BIN_DIR/kidvid-yt-dlp"
echo "kidvid-yt-dlp-install: ok"
