#!/bin/zsh
# Builds build/Sort.app from source with SwiftPM — no Xcode project required.
#
#   scripts/build-app.sh [--debug] [--universal] [--version 0.1.0] [--repo https://github.com/you/sort]
#                        [--sign "Developer ID Application: …"] [--bundle-id com.example.Sort]
#
# Without --sign the app is ad-hoc signed, which runs on this Mac. Distributing to
# other Macs needs a Developer ID signature and notarization (see Documentation/Distribution.md).
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG=release
UNIVERSAL=0
VERSION="0.1.0"
REPO_URL=""
SIGN_ID="-"
BUNDLE_ID="app.sort.Sort"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --debug) CONFIG=debug ;;
    --universal) UNIVERSAL=1 ;;
    --version) VERSION="$2"; shift ;;
    --repo) REPO_URL="$2"; shift ;;
    --sign) SIGN_ID="$2"; shift ;;
    --bundle-id) BUNDLE_ID="$2"; shift ;;
    *) echo "Unknown option $1" >&2; exit 2 ;;
  esac
  shift
done

# With Command Line Tools only, the newest SDK's SwiftUI needs macro plugins that
# ship only with Xcode. Fall back to the newest SDK that doesn't (macOS 26.x).
if [[ -z "${SDKROOT:-}" ]] && ! xcode-select -p | grep -q "Xcode"; then
  for candidate in /Library/Developer/CommandLineTools/SDKs/MacOSX26*.sdk(N); do SDKROOT="$candidate"; done
  [[ -n "${SDKROOT:-}" ]] && export SDKROOT && echo "Using SDK $SDKROOT"
fi

BUILD_NUMBER=$(date +%Y%m%d%H%M)
APP=build/Sort.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

if [[ $UNIVERSAL == 1 ]]; then
  swift build -c $CONFIG --triple arm64-apple-macosx15.0
  swift build -c $CONFIG --triple x86_64-apple-macosx15.0
  lipo -create \
    ".build/arm64-apple-macosx/$CONFIG/Sort" \
    ".build/x86_64-apple-macosx/$CONFIG/Sort" \
    -output "$APP/Contents/MacOS/Sort"
else
  swift build -c $CONFIG
  cp "$(swift build -c $CONFIG --show-bin-path)/Sort" "$APP/Contents/MacOS/Sort"
fi

sed -e "s|__VERSION__|$VERSION|" -e "s|__BUILD__|$BUILD_NUMBER|" \
    -e "s|__REPO_URL__|$REPO_URL|" -e "s|__BUNDLE_ID__|$BUNDLE_ID|" \
    Resources/Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

ICONSET=build/AppIcon.iconset
if [[ ! -f build/AppIcon.icns || scripts/make-icon.swift -nt build/AppIcon.icns ]]; then
  rm -rf "$ICONSET"
  swift scripts/make-icon.swift "$ICONSET" >/dev/null
  iconutil -c icns "$ICONSET" -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

codesign --force --options runtime --timestamp=none --sign "$SIGN_ID" "$APP"
codesign --verify --strict "$APP"
echo "Built $APP ($VERSION, $CONFIG$([[ $UNIVERSAL == 1 ]] && echo ', universal'))"
