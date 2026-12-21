#!/usr/bin/env bash
set -euo pipefail
NAME="Liuli Developer"

# Headless CI runners do not persist TCC grants; use ad-hoc signing there.
if [[ "${CI:-}" == "true" ]]; then
  echo "-"
  exit 0
fi

# If the user already has a valid "Liuli Developer" identity in default keychains, use it directly.
if security find-identity -v -p codesigning 2>/dev/null | grep -F "$NAME" >/dev/null; then
  echo "$NAME"
  exit 0
fi

DIR="${LIULI_SIGNING_DIR:-${HOME}/.liuli/signing}"
mkdir -p "$DIR"
chmod 700 "$DIR" 2>/dev/null || true
KEY="$DIR/liuli.key"
CRT="$DIR/liuli.crt"
P12="$DIR/liuli.p12"
CNF="$DIR/codesign.cnf"
PW_FILE="$DIR/keychain.pw"
KC="$DIR/liuli-signing.keychain-db"
OPENSSL_BIN="${OPENSSL_BIN:-/usr/bin/openssl}"

if [[ ! -s "$PW_FILE" ]]; then
  "$OPENSSL_BIN" rand -hex 24 > "$PW_FILE"
fi
chmod 600 "$PW_FILE" 2>/dev/null || true
KC_PASS="$(tr -d '\r\n' < "$PW_FILE")"

if [[ ! -s "$KEY" ]]; then
  "$OPENSSL_BIN" genrsa -out "$KEY" 2048 >/dev/null 2>&1
fi
chmod 600 "$KEY" 2>/dev/null || true

# Ensure the certificate includes X509v3 codeSigning extensions so macOS Security.framework recognizes it.
NEED_CERT=0
if [[ ! -s "$CRT" || ! -s "$P12" ]]; then
  NEED_CERT=1
elif ! "$OPENSSL_BIN" x509 -in "$CRT" -noout -text 2>/dev/null | grep "Code Signing" >/dev/null; then
  NEED_CERT=1
  rm -f "$KC" 2>/dev/null || true
fi

if [[ "$NEED_CERT" == "1" ]]; then
  cat > "$CNF" <<'EOF'
[req]
distinguished_name = dn
x509_extensions = v3_codesign
prompt = no
[dn]
CN = Liuli Developer
O = Liuli
[v3_codesign]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
  "$OPENSSL_BIN" req -new -x509 -key "$KEY" -sha256 -days 3650 -out "$CRT" -config "$CNF" >/dev/null 2>&1
  # LibreSSL PKCS#12 is importable by macOS Security.framework; Homebrew OpenSSL 3 is not.
  "$OPENSSL_BIN" pkcs12 -export -out "$P12" -inkey "$KEY" -in "$CRT" \
    -passout pass:liuli -name "$NAME" >/dev/null 2>&1
  rm -f "$CNF" 2>/dev/null || true
fi
chmod 600 "$KEY" "$P12" 2>/dev/null || true

# Maintain a self-contained local signing keychain so codesign never blocks on interactive modal trust prompts.
if [[ ! -s "$KC" ]]; then
  security create-keychain -p "$KC_PASS" "$KC" >/dev/null 2>&1 || { echo "-"; exit 0; }
fi
security set-keychain-settings "$KC" >/dev/null 2>&1 || true
security unlock-keychain -p "$KC_PASS" "$KC" >/dev/null 2>&1 || { echo "-"; exit 0; }

# macOS 15 codesign --keychain requires the keychain to be present in the user search list.
mkdir -p "${HOME}/Library/Preferences" 2>/dev/null || true
REAL_KC="$(cd "$(dirname "$KC")" && pwd -P)/$(basename "$KC")"
KC_CMD=(security list-keychains -d user -s)
KC_FOUND=0
while IFS= read -r kc_line; do
  kc_entry="$(sed -E 's/^[[:space:]]*"(.*)"[[:space:]]*$/\1/' <<<"$kc_line")"
  [[ -n "$kc_entry" ]] || continue
  KC_CMD+=("$kc_entry")
  if [[ "$kc_entry" == "$KC" || "$kc_entry" == "$REAL_KC" ]]; then
    KC_FOUND=1
  fi
done < <(security list-keychains -d user 2>/dev/null || true)
if [[ "$KC_FOUND" == "0" ]]; then
  KC_CMD+=("$REAL_KC")
  "${KC_CMD[@]}" >/dev/null 2>&1 || true
fi

if ! security find-identity -p codesigning "$KC" 2>/dev/null | grep -F "$NAME" >/dev/null; then
  security import "$P12" -k "$KC" -P liuli -T /usr/bin/codesign >/dev/null 2>&1 || true
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KC_PASS" "$KC" >/dev/null 2>&1 || true
fi

if security find-identity -p codesigning "$KC" 2>/dev/null | grep -F "$NAME" >/dev/null; then
  echo "$NAME"
else
  echo "-"
fi
