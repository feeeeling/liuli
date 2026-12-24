#!/usr/bin/env bash
set -euo pipefail

REPO="${LIULI_REPO:-feeeeling/liuli}"
BRANCH="${LIULI_BRANCH:-main}"
DEST="${LIULI_DEST:-$HOME/Applications}"
SRC="${LIULI_SRC:-$HOME/.liuli/src}"
FROM_SOURCE="${LIULI_FROM_SOURCE:-0}"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "琉璃只支持 macOS。" >&2
  exit 1
fi

export PATH="${HOME}/.local/bin:${HOME}/.npm-global/bin:/opt/homebrew/bin:/usr/local/bin:${PATH}"

ensure_pi() {
  if command -v pi >/dev/null 2>&1; then
    echo "已检测到 pi：$(command -v pi)"
    pi --version 2>/dev/null || true
    return 0
  fi
  if ! command -v npm >/dev/null 2>&1 && ! command -v node >/dev/null 2>&1; then
    echo "未检测到 pi，且没有 Node/npm，跳过 CLI 安装。可稍后: npm i -g --ignore-scripts @earendil-works/pi-coding-agent"
    return 0
  fi
  echo "未检测到 pi CLI，正在安装 @earendil-works/pi-coding-agent…"
  if command -v npm >/dev/null 2>&1 && npm install -g --ignore-scripts @earendil-works/pi-coding-agent; then
    hash -r 2>/dev/null || true
    if command -v pi >/dev/null 2>&1; then
      echo "pi 已安装：$(command -v pi)"
      return 0
    fi
  fi
  echo "npm 全局安装失败，改用官方安装脚本…"
  curl -fsSL https://pi.dev/install.sh | sh
  export PATH="${HOME}/.local/bin:${HOME}/.npm-global/bin:/usr/local/bin:${PATH}"
  hash -r 2>/dev/null || true
  if command -v pi >/dev/null 2>&1; then
    echo "pi 已安装：$(command -v pi)"
    return 0
  fi
  echo "警告：pi CLI 未装上。琉璃仍可运行，请在 App 设置 → 账号里登录。"
}

ensure_signing_identity() {
  local name="Liuli Developer" dir="${LIULI_SIGNING_DIR:-${HOME}/.liuli/signing}"
  local key crt p12 cnf pw_file kc kc_pass need_cert=0 kc_unlocked=0 openssl_bin="${OPENSSL_BIN:-/usr/bin/openssl}"
  local login_kc="${HOME}/Library/Keychains/login.keychain-db"
  kc="$dir/liuli-signing.keychain-db"
  if [[ "${CI:-}" == "true" ]]; then
    echo "-"
    return 0
  fi
  if [[ -z "${LIULI_SIGNING_DIR:-}" && ! -e "$kc" && -s "$login_kc" ]] && \
     security find-identity -v -p codesigning "$login_kc" 2>/dev/null | grep -F "$name" >/dev/null; then
    echo "$name"
    return 0
  fi
  mkdir -p "$dir" || { echo "-"; return 0; }
  chmod 700 "$dir" 2>/dev/null || true
  key="$dir/liuli.key"
  crt="$dir/liuli.crt"
  p12="$dir/liuli.p12"
  cnf="$dir/codesign.cnf"
  pw_file="$dir/keychain.pw"

  if [[ ! -s "$pw_file" ]]; then
    "$openssl_bin" rand -hex 24 > "$pw_file" 2>/dev/null || { echo "-"; return 0; }
  fi
  chmod 600 "$pw_file" 2>/dev/null || true
  kc_pass="$(tr -d '\r\n' < "$pw_file")"

  if [[ ! -s "$key" ]]; then
    "$openssl_bin" genrsa -out "$key" 2048 >/dev/null 2>&1 || { echo "-"; return 0; }
  fi
  chmod 600 "$key" 2>/dev/null || true

  if [[ ! -s "$crt" || ! -s "$p12" ]]; then
    need_cert=1
  elif ! "$openssl_bin" x509 -in "$crt" -noout -text 2>/dev/null | grep "Code Signing" >/dev/null; then
    need_cert=1
    security delete-keychain "$kc" >/dev/null 2>&1 || true
    rm -f "$kc" 2>/dev/null || true
  fi

  if [[ "$need_cert" == "1" ]]; then
    cat > "$cnf" <<'EOF'
[req]
distinguished_name = dn
x509_extensions = v3_codesign
prompt = no
[dn]
CN = Liuli Developer
O = Liuli
[v3_codesign]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
    if ! "$openssl_bin" req -new -x509 -key "$key" -sha256 -days 3650 -out "$crt" -config "$cnf" >/dev/null 2>&1 ||
       ! "$openssl_bin" pkcs12 -export -out "$p12" -inkey "$key" -in "$crt" -passout pass:liuli -name "$name" >/dev/null 2>&1; then
      rm -f "$cnf" 2>/dev/null || true
      echo "-"
      return 0
    fi
    rm -f "$cnf" 2>/dev/null || true
  fi
  chmod 600 "$key" "$p12" 2>/dev/null || true

  if [[ -s "$kc" ]] && security unlock-keychain -p "$kc_pass" "$kc" >/dev/null 2>&1; then
    kc_unlocked=1
  fi
  if [[ "$kc_unlocked" == "0" ]]; then
    security delete-keychain "$kc" >/dev/null 2>&1 || true
    rm -f "$kc" 2>/dev/null || true
    if security create-keychain -p "$kc_pass" "$kc" >/dev/null 2>&1 && \
       security unlock-keychain -p "$kc_pass" "$kc" >/dev/null 2>&1; then
      kc_unlocked=1
    fi
  fi
  if [[ "$kc_unlocked" == "0" ]]; then
    echo "-"
    return 0
  fi
  security set-keychain-settings "$kc" >/dev/null 2>&1 || true

  mkdir -p "${HOME}/Library/Preferences" 2>/dev/null || true
  local real_kc kc_line kc_entry kc_found=0
  real_kc="$(cd "$(dirname "$kc")" && pwd -P)/$(basename "$kc")"
  local kc_cmd=(security list-keychains -d user -s)
  while IFS= read -r kc_line; do
    kc_entry="$(sed -E 's/^[[:space:]]*"(.*)"[[:space:]]*$/\1/' <<<"$kc_line")"
    [[ -n "$kc_entry" ]] || continue
    kc_cmd+=("$kc_entry")
    if [[ "$kc_entry" == "$kc" || "$kc_entry" == "$real_kc" ]]; then
      kc_found=1
    fi
  done < <(security list-keychains -d user 2>/dev/null || true)
  if [[ "$kc_found" == "0" ]]; then
    kc_cmd+=("$real_kc")
    "${kc_cmd[@]}" >/dev/null 2>&1 || true
  fi

  if ! security find-identity -p codesigning "$kc" 2>/dev/null | grep -F "$name" >/dev/null; then
    security import "$p12" -k "$kc" -P liuli -T /usr/bin/codesign >/dev/null 2>&1 || true
  fi
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$kc_pass" "$kc" >/dev/null 2>&1 || true

  if security find-identity -p codesigning "$kc" 2>/dev/null | grep -F "$name" >/dev/null; then
    echo "$name"
  else
    echo "-"
  fi
}

verify_sha256_manifest() {
  local zip_path="$1" asset_name="$2" sums_path="$3" expected actual
  expected="$(awk -v target="$asset_name" '
    /^[[:space:]]*#/ || NF < 2 { next }
    {
      file = $2
      sub(/^\*/, "", file)
      n = split(file, parts, "/")
      if (parts[n] == target && length($1) == 64) {
        print tolower($1)
        exit
      }
    }
  ' "$sums_path")"
  [[ -n "$expected" ]] || return 1
  actual="$(shasum -a 256 "$zip_path" | awk '{print tolower($1)}')"
  [[ "$actual" == "$expected" ]]
}

resolve_signing_cert_sha1() {
  local identity="$1" sign_dir="${LIULI_SIGNING_DIR:-${HOME}/.liuli/signing}"
  local sign_kc="${sign_dir}/liuli-signing.keychain-db"
  local sign_crt="${sign_dir}/liuli.crt" openssl_bin="${OPENSSL_BIN:-/usr/bin/openssl}" sha1=""
  if [[ -s "$sign_kc" ]]; then
    sha1="$(security find-identity -p codesigning "$sign_kc" 2>/dev/null | awk -v name="\"$identity\"" '$0 ~ name && length($2) == 40 { print tolower($2); exit }')"
    if [[ -z "$sha1" && -s "$sign_crt" ]]; then
      sha1="$("$openssl_bin" x509 -in "$sign_crt" -noout -fingerprint -sha1 2>/dev/null | sed 's/.*=//; s/://g' | tr 'A-F' 'a-f')"
    fi
  fi
  if [[ -z "$sha1" && -z "${LIULI_SIGNING_DIR:-}" ]]; then
    sha1="$(security find-identity -v -p codesigning 2>/dev/null | awk -v name="\"$identity\"" '$0 ~ name && length($2) == 40 { print tolower($2); exit }')"
  fi
  if [[ ${#sha1} -eq 40 ]]; then
    echo "$sha1"
  fi
}

install_app() {
  local app_src="$1" stage candidate had_existing=0 identity prev_valid_req="" new_req=""
  mkdir -p "$DEST" || return 1
  stage="$(mktemp -d "$DEST/.liuli-upgrade.XXXXXXXX")" || return 1
  candidate="$stage/Liuli.app"
  if ! ditto "$app_src" "$candidate" ||
     [[ ! -x "$candidate/Contents/MacOS/Liuli" ||
        ! -s "$candidate/Contents/Info.plist" ||
        ! -s "$candidate/Contents/Resources/daemon/index.mjs" ||
        -z "$(find "$candidate/Contents/Resources/SwiftMath_SwiftMath.bundle" -name latinmodern-math.otf -type f -size +0c -print -quit 2>/dev/null)" ]]; then
    echo "安装包复制失败或资源不完整，已保留原版本。" >&2
    rm -rf "$stage"
    return 1
  fi
  xattr -dr com.apple.quarantine "$candidate" 2>/dev/null || true
  if codesign -dv "$candidate" >/dev/null 2>&1; then
    identity="$(ensure_signing_identity)"
    local sign_dir="${LIULI_SIGNING_DIR:-${HOME}/.liuli/signing}"
    local sign_kc="${sign_dir}/liuli-signing.keychain-db" cert_sha1=""
    if [[ -e "$sign_kc" ]]; then
      sign_kc="$(cd "$(dirname "$sign_kc")" && pwd -P)/$(basename "$sign_kc")"
    fi
    if [[ "$identity" != "-" ]]; then
      cert_sha1="$(resolve_signing_cert_sha1 "$identity")"
      local sign_cmd=(codesign --force)
      if [[ -s "$sign_kc" ]]; then
        sign_cmd+=(--keychain "$sign_kc")
      fi
      sign_cmd+=(--sign "$identity" --identifier app.liuli.desktop)
      if [[ ${#cert_sha1} -eq 40 ]]; then
        sign_cmd+=(--requirements "=designated => identifier \"app.liuli.desktop\" and certificate leaf = H\"${cert_sha1}\"")
      fi
      sign_cmd+=(--timestamp=none "$candidate")
      "${sign_cmd[@]}" >/dev/null 2>&1 || true
      if [[ ${#cert_sha1} -eq 40 ]] && ! codesign --verify --verbose=4 --deep --strict "$candidate" >/dev/null 2>&1; then
        codesign --force --sign - --identifier app.liuli.desktop --timestamp=none "$candidate" >/dev/null 2>&1 || true
      fi
    fi
  fi
  if [[ -e "$DEST/Liuli.app" ]]; then
    had_existing=1
    if codesign --verify --verbose=4 --deep --strict "$DEST/Liuli.app" >/dev/null 2>&1; then
      prev_valid_req="$(codesign -d -r- "$DEST/Liuli.app" 2>/dev/null || true)"
    fi
    osascript -e 'tell application id "app.liuli.desktop" to quit' >/dev/null 2>&1 || true
    sleep 0.3
    if ! mv "$DEST/Liuli.app" "$stage/previous.app"; then
      rm -rf "$stage"
      return 1
    fi
  fi
  if ! mv "$candidate" "$DEST/Liuli.app"; then
    if [[ "$had_existing" == "1" ]] && ! mv "$stage/previous.app" "$DEST/Liuli.app"; then
      echo "恢复失败，旧版本保留在 $stage/previous.app" >&2
      return 1
    fi
    rm -rf "$stage"
    return 1
  fi
  rm -rf "$stage"
  xattr -dr com.apple.quarantine "$DEST/Liuli.app" 2>/dev/null || true
  new_req="$(codesign -d -r- "$DEST/Liuli.app" 2>/dev/null || true)"
  if codesign -dv "$DEST/Liuli.app" 2>&1 | grep 'Signature=adhoc' >/dev/null ||
     { [[ "$had_existing" == "1" ]] && [[ -z "$prev_valid_req" || "$prev_valid_req" != "$new_req" ]]; }; then
    /usr/bin/tccutil reset Accessibility app.liuli.desktop >/dev/null 2>&1 || true
    /usr/bin/tccutil reset ScreenCapture app.liuli.desktop >/dev/null 2>&1 || true
    if [[ "$had_existing" == "1" ]]; then
      echo "已清除旧版本残留或失效的权限签名记录，启动后请重新勾选一次辅助功能与屏幕录制。"
    fi
  fi
  echo "已安装到 $DEST/Liuli.app"
}

download_release() {
  local meta url sums_url asset_name zip sums tmp
  echo "查找 GitHub Releases 预编译包…"
  meta="$(python3 - "$REPO" <<'PY'
import json, sys, urllib.error, urllib.request
repo = sys.argv[1]
req = urllib.request.Request(
    f"https://api.github.com/repos/{repo}/releases/latest",
    headers={"Accept": "application/vnd.github+json", "User-Agent": "liuli-installer"},
)
try:
    with urllib.request.urlopen(req, timeout=20) as resp:
        data = json.load(resp)
except urllib.error.HTTPError:
    sys.exit(1)
zip_url = ""
zip_name = ""
sums_url = ""
for asset in data.get("assets") or []:
    name = asset.get("name") or ""
    lower = name.lower()
    if lower == "sha256sums.txt":
        sums_url = asset.get("browser_download_url") or ""
    elif lower == "liuli-macos-arm64.zip":
        zip_url = asset.get("browser_download_url") or ""
        zip_name = name
if not zip_url:
    for asset in data.get("assets") or []:
        name = asset.get("name") or ""
        lower = name.lower()
        if lower.endswith(".zip") and "liuli" in lower and "windows" not in lower and "delta" not in lower:
            zip_url = asset.get("browser_download_url") or ""
            zip_name = name
            break
if not zip_url:
    sys.exit(1)
print(zip_url)
if sums_url and zip_name:
    print(sums_url)
    print(zip_name)
PY
)" || return 1
  url="$(sed -n '1p' <<<"$meta")"
  sums_url="$(sed -n '2p' <<<"$meta")"
  asset_name="$(sed -n '3p' <<<"$meta")"
  [[ -n "$url" ]] || return 1
  echo "下载 $url"
  tmp="$(mktemp -d)" || return 2
  zip="$tmp/Liuli.zip"
  if ! curl -fL --progress-bar -o "$zip" "$url"; then
    rm -rf "$tmp"
    return 2
  fi
  if [[ -n "$sums_url" && -n "$asset_name" ]]; then
    sums="$tmp/SHA256SUMS.txt"
    if ! curl -fsSL -o "$sums" "$sums_url" || ! verify_sha256_manifest "$zip" "$asset_name" "$sums"; then
      echo "安装包 SHA-256 校验未通过，已取消安装。" >&2
      rm -rf "$tmp"
      return 2
    fi
  fi
  if ! ditto -x -k "$zip" "$tmp" ||
     [[ ! -x "$tmp/Liuli.app/Contents/Resources/runtime/node" ]] ||
     ! install_app "$tmp/Liuli.app"; then
    rm -rf "$tmp"
    return 2
  fi
  rm -rf "$tmp"
}

build_from_source() {
  if ! xcode-select -p >/dev/null 2>&1; then
    echo "需要 Xcode Command Line Tools。正在唤起安装…" >&2
    xcode-select --install || true
    echo "安装完成后重新运行本命令。" >&2
    exit 1
  fi
  if ! command -v node >/dev/null 2>&1; then
    echo "从源码编译需要 Node.js 22+。可用: brew install node" >&2
    exit 1
  fi
  if ! command -v git >/dev/null 2>&1; then
    echo "需要 git。" >&2
    exit 1
  fi

  mkdir -p "$SRC" "$DEST"
  if [[ -d "$SRC/.git" ]]; then
    echo "更新源码 $SRC"
    git -C "$SRC" fetch --depth 1 origin "$BRANCH"
    git -C "$SRC" checkout -q "$BRANCH"
    git -C "$SRC" reset --hard "origin/$BRANCH"
  else
    echo "克隆 https://github.com/$REPO"
    rm -rf "$SRC"
    git clone --depth 1 --branch "$BRANCH" "https://github.com/$REPO.git" "$SRC"
  fi

  cd "$SRC"
  make daemon-install
  if [[ ! -x "$SRC/runtime/node" ]]; then
    "$SRC/scripts/vendor-node.sh" || echo "未打进 Node 运行时，将使用系统 node。"
  fi
  make app
  install_app "$SRC/dist/Liuli.app"
}

main() {
  if [[ "$FROM_SOURCE" == "1" ]]; then
    echo "LIULI_FROM_SOURCE=1，从源码编译。"
    build_from_source
  elif download_release; then
    echo "已使用预编译包（跳过本地编译）。"
  elif [[ "$?" == "1" ]]; then
    echo "没有可用的 Release，改为源码编译（较慢）。"
    build_from_source
  else
    echo "下载或安装失败，请重试。" >&2
    return 1
  fi
  ensure_pi
  echo
  echo "首次请在系统设置里打开：辅助功能、屏幕录制。"
  echo "模型登录：打开琉璃设置 → 账号，或运行 pi login。"
  open "$DEST/Liuli.app"
}

# Support both a downloaded script and curl | bash.
if [[ "${BASH_SOURCE[0]:-}" == "$0" || -z "${BASH_SOURCE[0]:-}" ]]; then
  main
fi
