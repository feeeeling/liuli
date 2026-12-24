#!/usr/bin/env bash
set -euo pipefail

VERSION="${1:?usage: render-homebrew-cask.sh <version> <sha256> [output_path]}"
SHA256="${2:?usage: render-homebrew-cask.sh <version> <sha256> [output_path]}"
OUT="${3:-}"
VERSION="${VERSION#v}"

render() {
  cat <<EOF
# frozen_string_literal: true

cask "liuli" do
  version "${VERSION}"
  sha256 "${SHA256}"

  url "https://github.com/feeeeling/liuli/releases/download/v#{version}/Liuli-macos-arm64.zip"
  name "Liuli"
  name "琉璃"
  desc "Native Liquid Glass AI translation, OCR, LaTeX, and encrypted clipboard panel"
  homepage "https://github.com/feeeeling/liuli"

  livecheck do
    url :url
    strategy :github_latest
  end

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sequoia

  app "Liuli.app"

  postflight_steps do
    run "/usr/bin/xattr", args: ["-dr", "com.apple.quarantine", "{{appdir}}/Liuli.app"]
  end

  uninstall quit: "app.liuli.desktop"

  zap trash: [
    "~/.liuli",
    "~/Library/Application Support/Liuli",
    "~/Library/Caches/app.liuli.desktop",
    "~/Library/Preferences/app.liuli.desktop.plist",
  ]
end
EOF
}

if [[ -n "$OUT" ]]; then
  mkdir -p "$(dirname "$OUT")"
  render > "$OUT"
else
  render
fi
