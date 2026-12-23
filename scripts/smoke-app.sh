#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="${1:-$ROOT/build/Linea Lite.app}"
BINARY="$APP_DIR/Contents/MacOS/Linea Lite"
LOG="$ROOT/build/app-smoke.log"

test -x "$BINARY"
# 1. Verify capture pipeline inside the signed .app bundle (synthetic 9ch VPIO + real hardware 3-mode capture).
"$BINARY" --self-test-capture
# 2. Verify full app launch, steady state, and graceful SIGTERM shutdown with zero orphan qwen-asr processes.
"$BINARY" >"$LOG" 2>&1 &
PID=$!
trap 'kill "$PID" 2>/dev/null || true' EXIT
sleep 3
kill -0 "$PID"
kill -TERM "$PID"
wait "$PID" 2>/dev/null || true
trap - EXIT
# Verify graceful SIGTERM shutdown also reaps any pre-warmed qwen-asr child process.
for _ in 1 2 3 4 5 6 7 8 9 10; do
  if ! pgrep -f "$APP_DIR/Contents/Resources/bin/qwen-asr" >/dev/null 2>&1; then
    break
  fi
  sleep 0.2
done
if pgrep -f "$APP_DIR/Contents/Resources/bin/qwen-asr" >/dev/null 2>&1; then
  echo "Orphan qwen-asr process survived SIGTERM shutdown" >&2
  pkill -f "$APP_DIR/Contents/Resources/bin/qwen-asr" >/dev/null 2>&1 || true
  exit 1
fi
echo "App launch smoke passed"
