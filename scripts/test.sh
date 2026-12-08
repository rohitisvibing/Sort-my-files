#!/bin/zsh
# Runs the test suite. With Command Line Tools only (no Xcode), Swift Testing's
# macro plugin and framework live outside SwiftPM's default search paths.
set -euo pipefail
cd "$(dirname "$0")/.."
FLAGS=()
if ! xcode-select -p | grep -q "Xcode"; then
  CLT=/Library/Developer/CommandLineTools
  FLAGS=(-Xswiftc -plugin-path -Xswiftc $CLT/usr/lib/swift/host/plugins/testing
         -Xswiftc -F -Xswiftc $CLT/Library/Developer/Frameworks
         -Xlinker -rpath -Xlinker $CLT/Library/Developer/Frameworks)
fi
if [[ -z "${SDKROOT:-}" ]] && ! xcode-select -p | grep -q "Xcode"; then for c in /Library/Developer/CommandLineTools/SDKs/MacOSX26*.sdk(N); do export SDKROOT="$c"; done; fi
swift test "${FLAGS[@]}" "$@"
