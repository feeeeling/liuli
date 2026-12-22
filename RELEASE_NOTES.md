# 琉璃 v0.5.4

macOS 与 Windows 双端桌面翻译、OCR、公式与剪贴板工具。

### v0.5.4 体验优化与修复说明
- **双端悬浮面板架构统一与剪贴板历史四角圆角修复**：
  - **macOS**：将主翻译卡片、剪贴板历史面板与轻量 Toast 统一收敛至同一 `FloatingGlassPanel` + `GlassChrome.makePanel/installContent` 实现，统一连续曲率圆角裁剪容器（`RoundedClipView` + `FloatingPanelSurface`）、AppKit 焦点环与滚动背景剥离，并修复非 Liquid Glass 毛玻璃回退板外框在四角绘制直角边框的问题。
  - **Windows**：将主翻译悬浮窗与剪贴板历史窗统一收敛至 `floatingWindowOptions` + `attachFloatingChrome` 与共享 `.floating-surface` 样式；为剪贴板历史窗补齐 `setBackgroundMaterial("none")`、移除每次展开/自适应高度时的 `setResizable(true/false)` 原生边框切换，并保留 `WindowChrome` 全客户区 DWM 逐像素透明通道（`MARGINS = -1`），彻底消除圆角外的直角残留色块。
- **后台自动更新检测与悬浮卡片极简圆形升级标**：启动后及日常呼出面板时静默检测新版本；检测到新版后自动在悬浮翻译面板「目标语言」左侧浮现极简蓝色圆形 **`↑`** 升级标，点击一键完成 SHA-256 校验下载、保留权限覆盖升级与自动重启。
- **双端 `Esc` 焦点归还、点击外部自动收起与纯键盘流优化**：支持 `Esc` 精准归还原前台窗口焦点、未钉住面板点击外部自动收起（豁免右上角输入法菜单）、macOS 输入翻译盲打聚焦与 `⌘↩` 快捷键提交、Windows `Alt+A` `<16ms` 秒开响应。
