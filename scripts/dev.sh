#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

if [[ ! -d "$ROOT/daemon/node_modules" ]]; then
  echo "Installing daemon dependencies…"
  (cd "$ROOT/daemon" && npm install)
fi

echo "Building 琉璃.app (debug)…"
"$ROOT/scripts/build-swift.sh" debug

BIN="$(cat "$ROOT/app/.build/packaging/debug-binary")"
if [[ ! -x "$BIN" ]]; then
  echo "Liuli debug binary not found" >&2
  exit 1
fi

APP="$ROOT/dist/Liuli.app"
# Keep the same .app path and signing identity so TCC (屏幕录制 / 辅助功能) sticks.
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Liuli"
cp "$ROOT/app/Resources/Info.plist" "$APP/Contents/Info.plist"
echo -n 'APPL????' >"$APP/Contents/PkgInfo"
"$ROOT/scripts/embed-icons.sh" "$APP"
"$ROOT/scripts/embed-math.sh" "$APP" "$BIN"
DAEMON_LINK="$APP/Contents/Resources/daemon"
# ln -sfn into an existing directory creates dest/daemon instead of replacing dest.
if [[ -e "$DAEMON_LINK" && ! -L "$DAEMON_LINK" ]]; then
  rm -rf "$DAEMON_LINK"
fi
ln -sfn "$ROOT/daemon" "$DAEMON_LINK"

IDENTITY="$("$ROOT/scripts/ensure-signing-identity.sh")"
SIGN_KC="${HOME}/.liuli/signing/liuli-signing.keychain-db"
if [[ "$IDENTITY" == "-" ]]; then
  codesign --force --sign - --identifier app.liuli.desktop --timestamp=none "$APP" >/dev/null 2>&1 || true
elif [[ -s "$SIGN_KC" ]] && ! security find-identity -v -p codesigning 2>/dev/null | grep -F "$IDENTITY" >/dev/null; then
  codesign --force --keychain "$SIGN_KC" --sign "$IDENTITY" --identifier app.liuli.desktop --timestamp=none "$APP" >/dev/null 2>&1 || \
    codesign --force --sign - --identifier app.liuli.desktop --timestamp=none "$APP" >/dev/null 2>&1 || true
else
  codesign --force --sign "$IDENTITY" --identifier app.liuli.desktop --timestamp=none "$APP" >/dev/null 2>&1 || \
    codesign --force --sign - --identifier app.liuli.desktop --timestamp=none "$APP" >/dev/null 2>&1 || true
fi

pkill -f "$APP/Contents/MacOS/Liuli" 2>/dev/null || true
sleep 0.3
echo "Opening $APP"
if [[ "${LIULI_FORCE_FROSTED:-}" == "1" ]]; then
  echo "LIULI_FORCE_FROSTED=1 — using frosted NSVisualEffectView"
  open --env LIULI_FORCE_FROSTED=1 "$APP"
else
  open "$APP"
fi
echo "菜单栏应出现「琉璃」。授权一次即可；不要删掉 dist/Liuli.app。"
