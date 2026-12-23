## Summary

<!-- Briefly describe what changed and why. -->

## Type of Change

- [ ] Bug fix
- [ ] New feature / enhancement
- [ ] UI / UX refinement
- [ ] Documentation / build / CI

## Verification

- [ ] `make lint`
- [ ] `make coverage` (>= 70% line coverage)
- [ ] `make test-menu` and `make test-hud`
- [ ] `make build` (`-warnings-as-errors -strict-concurrency=complete`, zero warnings)
- [ ] `make smoke` / `make test-capture` (where hardware allows)
- [ ] UI screenshots attached (for visual changes, Light & Dark)

## Checklist

- [ ] Any macOS 26+ SwiftUI API is guarded with both `#if compiler(>=6.2)` and `if #available(macOS 26.0, *)`.
- [ ] No model weights (`*.gguf`, `*.bin`), secrets, personal recordings, or `Resources/team-config.json` included.
- [ ] Docs (`README.md`, `CHANGELOG.md`, `docs/ARCHITECTURE.md`) updated if applicable.
