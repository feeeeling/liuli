# 琉璃 v0.4.4

新增 Google AI Ultra（Gemini）订阅登录支持，修复 macOS 升级后辅助功能权限残留失效（#17）以及悬浮卡片圆角灰框问题。

- **Google AI Ultra 订阅支持**：升级 Pi SDK 至 `1.9.0`，在「设置 → 账号」中新增官方 `Google AI Ultra plan` OAuth 登录（支持 Gemini 4 系列及视觉模型，与终端 `pi` 共用凭证）。
- **macOS 权限恢复（#17）**：在「设置 → 权限」、菜单栏及错误提示中新增一键「重置并重新申请」按钮以清除升级后残留的旧签名 TCC 记录；权限状态实时刷新并显示实际运行路径；`install.sh` 升级时自动退出旧进程、使用 `ditto` 安装并清理旧版 ad-hoc 权限记录。
- **圆角卡片显示修复**：修复 macOS 26+ Liquid Glass 无边框面板遗留的矩形系统阴影灰框、磨砂遮罩九宫格拉伸误差与聚焦样式覆写问题；修复 Windows 悬浮面板与剪贴板卡片重新显示时未重新应用原生圆角裁切的问题。

Windows 下载 `Liuli-windows-x64.zip`，解压并保留完整目录后运行 `Liuli.exe`。Mac 下载 `Liuli-macos-arm64.zip`。沿用现有设置与账号。
