<div align="center">

<img src="docs/assets/icon.png" width="108" alt="琉璃 Liuli 图标" />

# 琉璃 Liuli

**轻量、原生的 macOS / Windows 桌面 AI 翻译、OCR、公式识别与加密剪贴板面板**

[![Release](https://img.shields.io/github/v/release/feeeeling/liuli?style=flat-square&color=0ea5e9&label=Release)](https://github.com/feeeeling/liuli/releases/latest)
[![macOS CI](https://img.shields.io/github/actions/workflow/status/feeeeling/liuli/mac-ci.yml?branch=main&style=flat-square&label=macOS)](https://github.com/feeeeling/liuli/actions/workflows/mac-ci.yml)
[![Windows CI](https://img.shields.io/github/actions/workflow/status/feeeeling/liuli/desktop-ci.yml?branch=main&style=flat-square&label=Windows)](https://github.com/feeeeling/liuli/actions/workflows/desktop-ci.yml)
![Platform](https://img.shields.io/badge/Platform-macOS%2015%2B%20%7C%20Windows%2011%20x64-64748b?style=flat-square)
[![License](https://img.shields.io/github/license/feeeeling/liuli?style=flat-square&color=10b981)](LICENSE)

[核心特性](#核心特性) · [快速安装](#快速安装) · [快捷键与交互](#快捷键与交互) · [首次配置](#首次配置) · [隐私与安全](#隐私与安全) · [架构与开发](#架构与开发)

</div>

---

琉璃（Liuli）是一款面向日常阅读与写作工作流的跨平台悬浮翻译工具，交互风格接近 [Bob](https://github.com/ripperhe/Bob)。

- **macOS**：原生 SwiftUI + AppKit 实现，在 **macOS 26 (Tahoe)+** 自动呈现系统液态玻璃（`NSGlassEffectView`），**macOS 15–25** 自动降级为磨砂玻璃（`NSVisualEffectView`）。
- **Windows**：Electron 无边框半透明悬浮卡片与原生 DPI 圆角裁切，支持浅色 / 深色 / 跟随系统与高对比度模式。
- **底层引擎**：随客户端自动启停的 [Pi Agent](https://github.com/earendil-works/pi) 本地守护进程，凭证存储在 `~/.pi/agent/auth.json`，与终端 `pi` CLI 共用登录状态。

## 核心特性

| 能力 | 说明 |
| :--- | :--- |
| **选中即译** | 优先通过系统辅助功能（macOS AX / Windows UIA）读取选区，不兼容应用自动回退复制并还原原剪贴板；空选区不误译旧内容，自动跳过密码框，Windows 终端不发送 `Ctrl+C`。 |
| **截图翻译与 OCR** | 直接框选任意屏幕区域（兼容多屏缩放与负坐标）；结合系统本地 OCR 与视觉模型，原文与译文分开展示，亦支持无弹窗的「静默 OCR」复制与模型精修。 |
| **公式转 LaTeX** | 框选数学公式即可输出可复制的 LaTeX 源码，并内置本地排版渲染预览（Windows 使用本地 KaTeX，macOS 使用原生 SwiftMath，无需外部 CDN）。 |
| **连续解释与追问** | 在结果下方一键展开上下文追问，保留多轮对话并可关联本地 Markdown Wiki 目录辅助检索。 |
| **加密剪贴板历史** | 支持文字、HTML / RTF 富文本与图片，支持中文与多关键词检索；记录与索引全部本机加密保存，不发送给任何模型。 |
| **多模型直切** | 支持 ChatGPT 订阅（OpenAI Codex）、Google AI Ultra 订阅（Gemini 4）及主流 API Key 供应商，在线刷新模型目录，在悬浮卡片底部即可一键切换模型。 |

## 快速安装

### macOS（Apple Silicon · macOS 15+）

推荐一键安装（自动下载最新 [GitHub Releases](https://github.com/feeeeling/liuli/releases/latest) 中的预编译 `Liuli.app` 并安装至 `~/Applications`）：

```bash
curl -fsSL https://raw.githubusercontent.com/feeeeling/liuli/main/install.sh | bash
```

也可以直接前往 [Releases](https://github.com/feeeeling/liuli/releases/latest) 手动下载 `Liuli-macos-arm64.zip`，解压后将 `Liuli.app` 拖入 `~/Applications`。

### Windows（Windows 11 x64）

1. 前往 [Releases](https://github.com/feeeeling/liuli/releases/latest) 下载 `Liuli-windows-x64.zip`。
2. 解压并保留完整目录结构，运行 `Liuli-win32-x64\Liuli.exe`（已内置 Electron / Node 运行时与后端依赖，无需额外安装 Node.js）。

> [!NOTE]
> Windows 11 x64 已实机验证；Windows 10、ARM64 与复杂多屏组合尚未完整实测。

<details>
<summary>从源码编译与运行（macOS / Windows）</summary>

**macOS 强制从源码安装：**

```bash
LIULI_FROM_SOURCE=1 curl -fsSL https://raw.githubusercontent.com/feeeeling/liuli/main/install.sh | bash
```

或克隆仓库本地构建：

```bash
git clone https://github.com/feeeeling/liuli.git
cd liuli
make daemon-install && make app && make install
```

**Windows 从源码运行与打包（需 Node.js 22.12+ 与 Git）：**

```powershell
git clone https://github.com/feeeeling/liuli.git
cd liuli
.\scripts\desktop-windows.ps1 -Action Install
.\scripts\desktop-windows.ps1 -Action Start
```

检查与打包：

```powershell
.\scripts\desktop-windows.ps1 -Action Check
.\scripts\desktop-windows.ps1 -Action Package
```

脚本兼容 Windows PowerShell 5.1 / PowerShell 7，支持中文与空格路径。若本机执行策略限制脚本运行，可临时执行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\desktop-windows.ps1 -Action Start
```

</details>

## 快捷键与交互

| 功能 | macOS | Windows | 说明 |
| :--- | :--- | :--- | :--- |
| **选中 / 划词翻译** | `⌥D` | `Alt+D` | 光标选中文字后直接翻译，无需手动复制 |
| **截图翻译** | `⌥S` | `Alt+S` | 框选屏幕区域，自动识别并翻译（原文 / 译文分离） |
| **截图 OCR** | `⇧⌥S` | `Alt+Shift+S` | 框选区域识别文字 |
| **公式转 LaTeX** | `⌥L` | `Alt+L` | 框选公式并展示排版预览与 LaTeX 源码 |
| **输入翻译** | `⌥A` | `Alt+A` | 打开悬浮输入卡片（Windows 支持 `Ctrl+Enter` 提交） |
| **静默 OCR** | `⌥C` | `Alt+C` | 框选后直接复制文字，不弹出卡片（可选模型精修） |
| **剪贴板历史** | `⌥V` | `Alt+V` | `↑↓` 选择、`Enter` 复制、`⌥`/`Alt`+`1–9` 快选、`⌘⌫`/`Ctrl+Delete` 删除 |
| **解释与追问** | 译文下方 `>` | 译文下方 `›` | 展开多轮对话，可选检索本地 Wiki 目录 |
| **收起 / 取消** | `Esc` | `Esc` / 右键 | 收起面板或取消框选；图钉按钮可固定置顶 |

> [!TIP]
> - 以上 7 组全局快捷键均可在「设置 → 快捷键」中自定义（macOS 若同时运行 Bob 建议修改快捷键避免冲突）。
> - 悬浮卡片支持边缘拖拽缩放与尺寸记忆；Windows 卡片还支持 `Ctrl+Shift+V` / 右键菜单粘贴或选择图片，以及右下角手柄方向键微调（`Shift`+方向键步进 50px）。

## 首次配置

1. **登录账号**：打开「设置 → 账号」登录模型供应商（ChatGPT 订阅选 **OpenAI Codex**，Gemini Ultra 订阅选 **Google AI Ultra plan**，API Key 选对应供应商），或在终端执行 `pi login` 直接复用凭证。
2. **选择模型**：在「设置 → 模型」或面板底部下拉框切换模型（标有「视觉」的模型支持截图翻译、OCR 与公式识别）。启动或点击刷新会自动同步在线模型目录（`PI_OFFLINE=1` 时仅使用本地目录）。
3. **授予 macOS 系统权限**（仅首次需要）：
   - **辅助功能**：用于选中翻译（升级版本后若系统设置显示已开启但应用仍提示未授权，说明系统缓存了旧签名，请在设置 → 权限点击「重置并重新申请」，或在系统设置中选中「琉璃」点 `-` 删除后重新添加）。
   - **屏幕录制**：用于截图翻译 / OCR / 公式识别（无需开启系统音频，授权后需重启应用生效）。

## 隐私与安全

- **本机加密存储**：剪贴板历史的记录、搜索索引与图片均使用 **AES-256-GCM** 在本地加密保存，密钥分别由 macOS Keychain 与 Windows 当前用户保护（DPAPI），**绝不上传或发送给翻译模型**。
- **尊重隐私标记**：自动跳过 macOS（`Concealed` / `Transient` / `AutoGenerated`）与 Windows（`ExcludeClipboardContentFromMonitorProcessing` / `CanIncludeInClipboardHistory`）隐私标记，不记录启动前、暂停期间或划词内部复制的内容。
- **可控配额**：剪贴板默认保留最近 500 条（支持 100 / 500 / 1000 条切换、暂停与清空），单图上限 8 MiB、总容量上限 128 MiB（暂不支持文件复制记录）；翻译历史保留最近 40 条纯文本记录（不保存图片）。

## 架构与开发

```mermaid
flowchart TD
    Trigger["选中文字 / 截图框选 / 手动输入"]
    Client["桌面客户端<br/>macOS: Liuli.app (SwiftUI + AppKit)<br/>Windows: Liuli.exe (Electron)"]
    Daemon["liuli-daemon · Pi Agent SDK<br/>127.0.0.1 HTTP + SSE（桌面版自动分配空闲端口）"]
    Auth["~/.pi/agent/auth.json<br/>与终端 pi CLI 共用凭证"]

    Trigger --> Client --> Daemon --> Auth
```

### 目录结构

| 目录 / 文件 | 说明 |
| :--- | :--- |
| `app/` | macOS 原生客户端（SwiftUI 菜单栏、悬浮面板、加密剪贴板与单元测试） |
| `desktop/` | Windows Electron 桌面客户端、原生 C# 辅助工具与端到端测试 |
| `daemon/` | 基于 Pi Agent SDK 的本地 HTTP + SSE 守护进程 |
| `scripts/` | macOS 打包脚本、Windows PowerShell 入口与 Node 运行时内置脚本 |
| `docs/` | [Windows 测试记录](docs/windows-testing.md) 与 [图标设计说明](docs/icon.md) |
| `install.sh` | macOS 一键安装脚本 |

<details>
<summary>开发命令、环境变量与发版说明</summary>

### macOS 本地开发

```bash
make daemon-install
make dev          # 构建 debug .app 并启动（不要直接 swift run）
```

建议固定使用 `dist/Liuli.app` 或 `~/Applications/Liuli.app` 调试，避免 TCC 权限频繁失效。

### 仅启动 Windows 后端

可使用 `scripts\daemon-windows.ps1`（支持 `-Action Install/Check/Build/Start` 与 `-Port 17892`）。

### 环境变量

| 变量 | 说明 |
| :--- | :--- |
| `LIULI_PORT` | 守护进程端口（macOS 默认 `17891`；Windows 桌面版自动使用空闲端口） |
| `LIULI_HTTP_PROXY` | 手动指定 HTTP(S) 代理（优先于环境代理、系统静态代理与本地常见混合端口） |
| `LIULI_MODEL` | 启动时指定的模型 ID，例如 `openai-codex/gpt-5.4` |
| `LIULI_FORCE_FROSTED` | 设为 `1` 可在 macOS 26 Tahoe 上预览 macOS 15–25 磨砂玻璃降级效果 |
| `LIULI_USER_DATA_DIR` | 指定 Windows 桌面端偏好与数据存储目录 |
| `PI_OFFLINE` | 仅使用本地模型目录，不请求在线刷新 |

### 发布新版本

推送版本 Tag 后，GitHub Actions 会自动构建并验证 macOS / Windows 双端产物，完成后统一发布到 GitHub Releases：

```bash
git tag v0.4.3 && git push origin v0.4.3
```

</details>

## License

本项目采用 [MIT](LICENSE) 协议开源。
