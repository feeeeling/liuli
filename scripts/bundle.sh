#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$(cat "$ROOT/app/.build/packaging/release-binary")"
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

IDENTITY="$("$ROOT/scripts/ensure-signing-identity.sh")"
SIGN_KC="${HOME}/.liuli/signing/liuli-signing.keychain-db"
if [[ "$IDENTITY" == "-" ]]; then
  codesign --force --sign - --identifier app.liuli.desktop --timestamp=none "$APP"
elif [[ -s "$SIGN_KC" ]] && ! security find-identity -v -p codesigning 2>/dev/null | grep -F "$IDENTITY" >/dev/null; then
  codesign --force --keychain "$SIGN_KC" --sign "$IDENTITY" --identifier app.liuli.desktop --timestamp=none "$APP" >/dev/null 2>&1 || \
    codesign --force --sign - --identifier app.liuli.desktop --timestamp=none "$APP"
else
  codesign --force --sign "$IDENTITY" --identifier app.liuli.desktop --timestamp=none "$APP" >/dev/null 2>&1 || \
    codesign --force --sign - --identifier app.liuli.desktop --timestamp=none "$APP"
fi
echo "Built $APP"
