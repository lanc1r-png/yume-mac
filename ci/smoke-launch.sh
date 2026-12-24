#!/usr/bin/env bash
# Real macOS process, RootView and normal AppKit termination checks.
# CI uses a disposable runner account; do not run against a user's installed data.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == "true" ]] || { echo "Run this isolated smoke test in GitHub Actions."; exit 2; }
APP="build/Build/Products/Release/Yume.app"
BIN="$APP/Contents/MacOS/Yume"
[[ -x "$BIN" ]]
LOG="launch-smoke.log"
: > "$LOG"
pid=""
cleanup() {
  if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi
}
trap cleanup EXIT

run_case() {
  local platform="$1" route="$2" log="launch-$1-$2.log"
  echo "Testing platform=$platform route=$route" | tee -a "$LOG"
  YUME_CI_SMOKE=1 "$BIN" -set.platform "$platform" -debug.tab "$route" > "$log" 2>&1 &
  pid=$!
  local deadline=$((SECONDS + 30))
  while kill -0 "$pid" 2>/dev/null && (( SECONDS < deadline )); do sleep 1; done
  if kill -0 "$pid" 2>/dev/null; then
    cat "$log" >> "$LOG"
    echo "FAIL: app did not terminate normally" | tee -a "$LOG"
    return 1
  fi
  local code=0
  wait "$pid" || code=$?
  pid=""
  cat "$log" >> "$LOG"
  if [[ "$code" != "0" ]] || ! grep -Fq "YUME_QA_READY platform=$platform route=$route" "$log"; then
    echo "FAIL: exit=$code or real RootView readiness marker missing" | tee -a "$LOG"
    return 1
  fi
  echo "PASS: visible window, main actor, normal quit" | tee -a "$LOG"
}
run_case anime 4
run_case manga 6
run_case ranobe 7
