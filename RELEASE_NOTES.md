# 琉璃 v0.5.6

macOS 与 Windows 双端桌面翻译、OCR、公式与剪贴板工具。

### v0.5.6 极速升级与包体瘦身优化
- **`daemon` 运行时精简打包（文件数减少 96%+，启动与签名大幅提速）**：
  - 统一双端 `daemon` 运行时打包流水线，直接对接 `@earendil-works/pi-coding-agent` 预编译代码分块包并内联 `typebox`，将随包分发的 `daemon/node_modules` 从 **7,500+ 个零散文件（~71 MB）精简至 ~246 个文件（~18 MB）**，本地解压与 `codesign --deep` 签名耗时缩短至亚秒级，守护进程冷启动提速约 6 倍。
- **双端轻量增量更新包（`~8 MB` / `~6 MB` 秒级升级）**：
  - Release 自动构建并签名轻量核心更新包（macOS `liuli-delta-macos-arm64-node-<ver>.zip` 约 **8 MB**，Windows `liuli-delta-windows-x64-electron-<ver>.zip` 约 **6 MB**）；
  - 应用内升级器检测到本机内置 Node / Electron 运行时版本一致时，仅下载几 MB 核心包并安全复用本机运行时（同样经过完整 SHA-256 校验与重签/原子替换；若底层运行时大版本升级则自动无感回退下载完整包）。
- **悬浮升级标实时环形下载进度条与代理优先高速下载**：点击蓝色圆形 **`↑`** 升级标后原地展示 `0% → 100%` 实时环形下载进度条，走满后自动完成校验覆盖并重启。
