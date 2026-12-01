#!/bin/bash
# Build ScanDesk from source and install it in /Applications.
# The app sets itself up to start at login the first time it opens.
set -euo pipefail
cd "$(dirname "$0")"
./build.sh

# Remove launch agents left by earlier versions.
for old in local.scandesk local.epson-autoscan; do
  launchctl bootout "gui/$(id -u)/$old" 2>/dev/null || true
  rm -f "$HOME/Library/LaunchAgents/$old.plist"
done
rm -rf "$HOME/Applications/ScanDesk.app"

osascript -e 'quit app id "eu.lawrencebrown.ScanDesk"' 2>/dev/null || true
pkill -x ScanDesk 2>/dev/null || true
sleep 1
rm -rf /Applications/ScanDesk.app
cp -R dist/ScanDesk.app /Applications/
open /Applications/ScanDesk.app
echo "Installed /Applications/ScanDesk.app"
