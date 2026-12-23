#!/usr/bin/env bash
# Optional non-interactive launch check. Does not publish screenshots or logs to git.
set -euo pipefail
APP="build/Build/Products/Release/Yume.app"
"$APP/Contents/MacOS/Yume" > launch-smoke.log 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
sleep 12
kill -0 "$pid"
echo "Yume process is still running after 12 seconds."
