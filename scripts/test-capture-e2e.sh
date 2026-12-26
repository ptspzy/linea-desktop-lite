#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUNTIME_ARCH="${LINEA_RUNTIME_ARCH:-$(uname -m)}"
case "$RUNTIME_ARCH" in
  arm64|x86_64) ;;
  *) echo "LINEA_RUNTIME_ARCH must be arm64 or x86_64." >&2; exit 2 ;;
esac

if [[ -n "${LINEA_QWEN_RUNTIME:-}" ]]; then
  RUNTIME="$LINEA_QWEN_RUNTIME"
elif [[ -n "${1:-}" && -x "${1}/Contents/Resources/bin/qwen-asr" ]]; then
  APP_DIR="$1"
  RUNTIME="$APP_DIR/Contents/Resources/bin/qwen-asr"
elif [[ -x "$ROOT/build/Linea Lite.app/Contents/Resources/bin/qwen-asr" ]]; then
  RUNTIME="$ROOT/build/Linea Lite.app/Contents/Resources/bin/qwen-asr"
else
  RUNTIME="$ROOT/.runtime/macos-${RUNTIME_ARCH}/qwen-asr"
fi

MODELS_ROOT="$HOME/Library/Application Support/Linea Lite/models"
MODEL_PROFILE="${LINEA_MODEL_PROFILE:-qwen3-asr-1.7b}"

if [[ -n "${LINEA_MODEL_PATH:-}" ]]; then
  MODEL_PATH="$LINEA_MODEL_PATH"
else
  case "$MODEL_PROFILE" in
    qwen3-asr-0.6b)
      PROFILE_DIR="$MODELS_ROOT/qwen3-asr-0.6b-q4-k"
      CANDIDATES=(
        "$PROFILE_DIR/968e5695eaa8a6cafa2da1e080869072fdba8f3509c4b8dc1f489d519629bc91/qwen-asr-0.6b-q4_k.gguf"
        "$PROFILE_DIR/2f46312cca51dfdc5c65829199108c432d91183d0564148457b14c298e1ea1a7/qwen3-asr-0.6b-q4_k-imatrix.gguf"
        "$PROFILE_DIR/f547589d5ca582e093b2d3312ad9ff13b609b43d413f972c0e92b823dde70a00/qwen3-asr-0.6b-q8_0.gguf"
        "$PROFILE_DIR/f63771c02dfa486d9399d41ab6ab8cd2d8ca24e077cd32130ea1f67f4fd8dade/qwen3-asr-0.6b-q4_k.gguf"
      )
      ;;
    qwen3-asr-1.7b)
      PROFILE_DIR="$MODELS_ROOT/qwen3-asr-1.7b"
      CANDIDATES=(
        "$PROFILE_DIR/9851ab996591a2d0cb0efb216002764b509c86bd40c95e613d7b65b8e69c8a6e/qwen3-asr-1.7b-q8_0.gguf"
        "$PROFILE_DIR/c63ddb13133829495c8317f5135b2b3a81dd5e4c5f9e3691f5e18c1b87ed8626/qwen3-asr-1.7b-q4_k.gguf"
        "$PROFILE_DIR/361c9881dd8eaead03b4560798f9169b3500694350a0f2ee6283026d21fb2a0/qwen3-asr-1.7b-q4_k-imatrix.gguf"
        "$PROFILE_DIR/19cf933548253f5fa0f5ce029c816811e8c16478644e494767a49f64a94438ff/qwen3-asr-1.7b-q5_k.gguf"
      )
      ;;
    *)
      echo "LINEA_MODEL_PROFILE must be qwen3-asr-0.6b or qwen3-asr-1.7b." >&2
      exit 2
      ;;
  esac
  MODEL_PATH=""
  for candidate in "${CANDIDATES[@]}"; do
    if [[ -f "$candidate" ]]; then
      MODEL_PATH="$candidate"
      break
    fi
  done
fi

test -x "$RUNTIME" || { echo "qwen-asr runtime not executable at: $RUNTIME" >&2; exit 2; }
if [[ -z "$MODEL_PATH" || ! -f "$MODEL_PATH" ]]; then
  echo "Qwen model ($MODEL_PROFILE) not found. Import it in Linea Lite or set LINEA_MODEL_PATH." >&2
  exit 2
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/linea-capture-e2e.XXXXXX")"
E2E_TMP="$(mktemp -d "${TMPDIR:-/tmp}/linea-capture-e2e-tmp.XXXXXX")"
trap 'rm -rf "$WORK_DIR" "$E2E_TMP"' EXIT
RUNNER="$WORK_DIR/capture-e2e"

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
  "$ROOT/Sources/LineaLite/TextCleanup.swift" \
  "$ROOT/Sources/LineaLite/WorkspaceVocabulary.swift" \
  "$ROOT/Sources/LineaLite/DynamicContext.swift" \
  "$ROOT/Sources/LineaLite/QwenRuntime.swift" \
  "$ROOT/Tests/CaptureE2E/main.swift" \
  -o "$RUNNER"

BEFORE_PIDS="$WORK_DIR/before_qwen.pids"
AFTER_PIDS="$WORK_DIR/after_qwen.pids"
(pgrep -x qwen-asr || true) | sort -n >"$BEFORE_PIDS"

STATUS=0
TMPDIR="$E2E_TMP" \
LINEA_QWEN_PID_FILE="$WORK_DIR/qwen-asr.pid" \
LINEA_QWEN_RUNTIME="$RUNTIME" \
LINEA_MODEL_PATH="$MODEL_PATH" \
LINEA_RUNTIME_ARCH="$RUNTIME_ARCH" \
LINEA_FIXTURES_DIR="$ROOT/Tests/Fixtures" \
  "$RUNNER" || STATUS=$?

sleep 0.3
(pgrep -x qwen-asr || true) | sort -n >"$AFTER_PIDS"
NEW_ORPHANS="$(comm -13 "$BEFORE_PIDS" "$AFTER_PIDS" || true)"
if [[ -n "$NEW_ORPHANS" ]]; then
  echo "GATE FAIL: Orphan qwen-asr process(es) survived capture E2E run: $NEW_ORPHANS" >&2
  # shellcheck disable=SC2086
  kill -9 $NEW_ORPHANS 2>/dev/null || true
  STATUS=1
fi

STRAY_FILES="$(find "$E2E_TMP" -mindepth 1 -print 2>/dev/null || true)"
if [[ -n "$STRAY_FILES" ]]; then
  echo "GATE FAIL: Stray temp files remained after capture E2E run:" >&2
  printf '%s\n' "$STRAY_FILES" >&2
  STATUS=1
fi

exit "$STATUS"
