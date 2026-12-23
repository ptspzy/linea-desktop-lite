#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/linea-live-capture.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT
RUNNER="$WORK_DIR/capture-live"

xcrun swiftc -O -warnings-as-errors -strict-concurrency=complete \
  -target "$(uname -m)-apple-macosx13.0" \
  -framework AVFoundation \
  -framework CoreAudio \
  "$ROOT/Sources/LineaLite/AudioInputDevice.swift" \
  "$ROOT/Sources/LineaLite/AudioSegmentation.swift" \
  "$ROOT/Sources/LineaLite/CaptureRecovery.swift" \
  "$ROOT/Sources/LineaLite/CaptureVisuals.swift" \
  "$ROOT/Sources/LineaLite/LiveChunker.swift" \
  "$ROOT/Sources/LineaLite/LiveAudioSession.swift" \
  "$ROOT/Tests/CaptureLive/main.swift" \
  -o "$RUNNER"

"$RUNNER"
