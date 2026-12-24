const assert = require("node:assert/strict");
const { createHash } = require("node:crypto");
const fs = require("node:fs/promises");
const os = require("node:os");
const path = require("node:path");
const test = require("node:test");
const {
  parseVersion,
  compareVersions,
  parseSha256Sums,
  verifyAssetSha256,
  selectWindowsAsset,
  validateExtractedWindowsApp,
  buildWindowsSwapScript,
  DesktopUpdater,
} = require("../updater.cjs");

test("parseVersion and compareVersions handle v-prefixes, multi-digit segments, and prereleases", () => {
  assert.deepEqual(parseVersion("v0.5.0")?.numbers, [0, 5, 0]);
  assert.equal(parseVersion(""), null);
  assert.equal(parseVersion("v1.2.x"), null);
  assert.equal(compareVersions("v0.5.0", "0.4.5"), 1);
  assert.equal(compareVersions("0.4.5", "0.5.0"), -1);
  assert.equal(compareVersions("v0.5.0", "0.5.0"), 0);
  assert.equal(compareVersions("0.10.0", "0.9.9"), 1);
  assert.equal(compareVersions("0.5.0", "0.5.0-rc.1"), 1);
  assert.throws(() => compareVersions("invalid", "0.5.0"), /无效版本号/);
});

test("parseSha256Sums and verifyAssetSha256 validate checksums and reject tampered payloads", async () => {
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), "liuli-updater-sha-"));
  try {
    const payload = Buffer.from("Liuli verified Windows archive payload");
    const zipPath = path.join(dir, "Liuli-windows-x64.zip");
    await fs.writeFile(zipPath, payload);
    const expectedHash = createHash("sha256").update(payload).digest("hex");
    const otherHash = "a".repeat(64);
    const manifest = [
      "# Release checksums",
      `${otherHash}  release-assets/Liuli-macos-arm64.zip`,
      `${expectedHash.toUpperCase()} *Liuli-windows-x64.zip`,
      "",
    ].join("\n");

    const parsed = parseSha256Sums(manifest);
    assert.equal(parsed.get("Liuli-macos-arm64.zip"), otherHash);
    assert.equal(parsed.get("Liuli-windows-x64.zip"), expectedHash);

    const verified = await verifyAssetSha256(zipPath, "Liuli-windows-x64.zip", manifest);
    assert.equal(verified, expectedHash);

    await assert.rejects(
      verifyAssetSha256(zipPath, "Liuli-missing.zip", manifest),
      /缺少 Liuli-missing\.zip/,
    );
    await assert.rejects(verifyAssetSha256(zipPath, "Liuli-windows-x64.zip", ""), /为空或格式无效/);

    await fs.writeFile(zipPath, Buffer.from("tampered archive bytes"));
    await assert.rejects(
      verifyAssetSha256(zipPath, "Liuli-windows-x64.zip", manifest),
      /SHA-256 校验失败/,
    );
  } finally {
    await fs.rm(dir, { recursive: true, force: true });
  }
});

test("validateExtractedWindowsApp locates nested package folder and rejects incomplete archives", async () => {
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), "liuli-updater-extract-"));
  try {
    await assert.rejects(validateExtractedWindowsApp(dir), /缺少核心运行文件/);

    const nested = path.join(dir, "Liuli-win32-x64");
    await fs.mkdir(path.join(nested, "resources", "daemon", "dist"), { recursive: true });
    await fs.writeFile(path.join(nested, "Liuli.exe"), "MZ-stub");
    await fs.writeFile(path.join(nested, "resources", "app.asar"), "asar-stub");
    await assert.rejects(validateExtractedWindowsApp(dir), /缺少核心运行文件/);

    await fs.writeFile(
      path.join(nested, "resources", "daemon", "dist", "index.mjs"),
      "export default 1;",
    );
    const resolved = await validateExtractedWindowsApp(dir);
    assert.equal(resolved, nested);
  } finally {
    await fs.rm(dir, { recursive: true, force: true });
  }
});

test("buildWindowsSwapScript safely escapes Unicode and single quotes and includes rollback", () => {
  const script = buildWindowsSwapScript({
    pid: 4242,
    sourceDir: "C:\\Users\\O'Brien\\琉璃\\.liuli-update\\Liuli-win32-x64",
    targetDir: "C:\\Users\\O'Brien\\琉璃\\Liuli",
    backupDir: "C:\\Users\\O'Brien\\琉璃\\.liuli-update\\backup",
    stageRoot: "C:\\Users\\O'Brien\\琉璃\\.liuli-update",
  });
  assert.match(script, /Set-Location -LiteralPath \(\[System\.IO\.Path\]::GetTempPath\(\)\)/);
  assert.match(script, /\$targetPid = 4242/);
  assert.ok(script.includes("'C:\\Users\\O''Brien\\琉璃\\Liuli'"));
  assert.match(script, /for \(\$attempt = 0; \$attempt -lt 25; \$attempt\+\+\)/);
  assert.match(script, /Move-Item -LiteralPath \$backupDir -Destination \$targetDir/);
  assert.match(script, /Start-Process -FilePath \$exePath/);
});

test("DesktopUpdater verifies SHA-256, prepares atomic swap on valid update, and cleans up on tampered download", async () => {
  const root = await fs.mkdtemp(path.join(os.tmpdir(), "liuli-updater-flow-"));
  try {
    const appDir = path.join(root, "Liuli-win32-x64");
    await fs.mkdir(appDir, { recursive: true });
    const exePath = path.join(appDir, "Liuli.exe");
    await fs.writeFile(exePath, "old-exe");

    const zipBytes = Buffer.from("authentic-zip-archive-v0.5.0");
    const validSha = createHash("sha256").update(zipBytes).digest("hex");

    const releasePayload = {
      tag_name: "v0.5.0",
      html_url: "https://github.com/feeeeling/liuli/releases/tag/v0.5.0",
      body: "# 琉璃 v0.5.0\n\n- 单次流式双向高亮词典\n- 多库 llm-wiki 闭环",
      assets: [
        {
          name: "Liuli-windows-x64.zip",
          browser_download_url: "https://example.invalid/Liuli-windows-x64.zip",
          size: zipBytes.length,
        },
        {
          name: "SHA256SUMS.txt",
          browser_download_url: "https://example.invalid/SHA256SUMS.txt",
        },
      ],
    };

    const selected = selectWindowsAsset(releasePayload, "x64");
    assert.equal(selected.version, "0.5.0");
    assert.equal(selected.zipAsset?.name, "Liuli-windows-x64.zip");
    assert.equal(selected.sumsAsset?.name, "SHA256SUMS.txt");

    // 1. Tampered download must fail verification, clean up stage directory, and NOT quit
    let spawnedScript = null;
    let quitCalled = false;
    const tamperedUpdater = new DesktopUpdater({
      currentVersion: "0.4.5",
      arch: "x64",
      isPackaged: true,
      exePath,
      pid: 12345,
      fetchImpl: async (url) => {
        if (url.endsWith("/releases/latest")) {
          return new Response(JSON.stringify(releasePayload), { status: 200 });
        }
        if (url.endsWith("/SHA256SUMS.txt")) {
          return new Response(`${validSha}  Liuli-windows-x64.zip\n`, { status: 200 });
        }
        return new Response(Buffer.from("corrupted-bytes"), { status: 200 });
      },
      extractZip: async () => {
        throw new Error("extractZip must not run when SHA-256 fails");
      },
      spawnSwap: (s) => {
        spawnedScript = s;
      },
      quitApp: () => {
        quitCalled = true;
      },
    });

    const checkRes = await tamperedUpdater.checkForUpdates();
    assert.equal(checkRes.phase, "available");
    assert.equal(checkRes.latestVersion, "0.5.0");

    const failRes = await tamperedUpdater.installUpdate();
    assert.equal(failRes.phase, "error");
    assert.equal(failRes.hasUpdate, true);
    assert.match(failRes.message, /SHA-256 校验失败/);
    assert.equal(spawnedScript, null);
    assert.equal(quitCalled, false);
    const remainingAfterTamper = (await fs.readdir(root)).filter((f) =>
      f.startsWith(".liuli-update-"),
    );
    assert.deepEqual(remainingAfterTamper, []);

    // 2. Authentic download must pass SHA-256, validate extracted bundle, write swap script, and quit
    const validStatuses = [];
    const validUpdater = new DesktopUpdater({
      currentVersion: "0.4.5",
      arch: "x64",
      isPackaged: true,
      exePath,
      pid: 12345,
      onChange: (s) => validStatuses.push(s),
      fetchImpl: async (url) => {
        if (url.endsWith("/releases/latest")) {
          return new Response(JSON.stringify(releasePayload), { status: 200 });
        }
        if (url.endsWith("/SHA256SUMS.txt")) {
          return new Response(`${validSha}  Liuli-windows-x64.zip\n`, { status: 200 });
        }
        return new Response(zipBytes, { status: 200 });
      },
      extractZip: async (_zipPath, destDir) => {
        const inner = path.join(destDir, "Liuli-win32-x64");
        await fs.mkdir(path.join(inner, "resources", "daemon", "dist"), { recursive: true });
        await fs.writeFile(path.join(inner, "Liuli.exe"), "new-exe");
        await fs.writeFile(path.join(inner, "resources", "app.asar"), "new-asar");
        await fs.writeFile(
          path.join(inner, "resources", "daemon", "dist", "index.mjs"),
          "export default 2;",
        );
      },
      spawnSwap: (s) => {
        spawnedScript = s;
      },
      quitApp: () => {
        quitCalled = true;
      },
    });

    const okRes = await validUpdater.installUpdate();
    assert.equal(okRes.phase, "ready-to-restart");
    assert.equal(okRes.progress, 100);
    assert.ok(validStatuses.some((s) => s.phase === "downloading" && s.progress > 0 && s.progress < 100));
    assert.ok(validStatuses.some((s) => s.phase === "verifying" && s.progress === 100));
    assert.ok(spawnedScript && spawnedScript.endsWith("apply-update.ps1"));
    assert.equal(quitCalled, true);
    const writtenScript = await fs.readFile(spawnedScript, "utf8");
    assert.match(writtenScript, /Move-Item -LiteralPath \$sourceDir -Destination \$targetDir/);

    // 3. Matching Electron delta package reuses local Liuli.exe/Electron DLLs without downloading full 163MB zip
    const deltaBytes = Buffer.from("compact-windows-delta-archive", "utf8");
    const deltaSha = createHash("sha256").update(deltaBytes).digest("hex");
    let fullZipFetched = false;
    let deltaZipFetched = false;
    spawnedScript = null;
    quitCalled = false;

    const deltaReleasePayload = {
      tag_name: "v0.6.0",
      html_url: "https://github.com/feeeeling/liuli/releases/tag/v0.6.0",
      body: "Fast delta update",
      assets: [
        {
          name: "Liuli-windows-x64.zip",
          browser_download_url: "https://example.invalid/Liuli-windows-x64.zip",
          size: zipBytes.length,
        },
        {
          name: "liuli-delta-windows-x64-electron-45.0.0.zip",
          browser_download_url: "https://example.invalid/liuli-delta-windows-x64-electron-45.0.0.zip",
          size: deltaBytes.length,
        },
        {
          name: "SHA256SUMS.txt",
          browser_download_url: "https://example.invalid/SHA256SUMS.txt",
          size: 256,
        },
      ],
    };

    const deltaUpdater = new DesktopUpdater({
      currentVersion: "0.5.5",
      arch: "x64",
      electronVersion: "45.0.0",
      isPackaged: true,
      exePath,
      pid: 23456,
      fetchImpl: async (url) => {
        if (url.endsWith("/releases/latest")) {
          return new Response(JSON.stringify(deltaReleasePayload), { status: 200 });
        }
        if (url.endsWith("/SHA256SUMS.txt")) {
          return new Response(
            `${validSha}  Liuli-windows-x64.zip\n${deltaSha}  liuli-delta-windows-x64-electron-45.0.0.zip\n`,
            { status: 200 },
          );
        }
        if (url.includes("liuli-delta-windows-x64-electron-45.0.0.zip")) {
          deltaZipFetched = true;
          return new Response(deltaBytes, { status: 200 });
        }
        fullZipFetched = true;
        return new Response(zipBytes, { status: 200 });
      },
      extractZip: async (_zipPath, destDir) => {
        await fs.mkdir(path.join(destDir, "resources", "daemon", "dist"), { recursive: true });
        await fs.writeFile(path.join(destDir, "resources", "app.asar"), "delta-asar");
        await fs.writeFile(
          path.join(destDir, "resources", "daemon", "dist", "index.mjs"),
          "export default 'delta';",
        );
      },
      spawnSwap: (s) => {
        spawnedScript = s;
      },
      quitApp: () => {
        quitCalled = true;
      },
    });

    const deltaRes = await deltaUpdater.installUpdate();
    assert.equal(deltaRes.phase, "ready-to-restart");
    assert.equal(deltaZipFetched, true, "matching Electron runtime must download lightweight delta zip");
    assert.equal(fullZipFetched, false, "must skip downloading 163MB full zip when delta succeeds");
    assert.equal(quitCalled, true);
  } finally {
    await fs.rm(root, { recursive: true, force: true });
  }
});

test("DesktopUpdater silent background auto-check ignores offline failures and surfaces available updates", async () => {
  const changes = [];
  let online = false;
  const updater = new DesktopUpdater({
    currentVersion: "0.5.2",
    fetchImpl: async () => {
      if (!online) throw new Error("network down");
      return {
        ok: true,
        status: 200,
        json: async () => ({
          tag_name: "v0.6.0",
          html_url: "https://github.com/feeeeling/liuli/releases/tag/v0.6.0",
          body: "New update",
          assets: [
            { name: "Liuli-windows-x64.zip", browser_download_url: "https://example.com/win.zip", size: 123 },
            { name: "SHA256SUMS.txt", browser_download_url: "https://example.com/sums.txt", size: 64 },
          ],
        }),
      };
    },
    onChange: (s) => changes.push(s),
  });

  const offlineRes = await updater.checkForUpdates({ silent: true });
  assert.equal(offlineRes.phase, "idle");
  assert.equal(offlineRes.hasUpdate, false);
  assert.equal(changes.length, 0);

  online = true;
  const onlineRes = await updater.checkForUpdates({ silent: true });
  assert.equal(onlineRes.phase, "available");
  assert.equal(onlineRes.hasUpdate, true);
  assert.equal(onlineRes.latestVersion, "0.6.0");
});

test("DesktopUpdater autoPrestage downloads and stages silently in background for instant click-to-install", async () => {
  const root = await fs.mkdtemp(path.join(os.tmpdir(), "liuli-updater-prestage-"));
  try {
    const appDir = path.join(root, "Liuli-win32-x64");
    await fs.mkdir(appDir, { recursive: true });
    const exePath = path.join(appDir, "Liuli.exe");
    await fs.writeFile(exePath, "old-exe");

    const deltaBytes = Buffer.from("prestaged-windows-delta", "utf8");
    const deltaSha = createHash("sha256").update(deltaBytes).digest("hex");
    let downloadCalls = 0;
    let quitCalled = false;
    const statuses = [];

    const updater = new DesktopUpdater({
      currentVersion: "0.5.9",
      arch: "x64",
      electronVersion: "45.0.0",
      isPackaged: true,
      autoPrestage: true,
      exePath,
      pid: 34567,
      onChange: (s) => statuses.push(s.phase),
      fetchImpl: async (url) => {
        if (url.endsWith("/releases/latest")) {
          return new Response(
            JSON.stringify({
              tag_name: "v0.5.11",
              html_url: "https://github.com/feeeeling/liuli/releases/tag/v0.5.11",
              body: "Instant pre-staged update",
              assets: [
                {
                  name: "liuli-delta-windows-x64-electron-45.0.0.zip",
                  browser_download_url: "https://example.invalid/delta.zip",
                  size: deltaBytes.length,
                },
                {
                  name: "SHA256SUMS.txt",
                  browser_download_url: "https://example.invalid/SHA256SUMS.txt",
                },
              ],
            }),
            { status: 200 },
          );
        }
        if (url.endsWith("/SHA256SUMS.txt")) {
          return new Response(`${deltaSha}  liuli-delta-windows-x64-electron-45.0.0.zip\n`, { status: 200 });
        }
        downloadCalls += 1;
        return new Response(deltaBytes, { status: 200 });
      },
      extractZip: async (_zipPath, destDir) => {
        await fs.mkdir(path.join(destDir, "resources", "daemon", "dist"), { recursive: true });
        await fs.writeFile(path.join(destDir, "resources", "app.asar"), "new-asar");
        await fs.writeFile(path.join(destDir, "resources", "daemon", "dist", "index.mjs"), "export default 1;");
      },
      spawnSwap: () => {},
      quitApp: () => {
        quitCalled = true;
      },
    });

    const checkRes = await updater.checkForUpdates({ silent: true });
    assert.equal(checkRes.phase, "available");
    await updater._preparePromise;
    assert.equal(downloadCalls, 1, "delta archive must already be downloaded silently before user clicks upgrade");
    assert.deepEqual(statuses, ["available"], "background pre-staging must not disturb UI phase");

    const installRes = await updater.installUpdate();
    assert.equal(installRes.phase, "ready-to-restart");
    assert.equal(downloadCalls, 1, "clicking upgrade must swap immediately without re-downloading");
    assert.equal(quitCalled, true);
  } finally {
    await fs.rm(root, { recursive: true, force: true });
  }
});
