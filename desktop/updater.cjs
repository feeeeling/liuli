const { spawn, execFile } = require("node:child_process");
const { createHash, randomUUID } = require("node:crypto");
const { createReadStream, createWriteStream } = require("node:fs");
const fs = require("node:fs/promises");
const os = require("node:os");
const path = require("node:path");
const { pipeline } = require("node:stream/promises");
const { promisify } = require("node:util");

const execFileAsync = promisify(execFile);

function parseVersion(raw) {
  if (typeof raw !== "string") return null;
  const trimmed = raw.trim().replace(/^[vV]/, "");
  if (!trimmed) return null;
  const [corePart, prePart = ""] = trimmed.split("-", 2);
  const parts = corePart.split(".");
  if (!parts.length || parts.some((seg) => !/^\d+$/.test(seg))) return null;
  return {
    numbers: parts.map((seg) => Number.parseInt(seg, 10)),
    prerelease: prePart,
    normalized: parts.map((seg) => Number.parseInt(seg, 10)).join(".") + (prePart ? `-${prePart}` : ""),
  };
}

function compareVersions(a, b) {
  const va = parseVersion(a);
  const vb = parseVersion(b);
  if (!va || !vb) throw new Error(`无效版本号：${!va ? a : b}`);
  const len = Math.max(va.numbers.length, vb.numbers.length);
  for (let i = 0; i < len; i++) {
    const na = va.numbers[i] || 0;
    const nb = vb.numbers[i] || 0;
    if (na !== nb) return na > nb ? 1 : -1;
  }
  if (!va.prerelease && vb.prerelease) return 1;
  if (va.prerelease && !vb.prerelease) return -1;
  if (va.prerelease !== vb.prerelease) {
    return va.prerelease.localeCompare(vb.prerelease);
  }
  return 0;
}

function normalizeAssetKey(name) {
  const clean = String(name || "").trim().replace(/^\*/, "");
  const base = path.win32.basename(path.posix.basename(clean));
  return base;
}

function parseSha256Sums(text) {
  const map = new Map();
  if (typeof text !== "string") return map;
  for (const rawLine of text.split(/\r?\n/)) {
    const line = rawLine.trim();
    if (!line || line.startsWith("#")) continue;
    const match = line.match(/^([a-fA-F0-9]{64})\s+\*?(.+)$/);
    if (!match) continue;
    const hash = match[1].toLowerCase();
    const file = normalizeAssetKey(match[2]);
    if (file) map.set(file, hash);
  }
  return map;
}

async function sha256File(filePath) {
  const hash = createHash("sha256");
  await new Promise((resolve, reject) => {
    const stream = createReadStream(filePath);
    stream.on("data", (chunk) => hash.update(chunk));
    stream.on("error", reject);
    stream.on("end", resolve);
  });
  return hash.digest("hex").toLowerCase();
}

async function verifyAssetSha256(filePath, assetName, manifestText) {
  const sums = parseSha256Sums(manifestText);
  if (sums.size === 0) {
    throw new Error("校验清单 SHA256SUMS.txt 为空或格式无效。");
  }
  const key = normalizeAssetKey(assetName);
  const expected = sums.get(key);
  if (!expected) {
    throw new Error(`校验清单中缺少 ${key} 的 SHA-256 记录。`);
  }
  const actual = await sha256File(filePath);
  if (actual !== expected) {
    throw new Error(`安装包 SHA-256 校验失败（期望 ${expected.slice(0, 12)}…，实际 ${actual.slice(0, 12)}…）。`);
  }
  return actual;
}

function summarizeReleaseNotes(body) {
  if (typeof body !== "string" || !body.trim()) return "";
  const lines = body
    .replace(/\r\n/g, "\n")
    .split("\n")
    .map((line) => line.trim())
    .filter((line) => line && !/^#\s+/.test(line));
  const joined = lines.join("\n");
  return joined.length > 480 ? `${joined.slice(0, 480)}…` : joined;
}

function selectWindowsAsset(release, arch = process.arch, electronVersion = process.versions?.electron || "") {
  if (!release || typeof release !== "object") {
    throw new Error("GitHub Release 响应格式无效。");
  }
  const tag = typeof release.tag_name === "string" ? release.tag_name.trim() : "";
  const parsed = parseVersion(tag);
  if (!parsed) throw new Error(`Release 版本标签无效：${tag || "(空)"}`);

  const assets = Array.isArray(release.assets) ? release.assets : [];
  const preferredName = `Liuli-windows-${arch}.zip`.toLowerCase();
  const zipAsset =
    assets.find((item) => String(item?.name || "").toLowerCase() === preferredName) ||
    assets.find((item) => {
      const n = String(item?.name || "").toLowerCase();
      return n.endsWith(".zip") && n.includes("windows") && n.includes("liuli") && !n.includes("delta");
    });
  const cleanElectron = String(electronVersion || "").trim().toLowerCase();
  const deltaName = cleanElectron ? `liuli-delta-windows-${arch}-electron-${cleanElectron}.zip` : "";
  const deltaAsset = deltaName
    ? assets.find((item) => String(item?.name || "").toLowerCase() === deltaName)
    : null;
  const sumsAsset = assets.find(
    (item) => String(item?.name || "").toLowerCase() === "sha256sums.txt",
  );

  return {
    tag,
    version: parsed.normalized,
    releaseUrl:
      typeof release.html_url === "string" && release.html_url
        ? release.html_url
        : "https://github.com/feeeeling/liuli/releases/latest",
    notes: summarizeReleaseNotes(release.body),
    zipAsset: zipAsset
      ? {
          name: String(zipAsset.name),
          url: String(zipAsset.browser_download_url || ""),
          size: Number(zipAsset.size) || 0,
        }
      : null,
    deltaAsset: deltaAsset
      ? {
          name: String(deltaAsset.name),
          url: String(deltaAsset.browser_download_url || ""),
          size: Number(deltaAsset.size) || 0,
        }
      : null,
    sumsAsset: sumsAsset
      ? {
          name: String(sumsAsset.name),
          url: String(sumsAsset.browser_download_url || ""),
        }
      : null,
  };
}

async function nonEmptyFile(filePath) {
  try {
    const stat = await fs.stat(filePath);
    return stat.isFile() && stat.size > 0;
  } catch {
    return false;
  }
}

async function checkAppRootCandidate(candidateDir, exeName = "Liuli.exe") {
  const hasExe = await nonEmptyFile(path.join(candidateDir, exeName));
  const hasAsar = await nonEmptyFile(path.join(candidateDir, "resources", "app.asar"));
  const hasDaemon =
    (await nonEmptyFile(path.join(candidateDir, "resources", "daemon", "dist", "index.mjs"))) ||
    (await nonEmptyFile(path.join(candidateDir, "resources", "daemon", "index.mjs")));
  return hasExe && hasAsar && hasDaemon;
}

async function hydrateWindowsDelta(deltaExtractDir, currentTargetDir, hydratedOutDir, exeName = "Liuli.exe") {
  let deltaRoot = deltaExtractDir;
  if (!(await nonEmptyFile(path.join(deltaRoot, "resources", "app.asar")))) {
    const entries = await fs.readdir(deltaExtractDir, { withFileTypes: true });
    const nested = entries.find((e) => e.isDirectory());
    if (nested && (await nonEmptyFile(path.join(deltaExtractDir, nested.name, "resources", "app.asar")))) {
      deltaRoot = path.join(deltaExtractDir, nested.name);
    } else {
      throw new Error("增量更新包缺少 resources/app.asar，回退完整更新包。");
    }
  }
  await fs.mkdir(hydratedOutDir, { recursive: true });
  const existingEntries = await fs.readdir(currentTargetDir, { withFileTypes: true });
  for (const entry of existingEntries) {
    if (entry.name === "resources" || entry.name.startsWith(".liuli-update-")) continue;
    await fs.cp(
      path.join(currentTargetDir, entry.name),
      path.join(hydratedOutDir, entry.name),
      { recursive: true },
    );
  }
  await fs.cp(
    path.join(deltaRoot, "resources"),
    path.join(hydratedOutDir, "resources"),
    { recursive: true },
  );
  for (const docName of ["LICENSE-Liuli.txt", "使用说明.txt"]) {
    if (await nonEmptyFile(path.join(deltaRoot, docName))) {
      await fs.cp(path.join(deltaRoot, docName), path.join(hydratedOutDir, docName), { force: true });
    }
  }
  return validateExtractedWindowsApp(hydratedOutDir, exeName);
}

async function validateExtractedWindowsApp(extractDir, exeName = "Liuli.exe") {
  if (await checkAppRootCandidate(extractDir, exeName)) {
    return extractDir;
  }
  const entries = await fs.readdir(extractDir, { withFileTypes: true });
  for (const entry of entries) {
    if (!entry.isDirectory()) continue;
    const sub = path.join(extractDir, entry.name);
    if (await checkAppRootCandidate(sub, exeName)) {
      return sub;
    }
  }
  throw new Error("解压后的安装包缺少核心运行文件（Liuli.exe / app.asar / daemon），已中止升级。");
}

function escapePowerShellLiteral(value) {
  return `'${String(value).replace(/'/g, "''")}'`;
}

function buildWindowsSwapScript({
  pid,
  sourceDir,
  targetDir,
  backupDir,
  stageRoot,
  exeName = "Liuli.exe",
}) {
  if (!Number.isInteger(pid) || pid <= 0) throw new Error("无效进程 PID。");
  return [
    "$ErrorActionPreference = 'Stop'",
    "Set-Location -LiteralPath ([System.IO.Path]::GetTempPath())",
    `$targetPid = ${pid}`,
    `$sourceDir = ${escapePowerShellLiteral(sourceDir)}`,
    `$targetDir = ${escapePowerShellLiteral(targetDir)}`,
    `$backupDir = ${escapePowerShellLiteral(backupDir)}`,
    `$stageRoot = ${escapePowerShellLiteral(stageRoot)}`,
    `$exeName = ${escapePowerShellLiteral(exeName)}`,
    "for ($i = 0; $i -lt 200; $i++) {",
    "  if (-not (Get-Process -Id $targetPid -ErrorAction SilentlyContinue)) { break }",
    "  Start-Sleep -Milliseconds 200",
    "}",
    "if (Get-Process -Id $targetPid -ErrorAction SilentlyContinue) {",
    "  throw 'Liuli process did not exit in time.'",
    "}",
    "if (Test-Path -LiteralPath $backupDir) {",
    "  Remove-Item -LiteralPath $backupDir -Recurse -Force",
    "}",
    "$movedToBackup = $false",
    "$lastMoveError = $null",
    "for ($attempt = 0; $attempt -lt 25; $attempt++) {",
    "  Start-Sleep -Milliseconds 250",
    "  try {",
    "    Move-Item -LiteralPath $targetDir -Destination $backupDir",
    "    $movedToBackup = $true",
    "    break",
    "  } catch {",
    "    $lastMoveError = $_",
    "  }",
    "}",
    "if (-not $movedToBackup) {",
    "  $existingExe = Join-Path $targetDir $exeName",
    "  if (Test-Path -LiteralPath $existingExe) {",
    "    Start-Process -FilePath $existingExe -WorkingDirectory $targetDir",
    "  }",
    "  throw $lastMoveError",
    "}",
    "try {",
    "  Move-Item -LiteralPath $sourceDir -Destination $targetDir",
    "} catch {",
    "  if ((Test-Path -LiteralPath $backupDir) -and -not (Test-Path -LiteralPath $targetDir)) {",
    "    Move-Item -LiteralPath $backupDir -Destination $targetDir -ErrorAction SilentlyContinue",
    "  }",
    "  $restoredExe = Join-Path $targetDir $exeName",
    "  if (Test-Path -LiteralPath $restoredExe) {",
    "    Start-Process -FilePath $restoredExe -WorkingDirectory $targetDir",
    "  }",
    "  throw",
    "}",
    "Remove-Item -LiteralPath $backupDir -Recurse -Force -ErrorAction SilentlyContinue",
    "Remove-Item -LiteralPath $stageRoot -Recurse -Force -ErrorAction SilentlyContinue",
    "$exePath = Join-Path $targetDir $exeName",
    "Start-Process -FilePath $exePath -WorkingDirectory $targetDir",
    "",
  ].join("\r\n");
}

async function defaultExtractZip(zipPath, destDir) {
  await fs.mkdir(destDir, { recursive: true });
  const script = [
    "$ErrorActionPreference = 'Stop'",
    "Add-Type -AssemblyName System.IO.Compression.FileSystem",
    `[System.IO.Compression.ZipFile]::ExtractToDirectory(${escapePowerShellLiteral(zipPath)}, ${escapePowerShellLiteral(destDir)})`,
  ].join("; ");
  await execFileAsync(
    "powershell.exe",
    ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command", script],
    { windowsHide: true, timeout: 120_000 },
  );
}

function defaultSpawnSwap(scriptPath) {
  const child = spawn(
    "powershell.exe",
    ["-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-ExecutionPolicy", "Bypass", "-File", scriptPath],
    { cwd: os.tmpdir(), detached: true, stdio: "ignore", windowsHide: true },
  );
  child.unref();
}

class DesktopUpdater {
  constructor({
    currentVersion,
    repo = process.env.LIULI_REPO || "feeeeling/liuli",
    arch = process.arch,
    electronVersion = process.versions?.electron || "",
    isPackaged = false,
    allowUnpackaged = false,
    autoPrestage = false,
    exePath = process.execPath,
    pid = process.pid,
    fetchImpl = globalThis.fetch,
    extractZip = defaultExtractZip,
    spawnSwap = defaultSpawnSwap,
    quitApp = () => {},
    onChange = () => {},
  }) {
    this.currentVersion = currentVersion;
    this.repo = repo;
    this.arch = arch;
    this.electronVersion = electronVersion;
    this.isPackaged = isPackaged;
    this.allowUnpackaged = allowUnpackaged;
    this.autoPrestage = autoPrestage;
    this.exePath = exePath;
    this.pid = pid;
    this.fetchImpl = fetchImpl;
    this.extractZip = extractZip;
    this.spawnSwap = spawnSwap;
    this.quitApp = quitApp;
    this.onChange = onChange;
    this.availableRelease = null;
    this.busy = false;
    this.lastCheckedAt = 0;
    this._autoTimer = null;
    this._initialTimer = null;
    this._prepared = null;
    this._preparePromise = null;
    this._preparingVersion = null;
    this._bgProgress = 0;
    this._bgVerifying = false;
    this._userAwaitingInstall = false;
    this.status = {
      phase: "idle",
      currentVersion,
      latestVersion: null,
      releaseUrl: null,
      notes: "",
      message: `当前版本 v${currentVersion}`,
      progress: 0,
    };
  }

  getStatus() {
    return { ...this.status, hasUpdate: Boolean(this.availableRelease) };
  }

  setStatus(patch) {
    this.status = { ...this.status, ...patch };
    this.onChange(this.getStatus());
    return this.getStatus();
  }

  startAutoCheck({ initialDelayMs = 5000, intervalMs = 2 * 60 * 60 * 1000 } = {}) {
    if (this._autoTimer || this._initialTimer) return;
    this._initialTimer = setTimeout(() => {
      this._initialTimer = null;
      void this.checkForUpdates({ silent: true });
    }, initialDelayMs);
    this._initialTimer.unref?.();
    this._autoTimer = setInterval(() => {
      void this.checkForUpdates({ silent: true });
    }, intervalMs);
    this._autoTimer.unref?.();
  }

  stopAutoCheck() {
    if (this._initialTimer) {
      clearTimeout(this._initialTimer);
      this._initialTimer = null;
    }
    if (this._autoTimer) {
      clearInterval(this._autoTimer);
      this._autoTimer = null;
    }
  }

  checkIfStale(maxAgeMs = 30 * 60 * 1000) {
    if (this.busy || this.availableRelease) return;
    if (this.lastCheckedAt && Date.now() - this.lastCheckedAt < maxAgeMs) return;
    void this.checkForUpdates({ silent: true });
  }

  async checkForUpdates({ silent = false } = {}) {
    if (this.busy) return this.getStatus();
    this.busy = true;
    const prevStatus = { ...this.status };
    if (!silent) {
      this.setStatus({ phase: "checking", message: "正在检查 GitHub 最新版本…", progress: 0 });
    }
    try {
      const response = await this.fetchImpl(
        `https://api.github.com/repos/${this.repo}/releases/latest`,
        {
          headers: {
            Accept: "application/vnd.github+json",
            "User-Agent": `Liuli-Updater/${this.currentVersion}`,
          },
          signal: AbortSignal.timeout(20_000),
        },
      );
      if (!response.ok) {
        throw new Error(`检查更新失败（HTTP ${response.status}）`);
      }
      const json = await response.json();
      const parsed = selectWindowsAsset(json, this.arch, this.electronVersion);
      this.lastCheckedAt = Date.now();
      if (compareVersions(parsed.version, this.currentVersion) <= 0) {
        this.availableRelease = null;
        await this._clearPrepared();
        return this.setStatus({
          phase: "up-to-date",
          latestVersion: parsed.version,
          releaseUrl: parsed.releaseUrl,
          notes: "",
          message: `已是最新版本（v${this.currentVersion}）`,
          progress: 0,
        });
      }
      this.availableRelease = parsed;
      const nextStatus = this.setStatus({
        phase: "available",
        latestVersion: parsed.version,
        releaseUrl: parsed.releaseUrl,
        notes: parsed.notes,
        message: `发现新版本 v${parsed.version}`,
        progress: 0,
      });
      if (this.autoPrestage && (this.isPackaged || this.allowUnpackaged)) {
        void this._startBackgroundPrepare(parsed).catch(() => {});
      }
      return nextStatus;
    } catch (error) {
      if (silent) {
        this.status = prevStatus;
        return this.getStatus();
      }
      return this.setStatus({
        phase: "error",
        message: error instanceof Error ? error.message : String(error),
        progress: 0,
      });
    } finally {
      this.busy = false;
    }
  }

  async _clearPrepared() {
    this._preparePromise = null;
    this._preparingVersion = null;
    this._bgProgress = 0;
    this._bgVerifying = false;
    if (this._prepared?.stageRoot) {
      const oldRoot = this._prepared.stageRoot;
      this._prepared = null;
      await fs.rm(oldRoot, { recursive: true, force: true }).catch(() => {});
    } else {
      this._prepared = null;
    }
  }

  _reportStageProgress(pct, verifying, version) {
    this._bgProgress = pct;
    this._bgVerifying = verifying;
    if (!this._userAwaitingInstall) return;
    if (verifying) {
      this.setStatus({
        phase: "verifying",
        progress: 100,
        message: "下载完成，正在校验 SHA-256 并准备安装…",
      });
    } else {
      this.setStatus({
        phase: "downloading",
        progress: pct,
        message: `正在下载 v${version}（${pct}%）…`,
      });
    }
  }

  _startBackgroundPrepare(release) {
    if (!release?.sumsAsset?.url || (!release?.zipAsset?.url && !release?.deltaAsset?.url)) {
      return Promise.reject(new Error("该版本缺少校验清单或安装包。"));
    }
    if (this._prepared && this._prepared.version === release.version) {
      return Promise.resolve(this._prepared);
    }
    if (this._preparePromise && this._preparingVersion === release.version) {
      return this._preparePromise;
    }

    const targetDir = path.dirname(this.exePath);
    const exeName = path.basename(this.exePath);
    const parentDir = path.dirname(targetDir);
    const stageId = randomUUID().slice(0, 8);
    const stageRoot = path.join(parentDir, `.liuli-update-${stageId}`);
    const backupDir = path.join(stageRoot, "backup-app");
    const scriptPath = path.join(stageRoot, "apply-update.ps1");

    this._preparingVersion = release.version;
    this._bgProgress = 2;
    this._bgVerifying = false;

    const task = (async () => {
      if (this._prepared?.stageRoot) {
        await fs.rm(this._prepared.stageRoot, { recursive: true, force: true }).catch(() => {});
        this._prepared = null;
      }
      try {
        try {
          await fs.mkdir(stageRoot, { recursive: true });
        } catch (mkdirErr) {
          if (mkdirErr && (mkdirErr.code === "EACCES" || mkdirErr.code === "EPERM")) {
            throw new Error("当前安装目录无写入权限（如 Program Files），请以管理员身份运行或将琉璃移动到用户可写目录后再更新。");
          }
          throw mkdirErr;
        }
        this._reportStageProgress(2, false, release.version);

        const sumsRes = await this.fetchImpl(release.sumsAsset.url, {
          headers: { "User-Agent": `Liuli-Updater/${this.currentVersion}` },
          signal: AbortSignal.timeout(30_000),
        });
        if (!sumsRes.ok) {
          throw new Error(`下载 SHA256SUMS.txt 失败（HTTP ${sumsRes.status}）`);
        }
        const manifestText = await sumsRes.text();
        this._reportStageProgress(4, false, release.version);

        const downloadAndPrepareAsset = async (asset, isDelta, subdirName) => {
          const subRoot = path.join(stageRoot, subdirName);
          const extractDir = path.join(subRoot, "extracted");
          const safeAssetName = normalizeAssetKey(asset.name) || "Liuli-windows.zip";
          const zipPath = path.join(subRoot, safeAssetName);
          await fs.mkdir(subRoot, { recursive: true });

          const zipRes = await this.fetchImpl(asset.url, {
            headers: { "User-Agent": `Liuli-Updater/${this.currentVersion}` },
            signal: AbortSignal.timeout(300_000),
          });
          if (!zipRes.ok || !zipRes.body) {
            throw new Error(`下载安装包失败（HTTP ${zipRes.status}）`);
          }

          const totalBytes = Number(zipRes.headers?.get?.("content-length")) || asset.size || 0;
          let downloaded = 0;
          let lastReportedPct = 4;
          const writer = createWriteStream(zipPath);
          if (typeof zipRes.body.getReader === "function") {
            const reader = zipRes.body.getReader();
            try {
              while (true) {
                const { done, value } = await reader.read();
                if (done) break;
                const buf = Buffer.from(value);
                downloaded += buf.length;
                if (!writer.write(buf)) {
                  await new Promise((resolve) => writer.once("drain", resolve));
                }
                if (totalBytes > 0) {
                  const pct = Math.min(99, Math.max(4, Math.round((downloaded / totalBytes) * 100)));
                  if (pct !== lastReportedPct) {
                    lastReportedPct = pct;
                    this._reportStageProgress(pct, false, release.version);
                  }
                }
              }
            } finally {
              await new Promise((resolve, reject) => {
                writer.end((err) => (err ? reject(err) : resolve()));
              });
            }
          } else {
            await pipeline(zipRes.body, writer);
          }

          this._reportStageProgress(100, true, release.version);
          await verifyAssetSha256(zipPath, asset.name, manifestText);
          await this.extractZip(zipPath, extractDir);
          if (isDelta) {
            const hydratedDir = path.join(subRoot, "hydrated");
            return hydrateWindowsDelta(extractDir, targetDir, hydratedDir, exeName);
          }
          return validateExtractedWindowsApp(extractDir, exeName);
        };

        const canUseDelta = Boolean(release.deltaAsset?.url) && (await nonEmptyFile(this.exePath));
        let validatedSourceDir;
        if (canUseDelta) {
          try {
            validatedSourceDir = await downloadAndPrepareAsset(release.deltaAsset, true, "delta");
          } catch (deltaErr) {
            if (!release.zipAsset?.url) throw deltaErr;
            this._reportStageProgress(4, false, release.version);
            validatedSourceDir = await downloadAndPrepareAsset(release.zipAsset, false, "fallback-full");
          }
        } else {
          validatedSourceDir = await downloadAndPrepareAsset(release.zipAsset, false, "full");
        }

        const psScript = buildWindowsSwapScript({
          pid: this.pid,
          sourceDir: validatedSourceDir,
          targetDir,
          backupDir,
          stageRoot,
          exeName,
        });
        await fs.writeFile(scriptPath, "\uFEFF" + psScript, "utf8");

        const prepared = { version: release.version, stageRoot, scriptPath };
        this._prepared = prepared;
        this._preparePromise = null;
        this._preparingVersion = null;
        return prepared;
      } catch (err) {
        await fs.rm(stageRoot, { recursive: true, force: true }).catch(() => {});
        if (this._preparingVersion === release.version) {
          this._preparePromise = null;
          this._preparingVersion = null;
        }
        throw err;
      }
    })();

    this._preparePromise = task;
    return task;
  }

  async installUpdate() {
    if (this.busy) return this.getStatus();
    if (!this.availableRelease) {
      await this.checkForUpdates();
      if (this.status.phase !== "available" || !this.availableRelease) {
        return this.getStatus();
      }
    }
    if (!this.isPackaged && !this.allowUnpackaged) {
      return this.setStatus({
        phase: "error",
        message: "当前处于源码运行模式，请前往 GitHub Release 页面下载正式安装包。",
      });
    }
    const release = this.availableRelease;
    if (!release.zipAsset?.url && !release.deltaAsset?.url) {
      return this.setStatus({
        phase: "error",
        message: "该版本尚未提供 Windows 预编译安装包。",
      });
    }
    if (!release.sumsAsset?.url) {
      return this.setStatus({
        phase: "error",
        message: "该版本缺少 SHA256SUMS.txt 校验清单，出于安全考虑已取消自动更新。",
      });
    }

    this.busy = true;
    this._userAwaitingInstall = true;
    try {
      let prepared;
      if (
        this._prepared &&
        this._prepared.version === release.version &&
        (await nonEmptyFile(this._prepared.scriptPath))
      ) {
        prepared = this._prepared;
      } else {
        const initPct = Math.max(2, this._bgProgress || 2);
        if (this._bgVerifying) {
          this.setStatus({
            phase: "verifying",
            progress: 100,
            message: "下载完成，正在校验 SHA-256 并准备安装…",
          });
        } else {
          this.setStatus({
            phase: "downloading",
            progress: initPct,
            message: `正在下载 v${release.version}（${initPct === 2 ? 0 : initPct}%）…`,
          });
        }
        prepared = await this._startBackgroundPrepare(release);
      }

      this._prepared = null;
      this.setStatus({
        phase: "ready-to-restart",
        progress: 100,
        message: `校验通过，正在秒级重启并完成升级到 v${release.version}…`,
      });
      this.spawnSwap(prepared.scriptPath);
      this.quitApp();
      return this.getStatus();
    } catch (error) {
      await this._clearPrepared();
      return this.setStatus({
        phase: "error",
        progress: 0,
        message: error instanceof Error ? error.message : String(error),
      });
    } finally {
      this._userAwaitingInstall = false;
      this.busy = false;
    }
  }
}

module.exports = {
  parseVersion,
  compareVersions,
  parseSha256Sums,
  sha256File,
  verifyAssetSha256,
  selectWindowsAsset,
  validateExtractedWindowsApp,
  buildWindowsSwapScript,
  DesktopUpdater,
};
