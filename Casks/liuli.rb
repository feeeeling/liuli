# frozen_string_literal: true

cask "liuli" do
  version "0.5.12"
  sha256 "292286350d15f978ec0c8e49f0c9a671bb2c10ada56a5038109a548203c8864d"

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
