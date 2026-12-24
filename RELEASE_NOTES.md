# 琉璃 v0.5.10

macOS 与 Windows 双端桌面翻译、OCR、公式与剪贴板工具。

### v0.5.10 macOS 本地签名钥匙串静默解锁与自愈（消除 `liuli-signing` 密码弹窗）
- **修复休眠 / 重启后更新弹窗索要 `liuli-signing` 密码的问题**：
  - 本地签名管线（应用内自动更新、`install.sh` 与 `ensure-signing-identity.sh`）统一调整为**先凭本地密钥静默解锁 `liuli-signing.keychain-db`，再设置免自动锁定与 `codesign` 分区授权**，杜绝在锁定钥匙串上直接调用 `set-keychain-settings` 触发系统 `SecurityAgent` 密码弹窗。
- **钥匙串密码失步自愈（保留原有 TCC 辅助功能 / 屏幕录制授权）**：
  - 当检测到 `liuli-signing.keychain-db` 损坏或密码与 `keychain.pw` 不一致时，自动基于原 `liuli.p12` 静默重建钥匙串容器，100% 保持相同的 `Liuli Developer` 证书指纹与 Designated Requirement，无需用户手动干预或重新勾选系统权限。
- **同步支持 Homebrew Cask (`brew install --cask feeeeling/tap/liuli`) 无感升级**。
