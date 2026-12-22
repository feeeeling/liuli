#!/usr/bin/env node
// Stage a lean, production-only daemon runtime directory for macOS (.app) and Windows (Electron).
// Uses @earendil-works/pi-coding-agent's prebuilt code-split bundle (`dist/bundle/index.js`)
// instead of shipping 7,500+ loose transitive node_modules files (~71 MB -> ~14 MB, ~230 files).

import { cp, mkdir, readdir, readFile, rm, stat, writeFile } from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const daemonRoot = path.join(root, "daemon");

function parseArgs(argv) {
  let dest = "";
  let platform = process.platform;
  let arch = process.arch;
  let entryRel = "index.mjs";
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === "--dest") dest = argv[++i] || "";
    else if (arg === "--platform") platform = argv[++i] || platform;
    else if (arg === "--arch") arch = argv[++i] || arch;
    else if (arg === "--entry") entryRel = argv[++i] || entryRel;
  }
  if (!dest) {
    throw new Error("Usage: node scripts/stage-daemon-runtime.mjs --dest <dir> [--platform darwin|win32] [--arch arm64|x64] [--entry index.mjs|dist/index.mjs]");
  }
  return { dest: path.resolve(dest), platform, arch, entryRel };
}

function shouldKeepRuntimeFile(relPath) {
  if (!relPath) return true;
  const base = path.basename(relPath);
  const lower = base.toLowerCase();
  if (
    lower.endsWith(".map") ||
    lower.endsWith(".d.ts") ||
    lower.endsWith(".d.mts") ||
    lower.endsWith(".d.cts") ||
    /^readme(\..+)?\.md$/i.test(lower) ||
    /^changelog(\..+)?\.md$/i.test(lower) ||
    /^history(\..+)?\.md$/i.test(lower)
  ) {
    return false;
  }
  const parts = relPath.split(path.sep);
  if (parts.includes("test") || parts.includes("tests") || parts.includes("docs") || parts.includes("benchmarks")) {
    return false;
  }
  return true;
}

async function exists(p) {
  try {
    await stat(p);
    return true;
  } catch {
    return false;
  }
}

async function copyFiltered(src, dst) {
  if (!(await exists(src))) return;
  await mkdir(path.dirname(dst), { recursive: true });
  await cp(src, dst, {
    recursive: true,
    filter: (item) => {
      const rel = path.relative(src, item);
      return shouldKeepRuntimeFile(rel);
    },
  });
}

const { dest, platform, arch, entryRel } = parseArgs(process.argv.slice(2));
const srcNm = path.join(daemonRoot, "node_modules");
const dstNm = path.join(dest, "node_modules");

await rm(dest, { recursive: true, force: true });
await mkdir(dstNm, { recursive: true });

// 1. Copy compiled Liuli daemon entry and package.json
const dstEntry = path.join(dest, entryRel);
await mkdir(path.dirname(dstEntry), { recursive: true });
await cp(path.join(daemonRoot, "dist", "index.mjs"), dstEntry);
await cp(path.join(daemonRoot, "package.json"), path.join(dest, "package.json"));

// 2. Stage @earendil-works/pi-coding-agent pointing directly to its prebuilt code-split ESM bundle
const srcPi = path.join(srcNm, "@earendil-works", "pi-coding-agent");
const dstPi = path.join(dstNm, "@earendil-works", "pi-coding-agent");
await mkdir(dstPi, { recursive: true });

const piPkg = JSON.parse(await readFile(path.join(srcPi, "package.json"), "utf8"));
piPkg.main = "./dist/bundle/index.js";
piPkg.exports = {
  ".": { import: "./dist/bundle/index.js" },
  "./rpc-entry": { import: "./dist/bundle/rpc-entry.js" },
};
await writeFile(path.join(dstPi, "package.json"), JSON.stringify(piPkg, null, 2) + "\n", "utf8");

await copyFiltered(path.join(srcPi, "dist", "bundle"), path.join(dstPi, "dist", "bundle"));
await copyFiltered(path.join(srcPi, "dist", "modes", "interactive", "theme"), path.join(dstPi, "dist", "modes", "interactive", "theme"));
await copyFiltered(path.join(srcPi, "dist", "modes", "interactive", "assets"), path.join(dstPi, "dist", "modes", "interactive", "assets"));
await copyFiltered(path.join(srcPi, "schemas"), path.join(dstPi, "schemas"));
await copyFiltered(
  path.join(srcPi, "node_modules", "@silvia-odwyer", "photon-node"),
  path.join(dstPi, "node_modules", "@silvia-odwyer", "photon-node"),
);

// 3. Stage platform-specific native addons if present (@earendil-works/pi-tui & @mariozechner/clipboard-*)
const srcTui = path.join(srcNm, "@earendil-works", "pi-tui");
if (await exists(srcTui)) {
  const dstTui = path.join(dstNm, "@earendil-works", "pi-tui");
  await mkdir(dstTui, { recursive: true });
  await cp(path.join(srcTui, "package.json"), path.join(dstTui, "package.json"));
  const osDir = platform === "win32" ? "win32" : platform === "darwin" ? "darwin" : "linux";
  const prebuildName = `${osDir}-${arch}`;
  await copyFiltered(
    path.join(srcTui, "native", osDir, "prebuilds", prebuildName),
    path.join(dstTui, "native", osDir, "prebuilds", prebuildName),
  );
}

const marioScope = path.join(srcNm, "@mariozechner");
if (await exists(marioScope)) {
  for (const name of await readdir(marioScope)) {
    if (name.startsWith(`clipboard-${platform}-${arch}`)) {
      await copyFiltered(path.join(marioScope, name), path.join(dstNm, "@mariozechner", name));
    }
  }
}

// 4. Stage minimal external runtime packages referenced by daemon & pi-coding-agent bundle
for (const pkgName of ["undici", "quickjs-wasi"]) {
  await copyFiltered(path.join(srcNm, pkgName), path.join(dstNm, pkgName));
}
