#!/usr/bin/env bash
set -euo pipefail
app="$1"
resources="$app/Contents/Resources"
codesign --verify "$app"
[[ -x "$app/Contents/MacOS/Liuli" && -f "$resources/daemon/index.mjs" ]]
[[ -n "$(find "$resources/SwiftMath_SwiftMath.bundle" -name latinmodern-math.otf -print -quit)" ]]
"$app/Contents/MacOS/Liuli" --verify-formula
if [[ -x "$resources/runtime/node" ]]; then
  LIULI_DAEMON_DIR="$resources/daemon" "$resources/runtime/node" --test daemon/scripts/smoke.test.mjs
else
  echo "Missing bundled Node" >&2
  exit 1
fi
