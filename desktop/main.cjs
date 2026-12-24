const {
  app,
  BrowserWindow,
  Menu,
  Tray,
  clipboard,
  dialog,
  globalShortcut,
  ipcMain,
  nativeImage,
  net,
  shell,
  screen,
  utilityProcess,
  nativeTheme,
} = require("electron");
const { ocrClipboard } = require("./ocr-clipboard.cjs");
const { randomUUID } = require("node:crypto");
const fs = require("node:fs/promises");
const os = require("node:os");
const path = require("node:path");
const { execFile } = require("node:child_process");
const { promisify } = require("node:util");
const { consumeSSE } = require("./stream.cjs");
const { captureSelection, captureReadingContext } = require("./selection.cjs");
const {
  MIN_PANEL_WIDTH,
  STANDARD_PANEL_WIDTH,
  smartPanelWidth,
  constrain,
  fromEdge,
  heightLimit,
} = require("./panel-bounds.cjs");
const { roundedRegion, floatingWindowOptions, attachFloatingChrome } = require("./window-appearance.cjs");
const { WindowChrome } = require("./window-chrome.cjs");
const { ClipboardHistory } = require("./clipboard-history.cjs");
const { ClipboardWindow } = require("./clipboard-window.cjs");
const { panelMenuTemplate } = require("./panel-menu.cjs");
const { DesktopUpdater } = require("./updater.cjs");
const windowChrome = process.platform === "win32" ? new WindowChrome({ packaged: app.isPackaged, resourcesPath: process.resourcesPath }) : null;
module.exports.windowChrome = windowChrome;
const { captureRegion, cancelCapture } = require("./screenshot.cjs");
const { recognize } = require("./ocr.cjs");
const { unwrapLatex, splitTranslation } = require("./renderer/result-format.js");
const defaultShortcuts = { input: "Alt+A", clipboard: "Alt+D", screenshot: "Alt+S", ocr: "Alt+Shift+S", latex: "Alt+L", silent: "Alt+C", clipboardHistory: "Alt+V" };
let capturingScreen = false;
let history = [];
let historyWrites = Promise.resolve();

if (process.env.LIULI_USER_DATA_DIR) {
  app.setPath("userData", path.resolve(process.env.LIULI_USER_DATA_DIR));
}

let window;
let settingsWindow;
let clipboardHistory;
let clipboardUI;
let updater;
let tray;
let daemon;
let quitting = false;
let taskController;
let loginController;
let daemonUrl;
let daemonFailure;
let resolveDaemon;
let rejectDaemon;
let pinned = false;
let panelDialogOpen = false;
let preferenceWrites = Promise.resolve();
let capturingSelection = false;
let manualPanelSize;
let autoPanelWidth = STANDARD_PANEL_WIDTH;
let panelGesture;
let sizeWrites = Promise.resolve();
let nativeGlass = false;
let panelLayoutKey;
let panelChrome;
let panelTarget;
let inputContextSeq = 0;

function nativeHwnd(target) {
  if (!target || target.isDestroyed()) return "";
  try {
    const handle = target.getNativeWindowHandle();
    return handle.length >= 8 ? handle.readBigUInt64LE().toString() : String(handle.readUInt32LE());
  } catch {
    return "";
  }
}

function findOwnWindowByHwnd(hwnd) {
  if (!hwnd) return null;
  for (const candidate of [window, settingsWindow, clipboardUI?.window]) {
    if (candidate && !candidate.isDestroyed() && nativeHwnd(candidate) === hwnd) {
      return candidate;
    }
  }
  return null;
}

async function rememberForegroundTarget() {
  if (process.platform !== "win32" || !clipboardHistory) return undefined;
  try {
    const fg = await Promise.race([
      clipboardHistory.request("foreground"),
      new Promise((resolve) => setTimeout(() => resolve(undefined), 30)),
    ]);
    if (!fg || !/^[0-9]+$/.test(String(fg.hwnd)) || !Number.isInteger(fg.pid) || !fg.pid) {
      return undefined;
    }
    const own = findOwnWindowByHwnd(String(fg.hwnd));
    panelTarget = { hwnd: String(fg.hwnd), pid: fg.pid, isOwn: Boolean(own || fg.pid === process.pid) };
    return panelTarget;
  } catch {
    return undefined;
  }
}

async function hidePanel(restoreFocus = true) {
  if (!window || window.isDestroyed()) return;
  const wasVisible = window.isVisible();
  const target = panelTarget;
  if (restoreFocus && wasVisible && process.platform === "win32" && target?.hwnd && !quitting) {
    const own = findOwnWindowByHwnd(target.hwnd);
    if (own && own !== window) {
      window.hide();
      if (own.isVisible()) own.focus();
      return;
    }
    if (!target.isOwn) {
      const sender = nativeHwnd(window);
      const helper = app.isPackaged
        ? path.join(process.resourcesPath, "SelectionCapture.exe")
        : path.join(__dirname, "native", "bin", "SelectionCapture.exe");
      try {
        await promisify(execFile)(helper, ["--restore", target.hwnd, String(target.pid), sender], {
          windowsHide: true,
          timeout: 1500,
          encoding: "utf8",
          maxBuffer: 4096,
        });
      } catch {}
    }
  }
  if (!window.isDestroyed()) window.hide();
}

function panelLayout(value) {
  const key = JSON.stringify(value);
  if (panelLayoutKey === key) return;
  panelLayoutKey = key;
  send(window, "layout", value);
}

function appearance() {
  return { nativeGlass, dark: nativeTheme.shouldUseDarkColors,
    reducedTransparency: nativeTheme.prefersReducedTransparency,
    highContrast: nativeTheme.shouldUseHighContrastColors,
    fontScale: preferences.panelFontScale || "standard" };
}
function applyPanelShape(force = false) {
  panelChrome?.applyShape(force);
}
function applyAppearance() {
  // The Windows system Acrylic backdrop has its own rectangular compositor
  // surface, which can outlive a resize/region update around transparent corners.
  // Render the translucent material inside Chromium's antialiased card instead.
  nativeGlass = false;
  window.setBackgroundMaterial("none");
  settingsWindow.setBackgroundColor(nativeTheme.shouldUseDarkColors ? "#252527" : "#f3f3f5");
  applyPanelShape();
  if (clipboardUI?.window && !clipboardUI.window.isDestroyed()) {
    clipboardUI.window.setBackgroundMaterial("none");
    clipboardUI.applyShape?.();
  }
  broadcast("appearance", appearance());
}
let preferences = {
  theme: "system",
  panelFontScale: "standard",
  targetLang: "zh",
  hideOnBlur: true,
  enableDictionaryHighlight: true,
  enableContextAwareness: true,
  wikiRoot: "",
  wikiRoots: [],
  defaultWikiRoot: "",
  enhanceSilentOCR: true,
  clipboardEnabled: true,
  clipboardAutoPaste: true,
  clipboardLimit: 500,
  shortcuts: { ...defaultShortcuts },
};

function expandHomePath(input) {
  const trimmed = String(input || "").trim();
  if (trimmed === "~") return os.homedir();
  if (/^~[\\/]/.test(trimmed)) return path.join(os.homedir(), trimmed.slice(2));
  return trimmed;
}

function normalizeWikiPreferences(prefs, patch = null) {
  let roots;
  if (patch && "wikiRoots" in patch) {
    if (!Array.isArray(patch.wikiRoots) || patch.wikiRoots.some((r) => typeof r !== "string")) {
      throw new Error("设置值无效。");
    }
    roots = [...new Set(patch.wikiRoots.map((r) => r.trim()).filter(Boolean))];
  } else if (patch && "wikiRoot" in patch) {
    if (typeof patch.wikiRoot !== "string") throw new Error("设置值无效。");
    const single = patch.wikiRoot.trim();
    roots = single
      ? [single, ...(Array.isArray(prefs.wikiRoots) ? prefs.wikiRoots : []).filter((r) => r !== single && r !== prefs.wikiRoot)]
      : [];
  } else if (Array.isArray(prefs.wikiRoots) && prefs.wikiRoots.length > 0) {
    roots = [...new Set(prefs.wikiRoots.filter((r) => typeof r === "string").map((r) => r.trim()).filter(Boolean))];
  } else if (typeof prefs.wikiRoot === "string" && prefs.wikiRoot.trim()) {
    roots = [prefs.wikiRoot.trim()];
  } else {
    roots = [];
  }
  let def =
    patch && "wikiRoot" in patch && !("wikiRoots" in patch) && !("defaultWikiRoot" in patch)
      ? patch.wikiRoot.trim()
      : typeof prefs.defaultWikiRoot === "string"
        ? prefs.defaultWikiRoot.trim()
        : "";
  if (!def || !roots.includes(def)) def = roots[0] || "";
  return { wikiRoots: roots, defaultWikiRoot: def, wikiRoot: def };
}
const token = randomUUID();
const ready = new Promise((resolve, reject) => {
  resolveDaemon = resolve;
  rejectDaemon = reject;
});
void ready.catch(() => {});
const iconPath = app.isPackaged
  ? path.join(process.resourcesPath, "icon.png")
  : path.join(__dirname, "..", "docs", "assets", "icon.png");

function show(command) {
  if (!window || window.isDestroyed()) return;
  if (process.env.PI_OFFLINE !== "1") updater?.checkIfStale();
  if (!window.isVisible()) {
    const cursor = screen.getCursorScreenPoint();
    const area = screen.getDisplayNearestPoint(cursor).workArea;
    fitPanel(area);
    const bounds = window.getBounds();
    window.setPosition(
      Math.max(
        area.x + 12,
        Math.min(cursor.x + 18, area.x + area.width - bounds.width - 12),
      ),
      Math.max(
        area.y + 12,
        Math.min(cursor.y + 16, area.y + area.height - bounds.height - 12),
      ),
    );
  }
  if (window.isMinimized()) window.restore();
  window.show();
  window.focus();
  if (command) window.webContents.send("liuli:command", command);
}

function setPanelSize(width, height) {
  window.setSize(width, height);
  applyPanelShape();
}

function fitPanel(area) {
  const bounds = window.getBounds();
  const size = manualPanelSize ? constrain({ ...bounds, ...manualPanelSize }, area) : null;
  const targetAuto = Math.max(MIN_PANEL_WIDTH, Math.min(autoPanelWidth || STANDARD_PANEL_WIDTH, area.width - 24));
  const width = size?.width || targetAuto;
  const maxHeight = heightLimit(size?.height, area);
  if (Math.abs(bounds.width - width) >= 2 || bounds.height > maxHeight + 2)
    setPanelSize(width, Math.min(bounds.height, maxHeight));
  panelLayout({ maxHeight, userSized: Boolean(size), liveResize: Boolean(panelGesture) });
  return maxHeight;
}

function resetSessionPanelSize(spec = {}) {
  manualPanelSize = undefined;
  autoPanelWidth = smartPanelWidth(spec);
}

function persistPanelSize() {
  // Manual drag resize is intentionally temporary for the currently open panel session only.
  return Promise.resolve();
}

function applyManualBounds(bounds, area, vertical = true) {
  const next = constrain(bounds, area);
  const current = window.getBounds();
  if (!["x", "y", "width", "height"].some(key => current[key] !== next[key])) return;
  manualPanelSize = { width: next.width, height: vertical ? next.height : manualPanelSize?.height || 640 };
  // Keep the window style unchanged throughout the gesture. Toggling native
  // resizability can change its non-client geometry before the first movement.
  if (panelGesture) { panelGesture.changed = true; window.setBounds(next); applyPanelShape(); }
  else {
    window.setBounds(next);
    applyPanelShape();
    panelLayout({ maxHeight: heightLimit(manualPanelSize.height, area), userSized: true,
      liveResize: false, ...(vertical ? { heldHeight: next.height } : {}) });
  }
}

function beginPanelGesture(edge, cursor, native = false) {
  panelChrome?.clearMoveTimer();
  panelGesture = { edge, cursor, native, bounds: window.getBounds(),
    area: screen.getDisplayMatching(window.getBounds()).workArea };
  if (edge !== "move") panelLayout({ maxHeight: heightLimit(manualPanelSize?.height, panelGesture.area), userSized: true, liveResize: true });
}

function endPanelGesture() {
  const gesture = panelGesture;
  panelGesture = undefined;
  if (gesture) {
    if (gesture.edge === "move") {
      const area = screen.getDisplayMatching(window.getBounds()).workArea;
      const b = window.getBounds(), next = constrain(b, area);
      if (next.x !== b.x || next.y !== b.y) window.setPosition(next.x, next.y);
      applyPanelShape();
      return;
    }
    applyPanelShape();
    if (gesture.changed) panelLayout({ maxHeight: heightLimit(manualPanelSize?.height, gesture.area), userSized: true,
      liveResize: false, heldHeight: window.getBounds().height });
    else fitPanel(gesture.area);
  }
  return persistPanelSize();
}

async function translateSelection() {
  if (capturingSelection) return;
  if (taskController || loginController) {
    show({ type: "notice", message: "请先完成当前任务。" });
    return;
  }
  capturingSelection = true;
  try {
    await rememberForegroundTarget();
    await clipboardHistory?.request("suspend", true).catch(() => {});
    if (quitting) return { ok: false, error: "已退出。" };
    const captured = await captureSelection({ packaged: app.isPackaged, resourcesPath: process.resourcesPath });
    if (!quitting) {
      resetSessionPanelSize({ sourceText: captured.text, mode: "translate", editing: false });
      show({
        type: "selection",
        text: captured.text,
        readingInfo: preferences.enableContextAwareness ? captured.readingInfo : undefined,
      });
    }
    return { ok: true, method: captured.method };
  } catch (error) {
    if (!quitting) show({ type: "notice", message: error.killed
      ? "读取选中文字超时，请重试或使用粘贴文本。"
      : error.message });
    return { ok: false, error: error.message };
  } finally {
    await clipboardHistory?.request("suspend", false).catch(() => {});
    capturingSelection = false;
  }
}
module.exports.translateSelection = translateSelection;

function recordHistory(task, result) {
  if (!result.trim() || task.action && task.action !== "task") return;
  const split = task.mode === "ocr-translate" ? splitTranslation(result) : null;
  const entry = { id: randomUUID(), timestamp: new Date().toISOString(), mode: task.mode,
    source: split?.source || task.text || "", result: task.mode === "latex" ? unwrapLatex(result) : split?.translation || result,
    targetLang: task.targetLang || preferences.targetLang };
  if (history[0]?.source === entry.source && history[0]?.result === entry.result && history[0]?.mode === entry.mode) return;
  history.unshift(entry); history = history.slice(0, 40);
  const saved = JSON.stringify(history);
  historyWrites = historyWrites.then(() => fs.writeFile(path.join(app.getPath("userData"), "history.json"), saved)).catch(() => {});
  broadcast("history", history);
}

async function performTaskFull(task, onEvent) {
  if (taskController || loginController) throw new Error("已有任务正在进行。");
  const controller = new AbortController();
  taskController = controller; publishState();
  const timer = setTimeout(() => controller.abort(), 300_000);
  let result = "";
  let vocab;
  let wikiRefs;
  try {
    await consumeSSE(await api("/v1/task", task, controller.signal), event => {
      if (event.event === "delta") result += event.data.text;
      if (event.event === "vocab" && Array.isArray(event.data?.items)) vocab = event.data.items;
      if (event.event === "wiki_refs" && Array.isArray(event.data?.refs)) wikiRefs = event.data.refs;
      if (event.event === "done") {
        if (!result) result = event.data.text || "";
        if (!vocab && Array.isArray(event.data?.vocab)) vocab = event.data.vocab;
        if (!wikiRefs && Array.isArray(event.data?.wikiRefs)) wikiRefs = event.data.wikiRefs;
      }
      onEvent?.(event);
    });
    recordHistory(task, result);
    return { text: result, vocab, wikiRefs };
  } finally { clearTimeout(timer); taskController = undefined; publishState(); }
}

async function performTask(task, onEvent) {
  const completed = await performTaskFull(task, onEvent);
  return completed.text;
}
function notify(message) { if (tray) tray.displayBalloon({ title: "琉璃", content: message, noSound: true }); }
async function screenshotAction(action) {
  if (capturingScreen || capturingSelection) return;
  if (taskController || loginController) { show({ type: "notice", message: "请先完成当前任务。" }); return; }
  capturingScreen = true;
  const readingPromise =
    action !== "silent" && preferences.enableContextAwareness && process.platform === "win32"
      ? captureReadingContext({ packaged: app.isPackaged, resourcesPath: process.resourcesPath })
      : Promise.resolve(undefined);
  const previousPanel = window.isVisible(), previousSettings = settingsWindow.isVisible();
  window.hide(); settingsWindow.hide();
  if (clipboardUI?.window && !clipboardUI.window.isDestroyed()) clipboardUI.window.hide();
  try {
    const readingInfo = await readingPromise;
    // Let our own windows leave the desktop before showing live selection.
    await new Promise(resolve => setTimeout(resolve, 50));
    const snapshot = await captureRegion();
    if (!snapshot) {
      if (previousSettings) settingsWindow.show();
      if (previousPanel) show();
      return;
    }
    const payload = imagePayload(snapshot);
    const captureMode = { screenshot: "ocr-translate", ocr: "ocr", latex: "latex" }[action];
    if (action !== "silent" && !quitting) {
      resetSessionPanelSize({ mode: captureMode, hasImage: true, editing: false });
      show({
        type: "capture-pending",
        mode: captureMode,
        image: payload,
        recognizing: action !== "latex",
        readingInfo,
      });
    }
    const copyOCR = action === "silent"
      ? await ocrClipboard({ packaged: app.isPackaged, resourcesPath: process.resourcesPath })
      : undefined;
    let draft = "", localError;
    if (action !== "latex") {
      try { draft = await recognize(snapshot, { packaged: app.isPackaged, resourcesPath: process.resourcesPath }); }
      catch (error) { localError = error; }
    }
    if (quitting) return;
    if (action === "silent") {
      let copied = false;
      if (await copyOCR(draft)) {
        copied = true; notify("已复制（本地 OCR）");
      }
      if (!preferences.enhanceSilentOCR) {
        if (!copied) notify(localError ? "本地 OCR 不可用，请启用模型精修或检查 Windows OCR 语言包。" : draft.trim() ? "剪贴板已改变，保留现有内容。" : "未识别到文字。");
        return;
      }
      const health = await json("/health");
      if (!health.ok || !health.vision) {
        if (!copied) notify("请先登录支持图片的模型，或关闭静默 OCR 模型精修。");
        return;
      }
      const result = await performTask({ mode: "ocr", conversationId: randomUUID(), text: draft || undefined, ...payload, targetLang: preferences.targetLang });
      if (await copyOCR(result)) { notify("已精修并复制"); }
      else if (result.trim()) notify("OCR 已完成；剪贴板已改变，保留现有内容。结果已存入历史。");
      return;
    }
    resetSessionPanelSize({ sourceText: draft, mode: captureMode, hasImage: true, editing: false });
    show({ type: "capture", mode: captureMode, image: payload, text: draft, readingInfo });
  } catch (error) {
    if (quitting) return;
    if (action === "silent") notify(`OCR 失败：${error.message}`);
    else show({ type: "error", message: error.message });
  } finally { capturingScreen = false; }
}
async function openInputPanel() {
  const wasVisible = Boolean(window && !window.isDestroyed() && window.isVisible());
  if (!wasVisible) {
    resetSessionPanelSize({ mode: "translate", editing: true });
  }
  const seq = ++inputContextSeq;
  const fg = !wasVisible ? await rememberForegroundTarget() : undefined;
  if (quitting) return;
  show({ type: "input" });
  if (!wasVisible && preferences.enableContextAwareness && process.platform === "win32" && fg && !fg.isOwn) {
    void captureReadingContext({
      packaged: app.isPackaged,
      resourcesPath: process.resourcesPath,
      targetHwnd: fg.hwnd,
      selfPid: process.pid,
    }).then((readingInfo) => {
      if (quitting || seq !== inputContextSeq || !readingInfo) return;
      if (window && !window.isDestroyed() && window.isVisible()) {
        send(window, "command", { type: "reading-context", readingInfo });
      }
    });
  }
}

function invokeAction(action) {
  if (action === "clipboardHistory") {
    if (capturingScreen || capturingSelection || panelGesture) return;
    return void clipboardUI?.show().catch(error => { if (!quitting) notify(error.message); });
  }
  if (action === "clipboard") return void translateSelection();
  if (action === "input") {
    return void openInputPanel();
  }
  if (["screenshot", "ocr", "latex", "silent"].includes(action)) return void screenshotAction(action);
}
module.exports.screenshotAction = screenshotAction;

function send(target, channel, value) {
  if (target && !target.isDestroyed())
    target.webContents.send(`liuli:${channel}`, value);
}

function broadcast(channel, value) {
  for (const target of [window, settingsWindow]) send(target, channel, value);
  if (channel === "appearance") send(clipboardUI?.window, channel, value);
}
function clipboardStatus(status = clipboardHistory?.status) {
  return { count: 0, bytes: 0, available: false, error: "", ...status,
    enabled: preferences.clipboardEnabled,
    autoPaste: preferences.clipboardAutoPaste,
    recording: Boolean(preferences.clipboardEnabled && status?.recording),
    limit: preferences.clipboardLimit,
    shortcut: preferences.shortcuts.clipboardHistory };
}
function publishClipboardStatus(status) {
  const value = clipboardStatus(status);
  send(settingsWindow, "clipboard-changed", value);
  clipboardUI?.changed(value);
}

function state() {
  return {
    preferences,
    pinned,
    taskRunning: Boolean(taskController),
    loginRunning: Boolean(loginController),
  };
}

function publishState() {
  broadcast("state", state());
}

async function showSettings(section = "general") {
  if (!settingsWindow || settingsWindow.isDestroyed()) return;
  if (settingsWindow.isMinimized()) settingsWindow.restore();
  if (clipboardUI?.window && !clipboardUI.window.isDestroyed()) clipboardUI.window.hide();
  settingsWindow.show();
  settingsWindow.focus();
  send(settingsWindow, "command", { type: "section", section });
}

function bindShortcuts(shortcuts) {
  globalShortcut.unregisterAll();
  const failed = [];
  for (const [name, key] of Object.entries(shortcuts)) {
    if (!globalShortcut.register(key, () => invokeAction(name))) {
      failed.push(key);
    }
  }
  if (failed.length) throw new Error(`快捷键 ${failed.join("、")} 已被其他程序占用，请换一个组合。`);
}

async function savePreferences(patch) {
  if (!patch || typeof patch !== "object") throw new Error("设置值无效。");
  const merged = {
    ...preferences,
    ...patch,
    shortcuts: { ...preferences.shortcuts, ...patch.shortcuts },
  };
  const wiki = normalizeWikiPreferences(merged, patch);
  const next = { ...merged, ...wiki };
  if (
    !["auto", "zh", "en", "ja", "ko", "fr", "de", "zh-TW"].includes(next.targetLang) ||
    !["compact", "standard", "comfortable"].includes(next.panelFontScale) ||
    typeof next.hideOnBlur !== "boolean" || typeof next.enhanceSilentOCR !== "boolean" ||
    typeof next.enableDictionaryHighlight !== "boolean" ||
    typeof next.enableContextAwareness !== "boolean" ||
    typeof next.wikiRoot !== "string" || typeof next.defaultWikiRoot !== "string" ||
    !["system", "light", "dark"].includes(next.theme)
    || typeof next.clipboardEnabled !== "boolean"
    || typeof next.clipboardAutoPaste !== "boolean"
    || ![100, 500, 1000].includes(next.clipboardLimit)
  )
    throw new Error("设置值无效。");
  const keys = Object.values(next.shortcuts);
  if (
    keys.length !== Object.keys(defaultShortcuts).length ||
    Object.keys(next.shortcuts).some(key => !(key in defaultShortcuts)) ||
    keys.some(
      (key) =>
        typeof key !== "string" ||
        !/^(?:(?:Alt|Control|Ctrl|Shift|Super|CommandOrControl)\+)+(?:[A-Z0-9]|F\d{1,2}|Space)$/i.test(
          key,
        ),
    ) ||
    new Set(keys.map(key => { const parts = key.toLowerCase().replace(/ctrl/g, "control").split("+"); const letter = parts.pop(); return parts.sort().join("+") + "+" + letter; })).size !== keys.length
  )
    throw new Error("请为各项操作设置不同的组合快捷键，例如 Alt+A。");
  const previous = preferences;
  const shortcutsChanged =
    JSON.stringify(next.shortcuts) !== JSON.stringify(previous.shortcuts);
  try {
    if (shortcutsChanged) bindShortcuts(next.shortcuts);
    await fs.writeFile(
      path.join(app.getPath("userData"), "preferences.json"),
      JSON.stringify(next),
    );
    preferences = next;
    if (previous.theme !== next.theme) {
      nativeTheme.themeSource = next.theme;
      applyAppearance();
    } else if (previous.panelFontScale !== next.panelFontScale) {
      broadcast("appearance", appearance());
    }
  } catch (error) {
    if (shortcutsChanged) {
      try {
        bindShortcuts(previous.shortcuts);
      } catch {}
    }
    throw error;
  }
  if (clipboardHistory && (previous.clipboardEnabled !== next.clipboardEnabled || previous.clipboardLimit !== next.clipboardLimit))
    await clipboardHistory.request("configure", { enabled: next.clipboardEnabled, limit: next.clipboardLimit }).catch(() => {});
  publishClipboardStatus();
  publishState();
  return state();
}

async function api(route, body, signal) {
  if (daemonFailure) throw new Error(daemonFailure);
  const base = await ready;
  if (daemonFailure) throw new Error(daemonFailure);
  return fetch(`${base}${route}`, {
    method: body === undefined ? "GET" : "POST",
    headers: {
      Authorization: `Bearer ${token}`,
      "Content-Type": "application/json",
    },
    body: body === undefined ? undefined : JSON.stringify(body),
    signal: signal || AbortSignal.timeout(20_000),
  });
}

async function json(route, body) {
  const response = await api(route, body);
  const result = await response.json();
  if (!response.ok) throw new Error(result.error || `HTTP ${response.status}`);
  return result;
}

function handle(name, callback, roles = ["panel", "settings"]) {
  ipcMain.handle(`liuli:${name}`, (event, ...args) => {
    const owner =
      event.sender === window?.webContents
        ? window
        : event.sender === settingsWindow?.webContents
          ? settingsWindow
          : event.sender === clipboardUI?.window?.webContents ? clipboardUI.window : null;
    const role = owner === window ? "panel" : owner === settingsWindow ? "settings" : "clipboard";
    if (
      !owner ||
      event.senderFrame !== owner.webContents.mainFrame ||
      !roles.includes(role)
    )
      throw new Error("Invalid sender");
    return callback(...args);
  });
}

function imagePayload(image) {
  if (image.isEmpty())
    throw new Error("剪贴板里没有图片。请先按 Win+Shift+S 截图，再粘贴截图。");
  let target = image;
  const size = image.getSize();
  const maxEdge = 1920;
  if (size.width > maxEdge || size.height > maxEdge) {
    const scale = maxEdge / Math.max(size.width, size.height);
    target = image.resize({
      width: Math.max(1, Math.round(size.width * scale)),
      height: Math.max(1, Math.round(size.height * scale)),
      quality: "good",
    });
  }
  const png = target.toPNG();
  if (png.length > 12 * 1024 * 1024)
    throw new Error("图片过大，请选取较小区域（PNG 不超过 12 MB）。");
  return { imageBase64: png.toString("base64"), mimeType: "image/png" };
}

function popupPanelMenu(params = {}) {
  const template = panelMenuTemplate({ editable: params.isEditable, selectedText: params.selectionText,
    action: (action, value) => send(window, "command", { type: "panel-action", action, value }),
    capture: action => void screenshotAction(action), settings: () => void showSettings(),
    clipboard: () => invokeAction("clipboardHistory") });
  Menu.buildFromTemplate(template).popup({ window });
}

function registerIPC() {
  handle("panel-menu", () => popupPanelMenu(), ["panel"]);
  handle("state", () => state());
  handle("appearance", () => appearance(), ["panel", "settings", "clipboard"]);
  handle("clipboard-status", () => clipboardStatus(), ["panel", "settings", "clipboard"]);
  handle("clipboard-query", async query => {
    if (typeof query !== "string" || query.length > 1000) throw new Error("无效搜索内容。");
    const result = await clipboardHistory.request("query", query);
    clipboardUI.fit(result.entries.length);
    return { ...result, status: clipboardStatus(result.status) };
  }, ["clipboard"]);
  handle("clipboard-show", () => clipboardUI.show());
  handle("clipboard-hide", () => clipboardUI.hide(), ["clipboard"]);
  handle("clipboard-use", (id, options) => clipboardUI.use(id, options), ["clipboard"]);
  handle("clipboard-remove", id => clipboardHistory.request("remove", id), ["clipboard"]);
  handle("clipboard-clear", () => clipboardHistory.request("clear"), ["clipboard", "settings"]);
  const queuePreferences = (patch) => {
    const pending = preferenceWrites.then(() => savePreferences(patch));
    preferenceWrites = pending.catch(() => {});
    return pending;
  };
  handle("clipboard-recording", enabled => {
    if (typeof enabled !== "boolean") throw new Error("无效记录设置。");
    return queuePreferences({ clipboardEnabled: enabled });
  }, ["clipboard", "settings"]);
  handle("capture", action => { if (!["screenshot", "ocr", "latex", "silent"].includes(action)) throw new Error("无效截图操作。"); return screenshotAction(action); });
  handle("history", () => history);
  handle("history-restore", id => {
    const entry = history.find(item => item.id === id);
    if (entry) {
      resetSessionPanelSize({
        sourceText: entry.source,
        resultText: entry.result,
        mode: entry.mode,
        editing: false,
      });
      show({ type: "history", entry });
    }
  }, ["settings", "panel"]);
  handle("history-clear", async () => {
    history = [];
    const pending = historyWrites.then(() => fs.writeFile(path.join(app.getPath("userData"), "history.json"), "[]"));
    historyWrites = pending.catch(() => {});
    await pending;
    broadcast("history", history);
  }, ["settings"]);
  handle("preferences", (patch) => queuePreferences(patch), ["settings"]);
  handle("show-settings", (section) => showSettings(section), ["panel", "settings", "clipboard"]);
  handle("show-panel", () => openInputPanel());
  handle("hide-panel", () => hidePanel(true), ["panel"]);
  handle("close-settings", () => settingsWindow.close(), ["settings"]);
  handle("quit", () => app.quit(), ["settings"]);
  handle("panel-resize-start", (edge, cursor) => {
    if (!["move", "n", "s", "e", "w", "ne", "nw", "se", "sw"].includes(edge)) throw new Error("Invalid resize edge");
    if (!cursor || ![cursor.x, cursor.y].every(value => Number.isFinite(value) && Math.abs(value) < 1e7)) return;
    beginPanelGesture(edge, cursor);
  }, ["panel"]);
  handle("panel-resize-drag", (cursor) => {
    if (!panelGesture) return;
    if (!cursor || ![cursor.x, cursor.y].every(value => Number.isFinite(value) && Math.abs(value) < 1e7)) return;
    const { bounds, edge, area } = panelGesture;
    if (edge === "move") {
      const x = Math.round(bounds.x + cursor.x - panelGesture.cursor.x);
      const y = Math.round(bounds.y + cursor.y - panelGesture.cursor.y);
      const current = window.getBounds();
      if (current.x !== x || current.y !== y) window.setPosition(x, y);
      return;
    }
    applyManualBounds(fromEdge(bounds, edge, { x: cursor.x - panelGesture.cursor.x, y: cursor.y - panelGesture.cursor.y }, area), area, /[ns]/.test(edge));
  }, ["panel"]);
  handle("panel-resize-end", () => endPanelGesture(), ["panel"]);
  handle("panel-resize-step", (dx, dy) => {
    if (![dx, dy].every(value => Number.isFinite(value) && Math.abs(value) <= 50)) return;
    const bounds = window.getBounds();
    applyManualBounds({ ...bounds, width: (manualPanelSize?.width || bounds.width) + dx,
      height: bounds.height + dy }, screen.getDisplayMatching(bounds).workArea, dy !== 0);
    return persistPanelSize();
  }, ["panel"]);
  handle(
    "panel-resize-reset",
    (nextAutoWidth) => {
      panelGesture = undefined;
      manualPanelSize = undefined;
      if (Number.isFinite(nextAutoWidth) && nextAutoWidth >= MIN_PANEL_WIDTH) {
        autoPanelWidth = Math.round(nextAutoWidth);
      }
      const area = screen.getDisplayMatching(window.getBounds()).workArea;
      fitPanel(area);
    },
    ["panel"],
  );
  handle(
    "resize-panel",
    (height, nextAutoWidth) => {
      if (!Number.isFinite(height) || panelGesture) return;
      if (Number.isFinite(nextAutoWidth) && nextAutoWidth >= MIN_PANEL_WIDTH) {
        autoPanelWidth = Math.round(nextAutoWidth);
      }
      const area = screen.getDisplayMatching(window.getBounds()).workArea;
      const bounds = window.getBounds();
      const targetWidth = Math.max(
        MIN_PANEL_WIDTH,
        Math.min(manualPanelSize?.width || autoPanelWidth || STANDARD_PANEL_WIDTH, area.width - 24),
      );
      const nextHeight = Math.min(Math.max(Math.ceil(height), 140), heightLimit(manualPanelSize?.height, area));
      if (Math.abs(bounds.height - nextHeight) > 2 || Math.abs(bounds.width - targetWidth) > 2)
        setPanelSize(targetWidth, nextHeight);
      const finalWidth = Math.abs(bounds.width - targetWidth) > 2 ? targetWidth : bounds.width;
      const nextX = Math.max(area.x + 12, Math.min(bounds.x, area.x + area.width - finalWidth - 12));
      const nextY = Math.max(area.y + 12, Math.min(bounds.y, area.y + area.height - nextHeight - 12));
      if (nextX !== bounds.x || nextY !== bounds.y) window.setPosition(nextX, nextY);
    },
    ["panel"],
  );
  handle(
    "choose-wiki",
    async () => {
      const result = await dialog.showOpenDialog(settingsWindow, {
        properties: ["openDirectory"],
        title: "选择本地 Wiki 目录",
      });
      return result.canceled ? null : result.filePaths[0];
    },
    ["settings"],
  );
  handle("health", () => json("/health"));
  handle("providers", () => json("/v1/providers"));
  handle("models", () => json("/v1/models"));
  handle(
    "model",
    async (id) => {
      if (taskController || loginController)
        throw new Error("请先停止当前任务或完成登录。");
      if (typeof id !== "string" || !id) throw new Error("请选择模型。");
      const result = await json("/v1/model", { id });
      await fs.writeFile(
        path.join(app.getPath("userData"), "model.json"),
        JSON.stringify({ id }),
      );
      broadcast("changed");
      return result;
    },
    ["settings", "panel"],
  );
  handle(
    "task",
    ({ requestId, ...task }) => performTaskFull(task, event => send(window, "task-event", { ...event, requestId })),
    ["panel"],
  );
  handle("abort", async () => {
    taskController?.abort();
    await json("/v1/abort", {});
  });
  handle(
    "login",
    async (login) => {
      if (taskController || loginController)
        throw new Error("已有任务正在进行。");
      const controller = new AbortController();
      loginController = controller;
      publishState();
      const timer = setTimeout(() => controller.abort(), 600_000);
      try {
        await consumeSSE(
          await api("/v1/auth/login", login, controller.signal),
          (event) => {
            send(settingsWindow, "login-event", event);
          },
        );
      } finally {
        clearTimeout(timer);
        loginController = undefined;
        publishState();
        broadcast("changed");
      }
    },
    ["settings"],
  );
  handle("cancel-login", async () => {
    loginController?.abort();
    await json("/v1/auth/cancel", {});
  });
  handle("answer", (id, value) => json("/v1/auth/answer", { id, value }));
  handle(
    "logout",
    async (providerId) => {
      if (taskController || loginController)
        throw new Error("请先停止当前任务或完成登录。");
      const result = await json("/v1/auth/logout", { providerId });
      broadcast("changed");
      return result;
    },
    ["settings"],
  );
  handle("clipboard-text", () => clipboard.readText());
  handle("clipboard-image", async () => {
    for (const item of await clipboard.read()) {
      const type = item.types.find((value) => value.startsWith("image/"));
      if (!type) continue;
      const blob = await item.getType(type);
      if (blob.size > 12 * 1024 * 1024)
        throw new Error("图片文件不能超过 12 MB。");
      return imagePayload(
        nativeImage.createFromBuffer(Buffer.from(await blob.arrayBuffer())),
      );
    }
    throw new Error("剪贴板里没有图片。可按 Alt+S 框选截图，或复制图片后粘贴。");
  });
  handle("choose-image", async () => {
    panelDialogOpen = true;
    try {
      const result = await dialog.showOpenDialog(window, {
        title: "选择翻译 / OCR 图片",
        properties: ["openFile"],
        filters: [
          { name: "图片", extensions: ["png", "jpg", "jpeg", "webp", "bmp"] },
        ],
      });
      if (result.canceled) return null;
      const file = result.filePaths[0];
      if ((await fs.stat(file)).size > 12 * 1024 * 1024)
        throw new Error("图片文件不能超过 12 MB。");
      return imagePayload(nativeImage.createFromPath(file));
    } finally {
      panelDialogOpen = false;
      window.focus();
    }
  });
  handle("copy", (text) => {
    if (typeof text === "string") return clipboard.writeText(text);
  });
  handle(
    "pin",
    (value) => {
      pinned = Boolean(value);
      publishState();
      return pinned;
    },
    ["panel"],
  );
  handle("open-external", (value) => {
    const url = new URL(value);
    if (!["http:", "https:"].includes(url.protocol))
      throw new Error("仅支持 HTTP(S) 链接。");
    return shell.openExternal(url.href);
  });
  handle("open-path", async (fullPath) => {
    if (typeof fullPath !== "string" || !path.isAbsolute(fullPath)) {
      throw new Error("无效的本地文件路径。");
    }
    const resolved = path.resolve(fullPath);
    if (!/\.(?:md|markdown|txt)$/i.test(resolved)) {
      throw new Error("仅允许打开知识库内的 Markdown / 文本笔记文件。");
    }
    const roots = Array.isArray(preferences.wikiRoots) ? preferences.wikiRoots : [];
    const allowed = roots.some((root) => {
      const base = path.resolve(expandHomePath(root));
      const rel = path.relative(base, resolved);
      return rel !== "" && !rel.startsWith("..") && !path.isAbsolute(rel);
    });
    if (!allowed) {
      throw new Error("文件不在已挂载的 Wiki 知识库目录中。");
    }
    const err = await shell.openPath(resolved);
    if (err) throw new Error(err);
    return { ok: true };
  }, ["panel", "settings"]);
  handle("wiki-capture", async (payload) => {
    const response = await api("/v1/wiki/capture", payload, AbortSignal.timeout(120_000));
    const result = await response.json();
    if (!response.ok) throw new Error(result.error || `HTTP ${response.status}`);
    return result;
  }, ["panel"]);
  handle("updater-status", () => updater.getStatus(), ["panel", "settings"]);
  handle("updater-check", () => updater.checkForUpdates(), ["panel", "settings"]);
  handle("updater-install", () => updater.installUpdate(), ["panel", "settings"]);
}

async function resolveAgentDir() {
  if (process.env.PI_CODING_AGENT_DIR && process.env.PI_CODING_AGENT_DIR.trim()) {
    return process.env.PI_CODING_AGENT_DIR.trim();
  }
  const target = path.join(os.homedir(), ".liuli", "agent");
  const legacy = path.join(os.homedir(), ".pi", "agent");
  await fs.mkdir(target, { recursive: true, mode: 0o700 }).catch(() => {});
  for (const name of ["auth.json", "models.json", "settings.json"]) {
    const dst = path.join(target, name);
    const src = path.join(legacy, name);
    try {
      await fs.access(dst);
    } catch {
      await fs.copyFile(src, dst).then(() => fs.chmod(dst, 0o600)).catch(() => {});
    }
  }
  return target;
}

async function startDaemon() {
  let preferred;
  try {
    preferred = JSON.parse(
      await fs.readFile(
        path.join(app.getPath("userData"), "model.json"),
        "utf8",
      ),
    ).id;
  } catch {}
  const agentDir = await resolveAgentDir();
  const daemonDir = app.isPackaged
    ? path.join(process.resourcesPath, "daemon")
    : path.join(__dirname, "..", "daemon");
  daemon = utilityProcess.fork(path.join(__dirname, "daemon-entry.cjs"), [], {
    cwd: daemonDir,
    stdio: "pipe",
    serviceName: "Liuli translation daemon",
    env: {
      ...process.env,
      PI_CODING_AGENT_DIR: agentDir,
      LIULI_TOKEN: token,
      LIULI_PORT: "0",
      LIULI_DESKTOP_DAEMON: daemonDir,
      ...(preferred && !process.env.LIULI_MODEL
        ? { LIULI_MODEL: preferred }
        : {}),
    },
  });
  let logs = "";
  const startupTimer = setTimeout(() => {
    daemonFailure = "后端启动超时，请退出琉璃后重试。";
    rejectDaemon(new Error(daemonFailure));
  }, 90_000);
  for (const stream of [daemon.stdout, daemon.stderr])
    stream.on("data", (chunk) => {
      logs = (logs + chunk.toString()).slice(-8000);
      const match = logs.match(/\[liuli\] (http:\/\/127\.0\.0\.1:\d+)/);
      if (match && !daemonUrl) {
        daemonUrl = match[1];
        clearTimeout(startupTimer);
        resolveDaemon(daemonUrl);
        void json("/health").catch(() => {});
      }
    });
  daemon.on("exit", (code) => {
    clearTimeout(startupTimer);
    if (quitting) return;
    daemonFailure = `翻译后端已退出（${code}），请退出琉璃后重新打开。`;
    console.error(logs);
    rejectDaemon(new Error(daemonFailure));
    window?.webContents.send("liuli:command", {
      type: "error",
      message: daemonFailure,
    });
  });
}

if (!app.requestSingleInstanceLock()) app.quit();
else {
  app.on("second-instance", () => void showSettings());
  app
    .whenReady()
    .then(async () => {
      app.setAppUserModelId("app.liuli.desktop");
      Menu.setApplicationMenu(null);
      try {
        const savedHistory = JSON.parse(await fs.readFile(path.join(app.getPath("userData"), "history.json"), "utf8"));
        if (Array.isArray(savedHistory)) history = savedHistory.filter(item => item && typeof item.source === "string" && typeof item.result === "string").slice(0, 40);
      } catch {}
      try {
        const saved = JSON.parse(
          await fs.readFile(
            path.join(app.getPath("userData"), "preferences.json"),
            "utf8",
          ),
        );
        preferences = {
          ...preferences,
          ...saved,
          shortcuts: { ...preferences.shortcuts, ...saved.shortcuts },
        };
      } catch {}
      if (!["system", "light", "dark"].includes(preferences.theme)) preferences.theme = "system";
      if (!["compact", "standard", "comfortable"].includes(preferences.panelFontScale)) preferences.panelFontScale = "standard";
      if (typeof preferences.enableDictionaryHighlight !== "boolean") preferences.enableDictionaryHighlight = true;
      if (typeof preferences.enableContextAwareness !== "boolean") preferences.enableContextAwareness = true;
      if (typeof preferences.clipboardEnabled !== "boolean") preferences.clipboardEnabled = true;
      if (typeof preferences.clipboardAutoPaste !== "boolean") preferences.clipboardAutoPaste = true;
      if (![100, 500, 1000].includes(preferences.clipboardLimit)) preferences.clipboardLimit = 500;
      try {
        Object.assign(preferences, normalizeWikiPreferences(preferences));
      } catch {
        preferences.wikiRoots = [];
        preferences.defaultWikiRoot = "";
        preferences.wikiRoot = "";
      }
      nativeTheme.themeSource = preferences.theme;
      // Purge any legacy persisted manual panel dimensions so smart sizing always starts clean.
      await fs.rm(path.join(app.getPath("userData"), "panel-size.json"), { force: true }).catch(() => {});
      settingsWindow = new BrowserWindow({
        title: "琉璃 · 设置",
        width: 640,
        height: 560,
        minWidth: 580,
        minHeight: 460,
        backgroundColor: nativeTheme.shouldUseDarkColors ? "#252527" : "#f3f3f5",
        icon: iconPath,
        show: false,
        webPreferences: {
          preload: path.join(__dirname, "preload.cjs"),
          nodeIntegration: false,
          contextIsolation: true,
          sandbox: true,
        },
      });
      window = new BrowserWindow(
        floatingWindowOptions({
          title: "琉璃 Liuli",
          width: STANDARD_PANEL_WIDTH,
          height: 330,
          minWidth: MIN_PANEL_WIDTH,
          minHeight: 140,
          icon: iconPath,
          preload: path.join(__dirname, "preload.cjs"),
        }),
      );
      panelChrome = attachFloatingChrome(window, {
        screen,
        windowChrome,
        allowUserResize: true,
        onMoved: () => {
          if (window.isDestroyed() || panelGesture) return;
          fitPanel(screen.getDisplayMatching(window.getBounds()).workArea);
        },
      });
      for (const target of [window, settingsWindow]) {
        target.webContents.setWindowOpenHandler(() => ({ action: "deny" }));
        target.webContents.on("will-navigate", (event) =>
          event.preventDefault(),
        );
        target.webContents.session.setPermissionRequestHandler(
          (_contents, _permission, callback) => callback(false),
        );
      }
      window.on("blur", () => {
        if (preferences.hideOnBlur && !pinned && !panelDialogOpen && !panelGesture)
          window.hide();
      });
      window.on("hide", () => {
        if (!panelDialogOpen) {
          manualPanelSize = undefined;
          autoPanelWidth = STANDARD_PANEL_WIDTH;
        }
      });
      window.webContents.on("context-menu", (_event, params) => popupPanelMenu(params));
      // Windows can take the outermost pixels before Chromium receives a
      // pointer event. Treat that native sizing loop as the same gesture.
      window.on("will-resize", (event, requested, details) => {
        const edge = { top:"n", bottom:"s", left:"w", right:"e", "top-left":"nw", "top-right":"ne", "bottom-left":"sw", "bottom-right":"se" }[details.edge];
        if (!edge) return;
        if (panelGesture && !panelGesture.native) { event.preventDefault(); return; }
        if (!panelGesture) beginPanelGesture(edge, undefined, true);
        const { bounds, area } = panelGesture;
        const delta = { x: edge.includes("w") ? requested.x - bounds.x : requested.x + requested.width - bounds.x - bounds.width,
          y: edge.includes("n") ? requested.y - bounds.y : requested.y + requested.height - bounds.y - bounds.height };
        const next = fromEdge(bounds, edge, delta, area);
        panelGesture.changed = true;
        manualPanelSize = { width: next.width, height: /[ns]/.test(edge) ? next.height : manualPanelSize?.height || 640 };
        if (["x", "y", "width", "height"].some(key => next[key] !== requested[key])) {
          event.preventDefault(); window.setBounds(next); applyPanelShape();
        }
      });
      window.on("resized", () => {
        if (panelGesture?.native) void Promise.resolve(endPanelGesture()).catch(error => console.error("[liuli] panel size:", error.message));
      });
      screen.on("display-metrics-changed", () => fitPanel(screen.getDisplayMatching(window.getBounds()).workArea));
      window.on("close", (event) => {
        if (!quitting && tray) {
          event.preventDefault();
          window.hide();
        }
      });
      settingsWindow.on("close", (event) => {
        if (quitting) return;
        event.preventDefault();
        loginController?.abort();
        send(settingsWindow, "command", { type: "clear-secrets" });
        settingsWindow.hide();
      });
      if (process.env.LIULI_CLIPBOARD_MONITOR !== "0") {
        clipboardHistory = new ClipboardHistory({ directory: path.join(app.getPath("userData"), "clipboard-history"),
          enabled: preferences.clipboardEnabled, limit: preferences.clipboardLimit, onChanged: publishClipboardStatus });
      }
      clipboardUI = new ClipboardWindow({ history: clipboardHistory,
        chrome: windowChrome, primaryWindows: () => [window, settingsWindow],
        quitting: () => quitting, autoPaste: () => preferences.clipboardAutoPaste,
        onFallback: (reason) => {
          if (quitting) return;
          notify(reason === "password"
            ? "已复制到剪贴板（密码框请手动粘贴）"
            : "已复制到剪贴板（终端/隐私应用需手动粘贴）");
        } });
      updater = new DesktopUpdater({
        currentVersion: app.getVersion(),
        isPackaged: app.isPackaged,
        autoPrestage: app.isPackaged,
        exePath: process.execPath,
        fetchImpl: typeof net?.fetch === "function" ? (url, init) => net.fetch(url, init) : globalThis.fetch,
        quitApp: () => app.quit(),
        onChange: (status) => broadcast("updater", status),
      });
      module.exports.clipboardHistory = clipboardHistory;
      module.exports.clipboardUI = clipboardUI;
      module.exports.updater = updater;
      registerIPC();
      applyAppearance();
      nativeTheme.on("updated", applyAppearance);
      const rawTrayImg = nativeImage.createFromPath(path.join(__dirname, "renderer", "tray-icon.png"));
      const trayImg = (rawTrayImg.isEmpty() ? nativeImage.createFromPath(iconPath) : rawTrayImg).resize({ width: 20, height: 20 });
      tray = new Tray(trayImg);
      tray.setToolTip("琉璃 Liuli · 翻译与 OCR");
      tray.setContextMenu(
        Menu.buildFromTemplate([
          { label: "输入翻译", click: () => void openInputPanel() },
          { label: "划词翻译", click: () => void translateSelection() },
          { label: "截图翻译", click: () => invokeAction("screenshot") },
          { label: "截图 OCR", click: () => invokeAction("ocr") },
          { label: "公式转 LaTeX", click: () => invokeAction("latex") },
          { label: "静默 OCR", click: () => invokeAction("silent") },
          { label: "剪贴板历史", click: () => invokeAction("clipboardHistory") },
          { type: "separator" },
          { label: "检查更新…", click: () => { void showSettings("about"); void updater?.checkForUpdates(); } },
          { label: "设置…", click: () => void showSettings() },
          { label: "退出", click: () => app.quit() },
        ]),
      );
      tray.on("click", () => tray.popUpContextMenu());
      module.exports.tray = tray;
      let shortcutWarning;
      try {
        bindShortcuts(preferences.shortcuts);
      } catch (error) {
        shortcutWarning = error.message;
      }
      await Promise.all([
        window.loadFile(path.join(__dirname, "renderer", "panel.html")),
        settingsWindow.loadFile(
          path.join(__dirname, "renderer", "settings.html"),
        ),
      ]);
      window.hide();
      settingsWindow.show();
      if (shortcutWarning)
        send(settingsWindow, "command", {
          type: "notice",
          message: shortcutWarning,
        });
      await startDaemon();
      if (process.env.PI_OFFLINE !== "1") {
        updater?.startAutoCheck();
      }
      setTimeout(() => {
        if (!quitting && clipboardHistory && preferences.clipboardEnabled) {
          void clipboardUI?.create().catch(() => {});
        }
      }, 600).unref?.();
    })
    .catch((error) => {
      dialog.showErrorBox("琉璃启动失败", error.message);
      app.exit(1);
    });
  app.on("window-all-closed", () => {});
  app.on("before-quit", (event) => {
    event.preventDefault();
    if (quitting) return;
    quitting = true;
    panelChrome?.clearMoveTimer();
    updater?.stopAutoCheck();
    windowChrome?.close();
    cancelCapture();
    globalShortcut.unregisterAll();
    taskController?.abort();
    loginController?.abort();
    const timer = setTimeout(() => {
      daemon?.kill();
      void clipboardHistory?.worker?.terminate();
      app.exit(0);
    }, 3000);
    const daemonStopped = new Promise(resolve => {
      if (!daemon?.pid) return resolve();
      daemon.once("exit", resolve);
      try { daemon.postMessage("shutdown"); } catch { resolve(); }
    });
    void Promise.allSettled([daemonStopped, clipboardHistory?.close(), preferenceWrites, historyWrites, sizeWrites]).then(() => {
      clearTimeout(timer);
      app.exit(0);
    });
  });
}
