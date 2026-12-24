# 琉璃 v0.5.11

macOS 与 Windows 双端桌面翻译、OCR、公式与剪贴板工具。

### v0.5.11 彻底消除悬浮面板直角阴影 & Antigravity/Codex 式后台预下载秒级升级
- **彻底修复 macOS 26/27 Liquid Glass 悬浮面板四角直角阴影**：
  - 借鉴成熟开源实现（`thaw-app/Thaw`、`Maccy`），为 `NSGlassEffectView` 外层及窗口 `NSNextStepFrame` 统一施加连续超椭圆圆角裁剪（`cornerCurve = .continuous, masksToBounds = true`），阻断 `CABackdropLayer` / `SDFLayer` 向矩形窗口四角溢出的灰色直角底影，并启用随尺寸变化实时刷新的原生圆角窗口投影（`hasShadow = true` + `invalidateShadow()`）。
  - 新增 WindowServer GPU 合成级四角像素自动化校验，确保在动态伸缩与不同背景下四角零直角残影。
- **升级速度大幅提升（后台静默预下载 + 预签名 + 秒级替换）**：
  - 检测到新版本后即在后台静默下载增量包、完成 SHA-256 校验、注入本地 `Node` 运行时并完成本地代码签名；点击蓝色 `↑` 升级标即可在 `< 0.2s` 内直接通过 APFS 原子重命名替换并重启（若点击时仍在下载，则无缝接管当前进度，绝不从 0% 重下）。
  - 优化代理与直连策略（未开启系统代理 / TUN 模式下优先全速直连，失败自动回退本地代理），消除重复 `ditto` 整包拷贝与重复 `codesign --deep` 校验，并裁剪未使用的冗余数学字体使增量包体积显著缩小。
