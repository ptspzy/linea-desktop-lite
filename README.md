<div align="center">
  <img src="Design/AppIcon.png" alt="Linea Desktop Lite" width="96" height="96" />
  <h1>Linea Desktop Lite</h1>
  <p><strong>Minimal, local-first macOS voice dictation — multi-engine offline ASR, resumable mirror downloads, and native macOS 26 Liquid Glass UI.</strong></p>

  <p>
    <a href="https://github.com/ptspzy/linea-desktop-lite/actions/workflows/ci.yml"><img src="https://github.com/ptspzy/linea-desktop-lite/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
    <img src="https://img.shields.io/badge/macOS-13.0%2B-1D1C1A?style=flat" alt="macOS 13.0+" />
    <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-1D1C1A?style=flat" alt="Universal Binary" />
    <img src="https://img.shields.io/badge/Swift-6%20Strict-F05138?style=flat" alt="Swift 6" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache--2.0-1D7A66?style=flat" alt="Apache-2.0 License" /></a>
  </p>

  <p>
    <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a> · <a href="docs/ARCHITECTURE.md">Architecture</a> · <a href="SECURITY.md">Security</a> · <a href="CHANGELOG.md">Changelog</a>
  </p>
</div>

---

## Overview

**Linea Desktop Lite** is a native Swift (`AppKit` + `SwiftUI`) menu-bar dictation tool for macOS. Press or hold a global hotkey anywhere on your Mac, speak naturally in Chinese, English, or mixed technical speech, and watch clean text land directly at your cursor — powered 100% locally by the bundled [CrispASR](https://github.com/CrispStrobe/CrispASR) native runtime with Metal acceleration.

No accounts. No telemetry. No subscriptions. No bundled gigabyte model weights in the app binary.

### Screenshots

<table>
  <tr>
    <td><img src="docs/screenshots/voice-input-light.png" alt="Voice Input (Light)" /></td>
    <td><img src="docs/screenshots/model-engine-light.png" alt="Model Engine (Light)" /></td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/history-insights-light.png" alt="History & Insights (Light)" /></td>
    <td><img src="docs/screenshots/voice-input-dark.png" alt="Voice Input (Dark)" /></td>
  </tr>
</table>

---

## Key Features

- **4 Local ASR Engines + Hardware-Tier Recommendation**: Download, switch, and hot-reload verified local models directly in-app (`SenseVoice-Small`, `Whisper-Large-v3-Turbo`, `Qwen3-ASR 0.6B`, `Qwen3-ASR 1.7B`) with optional offline `.gguf`/`.bin` import. First launch guides setup in **3 steps** and automatically recommends the best tier for your Mac (`>= 24 GB` Apple Silicon → `Qwen3-ASR 1.7B`, `8–23 GB` Apple Silicon → `Qwen3-ASR 0.6B`, Intel / `< 8 GB` → `SenseVoice-Small`).
- **Resumable Mirror Downloads with Auto-Retry & SHA-256 Verification**: Streaming downloads with HTTP `Range` resume, transient-error exponential-backoff retries, automatic public mirror fallback (`HF-Mirror` ↔ `HuggingFace`), 7-day stale `.part` cleanup, and custom team/intranet mirror URLs (flat directory or `{repo}/{revision}/{filename}` templates). Every file is verified against pinned byte count and `SHA-256` before atomic install.
- **Team Distribution Ready (`team-config.json`)**: Pre-configure company brand name, intranet model mirror, default ASR profile, manual update manifest URL, and optional LLM defaults without overriding existing user preferences.
- **Native macOS 26 Liquid Glass + Warm Paper Editorial UI**: Uses native `NavigationSplitView` floating sidebar, unified toolbar, and `GlassEffectContainer` controls on macOS 26 (Tahoe), with clean macOS 13–25 native fallbacks, silent menu-bar residency, and multi-monitor/notch-safe floating HUD & live subtitle positioning.
- **Low-Latency Capture, Mouse-Chord Guard & Route Recovery**: Selectable audio inputs (System Default, Built-in Mic Preferred to avoid Bluetooth HFP latency, or specific hardware), 3 capture modes (`Soft-Gate Only`, `Near-Field Focus` with macOS VPIO, `Standard`), mouse-click chord cancellation for modifier shortcuts, automatic mid-recording audio-route switch recovery, live two-tone floating subtitle preview, relaxed pause segmentation, and 10-minute local retry for failed recordings.
- **Developer-Friendly Text Pipeline & 3 Punctuation Styles**: Pause-punctuation smoothing with 3 selectable styles (**Smart Punctuation**, **Space on Pause**, **No Punctuation**), 0 ms Pangu CJK-Latin spacing, spoken branch/version formatting (`dev/1.1`, `v1.2.3`), numbered list formatting, visual personal vocabulary CRUD (strictly prioritized over built-in tech aliases), workspace scanner (`.linea-vocabulary.json` + Git branch hotwords), two-layer pinyin/Latin phonetic matching, and 0 ms exact-utterance quick phrases (`quick-phrases.json`).
- **Opt-In LLM Polish & Voice-to-Edit (Disabled by Default)**: Works with local `Ollama` (`qwen2.5:3b` recommended), `LM Studio`, or any HTTPS OpenAI-compatible endpoint (automatic HTTP redirects disabled). API keys stay strictly in macOS Keychain, sensitive tokens/credentials are automatically redacted before context extraction or LLM requests, `<think>` tags and stray fences are stripped from Voice-to-Edit output, and timeouts fall back silently to local ASR output.
- **Commercial Security, Incognito History & Signed Updates**: Random 256-bit Bearer authentication on the loopback ASR server with crash-orphan reaping; direct Accessibility insertion with system-wide focus PID verification (preventing Spotlight/Raycast/Alfred background leaks) and Input Monitoring / re-grant diagnostics; `.currentHostOnly` transient `Cmd+V` fallback with concealed/large clipboard protection; password-field skipping; Ed25519-signed manual update checks (pre-configured for official GitHub Releases with zero background network calls) + Apple Developer Team ID DMG verification; searchable history with **Incognito (`Never`)** mode, launch-time retention, and a 16-week activity graph.

---

## Supported Local ASR Models

Model weights are downloaded on demand into `~/Library/Application Support/Linea Lite/models/` and are never bundled inside `.app` or `.dmg` packages.

| Engine | Default Variant | Size | Backend | Native Hotwords | Best For |
| --- | --- | --- | --- | --- | --- |
| **SenseVoice-Small** | `Q4_K` / `Q8_0` (`.gguf`) | ~129 MiB | `sensevoice` | — | Ultra-fast, low-memory machines |
| **Whisper-Large-v3-Turbo** | `Q5_0` / `Q8_0` (`.bin`) | ~547 MiB | `whisper` | Prompt bias | Multilingual dictation + GPU acceleration |
| **Qwen3-ASR 0.6B** | `Q4_K` / `imatrix` / `Q8_0` (`.gguf`) | ~638 MiB | `qwen3` | Yes | Balanced daily Chinese/English technical dictation (recommended) |
| **Qwen3-ASR 1.7B** | `Q4_K` / `imatrix` / `Q5_K` / `Q8_0` (`.gguf`) | ~1.50 GiB | `qwen3` | Yes | Flagship accuracy for long sentences and dense terminology |

---

## Requirements

- **macOS 13.0 (Ventura) or newer** on Apple Silicon (`arm64`) or Intel (`x86_64`).
  - macOS 26 (Tahoe) unlocks native Liquid Glass floating sidebar, toolbar, and interactive capture controls.
- To build from source: **Xcode Command Line Tools** and **CMake** (`brew install cmake`).

---

## Quick Start (Build from Source)

```bash
git clone https://github.com/ptspzy/linea-desktop-lite.git
cd linea-desktop-lite

# 1. Build the pinned CrispASR native runtime for your architecture (one-time)
make runtime-$(uname -m)

# 2. Build and launch build/Linea Lite.app
make run
```

On first launch without an installed model, Linea Lite walks through a **3-step guided onboarding** on **Voice Input**:

1. Install the hardware-recommended local ASR model (choose **HF-Mirror**, **HuggingFace**, **Custom Team Mirror**, or **Local Import…** — integrity is verified via exact size + `SHA-256`).
2. Grant **Microphone** and **Accessibility** permissions when prompted.
3. Tap or hold **Right Option** (customizable) to dictate your first sentence anywhere on macOS.

---

## Team Distribution (`team-config.json`)

For internal company or team rollouts, drop a `team-config.json` into `Resources/` before running `make package` (or deploy it to `~/Library/Application Support/Linea Lite/team-config.json`). See [examples/team-config.example.json](examples/team-config.example.json):

```json
{
  "teamName": "Acme Engineering Voice",
  "defaultMirror": "custom",
  "customMirrorBaseURL": "https://models.company.internal/linea-models/",
  "defaultModelProfile": "qwen3-asr-0.6b",
  "updateManifestURL": "https://releases.company.internal/linea/update.json",
  "defaultLLMBaseURL": "http://127.0.0.1:11434/v1",
  "defaultLLMModel": "qwen2.5:3b"
}
```

- `customMirrorBaseURL` supports either a flat directory URL (e.g. `http://192.168.1.10/models/`) or URL templates containing `{repo}`, `{revision}`, `{filename}`, `{profile}`.
- Both HTTPS and RFC1918 / `.local` / `.internal` intranet HTTP mirrors are supported (`NSAllowsLocalNetworking` enabled in `Info.plist`; public internet hosts strictly require HTTPS).
- `Resources/team-config.json` is `.gitignore`d so private team settings are never accidentally committed.

### Workspace Vocabulary (`.linea-vocabulary.json`)

Select a project folder in **Vocabulary & Phrases** to index package/dependency names and load explicit team terms from `.linea-vocabulary.json` at the repo root (see [examples/linea-vocabulary.example.json](examples/linea-vocabulary.example.json)):

```json
{
  "terms": [
    { "canonical": "Qwen3-ASR", "aliases": ["千问三 ASR"] },
    { "canonical": "Liquid Glass", "aliases": ["液态玻璃", "水玻璃"] }
  ]
}
```

---

## Testing & Packaging

```bash
# Recommended full local gate (lint + >=70% coverage + UI + live capture + build + smoke + E2E)
make check

# Individual suites
make test                 # Swift 6 strict concurrency & -warnings-as-errors unit suite
make coverage             # LLVM line coverage report (>= 70% gate)
make test-menu            # AppKit menu Light/Dark snapshots
make test-hud             # Floating HUD state & layout tests
make test-capture         # Real macOS AVAudioEngine 3-mode capture matrix
make test-capture-e2e     # Real speech fixtures -> LiveAudioSession -> CrispASR
make test-quality         # Real-model CER & developer-term gates (supports all 4 profiles)
./scripts/stress-100.sh   # 100-round real-model ASR endurance, RSS, FD & cancel-race gate

# Universal DMG (arm64 + x86_64, zero bundled model weights)
make runtimes
make package

# Signed & Apple-notarized release DMG (staples both .app for offline Macs and final .dmg)
make release \
  SIGN_IDENTITY="Developer ID Application: Your Organization (TEAMID)" \
  NOTARY_PROFILE="linea-notary"
```

Generate an Ed25519-signed HTTPS manual update manifest after notarization (pure Python stdlib, no Homebrew OpenSSL required; accepts either `LINEA_UPDATE_SIGNING_KEY_FILE` PKCS#8 PEM/DER or `LINEA_UPDATE_SIGNING_KEY_BASE64` raw 32-byte seed):

```bash
LINEA_UPDATE_SIGNING_KEY_FILE="$HOME/.config/linea-lite/update-signing-key.pem" \
LINEA_UPDATE_RELEASE_NOTES="Release highlights for 0.4.1" \
./scripts/create-update-manifest.sh \
  build/Linea-Lite-0.4.1-macos-universal.dmg \
  0.4.1 \
  https://releases.example.com/Linea-Lite-0.4.1-macos-universal.dmg \
  13.0 > update-manifest.json
```

---

## Privacy & Security

Linea Desktop Lite processes audio locally by default and contains zero telemetry, accounts, or automatic installers. Read [SECURITY.md](SECURITY.md) for the complete trust model, clipboard handling, Keychain policy, ATS scope, and vulnerability reporting instructions.

---

## Contributing & Community

Contributions are welcome! Please read [CONTRIBUTING.md](CONTRIBUTING.md), [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), and our [Code of Conduct](CODE_OF_CONDUCT.md) before opening a pull request.

---

## Acknowledgments

- [CrispASR](https://github.com/CrispStrobe/CrispASR) (MIT) — native C++/GGML speech recognition runtime
- [Qwen3-ASR](https://github.com/QwenLM/Qwen3-ASR) (Apache-2.0) — Alibaba Cloud multilingual ASR models
- [SenseVoice](https://github.com/FunAudioLLM/SenseVoice) (Apache-2.0) — FunAudioLLM ultra-fast speech model
- [OpenAI Whisper](https://github.com/openai/whisper) & [whisper.cpp](https://github.com/ggerganov/whisper.cpp) (MIT) — Whisper-Large-v3-Turbo GGML weights
- [cstr](https://huggingface.co/cstr) — GGUF model quantizations

## License

Licensed under the **Apache License, Version 2.0**. See [LICENSE](LICENSE) and [NOTICE](NOTICE) for details.
