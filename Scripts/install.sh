#!/bin/bash
# Builds Macord and puts it in /Applications. The copy that's there only goes away once the new one is known to be good.
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/bundle.sh "$@"
codesign --verify --strict --deep dist/Macord.app
WANT="${1:-$(cat VERSION)}"
[ "$(defaults read "$PWD/dist/Macord.app/Contents/Info.plist" CFBundleShortVersionString)" = "$WANT" ]
NEW=/Applications/.Macord-new.app
rm -rf "$NEW"
ditto dist/Macord.app "$NEW"
codesign --verify --strict --deep "$NEW"
OLD="$(mktemp -d)/Macord.app"
[ -d /Applications/Macord.app ] && mv /Applications/Macord.app "$OLD"
mv "$NEW" /Applications/Macord.app
echo "Installed Macord $WANT. Quit Macord and open it again to use it."
