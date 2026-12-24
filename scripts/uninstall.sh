#!/bin/bash
# Removes what scripts/install.sh put on this machine. Settings (~/.config/hog) and logs (~/.local/state/hog) stay.
# Commands that are running go on, each with its own watcher.
set -euo pipefail
LABEL="io.github.linhh-phv.hog.keeper"
if grep -q "hog-gate" "$HOME/.claude/settings.json" 2>/dev/null; then
  echo "hog: remove the hog-gate hook from ~/.claude/settings.json first, then run this again" >&2
  exit 1
fi
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist" "$HOME/.local/bin/hog-gate" "$HOME/.local/bin/hog"
osascript -e 'tell application id "io.github.linhh-phv.hog" to quit' >/dev/null 2>&1 || true
rm -rf "$HOME/Applications/Hog.app"
echo "hog: removed"
