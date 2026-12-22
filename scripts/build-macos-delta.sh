#!/usr/bin/env bash
# Build lightweight core delta archive (`liuli-delta-macos-arm64-node-<ver>.zip`)
# omitting the ~90 MB unchanged bundled Node binary so in-app updates with matching
# local Node runtime download only ~8 MB and reuse the existing verified runtime/node.
set -euo pipefail

APP_SRC="${1:-dist/Liuli.app}"
OUT_DIR="${2:-.}"

if [[ ! -d "$APP_SRC" ]]; then
  echo "App bundle not found: $APP_SRC" >&2
  exit 1
fi

NODE_BIN="$APP_SRC/Contents/Resources/runtime/node"
if [[ ! -x "$NODE_BIN" ]]; then
  echo "Bundled Node runtime not found in $APP_SRC" >&2
  exit 1
fi

NODE_VER="$("$NODE_BIN" -v | tr -d ' \r\n')"
if [[ ! "$NODE_VER" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Unexpected Node version string: $NODE_VER" >&2
  exit 1
fi

TMP_STAGE="$(mktemp -d)"
trap 'rm -rf "$TMP_STAGE"' EXIT

ditto "$APP_SRC" "$TMP_STAGE/Liuli.app"
printf '%s' "$NODE_VER" > "$TMP_STAGE/Liuli.app/Contents/Resources/runtime/node-version.txt"
rm -f "$TMP_STAGE/Liuli.app/Contents/Resources/runtime/node"

mkdir -p "$OUT_DIR"
OUT_ZIP="$(cd "$OUT_DIR" && pwd)/liuli-delta-macos-arm64-node-${NODE_VER}.zip"
rm -f "$OUT_ZIP"
ditto -c -k --keepParent "$TMP_STAGE/Liuli.app" "$OUT_ZIP"
echo "Built delta archive: $OUT_ZIP ($(du -h "$OUT_ZIP" | awk '{print $1}'))"
