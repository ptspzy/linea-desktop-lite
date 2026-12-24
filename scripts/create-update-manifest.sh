#!/usr/bin/env bash
set -euo pipefail

# Writes JSON to stdout only. Uploading the DMG and manifest is a separate, manual step.
exec /usr/bin/python3 - "$@" <<'PY'
import base64
import hashlib
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import urllib.parse


def fail(message):
    raise SystemExit(message)


def canonical_signing_payload(manifest):
    return "\n".join([
        "linea-update-v1",
        str(manifest["schemaVersion"]),
        manifest["version"],
        manifest["minimumSystemVersion"],
        manifest["downloadURL"],
        manifest["sha256"].lower(),
        str(manifest["byteCount"]),
    ]).encode("utf-8")


def sign_ed25519(payload, key_path=None, key_base64=None):
    # Supports either a PKCS8/PEM Ed25519 private key file (via openssl pkeyutl)
    # or a raw 32-byte base64 seed wrapped into PKCS8 DER automatically.
    temp_files = []
    try:
        payload_fd, payload_path = tempfile.mkstemp(prefix="linea-manifest-payload-")
        temp_files.append(payload_path)
        with os.fdopen(payload_fd, "wb") as handle:
            handle.write(payload)

        if key_path:
            effective_key_path = key_path
            key_form = []
        else:
            raw_seed = base64.b64decode(key_base64.strip())
            if len(raw_seed) != 32:
                fail("LINEA_UPDATE_SIGNING_KEY_BASE64 must decode to a 32-byte Ed25519 private seed.")
            # RFC 8410 PKCS#8 DER prefix for a 32-byte Ed25519 private key seed.
            pkcs8_der = bytes.fromhex("302e020100300506032b657004220420") + raw_seed
            key_fd, effective_key_path = tempfile.mkstemp(prefix="linea-ed25519-key-")
            temp_files.append(effective_key_path)
            os.chmod(effective_key_path, 0o600)
            with os.fdopen(key_fd, "wb") as handle:
                handle.write(pkcs8_der)
            key_form = ["-keyform", "DER"]

        sig_fd, sig_path = tempfile.mkstemp(prefix="linea-manifest-sig-")
        os.close(sig_fd)
        temp_files.append(sig_path)

        proc = subprocess.run(
            ["openssl", "pkeyutl", "-sign", "-inkey", effective_key_path, *key_form,
             "-rawin", "-in", payload_path, "-out", sig_path],
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            fail(f"Ed25519 manifest signing failed: {proc.stderr.strip() or proc.stdout.strip()}")
        sig_bytes = pathlib.Path(sig_path).read_bytes()
        if len(sig_bytes) != 64:
            fail(f"Unexpected Ed25519 signature length: {len(sig_bytes)}")
        return base64.b64encode(sig_bytes).decode("ascii")
    finally:
        for temp in temp_files:
            try:
                os.unlink(temp)
            except OSError:
                pass


if len(sys.argv) not in (4, 5):
    fail("usage: create-update-manifest.sh DMG VERSION HTTPS_DOWNLOAD_URL [MINIMUM_MACOS_VERSION]")

path = pathlib.Path(sys.argv[1])
version = sys.argv[2]
download_url = sys.argv[3]
minimum = sys.argv[4] if len(sys.argv) == 5 else "13.0"
numeric_version = r"(?:0|[1-9][0-9]{0,8})(?:\.(?:0|[1-9][0-9]{0,8})){0,2}"
if not all(re.fullmatch(numeric_version, value) for value in (version, minimum)):
    fail("Versions require one to three numeric components, without leading zeros.")

try:
    url = urllib.parse.urlsplit(download_url)
    host = (url.hostname or "").lower()
    labels = host.split(".")
    decoded_path = urllib.parse.unquote(url.path, errors="strict")
    valid_url = (
        len(download_url.encode("utf-8")) <= 8192
        and all(33 <= ord(c) <= 126 and c != "\\" for c in download_url)
        and url.scheme == "https" and (url.port is None or 1 <= url.port <= 65535)
        and url.username is None and url.password is None and "#" not in download_url
        and len(host) <= 253
        and all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label) for label in labels)
        and re.fullmatch(r"[a-z]+", labels[-1])
        and labels[-1] not in ("localhost", "local", "invalid")
        and not any(c in decoded_path for c in ("\\", "%"))
        and all(ord(c) >= 32 and ord(c) != 127 for c in decoded_path)
        and not any(part in (".", "..") for part in decoded_path.split("/"))
        and not decoded_path.endswith("/")
        and pathlib.PurePosixPath(decoded_path).suffix.lower() == ".dmg"
    )
except (ValueError, UnicodeError):
    valid_url = False
if not valid_url:
    fail("Download URL must be HTTPS on a DNS host, with a .dmg path and no credentials, fragment, or unsafe path.")
if path.suffix.lower() != ".dmg" or not path.is_file():
    fail("Input must be a regular .dmg file.")

digest = hashlib.sha256()
count = 0
with path.open("rb") as source:
    size = source.seek(0, 2)
    if not 512 <= size <= 1024 * 1024 * 1024:
        fail("DMG must be between 512 bytes and 1 GiB.")
    source.seek(-512, 2)
    if source.read(4) != b"koly":
        fail("Input must be a UDIF DMG with a koly trailer.")
    source.seek(0)
    for chunk in iter(lambda: source.read(1024 * 1024), b""):
        count += len(chunk)
        if count > 1024 * 1024 * 1024:
            fail("DMG exceeds 1 GiB.")
        digest.update(chunk)
    if count != size:
        fail("DMG size changed during hashing; retry with a stable release artifact.")

manifest = {
    "schemaVersion": 1,
    "version": version,
    "minimumSystemVersion": minimum,
    "downloadURL": download_url,
    "sha256": digest.hexdigest(),
    "byteCount": count,
}

release_notes = os.environ.get("LINEA_UPDATE_RELEASE_NOTES", "").strip()
if release_notes:
    manifest["releaseNotes"] = release_notes

signing_key_file = os.environ.get("LINEA_UPDATE_SIGNING_KEY_FILE", "").strip()
signing_key_b64 = os.environ.get("LINEA_UPDATE_SIGNING_KEY_BASE64", "").strip()
if signing_key_file or signing_key_b64:
    manifest["signature"] = sign_ed25519(
        canonical_signing_payload(manifest),
        key_path=signing_key_file or None,
        key_base64=signing_key_b64 or None,
    )

print(json.dumps(manifest, indent=2))
PY
