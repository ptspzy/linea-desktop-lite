# Changelog

All notable changes to **Linea Desktop Lite** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.4.1] - 2026-12-25

### Added

- **Zero-Dependency Ed25519 Manifest Signer**: Replaced the `openssl pkeyutl` subprocess in `scripts/create-update-manifest.sh` with a self-contained pure-Python RFC 8032 Ed25519 implementation (stdlib `hashlib.sha512` only, compatible with stock macOS LibreSSL & GitHub Actions `macos-15` runners without Homebrew OpenSSL) supporting both `LINEA_UPDATE_SIGNING_KEY_BASE64` (raw 32-byte seed) and `LINEA_UPDATE_SIGNING_KEY_FILE` (unencrypted PKCS#8 PEM/DER).
- **Offline Mac `.app` Notarization Stapling**: Extended `scripts/notarize.sh`, `Makefile` (`package` / `release`), and `.github/workflows/release.yml` to zip, notarize, staple, validate, and Gatekeeper-assess `build/Linea Lite.app` before DMG assembly (so dragged apps pass Gatekeeper even on completely offline Macs), followed by notarization and stapling of the final Universal DMG.
- **Incognito History Mode (`never`) & Launch-Time Retention**: Added `HistoryRetention.never` (`不保存历史（无痕模式）`) that records zero transcripts to disk and clears retained entries after confirmation, runs retention pruning immediately at launch, and caches filtered search results to eliminate redundant re-filtering.
- **Default Official Update Feed URL**: Pre-populated unconfigured installs with the official GitHub Releases manifest URL (`https://github.com/ptspzy/linea-desktop-lite/releases/latest/download/update-manifest.json`, strictly manual-check-only with zero background requests; explicitly clearing stays disabled across restarts).
- **Resilient Model Downloads (Auto-Retry, Mirror Fallback & Stale `.part` Cleanup)**: Added cancellable exponential-backoff retries on transient network/timeout/HTTP 408/429/5xx failures (preserving HTTP `Range` resume), automatic fallback between public mirrors (`HF-Mirror` ↔ `HuggingFace`, without overriding custom team mirrors), and automatic cleanup of stale `.part` partial downloads older than 7 days.

### Security

- **Secret Redaction for Active Context & LLM Prompts**: Added `redactedSensitiveContext(_:)` to strip API keys (`sk-...`, `sk_live_`, GitHub `gh*_`/`github_pat_`, AWS `AKIA`/`ASIA`, Google `AIza`, Slack `xox*`), JWTs, `Bearer <token>`, and `password=`/`api_key=`/`token=`/`secret=` assignments before dynamic hotword extraction and before truncating/attaching `windowTitle`/`surroundingText` to LLM requests.

### Fixed

- **Mouse-Click Chord Protection & Input Monitoring Diagnostics**: Monitored global and local mouse-down events so modifier-only holds used with mouse clicks (e.g., `Right Command + Click`, `Right Option + Click`) cancel cleanly and never latch recording on release; added `CGPreflightListenEventAccess()` checks and upgrade/re-sign Accessibility re-grant guidance (`−` then `+`) across onboarding, Settings, menu bar, and diagnostics.
- **Multi-Monitor & MacBook Notch HUD Cohesion**: Resolved both the floating recording capsule and live subtitle preview bubble onto the same target screen (anchor → pointer → key window → main) and clamped both strictly inside `safeVisibleFrame` (`visibleFrame` intersected with `safeAreaInsets`) so neither hides behind the menu bar or MacBook notch in fullscreen.
- **Voice-to-Edit Cleanup & Personal Vocabulary Priority**: Hardened `<think>...</think>` and stray outer Markdown fence stripping in Voice-to-Edit output, tightened `isVoiceEditIntent` so unrelated spoken requests do not overwrite highlighted text, and compiled vocabulary indexes in strict priority order so explicit personal canonical terms are never overridden by built-in tech lexicon aliases.

## [0.4.0] - 2026-12-24

### Added

- **Pause-Punctuation Control & 3 Punctuation Styles**: Switched live pause segmentation to a relaxed dictation preset (`relaxedDictation`) and added incomplete-clause boundary softening when merging chunks so brief mid-sentence thinking pauses do not inject stray periods. Added three selectable punctuation styles in Voice Input settings and the menu bar: **Smart Punctuation** (`智能标点`, smooths pause-induced micro-punctuation while keeping semantic clauses and question marks), **Space on Pause** (`停顿转空格`, replaces prose commas/periods/semicolons with spaces while preserving code, versions, paths, and decimals), and **No Punctuation** (`无标点`, strips everyday punctuation while keeping technical symbols intact).
- **3-Step Guided Onboarding & Hardware-Tier ASR Recommendation**: Replaced the empty first-run state with a guided 3-step onboarding card (1. Install hardware-recommended local ASR model, 2. Grant Microphone & Accessibility permissions, 3. Try first dictation) backed by automatic hardware-tier model selection (`recommendedASRProfile`: Apple Silicon `>= 24 GB` RAM → `Qwen3-ASR 1.7B`, Apple Silicon `8–23 GB` RAM → `Qwen3-ASR 0.6B`, Intel Mac or `< 8 GB` RAM → `SenseVoice-Small`).
- **Ed25519 Signed Update Manifests & Apple Team ID DMG Verification**: Pinned `LineaUpdatePublicKey` in `Info.plist` for mandatory `CryptoKit.Curve25519` signature verification over canonical `linea-update-v1` manifests, added optional `releaseNotes` support, enforced Apple Developer Team ID (`subject.OU`) code-signature validation on downloaded DMGs when running from Developer-ID-signed builds, and enabled user-confirmed atomic DMG replacement (`allowOverwrite`).

### Changed

- **Commercial Bundle Identifier (`com.linea.lite`) & Seamless Migration**: Updated `CFBundleIdentifier` and `Makefile` `BUNDLE_ID` from `io.github.linea.desktop-lite` to `com.linea.lite` (adding `LSApplicationCategoryType`, copyright metadata, and bilingual microphone usage copy), with automatic `UserDefaults` and macOS Keychain API-key migration for existing `v0.3.0` users.

### Security

- **Authenticated Loopback ASR & Orphan Reaping**: Protected the local `qwen-asr` loopback HTTP server with a per-session random 256-bit Bearer token (`SecRandomCopyBytes`), added PID-file tracking (`qwen-asr.pid`) to reap orphaned processes after crashes or `SIGKILL`, and introduced non-blocking `beginShutdown()` plus O(1) liveness checks so app exit and `@MainActor` UI never stall behind in-flight inference.
- **Concealed Clipboard Hygiene & System-Wide Focus Verification**: Detected password-manager concealed/transient clipboard entries and large/promised user clipboard content, scoped transient dictation pastes with `.currentHostOnly` so they never broadcast over Universal Clipboard Handoff or duplicate clipboard-manager history, and verified the true system-wide focused PID via `AXUIElementCreateSystemWide()` so floating panels (Spotlight, Raycast, Alfred) never inject text into background windows.
- **LLM Redirect Blocking & Keychain Resilience**: Disabled automatic HTTP redirects on LLM API requests to prevent HTTPS-to-HTTP downgrade or localhost SSRF with Bearer credentials, and prevented transient Keychain lock/ACL errors from poisoning the in-memory API-key cache.

### Fixed

- **Mid-Recording Audio Device Switch Recovery**: Registered `.AVAudioEngineConfigurationChange` before starting capture and automatically rebuilt the engine across mid-recording Bluetooth HFP / device route switches with a dismissible route notice, while avoiding VPIO `CurrentDevice` re-binding corruption.
- **Shortcuts, Sleep/Lock, Vocabulary & Local Import Hardening**: Added system sleep/screen-lock capture recovery, auto-healing for swallowed modifier key-up events across Secure Input or Mission Control, IOKit left-vs-right modifier discrimination with macOS screenshot chord (`Cmd+Shift+3/4/5`) protection, automatic backup of corrupted `personal-vocabulary.json` / `quick-phrases.json` files, longest-first hotword-echo stripping, and non-destructive handling of symlinked local model imports.

## [0.3.0] - 2026-12-23

### Added

- **Multi-Engine Local ASR**: Support for four local ASR profiles on the bundled CrispASR native runtime — **SenseVoice-Small** (~129 MiB), **Whisper-Large-v3-Turbo** (~547 MiB Q5_0 / Q8_0), **Qwen3-ASR 0.6B** (~638 MiB), and **Qwen3-ASR 1.7B** (~1.50 GiB) — installable side by side with instant switching and live engine reload.
- **In-App Resumable Model Downloader & Mirrors**: Streaming downloads to `.downloads/<sha256>.part` with HTTP `Range` resume, exact byte-size + `SHA-256` verification, atomic POSIX install, domestic `HF-Mirror` accelerator, official `HuggingFace`, custom team/intranet mirrors (flat directory or `{repo}/{revision}/{filename}` URL templates), and local `.gguf`/`.bin` offline import.
- **Team Distribution (`team-config.json`)**: Pre-configure team brand name, default mirror/intranet URL, default ASR model profile, update manifest URL, and optional LLM defaults without overriding existing user choices.
- **Minimalist macOS 26 Liquid Glass Control Dashboard**: Native SwiftUI + AppKit `NavigationSplitView` sidebar control center (`语音输入` / `模型引擎` / `历史与统计` / `词库与常用语` / `系统提示词` / `设置`) paired with silent menu-bar residency and the minimalist floating waveform HUD, with macOS 13–25 native fallbacks and `#if compiler(>=6.2)` SDK guards.
- **Visual Personal Vocabulary, Quick Phrases & System Prompt Studio**: Full inline create/edit/delete UI for personal vocabulary entries (`personal-vocabulary.json`), exact-utterance 0 ms quick phrase expansions (`quick-phrases.json`), and customizable LLM system prompts with style presets and automatic JSON contract preservation.
- **Instant Live Audio Capture & Real-Time Preview**: Pre-warmed `PreparedLiveEngine` startup (~41 ms hotkey start under the default `Soft-Gate Only` mode with zero idle mic indicator), selectable input devices (System Default, Built-in Preferred, or specific device), 3 capture modes (`Soft-Gate Only`, `Near-Field Focus` with macOS VPIO, `Standard`), two-tone live floating subtitle preview with optional cursor-anchored placement, and settled-tail cache reuse.
- **Optional LLM Polish & Voice-to-Edit**: Opt-in local (`Ollama`, `LM Studio`) or HTTPS OpenAI-compatible post-processing with Keychain API key storage, cold-load vs inference timing diagnostics, 3 processing modes (`App-Adaptive`, `Full Polish`, `Typo-Only`), Voice-to-Edit on selected text, and one-click original-text recovery.
- **Open-Source Governance & Signed/Notarized Release Automation**: Added bilingual documentation, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, `NOTICE`, `docs/ARCHITECTURE.md`, configuration templates under `examples/`, GitHub Issue/PR templates, Developer ID DMG signing in `Makefile`, and a Universal DMG GitHub Release workflow supporting both App Store Connect API Key (`.p8`) and App-Specific Password notarization.

### Fixed

- Added `NSAppTransportSecurity` (`NSAllowsLocalNetworking`) in `Info.plist` so RFC1918 / `.local` / `.internal` HTTP team mirrors and local LLM servers work reliably without weakening global HTTPS ATS.
- Unified menu-bar LLM configuration and uninstalled-model switching to route cleanly into the main dashboard, preventing prompt overrides from being overwritten by legacy dialogs.
- Extended `Makefile` packaging guard to block both `*.gguf` and `*.bin` weight files from ever entering `.app` or `.dmg` bundles, and added automatic Developer ID code-signing for `.dmg` images.
- Hardened Whisper prompt-echo stripping, HTTP `206` resume size verification, custom shortcut modifier selection, custom mirror URL validation, and dashboard self-test dictation handling.
- Fixed macOS `AVAudioEngine` silence (`taps=0`) when binding an explicit non-default microphone (e.g. Built-in Mic Preferred while AirPods are the system default) under VPIO mode, and switched live taps to native bus format with dynamic sample-rate resampler adaptation across Bluetooth HFP rate transitions.

## [0.2.0] - 2026-09-29

### Added

- Refined app icon, compact searchable history with 16-week activity graph, explicit 7/30/90-day retention policies, and direct history correction back into personal/workspace vocabulary.
- Spoken developer branch/version formatting (`dev/1.1`, `v1.2.3`), numbered list detection, and workspace Git branch hotword injection.
- Opt-in manual HTTPS update checks and verified DMG downloader (`AppUpdate`).
- Universal macOS (`arm64` + `x86_64`) build, smoke tests, and notarization scripts.
