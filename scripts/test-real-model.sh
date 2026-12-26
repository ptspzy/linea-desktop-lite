#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="${1:-$ROOT/build/Linea Lite.app}"
RUNTIME="$APP_DIR/Contents/Resources/bin/qwen-asr"
MODELS_ROOT="$HOME/Library/Application Support/Linea Lite/models"
MODEL_PROFILE="${LINEA_MODEL_PROFILE:-qwen3-asr-0.6b}"
if [[ -n "${LINEA_MODEL_PATH:-}" ]]; then
  MODEL_PATH="$LINEA_MODEL_PATH"
else
  case "$MODEL_PROFILE" in
    sensevoice-small)
      PROFILE_DIR="$MODELS_ROOT/sensevoice-small"
      CANDIDATES=(
        "$PROFILE_DIR/8a41cfd32e6fd8f5ca330e2425e87bfbed128b42779b40dcc5d100040ec63cc9/sensevoice-small-q4_k.gguf"
        "$PROFILE_DIR/6b84003db9da214c129bcdbb1c471d25b211775a905aecb253dd23aebf18b7f4/sensevoice-small-q8_0.gguf"
      )
      ;;
    whisper-large-v3-turbo)
      PROFILE_DIR="$MODELS_ROOT/whisper-large-v3-turbo"
      CANDIDATES=(
        "$PROFILE_DIR/394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2/ggml-large-v3-turbo-q5_0.bin"
        "$PROFILE_DIR/317eb69c11673c9de1e1f0d459b253999804ec71ac4c23c17ecf5fbe24e259a1/ggml-large-v3-turbo-q8_0.bin"
      )
      ;;
    qwen3-asr-0.6b)
      PROFILE_DIR="$MODELS_ROOT/qwen3-asr-0.6b-q4-k"
      CANDIDATES=(
        "$PROFILE_DIR/968e5695eaa8a6cafa2da1e080869072fdba8f3509c4b8dc1f489d519629bc91/qwen3-asr-0.6b-q4_k.gguf"
        "$PROFILE_DIR/2f46312cca51dfdc5c65829199108c432d91183d0564148457b14c298e1ea1a7/qwen3-asr-0.6b-q4_k-imatrix.gguf"
        "$PROFILE_DIR/f547589d5ca582e093b2d3312ad9ff13b609b43d413f972c0e92b823dde70a00/qwen3-asr-0.6b-q8_0.gguf"
        "$PROFILE_DIR/f63771c02dfa486d9399d41ab6ab8cd2d8ca24e077cd32130ea1f67f4fd8dade/qwen3-asr-0.6b-q4_k.gguf"
      )
      ;;
    qwen3-asr-1.7b)
      PROFILE_DIR="$MODELS_ROOT/qwen3-asr-1.7b"
      CANDIDATES=(
        "$PROFILE_DIR/c63ddb13133829495c8317f5135b2b3a81dd5e4c5f9e3691f5e18c1b87ed8626/qwen3-asr-1.7b-q4_k.gguf"
        "$PROFILE_DIR/361c9881dd8eaead03b4560798f91f69b3500694350a0f2ee6283026d21fb2a0/qwen3-asr-1.7b-q4_k-imatrix.gguf"
        "$PROFILE_DIR/19cf933548253f5fa0f5ce029c816811e8c16478644e494767a49f64a94438ff/qwen3-asr-1.7b-q5_k.gguf"
        "$PROFILE_DIR/9851ab996591a2d0cb0efb216002764b509c86bd40c95e613d7b65b8e69c8a6e/qwen3-asr-1.7b-q8_0.gguf"
      )
      ;;
    *)
      echo "LINEA_MODEL_PROFILE must be sensevoice-small, whisper-large-v3-turbo, qwen3-asr-0.6b, or qwen3-asr-1.7b." >&2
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
AUDIO="$ROOT/Tests/Fixtures/reference-004.wav"
REFERENCE="当前模型使用 Qwen3-ASR 0.6B 4-bit MLX balanced。"
MANIFEST="${LINEA_QUALITY_MANIFEST:-}"
RUNTIME_ARCH="${LINEA_RUNTIME_ARCH:-$(uname -m)}"
case "$RUNTIME_ARCH" in
  arm64|x86_64) ;;
  *) echo "LINEA_RUNTIME_ARCH must be arm64 or x86_64." >&2; exit 2 ;;
esac
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/linea-quality.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT
CHECKER="$WORK_DIR/quality-check"
export LINEA_QWEN_RUNTIME="$RUNTIME" LINEA_MODEL_PATH="$MODEL_PATH" LINEA_RUNTIME_ARCH="$RUNTIME_ARCH" LINEA_MODEL_PROFILE="$MODEL_PROFILE" LINEA_QWEN_PID_FILE="$WORK_DIR/qwen-asr.pid"

test -x "$RUNTIME"
test -f "$AUDIO"
if [[ -z "$MODEL_PATH" || ! -f "$MODEL_PATH" ]]; then
  echo "Qwen model ($MODEL_PROFILE) not found. Import it in Linea Lite or set LINEA_MODEL_PATH." >&2
  exit 2
fi

xcrun swiftc -O -warnings-as-errors -strict-concurrency=complete \
  -target "$(uname -m)-apple-macosx13.0" \
  -framework AVFoundation \
  "$ROOT/Sources/LineaLite/AudioSegmentation.swift" \
  "$ROOT/Sources/LineaLite/TextCleanup.swift" \
  "$ROOT/Sources/LineaLite/WorkspaceVocabulary.swift" \
  "$ROOT/Sources/LineaLite/QwenRuntime.swift" \
  "$ROOT/Tests/Quality/main.swift" \
  -o "$CHECKER"

check_audio() {
  "$CHECKER" "$@"
}

if [[ -n "$MANIFEST" ]]; then
  test -f "$MANIFEST"
  count=0
  total_cer=0
  worst_cer=0
  pipeline_times=""
  /usr/bin/ruby -rjson -rbase64 -e '
    manifest_dir = File.dirname(File.expand_path(ARGV.first))
    ARGF.each_line do |line|
      row = JSON.parse(line)
      audio = row.fetch("audio")
      reference = row.fetch("reference")
      required = row.fetch("required_terms", [])
      forbidden = row.fetch("forbidden_terms", [])
      category = row.fetch("category", "uncategorized")
      abort "Invalid manifest row" unless audio.is_a?(String) && !audio.empty? && reference.is_a?(String) && !reference.empty? && required.is_a?(Array) && forbidden.is_a?(Array) && (required + forbidden).all? { |v| v.is_a?(String) && !v.empty? } && category.is_a?(String)
      audio = File.expand_path(audio, manifest_dir) unless audio.start_with?("/")
      puts [audio, reference, required, forbidden, category].map { |v| Base64.strict_encode64([v].flatten.to_json) }.join("\t")
    end
  ' "$MANIFEST" >"$WORK_DIR/manifest.tsv"
  while IFS=$'\t' read -r audio64 reference64 required64 forbidden64 category64; do
    audio="$(base64 -D <<<"$audio64" | ruby -rjson -e 'print JSON.parse(STDIN.read).fetch(0)')"
    reference="$(base64 -D <<<"$reference64" | ruby -rjson -e 'print JSON.parse(STDIN.read).fetch(0)')"
    required64="$(base64 -D <<<"$required64" | base64 | tr -d '\n')"
    forbidden64="$(base64 -D <<<"$forbidden64" | base64 | tr -d '\n')"
    category="$(base64 -D <<<"$category64" | ruby -rjson -e 'print JSON.parse(STDIN.read).fetch(0)')"
    test -f "$audio"
    count=$((count + 1))
    echo "Voice quality $count [$category]: $(basename "$audio")"
    if ! result="$(LINEA_MAX_CER=10 LINEA_REQUIRED_TERMS_B64="$required64" LINEA_FORBIDDEN_TERMS_B64="$forbidden64" check_audio "$audio" "$reference" 2>&1)"; then
      printf '%s\n' "$result" >&2
      exit 1
    fi
    echo "$result"
    cer="$(awk '$1 == "CER" { print $2; exit }' <<<"$result")"
    pipeline="$(awk '$1 == "Pipeline" { print $2 * 1000; exit }' <<<"$result")"
    test -n "$cer"
    test -n "$pipeline"
    pipeline_times+="$pipeline "
    total_cer="$(awk -v total="$total_cer" -v cer="$cer" 'BEGIN { print total + cer }')"
    if awk -v cer="$cer" -v worst="$worst_cer" 'BEGIN { exit !(cer > worst) }'; then
      worst_cer="$cer"
    fi
  done <"$WORK_DIR/manifest.tsv"
  test "$count" -gt 0
  average_cer="$(awk -v total="$total_cer" -v count="$count" 'BEGIN { print total / count }')"
  p95_pipeline_ms="$(printf '%s\n' $pipeline_times | sort -n | awk -v count="$count" 'NR == int(count * 0.95 + 0.999) { print; exit }')"
  printf 'Voice corpus: %d recordings, average CER %.4f, worst CER %.4f\n' \
    "$count" "$average_cer" "$worst_cer"
  printf 'Pipeline latency: P95 %.0f ms\n' "$p95_pipeline_ms"
  awk \
    -v average="$average_cer" \
    -v worst="$worst_cer" \
    -v maximum_average="${LINEA_MAX_AVERAGE_CER:-0.23}" \
    -v maximum_worst="${LINEA_MAX_WORST_CER:-0.75}" \
    'BEGIN {
      if (average > maximum_average || worst > maximum_worst) {
        printf "Voice CER gate failed (average %.4f/%.2f, worst %.4f/%.2f)\n", average, maximum_average, worst, maximum_worst > "/dev/stderr"
        exit 1
      }
    }'
  if [[ -n "${LINEA_MAX_P95_PIPELINE_MS:-}" ]]; then
    awk -v p95="$p95_pipeline_ms" -v max="$LINEA_MAX_P95_PIPELINE_MS" 'BEGIN { if (p95 > max) { printf "Pipeline P95 %.0f ms exceeds %.0f ms\n", p95, max > "/dev/stderr"; exit 1 } }'
  fi
else
  check_audio "$AUDIO" "$REFERENCE" Qwen3-ASR 0.6B 4-bit MLX
  check_audio "$ROOT/Tests/Fixtures/spoken-decimal.wav" "数值是3.14159263" 3.14159263
  check_audio "$ROOT/Tests/Fixtures/developer-branch.wav" "分支是dev/1.1" "dev/1.1"
  LINEA_MAX_CER=0 check_audio "$ROOT/Tests/Fixtures/developer-spelled-branch.wav" "dev/1.1" "dev/1.1"
  check_audio "$ROOT/Tests/Fixtures/developer-list.wav" \
    $'1. 修复登录\n2. 补充测试\n3. 发布版本' $'1. 修复登录\n2. 补充测试\n3. 发布版本'
  check_audio "$ROOT/Tests/Fixtures/developer-paragraphs.wav" \
    $'接口已经修复。\n\n接下来补测试。\n\n最后发布版本。' \
    $'接口已经修复。\n\n接下来补测试。\n\n最后发布版本。'
fi

# Synthetic fixture only: three separated utterances cover beginning/middle/end without playback.
"$CHECKER" --long-fixture "$AUDIO" "$REFERENCE" Qwen3-ASR 0.6B 4-bit MLX
