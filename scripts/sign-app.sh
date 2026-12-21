#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$1"
BUNDLE_ID="${2:-app.liuli.desktop}"
MODE="${3:-release}"

IDENTITY="$("$ROOT/scripts/ensure-signing-identity.sh")"
SIGN_KC="${HOME}/.liuli/signing/liuli-signing.keychain-db"
SIGN_CRT="${HOME}/.liuli/signing/liuli.crt"
OPENSSL_BIN="${OPENSSL_BIN:-/usr/bin/openssl}"

sign_adhoc() {
  codesign --force --sign - --identifier "$BUNDLE_ID" --timestamp=none "$APP"
}

if [[ "$IDENTITY" == "-" ]]; then
  sign_adhoc
  exit 0
fi

USE_KC=0
CERT_SHA1="$(security find-identity -v -p codesigning 2>/dev/null | awk -v name="\"$IDENTITY\"" '$0 ~ name && length($2) == 40 { print tolower($2); exit }')"
if [[ -z "$CERT_SHA1" && -s "$SIGN_KC" ]]; then
  USE_KC=1
  CERT_SHA1="$(security find-identity -p codesigning "$SIGN_KC" 2>/dev/null | awk -v name="\"$IDENTITY\"" '$0 ~ name && length($2) == 40 { print tolower($2); exit }')"
  if [[ -z "$CERT_SHA1" && -s "$SIGN_CRT" ]]; then
    CERT_SHA1="$("$OPENSSL_BIN" x509 -in "$SIGN_CRT" -noout -fingerprint -sha1 2>/dev/null | sed 's/.*=//; s/://g' | tr 'A-F' 'a-f')"
  fi
fi

if [[ ${#CERT_SHA1} -ne 40 ]]; then
  sign_adhoc
  exit 0
fi

REQ="=designated => identifier \"${BUNDLE_ID}\" and certificate leaf = H\"${CERT_SHA1}\""
KC_ARGS=()
if [[ "$USE_KC" == "1" ]]; then
  KC_ARGS=(--keychain "$SIGN_KC")
fi

VERIFY_ARGS=(--verify --verbose=4 --deep --strict)
if [[ "$MODE" == "--dev" ]]; then
  VERIFY_ARGS=(--verify --verbose=4)
fi

if ! codesign --force "${KC_ARGS[@]}" --sign "$IDENTITY" --identifier "$BUNDLE_ID" --requirements "$REQ" --timestamp=none "$APP" >/dev/null 2>&1 ||
   ! codesign "${VERIFY_ARGS[@]}" "$APP" >/dev/null 2>&1; then
  sign_adhoc
fi
