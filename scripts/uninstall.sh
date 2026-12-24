#!/bin/bash
# Removes what scripts/install.sh put on this machine. Settings (~/.config/hog) and logs (~/.local/state/hog) stay.
# Commands that are running go on, each with its own watcher.
set -euo pipefail
LABEL="io.github.linhh-phv.hog.keeper"
APP="$HOME/Applications/Hog.app"
if grep -q "hog-gate" "$HOME/.claude/settings.json" 2>/dev/null; then
  echo "hog: remove the hog-gate hook from ~/.claude/settings.json first, then run this again" >&2
  exit 1
fi
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist" "$HOME/.local/bin/hog-gate" "$HOME/.local/bin/hog"
# The menu bar app started from here; a build that is being tried somewhere else is left alone. It has nothing to save, and a plain signal,
# unlike an Apple event, needs no permission that nobody may be there to give.
running() { pgrep -x HogBar | while read -r p; do [ "$(ps -o comm= -p "$p" 2>/dev/null)" != "$APP/Contents/MacOS/HogBar" ] || echo "$p"; done; }
for p in $(running || true); do kill "$p" 2>/dev/null || true; done
rm -rf "$HOME/Applications/Hog.app"
echo "hog: removed"
