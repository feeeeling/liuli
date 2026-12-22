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
NODE_BIN="$(command -v node || true)"
if [[ -z "$NODE_BIN" && -x "$ROOT/runtime/node" ]]; then
  NODE_BIN="$ROOT/runtime/node"
fi
ARCH_RAW="$(uname -m)"
NODE_ARCH="arm64"
if [[ "$ARCH_RAW" == "x86_64" ]]; then
  NODE_ARCH="x64"
fi
"$NODE_BIN" "$ROOT/scripts/stage-daemon-runtime.mjs" \
  --dest "$APP/Contents/Resources/daemon" \
  --platform darwin \
  --arch "$NODE_ARCH" \
  --entry index.mjs

if [[ -x "$ROOT/runtime/node" ]]; then
  mkdir -p "$APP/Contents/Resources/runtime"
  cp "$ROOT/runtime/node" "$APP/Contents/Resources/runtime/node"
  chmod u+w "$APP/Contents/Resources/runtime/node"
  if strip -x "$APP/Contents/Resources/runtime/node" 2>/dev/null; then
    codesign --force --sign - --timestamp=none "$APP/Contents/Resources/runtime/node"
  fi
  "$APP/Contents/Resources/runtime/node" -v | tr -d '\r\n' > "$APP/Contents/Resources/runtime/node-version.txt"
fi

"$ROOT/scripts/sign-app.sh" "$APP" app.liuli.desktop
echo "Built $APP"
