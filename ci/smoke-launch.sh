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
  local platform="$1" route="$2" section="${3:-}"
  local log="launch-$platform-$route${section:+-$section}.log"
  local args=(-set.platform "$platform" -debug.tab "$route")
  if [[ -n "$section" ]]; then args+=(-debug.settings.section "$section"); fi
  echo "Testing platform=$platform route=$route section=$section" | tee -a "$LOG"
  YUME_CI_SMOKE=1 "$BIN" "${args[@]}" > "$log" 2>&1 &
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
  if [[ -n "$section" ]]; then
    grep -Fq "YUME_QA_SETTINGS section=$section" "$log" || { echo "FAIL: settings section missing" | tee -a "$LOG"; return 1; }
  fi
  if [[ "$section" == manga ]]; then
    grep -Fq "YUME_QA_STRIP_QUALITY_OK" "$log" || { echo "FAIL: tall strip decode" | tee -a "$LOG"; return 1; }
  fi
  if [[ "$section" == playback ]]; then
    grep -Fq "YUME_QA_PLAYER_CHROME_OK" "$log" || { echo "FAIL: player chrome restoration" | tee -a "$LOG"; return 1; }
  fi
  echo "PASS: visible window, main actor, normal quit" | tee -a "$LOG"
}
run_case anime 4 playback
run_case manga 4 manga
run_case ranobe 4 novel
run_case anime 4 appearance
run_case manga 6
run_case ranobe 7
