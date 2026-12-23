# Changelog

All notable changes to **Linea Desktop Lite** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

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
