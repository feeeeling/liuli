#!/usr/bin/env bash
set -euo pipefail
app="$1"
resources="$app/Contents/Resources"
codesign --verify --verbose=4 --deep --strict "$app"
[[ -x "$app/Contents/MacOS/Liuli" && -f "$resources/daemon/index.mjs" ]]
[[ -n "$(find "$resources/SwiftMath_SwiftMath.bundle" -name latinmodern-math.otf -print -quit)" ]]
binary="$app/Contents/MacOS/Liuli"
if LC_ALL=C grep -aq 'could not load resource bundle: from' "$binary"; then
  echo "Unexpected command-line SwiftMath accessor in packaged client" >&2
  exit 1
fi
xcrun vtool -show-build "$binary"
imports="$(nm -m -u "$binary")"
if grep -E 'external _OBJC_CLASS_.*(SCScreenshotConfiguration|SCScreenshotOutput|NSGlassEffectView) ' <<<"$imports" | grep -v 'weak external'; then
  echo 'Unexpected required macOS 26 class on macOS 15' >&2
  exit 1
fi
"$binary" --verify-formula
"$binary" --verify-ui
if [[ -x "$resources/runtime/node" ]]; then
  LIULI_DAEMON_DIR="$resources/daemon" "$resources/runtime/node" --test daemon/scripts/smoke.test.mjs
else
  echo "Missing bundled Node" >&2
  exit 1
fi
