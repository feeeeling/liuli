#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MARKER="$ROOT/app/.build/packaging/release-binary"
BIN=""
if [[ -f "$MARKER" ]]; then
  BIN="$(cat "$MARKER")"
fi
if [[ -z "$BIN" || ! -x "$BIN" ]] || [[ -n "$(find "$ROOT/app/Sources" "$ROOT/app/ClipboardCore" "$ROOT/app/ClipboardMac" "$ROOT/app/Package.swift" -newer "$BIN" -print -quit 2>/dev/null)" ]]; then
  "$ROOT/scripts/build-swift.sh" release
  BIN="$(cat "$MARKER")"
fi
if [[ ! -x "$BIN" ]]; then
  echo "Liuli binary not found. Run: make app" >&2
  exit 1
fi

APP="${LIULI_BUNDLE_PATH:-$ROOT/dist/Liuli.app}"
if [[ -L "$APP/Contents/Resources/daemon" ]]; then
  rm -f "$APP/Contents/Resources/daemon"
fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/daemon"
cp "$BIN" "$APP/Contents/MacOS/Liuli"
cp "$ROOT/app/Resources/Info.plist" "$APP/Contents/Info.plist"
echo -n 'APPL????' >"$APP/Contents/PkgInfo"
"$ROOT/scripts/embed-icons.sh" "$APP"
"$ROOT/scripts/embed-math.sh" "$APP" "$BIN"

if [[ ! -d "$ROOT/daemon/node_modules" ]]; then
  (cd "$ROOT/daemon" && npm install)
fi
(cd "$ROOT/daemon" && npm run build)
cp "$ROOT/daemon/dist/index.mjs" "$APP/Contents/Resources/daemon/index.mjs"
cp "$ROOT/daemon/package.json" "$APP/Contents/Resources/daemon/package.json"
rsync -a --delete \
  --exclude typescript \
  --exclude tsx \
  --exclude esbuild \
  --exclude '@esbuild' \
  --exclude '@types' \
  "$ROOT/daemon/node_modules" "$APP/Contents/Resources/daemon/"
"$ROOT/scripts/prune-daemon-modules.sh" "$APP/Contents/Resources/daemon/node_modules"

if [[ -x "$ROOT/runtime/node" ]]; then
  mkdir -p "$APP/Contents/Resources/runtime"
  cp "$ROOT/runtime/node" "$APP/Contents/Resources/runtime/node"
  chmod u+w "$APP/Contents/Resources/runtime/node"
  if strip -x "$APP/Contents/Resources/runtime/node" 2>/dev/null; then
    codesign --force --sign - --timestamp=none "$APP/Contents/Resources/runtime/node"
  fi
fi

"$ROOT/scripts/sign-app.sh" "$APP" app.liuli.desktop
echo "Built $APP"
