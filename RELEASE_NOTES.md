# 琉璃 v0.4.3

修复 macOS 与 Windows 选中/划词翻译无需手动复制即可直接读取光标选区的问题（#16）。

- **macOS 客户端**：增强辅助功能选区读取（支持当前前台应用查询、父级元素回溯、`AXSelectedTextRange` 与 WebKit `AXSelectedTextMarkerRange`，并拒绝密码框）；剪贴板回退改为先等待快捷键修饰键与触发键松开，使用独立事件源发送纯净 `⌘C` 并轮询等待最多 500ms（修复因快捷键未松开误触发 `⌥⌘C` 及 90ms 超时过短导致的失败），同时修复菜单栏触发延迟、并发防重入与辅助功能权限提示。
- **Windows 客户端**：移除 UI Automation 焦点未就绪时直接放弃回退的限制，使浏览器、PDF 阅读器及无完整 UIA 支持的应用也能自动回退 `Ctrl+C` 读取选区并恢复原剪贴板；补充 Win32 `ES_PASSWORD` 密码框保护。

Windows 下载 `Liuli-windows-x64.zip`，解压并保留完整目录后运行 `Liuli.exe`。Mac 下载 `Liuli-macos-arm64.zip`。沿用现有设置与账号。
