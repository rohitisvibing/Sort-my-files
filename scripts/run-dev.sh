#!/bin/zsh
# Builds a debug app bundle and launches it (quitting any running copy first).
#   SORT_SUPPORT_DIR=/tmp/sort-dev scripts/run-dev.sh   # isolated data folder
set -euo pipefail
cd "$(dirname "$0")/.."
pkill -x Sort 2>/dev/null || true
scripts/build-app.sh --debug
if [[ -n "${SORT_SUPPORT_DIR:-}" ]]; then
  SORT_SUPPORT_DIR="$SORT_SUPPORT_DIR" build/Sort.app/Contents/MacOS/Sort &
  echo "Sort running (pid $!) with data in $SORT_SUPPORT_DIR"
else
  open build/Sort.app
fi
