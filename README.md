<div align="center">

<br />

<img src="docs/assets/icon.png" width="116" alt="琉璃 Liuli" />

# 琉璃 · Liuli

**面向 macOS 与 Windows 的原生液态玻璃 AI 悬浮翻译、视觉 OCR、公式识别与加密剪贴板工作台**

*Native Liquid Glass AI Translation · Vision OCR · LaTeX Formula · Bidirectional Lexicon · Local `llm-wiki`*

<p>
  <a href="https://github.com/feeeeling/liuli/releases/latest"><img src="https://img.shields.io/github/v/release/feeeeling/liuli?style=flat-square&color=0284c7&label=Release" alt="Latest Release" /></a>
  <a href="https://github.com/feeeeling/homebrew-tap/blob/main/Casks/liuli.rb"><img src="https://img.shields.io/badge/Homebrew-feeeeling%2Ftap%2Fliuli-f59e0b?style=flat-square&logo=homebrew&logoColor=white" alt="Homebrew Cask" /></a>
  <a href="https://github.com/feeeeling/liuli/actions/workflows/mac-ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/feeeeling/liuli/mac-ci.yml?branch=main&style=flat-square&label=macOS%20CI" alt="macOS CI" /></a>
  <a href="https://github.com/feeeeling/liuli/actions/workflows/desktop-ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/feeeeling/liuli/desktop-ci.yml?branch=main&style=flat-square&label=Windows%20CI" alt="Windows CI" /></a>
  <img src="https://img.shields.io/badge/Platform-macOS%2015%2B%20%7C%20Windows%2011%20x64-334155?style=flat-square" alt="Platform" />
  <a href="LICENSE"><img src="https://img.shields.io/github/license/feeeeling/liuli?style=flat-square&color=10b981" alt="MIT License" /></a>
</p>

<p>
  <a href="#安装与升级"><b>快速安装</b></a> ·
  <a href="#设计亮点"><b>设计亮点</b></a> ·
  <a href="#快捷键与交互"><b>快捷键</b></a> ·
  <a href="#首次配置"><b>首次配置</b></a> ·
  <a href="#隐私与安全"><b>隐私安全</b></a> ·
  <a href="#架构与开发"><b>架构开发</b></a>
</p>

<br />

<img src="docs/assets/liuli-macos-demo.gif" width="880" alt="琉璃 Liuli macOS 实机工作流演示" />

<sub>macOS 实机工作流：<code>⌥D</code> 论文选中即译 → 双向词典联动悬停释义 → 免点展开直出「继续追问」输出 LaTeX 公式与本地 Wiki 溯源 → <code>348pt</code> 短词紧凑卡与圆环秒级热更新</sub>

</div>

<br />

---

## 安装与升级

### macOS（Apple Silicon · macOS 15 Sequoia / macOS 26 Tahoe+）

**方式一：Homebrew Cask（推荐）**

```bash
brew install --cask feeeeling/tap/liuli
```

> 后续可通过 `brew upgrade --cask liuli` 管理版本，也可直接在悬浮面板底部点击**蓝色圆形 `↑` 升级标**体验 `~12 MB` 环形进度增量热更新。

**方式二：终端一键安装脚本**（自动配置本机持久化证书签名，跨版本保留辅助功能与屏幕录制授权）

```bash
curl -fsSL https://raw.githubusercontent.com/feeeeling/liuli/main/install.sh | bash
```

**方式三：手动下载预编译包**

前往 [GitHub Releases](https://github.com/feeeeling/liuli/releases/latest) 下载 `Liuli-macos-arm64.zip`，解压后将 `Liuli.app` 拖入 `/Applications` 或 `~/Applications`。

### Windows（Windows 11 x64 · 免装任何运行时）

1. 前往 [GitHub Releases](https://github.com/feeeeling/liuli/releases/latest) 下载 `Liuli-windows-x64.zip`。
2. 解压并保留完整目录结构，双击运行 `Liuli-win32-x64\Liuli.exe`（已内置 Electron / Node 运行时与后端引擎，开箱即用，支持 `~5 MB` 应用内增量热更新）。

---

## 设计亮点

| 维度 | 体验细节 |
| :--- | :--- |
| **原生光学毛玻璃与智能三档尺寸** | **macOS 26+** 原生采用 `NSGlassEffectView` 液态玻璃折射，**macOS 15** 自动适配 `NSVisualEffectView` 磨砂板；**Windows 11** 采用无边框 DWM 逐像素圆角透明卡片。面板按内容自动分档：**`348pt` 短词紧凑卡**、**`440pt` 常规句读卡**、**`540pt` 长文 / 公式 / 追问宽屏抽屉**，支持会话内临时拖拽与双击顶栏即时归位。 |
| **零阻力「译后直出追问」流** | 彻底砍掉繁琐的展开按钮——译文落定瞬间，底部**「继续追问」输入框已原地就绪焦点**。未提问前保持卡片紧凑且零额外 Token 消耗；直接打字回车即刻平滑展开多轮 Markdown + 数学公式解答（追问框 `0.0pt` 零跳动锁定），按 `Esc` 或点击面板外随时收起并归还原窗口焦点。 |
| **阅读语境感知 & 双向词典联动** | 自动采集来源应用、窗口标题与选区上下文辅助多义词消歧；原文与译文重点术语**虚线双向高亮联动**，悬停即看音标、词性与当前语境例句，复制译文依然保持纯净文本。 |
| **本地 `llm-wiki` 知识库闭环** | 挂载本地 Markdown / Obsidian 笔记目录后：首轮翻译自动对齐库内术语译法；追问支持 Agent 多轮跨库检索与引用溯源胶囊；点击书签图标可一键将新概念智能合并或新建至知识库，并同步维护 `index.md` 与 `log.md`。 |
| **视觉 OCR 与本地原生 LaTeX** | 任意屏幕框选（兼容多屏混合 DPI 与负坐标）：支持原文/译文分离的**截图翻译**、无弹窗直贴剪贴板的**静默 OCR**，以及**数学公式转 LaTeX**（macOS 原生 `SwiftMath` / Windows 本地 `KaTeX` 离线矢量排版预览，零外部 CDN 依赖）。 |
| **端到端加密剪贴板 & 订阅直连** | 剪贴板文字、HTML/RTF 富文本与图片采用 **AES-256-GCM** 本机加密（macOS Keychain / Windows DPAPI 托管密钥），自动跳过密码框与隐私标记；底层基于 [Pi Agent](https://github.com/earendil-works/pi) 本地守护进程，原生直连 **ChatGPT 订阅（OpenAI Codex）**、**Google AI Ultra 订阅（Gemini 4）** 与主流 API Key 模型。 |

---

## 快捷键与交互

> 所有 7 组全局唤起快捷键均可在 **「设置 → 快捷键」** 中自由录制改键（若与 Bob / Raycast 等工具同开，可按习惯错开组合键）。

| 动作 | macOS 默认 | Windows 默认 | 交互说明 |
| :--- | :---: | :---: | :--- |
| **选中即译** | `⌥D` | `Alt + D` | 光标划选文字后直接唤起翻译，自动保护并还原系统原剪贴板 |
| **截图翻译** | `⌥S` | `Alt + S` | 框选屏幕区域，本地 OCR 预识别 + 视觉模型图文对照精译 |
| **截图 OCR** | `⇧⌥S` | `Alt + Shift + S` | 框选屏幕区域提取原始排版文本 |
| **公式转 LaTeX** | `⌥L` | `Alt + L` | 框选论文/网页数学公式，生成矢量排版预览与纯净 LaTeX 源码 |
| **输入翻译** | `⌥A` | `Alt + A` | 唤起悬浮输入卡片（`⌘↩` / `Ctrl+Enter` 提交；Windows 支持 `Ctrl+Shift+V` 贴图） |
| **静默 OCR** | `⌥C` | `Alt + C` | 框选后静默识别并写入剪贴板，不打断当前心流（可选视觉模型精修） |
| **剪贴板历史** | `⌥V` | `Alt + V` | `↑↓` 检索、`↵` 直接粘贴回原窗口（`⇧↵` 仅复制）、`⌥`/`Alt`+`1–9` 速选、`⌘⌫` 删除 |
| **连续追问** | 译后直接打字 `↩` | 译后直接打字 `Enter` | 译后焦点自动就绪底部追问框，回车开启多轮追问与本地 Wiki 检索 |
| **收起 / 归位** | `Esc` / 双击顶栏 | `Esc` / 双击边缘 | `Esc` 或点击外部自动收起（未钉住时）；双击顶栏/拖拽角标恢复智能自适应尺寸 |

---

## 首次配置

1. **连接模型账号**：打开 **「设置 → 账号」** 登录任一供应商（ChatGPT Plus/Pro 订阅选 **OpenAI Codex**，Gemini Ultra 订阅选 **Google AI Ultra plan**，API Key 用户选对应厂商），亦可在终端执行 `pi login` 与 CLI 无缝共用 `~/.liuli/agent` / `~/.pi/agent` 凭证。
2. **切换主力模型**：在悬浮卡片右下角或 **「设置 → 模型」** 中一键切换模型（带有 **「视觉」** 标记的模型支持截图翻译、OCR 精修与公式转 LaTeX）。
3. **授予 macOS 权限**（仅首次启动需开启一次）：
   - **辅助功能（Accessibility）**：用于读取划词选区与剪贴板自动回贴。*注：在 macOS 26/27+ 位于「系统设置 → 隐私与安全 → 系统与 App 保护覆盖」，点击左下角 `+ → 最近请求` 勾选琉璃即可。*
   - **屏幕录制（Screen Recording）**：用于框选截图翻译、OCR 与公式识别（绝不采集音频或后台录屏）。

---

## 隐私与安全

- **零云端留存剪贴板**：剪贴板历史的正文、检索索引与缩略图全程以 **AES-256-GCM** 加密落盘于本机，密钥分别由 macOS 系统钥匙串（Keychain）与 Windows 当前用户凭据（DPAPI）硬件级隔离保护，**绝不上传或注入任何大模型请求**。
- **严苛隐私边界**：自动识别并跳过 1Password / Bitwarden / Keychain / 系统密码框及 `Concealed` / `Transient` / `ExcludeClipboardContentFromMonitorProcessing` 隐私剪贴板标记；终端环境下剪贴板回贴自动安全降级为「仅复制」，防止误执行粘贴指令。
- **签名与校验闭环**：所有应用内自动升级包与增量包均经过 **SHA-256 清单强校验**，macOS 端升级时自动使用本机持久化证书重签或回滚保护，避免跨版本权限丢失。

---

## 架构与开发

```mermaid
flowchart LR
    Trigger["划词选区 / 屏幕框选 / 快捷输入 / 剪贴板"]
    Client["原生悬浮客户端<br/>macOS: SwiftUI + AppKit + SwiftMath<br/>Windows: Electron + DWM Native C#"]
    Daemon["liuli-daemon · Pi Agent SDK<br/>127.0.0.1 Loopback HTTP + SSE"]
    Vault["本地凭证 & 知识库<br/>~/.liuli/agent · 本地 llm-wiki"]

    Trigger --> Client <--> Daemon <--> Vault
```

| 模块路径 | 职责说明 |
| :--- | :--- |
| [`app/`](app/) | macOS 原生客户端（SwiftUI + AppKit 统一液态玻璃面板栈、SwiftMath 公式排版、加密剪贴板与无头像素级测试） |
| [`desktop/`](desktop/) | Windows 桌面客户端（Electron 无边框透明卡片、C# 原生 UIA 选区/DWM 圆角/剪贴板守护进程与 Playwright E2E 测试） |
| [`daemon/`](daemon/) | 基于 Pi Agent SDK 的本地回环 HTTP + SSE 守护进程（流式词典过滤器、BM25 双字节本地 Wiki 检索引擎与代理自适应） |
| [`Casks/liuli.rb`](Casks/liuli.rb) | Homebrew Cask 定义模板（与 [`feeeeling/homebrew-tap`](https://github.com/feeeeling/homebrew-tap) 自动同步） |
| [`scripts/`](scripts/) | 双端运行时精简打包、秒级增量更新包构建（`build-macos-delta.sh` / `archive-windows.ps1`）与回归测试套件 |

<details>
<summary><b>从源码构建、本地调试与环境变量参考</b></summary>

### macOS 从源码构建

```bash
git clone https://github.com/feeeeling/liuli.git
cd liuli
make daemon-install
make dev          # 构建 Debug Liuli.app 并启动（请勿直接 swift run 以免辅助功能签名漂移）
```

生产打包与全量验证：

```bash
./scripts/bundle.sh
swift test --package-path app
./dist/Liuli.app/Contents/MacOS/Liuli --verify-formula
./dist/Liuli.app/Contents/MacOS/Liuli --verify-corners
```

### Windows 从源码构建（需 Node.js 22.12+ 与 Git）

```powershell
git clone https://github.com/feeeeling/liuli.git
cd liuli
.\scripts\desktop-windows.ps1 -Action Install
.\scripts\desktop-windows.ps1 -Action Check
.\scripts\desktop-windows.ps1 -Action Package
```

### 常用环境变量

| 环境变量 | 说明 |
| :--- | :--- |
| `LIULI_PORT` | 指定守护进程监听端口（桌面端默认自动分配本机空闲回环端口） |
| `LIULI_HTTP_PROXY` | 显式指定 HTTP(S) 代理地址（默认自动探测环境变量、系统代理与本地常见代理端口） |
| `LIULI_MODEL` | 指定启动默认模型 ID（如 `google-ai-ultra/gemini-4-neon`、`openai-codex/gpt-5.4`） |
| `LIULI_FORCE_FROSTED` | macOS 26+ 下设为 `1` 可强制预览 `NSVisualEffectView` 磨砂玻璃外观 |
| `LIULI_USER_DATA_DIR` | 自定义 Windows 客户端配置与加密历史存储目录 |
| `PI_OFFLINE` | 设为 `1` 时仅使用本地模型缓存目录，跳过后台在线刷新与更新检查 |

</details>

---

## License

本项目基于 [MIT License](LICENSE) 开源。
