#!/bin/bash
# Build ScanDesk.app (universal), sign it and, with NOTARY_PROFILE set,
# notarise it. Output: dist/ScanDesk.app and dist/ScanDesk-<version>.zip
#
#   ./build.sh                                  # signed if a Developer ID is in the keychain
#   NOTARY_PROFILE=scandesk ./build.sh          # also notarise and staple
#
# Store notarisation credentials once with:
#   xcrun notarytool store-credentials scandesk --apple-id <id> --team-id <team>
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${VERSION:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)}"
VERSION="${VERSION:-1.0.0}"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | grep -m1 'Developer ID Application' | sed -E 's/.*"(.*)"/\1/' || true)}"
IDENTITY="${IDENTITY:--}"   # "-" = ad-hoc (runs only on this Mac)

swift build -c release --arch arm64 --arch x86_64
BIN=.build/apple/Products/Release/ScanDesk

APP=dist/ScanDesk.app
rm -rf dist && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Library/LaunchAgents"
cp "$BIN" "$APP/Contents/MacOS/ScanDesk"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp Resources/eu.lawrencebrown.ScanDesk.agent.plist "$APP/Contents/Library/LaunchAgents/"
sed -e "s/VERSION/$VERSION/" -e "s/BUILD/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"

if [ "$IDENTITY" = "-" ]; then
  echo "No Developer ID found: signing ad hoc (this build runs only on this Mac)."
  codesign --force --sign - "$APP"
else
  echo "Signing with: $IDENTITY"
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
fi
codesign --verify --strict --verbose=1 "$APP"

ZIP="dist/ScanDesk-$VERSION.zip"
ditto -c -k --keepParent "$APP" "$ZIP"
if [ -n "${NOTARY_PROFILE:-}" ]; then
  xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
  rm "$ZIP" && ditto -c -k --keepParent "$APP" "$ZIP"
  spctl --assess --type execute --verbose "$APP"
fi
echo "Built $APP and $ZIP (version $VERSION)"
