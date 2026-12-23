# Security Policy

## Privacy & Trust Model

Linea Desktop Lite is designed as a **local-first** macOS dictation application:

- **Offline Speech Recognition**: All audio capture and ASR inference (`SenseVoice-Small`, `Whisper-Large-v3-Turbo`, `Qwen3-ASR 0.6B/1.7B`) run 100% locally via the bundled `CrispASR` native binary. Audio is never uploaded to any third-party service.
- **No Telemetry or Accounts**: The app contains no analytics SDKs, crash-reporting uploads, license servers, or accounts.
- **Temporary Audio Isolation**: Failed recordings retained for retry are stored in owner-only (`0600`) private temporary files and deleted automatically after 10 minutes, on retry success, or on exit.
- **Secure Input & Password Protection**: Active window/caret context collection and automatic paste strictly skip secure password fields (`AXSecureTextField` / Secure Event Input).
- **Clipboard Hygiene**: When direct Accessibility insertion is unavailable and transient `Cmd+V` fallback is used, pasteboard items are marked transient (`org.nspasteboard.TransientType`) so clipboard managers skip them, and prior clipboard contents are restored without clobbering newer user copies.
- **Model Integrity Verification**: Every downloaded or locally imported model weight is verified against an exact pinned byte count and `SHA-256` digest before being atomically moved into `~/Library/Application Support/Linea Lite/models/`. Tampered or truncated downloads are rejected and deleted immediately.
- **Network Scope & ATS**:
  - Public network downloads (`HF-Mirror`, `HuggingFace`, manual update feeds, remote LLM APIs) strictly require `https://` without embedded credentials, fragments, or path traversal.
  - `Info.plist` enables `NSAllowsLocalNetworking` strictly so self-hosted RFC1918 / `.local` / `.internal` team model mirrors and local LLM servers (`Ollama`, `LM Studio`) can operate over intranet HTTP without weakening global ATS for public hosts.
  - Optional LLM API keys are stored exclusively in the macOS Keychain (`Security.framework`), never in `UserDefaults`, logs, or diagnostics reports.
- **Manual Updates**: Update checks are opt-in and manual. `AppUpdate` validates HTTPS manifests, enforces size limits, verifies `SHA-256` and UDIF DMG trailers, and never auto-mounts, auto-installs, or strips Gatekeeper quarantine flags.
- **Local Storage Note**: `history.json`, `personal-vocabulary.json`, and `quick-phrases.json` are stored in `~/Library/Application Support/Linea Lite/` as owner-readable local plaintext (not an encrypted vault). Diagnostics reports never include transcript text, API keys, or audio data.

## Supported Versions

Security fixes are applied to the latest minor release on `main`:

| Version | Supported |
| ------- | --------- |
| `0.3.x` | Yes       |
| `< 0.3` | No        |

## Reporting a Vulnerability

Please **do not** open public GitHub issues for security vulnerabilities.

Instead, report vulnerabilities privately through GitHub Security Advisories:

- <https://github.com/ptspzy/linea-desktop-lite/security/advisories/new>

Please include:

1. Affected version, macOS version, and CPU architecture (`arm64` / `x86_64`).
2. Step-by-step reproduction instructions or a minimal proof of concept.
3. Impact assessment (e.g., privilege boundary, clipboard leak, model verification bypass, URL validation bypass).

We aim to acknowledge reports within 72 hours and coordinate a fix and disclosure timeline with you.
