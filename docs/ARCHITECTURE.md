# Architecture Overview

Linea Desktop Lite is a single-binary native macOS application (`AppKit` + `SwiftUI`, `macOS 13.0+`) that bundles a pinned [CrispASR](https://github.com/CrispStrobe/CrispASR) C++ inference binary (`Contents/Resources/bin/qwen-asr`) and downloads verified ASR weights on demand into `~/Library/Application Support/Linea Lite/models/`.

## High-Level Data Flow

```text
  Global Hotkey (PushToTalkKey / Carbon + NSEvent)
        │
        ▼
  LiveAudioSession (AVAudioEngine / VPIO / Soft-Gate / 16 kHz Mono PCM)
        │
        ├──▶ LiveChunker ──▶ CrispASR Local Server (127.0.0.1) ──▶ LivePreview HUD
        │
        ▼  (on key release / stop)
  AudioSegmentation + QwenRuntime (SenseVoice / Whisper / Qwen3-ASR)
        │
        ▼
  TextCleanup + WorkspaceVocabulary (Pinyin & Latin phonetic matching)
        │
        ├──▶ QuickPhrase exact-utterance 0 ms expansion
        ├──▶ Optional LLMPostProcessor (Ollama / LM Studio / HTTPS OpenAI-compat)
        ▼
  Direct AX Insertion (verified Apple text views) OR Transient Cmd+V Paste + Clipboard Restore
        │
        ▼
  HistoryStore (~/Library/Application Support/Linea Lite/history.json)
```

## Module Map (`Sources/LineaLite/`)

### Capture & Audio Pipeline

| File | Responsibility |
| --- | --- |
| `AudioInputDevice.swift` | CoreAudio device enumeration, built-in/Bluetooth detection, input selection persistence. |
| `LiveAudioSession.swift` | Low-latency `AVAudioEngine` capture across 3 modes (`nearFieldFocus`, `softGateOnly`, `standard`), arbitrary channel/format conversion (including 9-channel macOS VPIO `DiscreteInOrder`), and warm engine recycling. |
| `AudioSegmentation.swift` | Silence-aware ~40s chunking with overlap, near-field soft gate, and in-memory WAV encoding. |
| `LiveChunker.swift` | Pause-based streaming pre-recognition chunk scheduling during active recording. |
| `DictationEngine.swift` | End-to-end audio capture, live chunk/preview streaming, warm engine recycling, and fail-safe ASR handoff. |
| `CaptureRecovery.swift` | Owner-only (`0600`) temporary retention of failed recordings for 10-minute local retry and crash-stale cleanup. |
| `CaptureSelfTest.swift` | Headless `--self-test-capture` verification for synthetic 9-channel VPIO and live hardware capture modes. |
| `PushToTalkState.swift` | Modifier-only tap/hold state machine, chord cancellation (keyboard & mouse), and custom shortcut transitions. |
| `PushToTalkKey.swift` | Global `NSEvent` + Carbon `EventHotKey` listener and active keyboard-layout `⌘V` keycode resolver. |

### Speech Recognition & Model Management

| File | Responsibility |
| --- | --- |
| `QwenRuntime.swift` | Model catalog (`SenseVoice-Small`, `Whisper-Large-v3-Turbo`, `Qwen3-ASR 0.6B`, `Qwen3-ASR 1.7B`), pinned sizes & SHA-256 digests, local HTTP server lifecycle, idle memory release, backend-specific multipart payloads (`/inference` & `/v1/audio/transcriptions`), CLI fallback, and tag/prompt-echo stripping. |
| `ModelDownloader.swift` | Streaming resumable downloader (`.downloads/<sha256>.part`, HTTP `206` Range), mirror URL validation (`HF-Mirror`, `HuggingFace`, custom team/intranet URL templates), mandatory size + `SHA-256` verification, atomic POSIX rename, and `TeamDistributionConfig` (`team-config.json`). |

### Post-Processing, Vocabulary & Optional LLM

| File | Responsibility |
| --- | --- |
| `TextCleanup.swift` | Local punctuation/paragraph/list formatting, spoken decimal/version/branch normalization, Pangu CJK-Latin spacing, filler-word cleanup, and pathological repetition rejection. |
| `WorkspaceVocabulary.swift` | Built-in developer lexicon (150+ terms), workspace/package scanner, `.linea-vocabulary.json` & `personal-vocabulary.json` CRUD, and two-layer pinyin/Latin phonetic matching. |
| `DynamicContext.swift` | Active window/caret/Git-branch context extraction (skipping secure password fields) and dynamic top-28 ASR hotword selection with 15-minute LRU boost. |
| `FocusedContextReader.swift` | Single-pass batched Accessibility IPC reader for focused window title, document URL, non-secure surrounding/selected text, and caret anchor rect. |
| `PromptAndPhraseStore.swift` | `QuickPhrase` CRUD & 0 ms exact-utterance expansion (`quick-phrases.json`), `SystemPromptKind`, `SystemPromptOverrides`, and style presets. |
| `LLMPostProcessor.swift` | Opt-in Ollama/LM Studio/OpenAI-compatible polish, typo correction, Voice-to-Edit, Keychain API key storage, speculative local warmup, and anti-hallucination/anti-translation guardrails. |

### Delivery, History, Updates & App Lifecycle

| File | Responsibility |
| --- | --- |
| `PasteboardSupport.swift` | Pasteboard snapshot/restore (with size/promise guards) and transient-type marking. |
| `HistoryStore.swift` | Local history storage, schema migration, retention policies (500 / 7d / 30d / 90d), corrupt-file backup, and 16-week activity aggregation. |
| `AppUpdate.swift` | Opt-in HTTPS update manifest verification (Ed25519 signature + Apple Team ID + SHA-256) and quarantine-preserving DMG download. |
| `SingleInstance.swift` | Advisory file lock preventing duplicate app processes. |
| `main.swift` | `AppDelegate`, menu bar status item, Accessibility paste orchestration, diagnostics export, and `DashboardViewModel` wiring. |

### Native UI (`AppKit` + `SwiftUI`)

| File | Responsibility |
| --- | --- |
| `LineaGlassTheme.swift` | Canonical warm paper/ink Light & Dark palette, vector `LineaLogoMark`, macOS 26 Liquid Glass primitives (`#if compiler(>=6.2)` + `#available(macOS 26.0, *)`), and shared grouped settings/tab controls. |
| `MainDashboardWindow.swift` | `MainWindowController` and `NavigationSplitView` sidebar/toolbar shell with floating glass toast. |
| `CaptureAndInsightsViews.swift` | `VoiceInputPageView` (editorial capture stage + Liquid Glass action capsule + audio/hotkey settings) and `HistoryPageView` (Insights overview + 16-week heatmap + master-detail reader). |
| `EngineAndSettingsViews.swift` | `ModelEnginePageView`, `VocabularyPageView`, `PromptsPageView`, and `SettingsPageView`. |
| `CaptureHUD.swift` / `CaptureVisuals.swift` / `LivePreview.swift` / `HistoryMenuView.swift` | Floating waveform HUD, two-tone live subtitle overlay, and compact menu-bar history dropdown. |

## Build & Testing Architecture

- **No SwiftPM external dependencies**: Compiled directly via `xcrun swiftc` in [Makefile](../Makefile) with `-O -warnings-as-errors -strict-concurrency=complete`.
- **Coverage boundary**: Core business logic files (`COVERAGE_SOURCES`) are compiled into `build/coverage/tests` and gated at **>= 70% line coverage** (`make coverage`).
- **Offline determinism**: Network layers (`ModelDownloader`, `AppUpdate`, `LLMPostProcessor`) use injectable `URLSessionConfiguration` / isolated `URLProtocol` stubs so `make test` and CI never depend on live external internet access.
