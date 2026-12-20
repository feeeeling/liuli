const path = require("node:path");

const development = new Set([
  ".bin", "@types", "@esbuild", "esbuild", "fsevents", "tsx", "typescript", "undici-types",
]);

function includeRuntimeFile(relative, arch) {
  if (!relative) return true;
  const parts = relative.split(path.sep);
  const last = parts[parts.length - 1] || "";
  const lowerLast = last.toLowerCase();

  if (development.has(parts[0])) return false;
  if (
    relative.endsWith(".map") ||
    relative.endsWith(".d.ts") ||
    relative.endsWith(".d.mts") ||
    relative.endsWith(".d.cts") ||
    /^readme(\..+)?\.md$/i.test(lowerLast) ||
    /^changelog(\..+)?\.md$/i.test(lowerLast) ||
    /^history(\..+)?\.md$/i.test(lowerLast)
  ) {
    return false;
  }

  // Drop raw TypeScript sources in openai and non-runtime docs/examples (e.g. doom.wasm)
  if (parts[0] === "openai" && parts[1] === "src") return false;
  if (
    parts[0] === "@earendil-works" &&
    parts[1] === "pi-coding-agent" &&
    (parts[2] === "docs" || parts[2] === "examples")
  ) {
    return false;
  }

  for (let i = 1; i < parts.length; i++) {
    if (parts[i - 1] === "@esbuild" && parts[i] !== `win32-${arch}`) return false;
    if (
      parts[i - 1] === "@mariozechner" &&
      parts[i].startsWith("clipboard-") &&
      !parts[i].startsWith(`clipboard-win32-${arch}-`)
    ) {
      return false;
    }
    if (parts[i - 1] === "pi-tui" && parts[i] === "native") {
      const osDir = parts[i + 1];
      if (osDir && osDir !== "win32") return false;
      const prebuild = parts[i + 3];
      if (parts[i + 2] === "prebuilds" && prebuild && prebuild !== `win32-${arch}`) {
        return false;
      }
    }
  }
  return true;
}

module.exports = { includeRuntimeFile };
