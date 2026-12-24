#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/../install.sh"
root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT
DEST="$root/Applications"
candidate="$root/new.app"
mkdir -p "$DEST/Liuli.app" "$candidate/Contents/MacOS" "$candidate/Contents/Resources/daemon" "$candidate/Contents/Resources/SwiftMath_SwiftMath.bundle"
fonts="$candidate/Contents/Resources/SwiftMath_SwiftMath.bundle/Contents/Resources/mathFonts.bundle"
mkdir -p "$fonts"
echo font > "$fonts/latinmodern-math.otf"
touch "$DEST/Liuli.app/original" "$candidate/Contents/MacOS/Liuli"
chmod +x "$candidate/Contents/MacOS/Liuli"
echo info > "$candidate/Contents/Info.plist"
echo code > "$candidate/Contents/Resources/daemon/index.mjs"
osascript() { :; }
codesign() { return 1; }
xattr() { :; }
ditto() { [[ "$scenario" != "copy" ]] && command ditto "$@"; }
mv() {
  if [[ "$scenario" == "swap" && "$1" == */.liuli-upgrade.*/Liuli.app ]]; then return 1; fi
  command mv "$@"
}
for scenario in copy swap invalid; do
  input="$candidate"
  if [[ "$scenario" == invalid ]]; then input="$root/empty"; mkdir "$input"; fi
  if install_app "$input"; then echo "unexpected success: $scenario"; exit 1; fi
  [[ -f "$DEST/Liuli.app/original" ]]
done
scenario=success
(
  python3() { echo https://example.invalid/release.zip; }
  curl() { echo broken > "$4"; }
  if download_release; then exit 12; else [[ $? == 2 ]]; fi
  [[ -f "$DEST/Liuli.app/original" ]]
)
(
  DEST="$DEST/Liuli.app/original"
  if install_app "$candidate"; then exit 13; fi
)
mv "$fonts/latinmodern-math.otf" "$root/backup-font"
if install_app "$candidate"; then exit 14; fi
[[ -f "$DEST/Liuli.app/original" ]]
mv "$root/backup-font" "$fonts/latinmodern-math.otf"
install_app "$candidate"
[[ -x "$DEST/Liuli.app/Contents/MacOS/Liuli" && ! -f "$DEST/Liuli.app/original" ]]
(
  sample="$root/sample.zip"
  sums="$root/SHA256SUMS.txt"
  echo "verified-archive" > "$sample"
  good_hash="$(shasum -a 256 "$sample" | awk '{print $1}')"
  printf "%s  release-assets/Liuli-macos-arm64.zip\n" "$good_hash" > "$sums"
  verify_sha256_manifest "$sample" "Liuli-macos-arm64.zip" "$sums"
  echo "tampered" > "$sample"
  if verify_sha256_manifest "$sample" "Liuli-macos-arm64.zip" "$sums"; then exit 15; fi
)
(
  signed_args=""
  ensure_signing_identity() { echo "Liuli Developer"; }
  codesign() {
    if [[ "$1" == "-dv" ]]; then
      echo "Authority=Liuli Developer"
      return 0
    fi
    if [[ "$1" == "--force" ]]; then
      signed_args="$*"
    fi
    return 0
  }
  install_app "$candidate"
  [[ "$signed_args" == *"--sign Liuli Developer --identifier app.liuli.desktop"* ]]
)
(
  restore_cmd=(security list-keychains -d user -s)
  while IFS= read -r kc_line; do
    kc_entry="$(sed -E 's/^[[:space:]]*"(.*)"[[:space:]]*$/\1/' <<<"$kc_line")"
    [[ -n "$kc_entry" ]] && restore_cmd+=("$kc_entry")
  done < <(security list-keychains -d user 2>/dev/null || true)
  LIULI_SIGNING_DIR="$root/fake-signing"
  export LIULI_SIGNING_DIR
  cleanup_test_keychain() {
    security delete-keychain "$LIULI_SIGNING_DIR/liuli-signing.keychain-db" >/dev/null 2>&1 || true
    if [[ ${#restore_cmd[@]} -gt 5 ]]; then
      "${restore_cmd[@]}" >/dev/null 2>&1 || true
    fi
  }
  trap cleanup_test_keychain EXIT

  CI=""
  export CI
  id_first="$(ensure_signing_identity)"
  [[ "$id_first" == "Liuli Developer" ]]
  /usr/bin/openssl x509 -in "$LIULI_SIGNING_DIR/liuli.crt" -noout -text | grep -q "Code Signing"
  key_hash_before="$(shasum -a 256 "$LIULI_SIGNING_DIR/liuli.key" | awk '{print $1}')"
  chmod 644 "$LIULI_SIGNING_DIR/liuli.key" "$LIULI_SIGNING_DIR/liuli.p12"
  id_second="$(ensure_signing_identity)"
  [[ "$id_second" == "Liuli Developer" ]]
  key_hash_after="$(shasum -a 256 "$LIULI_SIGNING_DIR/liuli.key" | awk '{print $1}')"
  [[ "$key_hash_before" == "$key_hash_after" ]]
  [[ "$(stat -f '%Lp' "$LIULI_SIGNING_DIR/liuli.key")" == "600" ]]
  [[ "$(stat -f '%Lp' "$LIULI_SIGNING_DIR/liuli.p12")" == "600" ]]

  # Regression: locked keychain + mismatched keychain.pw must self-heal silently without SecurityAgent modal
  security lock-keychain "$LIULI_SIGNING_DIR/liuli-signing.keychain-db"
  id_locked="$(ensure_signing_identity)"
  [[ "$id_locked" == "Liuli Developer" ]]
  echo "rotated-secret-keychain-pw-987654" > "$LIULI_SIGNING_DIR/keychain.pw"
  security lock-keychain "$LIULI_SIGNING_DIR/liuli-signing.keychain-db"
  id_healed="$(ensure_signing_identity)"
  [[ "$id_healed" == "Liuli Developer" ]]
  [[ "$(shasum -a 256 "$LIULI_SIGNING_DIR/liuli.key" | awk '{print $1}')" == "$key_hash_before" ]]
  unset -f codesign
  real_app="$root/real-src.app"
  real_dest="$root/RealApplications"
  mkdir -p "$real_app/Contents/MacOS" "$real_app/Contents/Resources/daemon" \
    "$real_app/Contents/Resources/SwiftMath_SwiftMath.bundle/Contents/Resources/mathFonts.bundle"
  printf 'int main(void) { return 0; }\n' | /usr/bin/clang -x c - -o "$real_app/Contents/MacOS/Liuli"
  chmod 755 "$real_app/Contents/MacOS/Liuli"
  cat > "$real_app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>Liuli</string>
  <key>CFBundleIdentifier</key><string>app.liuli.desktop</string>
  <key>CFBundleName</key><string>Liuli</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.5.1</string>
  <key>CFBundleVersion</key><string>15</string>
</dict>
</plist>
PLIST
  echo "export default 1;" > "$real_app/Contents/Resources/daemon/index.mjs"
  echo "font" > "$real_app/Contents/Resources/SwiftMath_SwiftMath.bundle/Contents/Resources/mathFonts.bundle/latinmodern-math.otf"
  /usr/bin/codesign --force --sign - --identifier app.liuli.desktop --timestamp=none "$real_app"
  tccutil() { :; }
  DEST="$real_dest" install_app "$real_app"
  /usr/bin/codesign --verify --verbose=4 --deep --strict "$real_dest/Liuli.app"
  req_out="$(/usr/bin/codesign -d -r- "$real_dest/Liuli.app" 2>&1)"
  echo "$req_out"
  grep -q 'certificate leaf = H"' <<<"$req_out"
)
download_release() { return 2; }
build_from_source() { exit 9; }
ensure_pi() { exit 10; }
if main; then exit 11; fi
echo "Installer rollback OK"
