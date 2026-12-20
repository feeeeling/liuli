import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import {
  applyWikiCapture,
  expandHome,
  preRetrieveWikiContext,
  readWikiPage,
  resolveUnderWiki,
  searchWiki,
  searchWikiMulti,
} from "./wiki.ts";

function makeWiki(): string {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "liuli-wiki-"));
  fs.mkdirSync(path.join(root, "wiki"));
  fs.writeFileSync(
    path.join(root, "wiki", "blockchain-oracle.md"),
    "# Oracle\n\nChainlink OCR is a blockchain oracle protocol.\n",
  );
  fs.writeFileSync(
    path.join(root, "wiki", "tieta.md"),
    "# 铁塔\n\n低空飞行管理平台。\n",
  );
  return root;
}

test("wiki search ranks relevant pages", () => {
  const root = makeWiki();
  const hits = searchWiki(root, "oracle chainlink");
  assert.ok(hits.some((h) => h.path.includes("blockchain-oracle")));
});

test("wiki read returns page body", () => {
  const root = makeWiki();
  const body = readWikiPage(root, "wiki/tieta.md");
  assert.match(body, /低空飞行/);
});

test("wiki path cannot escape the root", () => {
  const root = makeWiki();
  assert.throws(() => resolveUnderWiki(root, "../etc/passwd"), /超出/);
});

test("Windows home paths expand like slash-separated home paths", () => {
  assert.equal(expandHome("~\\资料 库"), path.join(os.homedir(), "资料 库"));
  assert.equal(expandHome("~/资料 库"), path.join(os.homedir(), "资料 库"));
});

test("wiki supports Chinese paths, backslashes, uppercase Markdown and CRLF", (t) => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "liuli-中文 wiki-"));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  fs.mkdirSync(path.join(root, "wiki"));
  fs.writeFileSync(path.join(root, "wiki", "知识.MD"),
    "---\r\ntitle: metadata\r\n---\r\n# 知识\r\n\r\nWindows 兼容性\r\n");
  const hits = searchWiki(root, "兼容性");
  assert.equal(hits.length, 1);
  assert.equal(hits[0].path, "wiki/知识.MD");
  assert.equal(hits[0].summary, "# 知识");
  assert.match(readWikiPage(root, "wiki\\知识.MD"), /Windows 兼容性/);
});

test("Windows drive paths and backslash traversal cannot escape the wiki", {
  skip: process.platform !== "win32",
}, () => {
  const root = path.resolve(os.tmpdir(), "liuli-wiki");
  assert.throws(() => resolveUnderWiki(root, "..\\outside.md"), /超出/);
  assert.throws(() => resolveUnderWiki(root, path.resolve(root, "..", "outside.md")), /超出/);
  assert.equal(resolveUnderWiki(root, path.join(root.toUpperCase(), "page.md")),
    path.join(root.toUpperCase(), "page.md"));
});

test("CJK bigram BM25, YAML aliases, multi-vault search, section read, and atomic capture", (t) => {
  const vaultA = fs.mkdtempSync(path.join(os.tmpdir(), "liuli-vault-a-"));
  const vaultB = fs.mkdtempSync(path.join(os.tmpdir(), "liuli-vault-b-"));
  t.after(() => {
    fs.rmSync(vaultA, { recursive: true, force: true });
    fs.rmSync(vaultB, { recursive: true, force: true });
  });
  fs.mkdirSync(path.join(vaultA, "wiki"));
  fs.mkdirSync(path.join(vaultB, "wiki"));

  fs.writeFileSync(
    path.join(vaultA, "wiki", "random-oracle.md"),
    "---\ntitle: 随机谕示模型\naliases: [ROM, Random Oracle Model]\ntags: [crypto, proof]\n---\n# 随机谕示模型\n\n密码学安全证明中的理想哈希假设，关联 [[commitment-scheme]]。\n\n## 局限性\n\n现实哈希函数无法完全等价于理想随机谕示。\n",
  );
  fs.writeFileSync(
    path.join(vaultB, "wiki", "commitment-scheme.md"),
    "# 承诺方案\n\n满足隐藏性与绑定性的密码学原语。\n",
  );

  // Chinese phrase query hits via CJK 2-grams even without exact full-query substring
  const cjkHits = searchWikiMulti([vaultA, vaultB], "随机谕示安全证明里的哈希假设");
  assert.ok(cjkHits.length >= 1);
  assert.equal(cjkHits[0].path, "wiki/random-oracle.md");
  assert.deepEqual(cjkHits[0].links, ["commitment-scheme"]);

  // YAML alias lookup + fast pre-retrieval
  const pre = preRetrieveWikiContext([vaultA, vaultB], "In the ROM, hash queries are simulated.", "窗口：Crypto Paper");
  assert.match(pre.promptBlock, /随机谕示模型/);
  assert.equal(pre.refs[0].path, "wiki/random-oracle.md");

  // Section-scoped read
  const sec = readWikiPage(vaultA, "wiki/random-oracle.md", { section: "局限性" });
  assert.match(sec, /现实哈希函数/);
  assert.doesNotMatch(sec, /密码学安全证明中的理想哈希假设/);

  // Atomic capture updates target page, index.md and log.md
  const captured = applyWikiCapture(vaultA, {
    relativePath: "zero-knowledge.md",
    title: "零知识证明",
    summary: "不泄露秘密本身即可证明命题成立",
    markdown: "---\ntitle: 零知识证明\naliases: [ZKP]\n---\n# 零知识证明\n\n核心性质：完备性、可靠性、零知识性。\n",
  });
  assert.equal(captured.action, "created");
  assert.equal(captured.path, "wiki/zero-knowledge.md");
  assert.match(fs.readFileSync(path.join(vaultA, "wiki", "index.md"), "utf8"), /\[零知识证明\]\(zero-knowledge\.md\)/);
  assert.match(fs.readFileSync(path.join(vaultA, "wiki", "log.md"), "utf8"), /ingest \| 零知识证明/);
  assert.equal(searchWiki(vaultA, "ZKP")[0].path, "wiki/zero-knowledge.md");

  // Flat vault without wiki/ subdirectory also updates target .md, index.md, and log.md
  const flatVault = fs.mkdtempSync(path.join(os.tmpdir(), "liuli-vault-flat-"));
  t.after(() => fs.rmSync(flatVault, { recursive: true, force: true }));
  const flatRes = applyWikiCapture(flatVault, {
    relativePath: "merkle-tree.md",
    title: "默克尔树",
    summary: "支持高效成员证明的哈希树结构",
    markdown: "# 默克尔树\n\n根节点摘要唯一承诺叶子集合。\n",
  });
  assert.equal(flatRes.path, "merkle-tree.md");
  assert.match(fs.readFileSync(path.join(flatVault, "index.md"), "utf8"), /\[默克尔树\]\(merkle-tree\.md\)/);
  assert.match(fs.readFileSync(path.join(flatVault, "log.md"), "utf8"), /ingest \| 默克尔树/);
});
