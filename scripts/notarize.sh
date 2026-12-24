#!/usr/bin/env bash
set -euo pipefail

TARGET="${1:?usage: notarize.sh PATH_TO_APP_OR_DMG}"
NOTARY_PROFILE="${NOTARY_PROFILE:?NOTARY_PROFILE is required}"

# Normalize trailing slash so "build/Linea Lite.app/" behaves identically to "build/Linea Lite.app".
TARGET="${TARGET%/}"

if [[ -d "$TARGET" && "$TARGET" == *.app ]]; then
  codesign --verify --deep --strict "$TARGET"
  WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/linea-notarize.XXXXXX")"
  trap 'rm -rf "$WORK_DIR"' EXIT
  ZIP_PATH="$WORK_DIR/$(basename "$TARGET").zip"
  ditto -c -k --keepParent "$TARGET" "$ZIP_PATH"
  xcrun notarytool submit "$ZIP_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$TARGET"
  xcrun stapler validate "$TARGET"
  spctl --assess --type execute --verbose=2 "$TARGET"
elif [[ -f "$TARGET" && "$TARGET" == *.dmg ]]; then
  xcrun notarytool submit "$TARGET" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$TARGET"
  xcrun stapler validate "$TARGET"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$TARGET"
else
  echo "notarize.sh expects an existing .app bundle or .dmg file: $TARGET" >&2
  exit 2
fi
