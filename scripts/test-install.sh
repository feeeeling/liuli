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
    signed_args="$*"
    return 0
  }
  install_app "$candidate"
  [[ "$signed_args" == *"--sign Liuli Developer --identifier app.liuli.desktop"* ]]
)
(
  HOME="$root/fake-home"
  CI=""
  mkdir -p "$HOME"
  id_first="$(ensure_signing_identity)"
  [[ "$id_first" == "Liuli Developer" ]]
  /usr/bin/openssl x509 -in "$HOME/.liuli/signing/liuli.crt" -noout -text | grep -q "Code Signing"
  key_hash_before="$(shasum -a 256 "$HOME/.liuli/signing/liuli.key" | awk '{print $1}')"
  chmod 644 "$HOME/.liuli/signing/liuli.key" "$HOME/.liuli/signing/liuli.p12"
  id_second="$(ensure_signing_identity)"
  [[ "$id_second" == "Liuli Developer" ]]
  key_hash_after="$(shasum -a 256 "$HOME/.liuli/signing/liuli.key" | awk '{print $1}')"
  [[ "$key_hash_before" == "$key_hash_after" ]]
  [[ "$(stat -f '%Lp' "$HOME/.liuli/signing/liuli.key")" == "600" ]]
  [[ "$(stat -f '%Lp' "$HOME/.liuli/signing/liuli.p12")" == "600" ]]
  security delete-keychain "$HOME/.liuli/signing/liuli-signing.keychain-db" >/dev/null 2>&1 || true
)
download_release() { return 2; }
build_from_source() { exit 9; }
ensure_pi() { exit 10; }
if main; then exit 11; fi
echo "Installer rollback OK"
