# Contributing to Linea Desktop Lite

Thank you for your interest in contributing to **Linea Desktop Lite**!

## Architecture & Principles

Linea Desktop Lite stays intentionally small, native, and auditable:

- **Zero third-party Swift package bloat**: Pure Swift (`AppKit` + `SwiftUI`) compiled directly with `xcrun swiftc` and `Makefile`.
- **Zero bundled model weights**: `.gguf` and `.bin` model weights are downloaded or imported by the user and verified via `SHA-256`. Never commit model binaries or `Resources/team-config.json`.
- **Swift 6 strictness**: All targets compile with `-O -warnings-as-errors -strict-concurrency=complete` targeting `macOS 13.0+`.
- **Native macOS design**: On macOS 26 (Tahoe), Liquid Glass (`NavigationSplitView` floating sidebar, `.toolbar`, `GlassEffectContainer`, `.glassEffect`) is guarded by both `#if compiler(>=6.2)` and `if #available(macOS 26.0, *)`, with clean macOS 13–25 fallbacks.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for a module-by-module map.

## Prerequisites

- macOS 13.0+ (macOS 15+ or macOS 26 recommended for development)
- Xcode Command Line Tools (`xcode-select --install`)
- `cmake` (`brew install cmake`) to build the pinned [CrispASR](https://github.com/CrispStrobe/CrispASR) native runtime

## Getting Started

1. Clone the repository:

   ```bash
   git clone https://github.com/ptspzy/linea-desktop-lite.git
   cd linea-desktop-lite
   ```

2. Build the native ASR runtime for your architecture (one-time setup):

   ```bash
   make runtime-$(uname -m)
   ```

3. Build and launch the app:

   ```bash
   make run
   ```

## Verification Gates

Run the full verification suite before opening a pull request:

```bash
make check
```

`make check` executes:

- `make lint` — validates `Info.plist`, `Entitlements.plist`, and all shell scripts (`bash -n`).
- `make coverage` — runs all unit, capture, downloader, vocabulary, prompt, LLM, and update tests under Swift 6 strict concurrency and enforces **>= 70% line coverage** across core modules.
- `make test-menu` & `make test-hud` — renders Light/Dark AppKit layout & HUD state regressions.
- `make test-capture` — tests real macOS `AVAudioEngine` capture across all 3 capture modes.
- `make build` — builds and strictly signs `build/Linea Lite.app`.
- `make smoke` — runs `"Linea Lite" --self-test-capture`, verifies launch, and checks zero orphan `qwen-asr` processes on `SIGTERM`.
- `make test-capture-e2e` — streams real speech fixtures through `LiveAudioSession` into `qwen-asr` and checks transcript accuracy.

If you modify ASR runtime, vocabulary, or formatting code and have models installed, also run:

```bash
make test-quality
make test-quality-gates
```

## Pull Request Checklist

- [ ] Code compiles cleanly under `-warnings-as-errors -strict-concurrency=complete`.
- [ ] Any macOS 26+ SwiftUI API is wrapped in both `#if compiler(>=6.2)` and `if #available(macOS 26.0, *)` so macOS 15 CI runners pass.
- [ ] Unit tests cover new behavior (offline `URLProtocol` tests for any network code; never require live internet in `make test`).
- [ ] `make check` passes locally with line coverage >= 70%.
- [ ] No personal paths, API keys, audio recordings, or model weights are included.
- [ ] Documentation (`README.md`, `CHANGELOG.md`, `docs/ARCHITECTURE.md`) is updated if user-facing behavior changes.

## Code of Conduct

All participants are expected to follow our [Code of Conduct](CODE_OF_CONDUCT.md).
