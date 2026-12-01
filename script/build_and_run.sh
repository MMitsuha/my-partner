#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
build_path="$PWD/.build/mac"
executable="$build_path/Build/Products/Debug/Partner.app/Contents/MacOS/Partner"
if [[ -x "$executable" ]]; then
  pkill -f "^$executable$" || true
fi
python3 script/build.py macos Debug
open "$build_path/Build/Products/Debug/Partner.app"
if [[ "${1:-}" == "--verify" ]]; then
  sleep 1
  pgrep -f "^$executable$" >/dev/null
fi
