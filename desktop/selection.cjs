const { execFile } = require("node:child_process");
const path = require("node:path");
const { promisify } = require("node:util");

function helperPath(packaged, resourcesPath) {
  return packaged
    ? path.join(resourcesPath, "SelectionCapture.exe")
    : path.join(__dirname, "native", "bin", "SelectionCapture.exe");
}

function formatReading(reading) {
  if (!reading || typeof reading !== "object") return undefined;
  const title = String(reading.windowTitle || "").trim();
  const app = String(reading.appName || "").trim();
  if (
    title === "琉璃 Liuli" ||
    title.startsWith("琉璃 · ") ||
    app.toLowerCase() === "liuli" ||
    app === "琉璃"
  ) {
    return undefined;
  }
  const lines = [];
  if (reading.appName) lines.push(`应用：${reading.appName}`);
  if (reading.windowTitle) lines.push(`窗口：${reading.windowTitle}`);
  if (reading.url) lines.push(`网址：${reading.url}`);
  if (reading.nearbyText) lines.push(`选区周边段落：\n${reading.nearbyText}`);
  if (!lines.length) return undefined;
  const shortTitle = reading.windowTitle
    ? reading.windowTitle.length > 26
      ? `${reading.windowTitle.slice(0, 26)}…`
      : reading.windowTitle
    : "";
  const badge =
    reading.appName && shortTitle
      ? `${reading.appName} · ${shortTitle}`
      : reading.appName || shortTitle;
  return { formatted: lines.join("\n"), badge };
}

async function captureSelection({ packaged = false, resourcesPath, copyOnly = false } = {}) {
  const helper = helperPath(packaged, resourcesPath);
  const { stdout } = await promisify(execFile)(helper, copyOnly ? ["--copy-only"] : [], {
    windowsHide: true, timeout: 5000, maxBuffer: 1024 * 1024, encoding: "utf8",
  });
  const result = JSON.parse(stdout.replace(/^\uFEFF/, ""));
  if (result.error) throw new Error(result.error);
  if (typeof result.text !== "string" || !result.text.trim())
    throw new Error("请先选中文字再按划词快捷键。");
  return { ...result, readingInfo: formatReading(result.reading) };
}

async function captureReadingContext({ packaged = false, resourcesPath, targetHwnd, selfPid = process.pid } = {}) {
  try {
    const helper = helperPath(packaged, resourcesPath);
    const args = ["--context-only"];
    if (targetHwnd && /^[0-9]+$/.test(String(targetHwnd))) {
      args.push(String(targetHwnd), String(selfPid || 0));
    }
    const { stdout } = await promisify(execFile)(helper, args, {
      windowsHide: true, timeout: 1500, maxBuffer: 256 * 1024, encoding: "utf8",
    });
    const result = JSON.parse(stdout.replace(/^\uFEFF/, ""));
    return formatReading(result.reading);
  } catch {
    return undefined;
  }
}

module.exports = { captureSelection, captureReadingContext, formatReading };
