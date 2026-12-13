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
download_release() { return 2; }
build_from_source() { exit 9; }
ensure_pi() { exit 10; }
if main; then exit 11; fi
echo "Installer rollback OK"
