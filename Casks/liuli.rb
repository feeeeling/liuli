# frozen_string_literal: true

cask "liuli" do
  version "0.5.9"
  sha256 "a4b44b497b2e3af349f40818d2688ddd7c3e8a322e66e9f6a38cdd2177ff3a96"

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
