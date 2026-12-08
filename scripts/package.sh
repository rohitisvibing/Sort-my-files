#!/bin/zsh
# Packages build/Sort.app into dist/Sort-<version>.zip and .dmg.
#   scripts/package.sh [--version 0.1.0] [--notarize <keychain-profile>]
# Notarization requires a Developer ID signed build (scripts/build-app.sh --sign …)
# and a stored notarytool profile: xcrun notarytool store-credentials <profile>.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="0.1.0"
PROFILE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --version) VERSION="$2"; shift ;;
    --notarize) PROFILE="$2"; shift ;;
    *) echo "Unknown option $1" >&2; exit 2 ;;
  esac
  shift
done

APP=build/Sort.app
[[ -d $APP ]] || { echo "Run scripts/build-app.sh first" >&2; exit 1; }
mkdir -p dist
ZIP="dist/Sort-$VERSION.zip"
DMG="dist/Sort-$VERSION.dmg"
rm -f "$ZIP" "$DMG"

ditto -c -k --keepParent "$APP" "$ZIP"

if [[ -n $PROFILE ]]; then
  xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
  xcrun stapler staple "$APP"
  rm -f "$ZIP" && ditto -c -k --keepParent "$APP" "$ZIP"
fi

STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Sort" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
[[ -n $PROFILE ]] && { xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait; xcrun stapler staple "$DMG"; }

shasum -a 256 "$ZIP" "$DMG" | tee dist/SHA256SUMS.txt
