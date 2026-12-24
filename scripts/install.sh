#!/bin/bash
# Builds and installs hog for the current user:
#   ~/Applications/Hog.app             menu bar app (also contains the CLI)
#   ~/.local/bin/hog                   symlink to the CLI inside it
#   ~/.local/bin/hog-gate              what a Claude Code hook calls; it does nothing until you add that hook (README)
#   ~/Library/LaunchAgents/…keeper…    the always-on part: launchd starts it at login and again whenever it dies
#
# An update is swapped in whole, and only after the new build has shown that it works. If the always-on part does not come up with
# it, the previous version goes back. Commands that are queued or running are not disturbed: each one has its own watcher.
#   scripts/install.sh [--no-build]    --no-build installs dist/Hog.app as it is
set -euo pipefail
cd "$(dirname "$0")/.."
[ "${1:-}" = --no-build ] || scripts/build-app.sh

DEST="$HOME/Applications"
APP="$DEST/Hog.app"
NEW="$DEST/.Hog.new.app"
PREVIOUS="$DEST/.Hog.previous.app"
STATE="$HOME/.local/state/hog"
LABEL="io.github.linhh-phv.hog.keeper"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"

say() { echo "hog: $*"; }

# 1. The new build has to work before anything is replaced: its own queue folder, fake numbers, one real command.
mkdir -p "$DEST" "$HOME/.local/bin" "$HOME/Library/LaunchAgents" "$STATE"
rm -rf "$DEST/.Hog.new.app" "$DEST/.Hog.previous.app"
cp -R dist/Hog.app "$NEW"
TRY=$(mktemp -d)
got=$(HOG_QUEUE_DIR="$TRY/queue" HOG_QUEUE_LOG="$TRY/log" HOG_QUEUE_TEST='{"freePct":80}' "$NEW/Contents/MacOS/hog" run --ram 0.1 -- /bin/echo works 2>/dev/null || true)
if [ "$got" != works ] || ! "$NEW/Contents/MacOS/hog" queue --json >/dev/null; then
  say "the new build does not run a command: nothing was changed" >&2
  rm -rf "$DEST/.Hog.new.app" "$TRY"
  exit 1
fi
rm -rf "$TRY"

# 2. Swap.
# The menu bar app started from here; a build that is being tried somewhere else is left alone. It has nothing to save, and a plain signal,
# unlike an Apple event, needs no permission that nobody may be there to give.
running() { pgrep -x HogBar | while read -r p; do [ "$(ps -o comm= -p "$p" 2>/dev/null)" != "$APP/Contents/MacOS/HogBar" ] || echo "$p"; done; }
was_open=no
for p in $(running || true); do was_open=yes; kill "$p" 2>/dev/null || true; done
for _ in $(seq 1 50); do [ -n "$(running || true)" ] || break; sleep 0.1; done
first=yes
if [ -d "$APP" ]; then first=no; mv "$APP" "$PREVIOUS"; fi
mv "$NEW" "$APP"
ln -sfn "$APP/Contents/MacOS/hog" "$HOME/.local/bin/hog"
cp scripts/hog-gate "$HOME/.local/bin/.hog-gate.new"
chmod 755 "$HOME/.local/bin/.hog-gate.new"
mv "$HOME/.local/bin/.hog-gate.new" "$HOME/.local/bin/hog-gate"

# 3. The always-on part.
stop_keeper() {
  launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
  # It may be stopping a command, and finishes that first.
  for _ in $(seq 1 130); do launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1 || return 0; sleep 0.1; done
}
start_keeper() {
  cat >"$PLIST" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$APP/Contents/MacOS/hog</string><string>keeper</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>2</integer>
  <key>ProcessType</key><string>Interactive</string>
  <key>ExitTimeOut</key><integer>12</integer>
  <key>StandardOutPath</key><string>/dev/null</string>
  <key>StandardErrorPath</key><string>$STATE/keeper.err</string>
</dict></plist>
XML
  stop_keeper
  rm -f "$STATE/keeper.json"
  launchctl bootstrap "$DOMAIN" "$PLIST" || return 1
  for _ in $(seq 1 80); do "$APP/Contents/MacOS/hog" keeper status >/dev/null 2>&1 && return 0; sleep 0.1; done
  return 1
}
if ! start_keeper; then
  stop_keeper
  if [ "$first" = yes ]; then
    say "the always-on part did not start: nothing is installed" >&2
    rm -f "$PLIST" "$HOME/.local/bin/hog" "$HOME/.local/bin/hog-gate"
    rm -rf "$DEST/Hog.app"
  else
    say "the always-on part did not start with this build: going back to the previous version" >&2
    mv "$APP" "$NEW"
    mv "$PREVIOUS" "$APP"
    # A version from before the keeper has none to start.
    start_keeper || { stop_keeper; rm -f "$PLIST"; }
    [ "$was_open" = yes ] && open "$APP" || true
  fi
  exit 1
fi

if [ "$was_open" = yes ] || [ "$first" = yes ]; then open "$APP" || say "the menu bar app did not open, open it by hand: $APP" >&2; fi
rm -rf "$DEST/.Hog.previous.app"
say "installed: $("$APP/Contents/MacOS/hog" keeper status)"
