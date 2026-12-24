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
import sys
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


# Pure-Python RFC 8032 Ed25519 signing (stdlib only — zero OpenSSL / LibreSSL dependency).
_ED25519_P = (1 << 255) - 19
_ED25519_L = (1 << 252) + 27742317777372353535851937790883648493
_ED25519_D = (-121665 * pow(121666, _ED25519_P - 2, _ED25519_P)) % _ED25519_P
_ED25519_2D = (2 * _ED25519_D) % _ED25519_P
_ED25519_I = pow(2, (_ED25519_P - 1) // 4, _ED25519_P)


def _ed25519_recover_x(y):
    y2 = (y * y) % _ED25519_P
    u = (y2 - 1) % _ED25519_P
    v = (_ED25519_D * y2 + 1) % _ED25519_P
    x2 = (u * pow(v, _ED25519_P - 2, _ED25519_P)) % _ED25519_P
    x = pow(x2, (_ED25519_P + 3) // 8, _ED25519_P)
    if (x * x - x2) % _ED25519_P != 0:
        x = (x * _ED25519_I) % _ED25519_P
    if x % 2 != 0:
        x = _ED25519_P - x
    return x


_ED25519_BY = (4 * pow(5, _ED25519_P - 2, _ED25519_P)) % _ED25519_P
_ED25519_BX = _ed25519_recover_x(_ED25519_BY)
_ED25519_B = (_ED25519_BX, _ED25519_BY, 1, (_ED25519_BX * _ED25519_BY) % _ED25519_P)
_ED25519_NEUTRAL = (0, 1, 1, 0)


def _ed25519_point_add(p1, p2):
    x1, y1, z1, t1 = p1
    x2, y2, z2, t2 = p2
    a = ((y1 - x1) * (y2 - x2)) % _ED25519_P
    b = ((y1 + x1) * (y2 + x2)) % _ED25519_P
    c = (t1 * _ED25519_2D * t2) % _ED25519_P
    d = (z1 * 2 * z2) % _ED25519_P
    e = b - a
    f = d - c
    g = d + c
    h = b + a
    return (
        (e * f) % _ED25519_P,
        (g * h) % _ED25519_P,
        (f * g) % _ED25519_P,
        (e * h) % _ED25519_P,
    )


def _ed25519_scalar_mul(scalar, point):
    acc = _ED25519_NEUTRAL
    base = point
    while scalar > 0:
        if scalar & 1:
            acc = _ed25519_point_add(acc, base)
        base = _ed25519_point_add(base, base)
        scalar >>= 1
    return acc


def _ed25519_point_encode(point):
    x, y, z, _ = point
    z_inv = pow(z, _ED25519_P - 2, _ED25519_P)
    x = (x * z_inv) % _ED25519_P
    y = (y * z_inv) % _ED25519_P
    return (y | ((x & 1) << 255)).to_bytes(32, "little")


def load_ed25519_seed(key_path=None, key_base64=None):
    if key_path:
        try:
            raw = pathlib.Path(key_path).read_bytes()
        except OSError as exc:
            fail(f"Failed to read Ed25519 signing key file: {exc}")
        if b"-----BEGIN " in raw:
            if b"-----BEGIN ENCRYPTED PRIVATE KEY-----" in raw:
                fail("Encrypted Ed25519 private keys are not supported; provide an unencrypted PKCS#8 PEM/DER key.")
            match = re.search(
                rb"-----BEGIN PRIVATE KEY-----\s*([A-Za-z0-9+/=\s]+?)\s*-----END PRIVATE KEY-----",
                raw,
            )
            if not match:
                fail("LINEA_UPDATE_SIGNING_KEY_FILE must contain a PKCS#8 PRIVATE KEY PEM block or PKCS#8 DER.")
            try:
                der = base64.b64decode(re.sub(rb"\s+", b"", match.group(1)), validate=True)
            except (ValueError, TypeError):
                fail("LINEA_UPDATE_SIGNING_KEY_FILE contains invalid base64 PEM data.")
        else:
            der = raw

        # RFC 8410 PKCS#8 v1 Ed25519 DER (48 bytes):
        # 30 2e 02 01 00 30 05 06 03 2b 65 70 04 22 04 20 <32-byte seed>
        oid_and_octet = bytes.fromhex("300506032b657004220420")
        if len(der) == 48 and der.startswith(bytes.fromhex("302e020100") + oid_and_octet):
            return der[-32:]
        # Also support RFC 8410 PKCS#8 v2 (OneAsymmetricKey with optional trailing publicKey).
        marker = der.find(oid_and_octet)
        if der.startswith(b"\x30") and marker != -1:
            seed_start = marker + len(oid_and_octet)
            seed_end = seed_start + 32
            if seed_end <= len(der):
                return der[seed_start:seed_end]
        fail("LINEA_UPDATE_SIGNING_KEY_FILE must be an unencrypted PKCS#8 Ed25519 PEM or DER key.")

    try:
        cleaned = re.sub(r"\s+", "", key_base64 or "")
        raw_seed = base64.b64decode(cleaned, validate=True)
    except (ValueError, TypeError):
        fail("LINEA_UPDATE_SIGNING_KEY_BASE64 is not valid base64.")
    if len(raw_seed) != 32:
        fail("LINEA_UPDATE_SIGNING_KEY_BASE64 must decode to a 32-byte Ed25519 private seed.")
    return raw_seed


def sign_ed25519(payload, key_path=None, key_base64=None):
    seed = load_ed25519_seed(key_path=key_path, key_base64=key_base64)
    digest = hashlib.sha512(seed).digest()
    scalar_bytes = bytearray(digest[:32])
    scalar_bytes[0] &= 248
    scalar_bytes[31] &= 127
    scalar_bytes[31] |= 64
    scalar = int.from_bytes(scalar_bytes, "little")
    prefix = digest[32:]

    public_key = _ed25519_point_encode(_ed25519_scalar_mul(scalar, _ED25519_B))
    nonce = int.from_bytes(hashlib.sha512(prefix + payload).digest(), "little") % _ED25519_L
    r_encoded = _ed25519_point_encode(_ed25519_scalar_mul(nonce, _ED25519_B))
    challenge = int.from_bytes(
        hashlib.sha512(r_encoded + public_key + payload).digest(), "little"
    ) % _ED25519_L
    s_value = (nonce + challenge * scalar) % _ED25519_L
    sig_bytes = r_encoded + s_value.to_bytes(32, "little")
    if len(sig_bytes) != 64:
        fail(f"Unexpected Ed25519 signature length: {len(sig_bytes)}")
    return base64.b64encode(sig_bytes).decode("ascii")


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
