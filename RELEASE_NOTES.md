# 琉璃 v0.5.5

macOS 与 Windows 双端桌面翻译、OCR、公式与剪贴板工具。

### v0.5.5 体验优化与修复说明
- **悬浮升级标实时环形下载进度条与一键到底安装重启**：
  - 点击悬浮面板底部蓝色圆形 **`↑`** 升级标后，原地无缝切换为 **`16×16` 实时环形下载进度条（`0% → 100%` 圆弧推进 + 悬停百分比提示）**；
  - 环形进度走满后自动过渡为校验安装态（旋转蓝环 + 对勾指示），完成 SHA-256 严格校验、保留系统 TCC 权限重签覆盖并自动重启，全程无需二次点击；
  - **代理优先高速下载**：macOS 自动更新优先走本地已探测到的系统代理 / Clash 代理端口（失败自动回退直连），Windows 自动更新接入 Electron `net.fetch` 系统代理栈，大幅缩短 GitHub Release 安装包下载耗时。
- **双端悬浮面板架构统一与剪贴板历史四角圆角修复**：统一 macOS（`FloatingGlassPanel` + `GlassChrome`）与 Windows（`floatingWindowOptions` + `attachFloatingChrome` + `.floating-surface`）所有悬浮面板实现，消除四角直角边框与背景残留。
