const path = require("node:path");
const { execFile } = require("node:child_process");

// The native helper compares the sequence and writes while holding the clipboard.
// Once a user copy wins, neither the draft nor the final result may overwrite it.
async function beginOCRCopy(command) {
  let expected = await command([]);
  return async text => {
    if (expected === null || !text.trim()) return false;
    expected = await command([String(expected)], text);
    return expected !== null;
  };
}

function ocrClipboard({ packaged, resourcesPath }) {
  const helper = packaged ? path.join(resourcesPath, "ClipboardMonitor.exe")
    : path.join(__dirname, "native", "bin", "ClipboardMonitor.exe");
  return beginOCRCopy((args, text) => new Promise((resolve, reject) => {
    const child = execFile(helper, ["--ocr", ...args], { windowsHide: true, timeout: 5000 },
      (error, stdout) => {
        if (error) return reject(error);
        const value = stdout.trim();
        resolve(/^\d+$/.test(value) ? value : null);
      });
    child.stdin.on("error", reject);
    child.stdin.end(text);
  }));
}
module.exports = { beginOCRCopy, ocrClipboard };
