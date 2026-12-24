# frozen_string_literal: true

cask "liuli" do
  version "0.5.10"
  sha256 "6b73aa54f0ff1378c697313f299cbc0a7a0c459f62331af60eafa65cee4c7a0c"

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
