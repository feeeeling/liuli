import { randomUUID } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { Type } from "typebox";
import { defineTool } from "@earendil-works/pi-coding-agent";
import type { WikiCaptureResult, WikiRef } from "./types.ts";

const MAX_SNIPPET = 240;
const MAX_READ = 8000;
const MAX_HITS = 8;
const BODY_INDEX_LIMIT = 12000;

export function expandHome(input: string): string {
  const trimmed = input.trim();
  if (trimmed === "~") return os.homedir();
  if (/^~[\\/]/.test(trimmed)) return path.join(os.homedir(), trimmed.slice(2));
  return trimmed;
}

export function normalizeWikiRoots(
  wikiRoot?: string,
  wikiRoots?: readonly string[],
): string[] {
  const raw: string[] = [];
  if (Array.isArray(wikiRoots)) raw.push(...wikiRoots);
  if (wikiRoot) raw.push(wikiRoot);
  const seen = new Set<string>();
  const result: string[] = [];
  for (const item of raw) {
    const trimmed = item.trim();
    if (!trimmed) continue;
    const resolved = path.resolve(expandHome(trimmed));
    if (seen.has(resolved)) continue;
    if (!isDirectory(resolved)) continue;
    seen.add(resolved);
    result.push(resolved);
  }
  return result;
}

export function resolveWritableVault(
  defaultWikiRoot?: string,
  wikiRoot?: string,
  wikiRoots?: readonly string[],
): string | undefined {
  if (defaultWikiRoot?.trim()) {
    const target = path.resolve(expandHome(defaultWikiRoot.trim()));
    if (isDirectory(target)) return target;
  }
  const all = normalizeWikiRoots(wikiRoot, wikiRoots);
  return all[0];
}

export function resolveUnderWiki(root: string, rel: string): string {
  const base = path.resolve(expandHome(root));
  const cleaned = rel.replace(/\\/g, "/").replace(/^\/+/, "");
  const target = path.resolve(base, cleaned);
  const relative = path.relative(base, target);
  if (
    relative === ".." ||
    relative.startsWith(`..${path.sep}`) ||
    path.isAbsolute(relative)
  ) {
    throw new Error("路径超出 wiki 目录");
  }
  return target;
}

export interface WikiHit {
  vault?: string;
  vaultRoot?: string;
  fullPath?: string;
  title?: string;
  aliases?: string[];
  links?: string[];
  path: string;
  score: number;
  summary: string;
  snippet: string;
}

interface IndexedPage {
  relPath: string;
  fullPath: string;
  mtimeMs: number;
  title: string;
  aliases: string[];
  tags: string[];
  links: string[];
  summary: string;
  snippet: string;
  titleLower: string;
  aliasesLower: string[];
  bodyLower: string;
  fieldFreqs: Map<string, number>;
  docLen: number;
}

interface VaultCache {
  root: string;
  name: string;
  pages: Map<string, IndexedPage>;
  df: Map<string, number>;
  avgDocLen: number;
  indexMdPath?: string;
  indexMdMtimeMs?: number;
  indexSummaries: Map<string, string>;
  lastScanMs: number;
}

const vaultCaches = new Map<string, VaultCache>();

function isDirectory(target: string): boolean {
  try {
    return fs.statSync(target).isDirectory();
  } catch {
    return false;
  }
}

function walkMarkdown(dir: string, acc: string[] = []): string[] {
  if (!isDirectory(dir)) return acc;
  let entries: fs.Dirent[];
  try {
    entries = fs.readdirSync(dir, { withFileTypes: true });
  } catch {
    return acc;
  }
  for (const entry of entries) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      if (
        entry.name === ".git" ||
        entry.name === "node_modules" ||
        entry.name === ".obsidian" ||
        entry.name === "raw"
      ) {
        continue;
      }
      walkMarkdown(full, acc);
    } else if (entry.isFile() && entry.name.toLowerCase().endsWith(".md")) {
      acc.push(full);
    }
  }
  return acc;
}

const STOP_WORDS = new Set([
  "the", "and", "for", "with", "that", "this", "from", "are", "was", "were",
  "have", "has", "had", "not", "but", "what", "when", "where", "which", "who",
  "how", "why", "can", "will", "into", "about", "than", "then", "them", "they",
]);

export function tokenizeSearch(text: string): string[] {
  const lower = text.toLowerCase();
  const tokens: string[] = [];

  // Latin / numeric words (+ simple singular stem)
  for (const match of lower.matchAll(/[a-z0-9][a-z0-9_-]{1,}/g)) {
    const word = match[0];
    if (STOP_WORDS.has(word)) continue;
    tokens.push(word);
    if (word.length > 4 && word.endsWith("ies")) {
      tokens.push(`${word.slice(0, -3)}y`);
    } else if (word.length > 4 && word.endsWith("es")) {
      tokens.push(word.slice(0, -2));
    } else if (word.length > 3 && word.endsWith("s") && !word.endsWith("ss")) {
      tokens.push(word.slice(0, -1));
    }
  }

  // CJK contiguous runs -> bigrams (plus single chars for short runs <= 2)
  for (const match of lower.matchAll(/[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}]+/gu)) {
    const run = Array.from(match[0]);
    if (run.length === 1) {
      tokens.push(run[0]);
    } else {
      if (run.length <= 2) {
        for (const ch of run) tokens.push(ch);
      }
      for (let i = 0; i < run.length - 1; i++) {
        tokens.push(run[i] + run[i + 1]);
      }
    }
  }

  return tokens;
}

function parseYamlList(raw: string): string[] {
  const trimmed = raw.trim();
  if (!trimmed) return [];
  if (trimmed.startsWith("[") && trimmed.endsWith("]")) {
    return trimmed
      .slice(1, -1)
      .split(",")
      .map((s) => s.trim().replace(/^['"]|['"]$/g, ""))
      .filter(Boolean);
  }
  return trimmed
    .split(/[,，]/)
    .map((s) => s.trim().replace(/^['"]|['"]$/g, ""))
    .filter(Boolean);
}

function parseFrontmatter(raw: string): {
  title?: string;
  aliases: string[];
  tags: string[];
  body: string;
} {
  const match = raw.match(/^---\r?\n([\s\S]*?)\r?\n---\r?\n?/);
  if (!match) return { aliases: [], tags: [], body: raw };
  const yaml = match[1];
  const body = raw.slice(match[0].length);
  let title: string | undefined;
  const aliases: string[] = [];
  const tags: string[] = [];

  const lines = yaml.split(/\r?\n/);
  let currentList: string[] | undefined;
  for (const line of lines) {
    const listItem = line.match(/^\s*-\s+(.+)$/);
    if (listItem && currentList) {
      const val = listItem[1].trim().replace(/^['"]|['"]$/g, "");
      if (val) currentList.push(val);
      continue;
    }
    currentList = undefined;
    const kv = line.match(/^([A-Za-z0-9_-]+)\s*:\s*(.*)$/);
    if (!kv) continue;
    const key = kv[1].toLowerCase();
    const val = kv[2].trim();
    if (key === "title" && val) {
      title = val.replace(/^['"]|['"]$/g, "");
    } else if (key === "aliases" || key === "alias") {
      if (val) aliases.push(...parseYamlList(val));
      else currentList = aliases;
    } else if (key === "tags" || key === "tag") {
      if (val) tags.push(...parseYamlList(val));
      else currentList = tags;
    }
  }
  return { title, aliases, tags, body };
}

function extractWikilinks(markdown: string): string[] {
  const links = new Set<string>();
  for (const m of markdown.matchAll(/\[\[([^\]|#\n]+)(?:#[^\]|\n]*)?(?:\|[^\]\n]+)?\]\]/g)) {
    const target = m[1].trim();
    if (target) links.add(target);
  }
  return [...links].slice(0, 20);
}

function parseIndexSummaries(indexContent: string, hasWikiSubdir: boolean): Map<string, string> {
  const map = new Map<string, string>();
  for (const line of indexContent.split(/\r?\n/)) {
    const mdLink = line.match(/\[([^\]]+)\]\(([^)]+\.md)\)\s*(?:[-—:：]\s*(.+))?/i);
    if (mdLink) {
      let rel = mdLink[2].trim().replace(/^\.\//, "").replace(/\\/g, "/");
      if (hasWikiSubdir && !rel.startsWith("wiki/")) rel = `wiki/${rel}`;
      const desc = (mdLink[3] || mdLink[1]).trim();
      if (desc) map.set(rel.toLowerCase(), desc);
      continue;
    }
    const wikiLink = line.match(/\[\[([^\]|]+)(?:\|([^\]]+))?\]\]\s*(?:[-—:：]\s*(.+))?/);
    if (wikiLink) {
      const slug = wikiLink[1].trim().replace(/\.md$/i, "");
      const rel = hasWikiSubdir ? `wiki/${slug}.md` : `${slug}.md`;
      const desc = (wikiLink[3] || wikiLink[2] || slug).trim();
      if (desc) map.set(rel.toLowerCase(), desc);
    }
  }
  return map;
}

function buildIndexedPage(
  relPath: string,
  fullPath: string,
  mtimeMs: number,
  raw: string,
  indexSummary?: string,
): IndexedPage {
  const { title: fmTitle, aliases, tags, body } = parseFrontmatter(raw);
  const normalized = body.replaceAll("\r\n", "\n").trim();
  const headingMatch = normalized.match(/^#\s+(.+)$/m);
  const fallbackTitle = path.basename(relPath, path.extname(relPath));
  const title = (fmTitle || headingMatch?.[1] || fallbackTitle).trim();
  const links = extractWikilinks(normalized);

  const firstLine = normalized.split("\n").find((l) => l.trim()) || title;
  const summary = (indexSummary || firstLine).slice(0, MAX_SNIPPET);
  const snippet = normalized.slice(0, MAX_SNIPPET);

  const fieldFreqs = new Map<string, number>();
  const addWeighted = (text: string, weight: number) => {
    for (const tok of tokenizeSearch(text)) {
      fieldFreqs.set(tok, (fieldFreqs.get(tok) ?? 0) + weight);
    }
  };

  addWeighted(title, 4.5);
  for (const alias of aliases) addWeighted(alias, 4.0);
  addWeighted(relPath.replace(/\.md$/i, ""), 2.5);
  for (const tag of tags) addWeighted(tag, 2.2);
  if (indexSummary) addWeighted(indexSummary, 2.0);
  addWeighted(normalized.slice(0, BODY_INDEX_LIMIT), 1.0);

  let docLen = 0;
  for (const freq of fieldFreqs.values()) docLen += freq;

  return {
    relPath,
    fullPath,
    mtimeMs,
    title,
    aliases,
    tags,
    links,
    summary,
    snippet,
    titleLower: title.toLowerCase(),
    aliasesLower: aliases.map((a) => a.toLowerCase()),
    bodyLower: `${relPath}\n${title}\n${aliases.join(" ")}\n${normalized.slice(0, BODY_INDEX_LIMIT)}`.toLowerCase(),
    fieldFreqs,
    docLen: Math.max(docLen, 1),
  };
}

export function invalidateVaultCache(root?: string): void {
  if (!root) {
    vaultCaches.clear();
    return;
  }
  vaultCaches.delete(path.resolve(expandHome(root)));
}

function getVaultCache(rootInput: string, forceScan = false): VaultCache {
  const base = path.resolve(expandHome(rootInput));
  const now = Date.now();
  let cache = vaultCaches.get(base);
  if (cache && !forceScan && now - cache.lastScanMs < 400) {
    return cache;
  }

  const candidate = path.join(base, "wiki");
  const hasWikiSubdir = isDirectory(candidate);
  const wikiDir = hasWikiSubdir ? candidate : base;
  const indexMdCandidate = path.join(wikiDir, "index.md");

  if (!cache) {
    cache = {
      root: base,
      name: path.basename(base) || "wiki",
      pages: new Map(),
      df: new Map(),
      avgDocLen: 1,
      indexSummaries: new Map(),
      lastScanMs: 0,
    };
    vaultCaches.set(base, cache);
  }

  let indexChanged = false;
  try {
    const st = fs.statSync(indexMdCandidate);
    if (st.isFile() && st.mtimeMs !== cache.indexMdMtimeMs) {
      cache.indexMdPath = indexMdCandidate;
      cache.indexMdMtimeMs = st.mtimeMs;
      cache.indexSummaries = parseIndexSummaries(
        fs.readFileSync(indexMdCandidate, "utf8"),
        hasWikiSubdir,
      );
      indexChanged = true;
    }
  } catch {
    if (cache.indexMdPath) {
      cache.indexMdPath = undefined;
      cache.indexMdMtimeMs = undefined;
      cache.indexSummaries.clear();
      indexChanged = true;
    }
  }

  const files = walkMarkdown(wikiDir);
  const seen = new Set<string>();
  let mutated = indexChanged;

  for (const file of files) {
    const rel = path.relative(base, file).replaceAll(path.sep, "/");
    const relLower = rel.toLowerCase();
    if (
      relLower === "wiki/log.md" ||
      relLower === "log.md" ||
      relLower === "wiki/index.md" ||
      relLower === "index.md"
    ) {
      continue;
    }
    seen.add(rel);
    let mtimeMs = 0;
    try {
      mtimeMs = fs.statSync(file).mtimeMs;
    } catch {
      continue;
    }
    const existing = cache.pages.get(rel);
    if (existing && existing.mtimeMs === mtimeMs && !indexChanged) {
      continue;
    }
    try {
      const raw = fs.readFileSync(file, "utf8");
      const page = buildIndexedPage(
        rel,
        file,
        mtimeMs,
        raw,
        cache.indexSummaries.get(relLower),
      );
      cache.pages.set(rel, page);
      mutated = true;
    } catch {
      continue;
    }
  }

  for (const rel of cache.pages.keys()) {
    if (!seen.has(rel)) {
      cache.pages.delete(rel);
      mutated = true;
    }
  }

  if (mutated) {
    const df = new Map<string, number>();
    let totalLen = 0;
    for (const page of cache.pages.values()) {
      totalLen += page.docLen;
      for (const tok of page.fieldFreqs.keys()) {
        df.set(tok, (df.get(tok) ?? 0) + 1);
      }
    }
    cache.df = df;
    cache.avgDocLen = cache.pages.size > 0 ? totalLen / cache.pages.size : 1;
  }

  cache.lastScanMs = now;
  return cache;
}

function scorePage(page: IndexedPage, cache: VaultCache, query: string, qTokens: string[]): number {
  const qLower = query.toLowerCase().trim();
  if (!qLower) return 0;

  let score = 0;
  if (page.titleLower === qLower || page.aliasesLower.includes(qLower)) {
    score += 18;
  } else if (
    qLower.length >= 2 &&
    (page.titleLower.includes(qLower) || page.aliasesLower.some((a) => a.includes(qLower)))
  ) {
    score += 11;
  } else if (qLower.length >= 2 && page.bodyLower.includes(qLower)) {
    score += 6;
  }

  const N = Math.max(cache.pages.size, 1);
  const k1 = 1.5;
  const b = 0.75;

  for (const tok of qTokens) {
    const tf = page.fieldFreqs.get(tok) ?? 0;
    if (tf <= 0) continue;
    const docFreq = cache.df.get(tok) ?? 1;
    const idf = Math.log(1 + (N - docFreq + 0.5) / (docFreq + 0.5));
    const denom = tf + k1 * (1 - b + b * (page.docLen / cache.avgDocLen));
    score += idf * ((tf * (k1 + 1)) / denom);
  }

  return Number(score.toFixed(3));
}

function disambiguateVaultNames(roots: readonly string[]): Map<string, string> {
  const counts = new Map<string, number>();
  for (const r of roots) {
    const base = path.basename(r) || "wiki";
    counts.set(base, (counts.get(base) ?? 0) + 1);
  }
  const names = new Map<string, string>();
  for (const r of roots) {
    const base = path.basename(r) || "wiki";
    if ((counts.get(base) ?? 0) > 1) {
      const parent = path.basename(path.dirname(r));
      names.set(r, parent ? `${parent}/${base}` : base);
    } else {
      names.set(r, base);
    }
  }
  return names;
}

export function searchWikiMulti(
  roots: readonly string[],
  query: string,
  limit = MAX_HITS,
): WikiHit[] {
  const q = query.trim();
  if (!q || roots.length === 0) return [];
  const qTokens = [...new Set(tokenizeSearch(q))];
  const names = disambiguateVaultNames(roots);
  const hits: WikiHit[] = [];

  for (const root of roots) {
    const cache = getVaultCache(root);
    const vaultLabel = names.get(cache.root) ?? cache.name;
    for (const page of cache.pages.values()) {
      const score = scorePage(page, cache, q, qTokens);
      if (score <= 0) continue;
      hits.push({
        vault: vaultLabel,
        vaultRoot: cache.root,
        fullPath: page.fullPath,
        title: page.title,
        aliases: page.aliases,
        links: page.links,
        path: page.relPath,
        score,
        summary: page.summary,
        snippet: page.snippet,
      });
    }
  }

  hits.sort((a, b) => b.score - a.score);
  return hits.slice(0, Math.max(1, Math.min(limit, MAX_HITS)));
}

export function searchWiki(
  root: string,
  query: string,
  limit = MAX_HITS,
): WikiHit[] {
  return searchWikiMulti([path.resolve(expandHome(root))], query, limit);
}

/**
 * Fast (<3ms) in-memory pre-retrieval for first-pass translation & dictionary cards.
 * Only injects high-confidence matches so irrelevant wiki pages do not pollute prompts.
 */
export function preRetrieveWikiContext(
  roots: readonly string[],
  text?: string,
  reading?: string,
  limit = 3,
): { promptBlock: string; refs: WikiRef[] } {
  if (roots.length === 0) return { promptBlock: "", refs: [] };
  const primary = (text || "").trim().slice(0, 600);
  const windowHint = (reading || "")
    .split("\n")
    .filter((l) => l.startsWith("窗口：") || l.startsWith("网址："))
    .join(" ")
    .slice(0, 200);
  const combined = `${primary} ${windowHint}`.trim();
  if (!combined) return { promptBlock: "", refs: [] };

  const hits = searchWikiMulti(roots, combined, limit * 2);
  const lowerCombined = combined.toLowerCase();
  const strong = hits
    .filter((hit) => {
      if (hit.score >= 5.5) return true;
      const t = (hit.title || "").toLowerCase();
      if (t.length >= 2 && lowerCombined.includes(t)) return true;
      return (hit.aliases || []).some(
        (a) => a.length >= 2 && lowerCombined.includes(a.toLowerCase()),
      );
    })
    .slice(0, limit);

  if (strong.length === 0) return { promptBlock: "", refs: [] };

  const lines: string[] = [];
  const refs: WikiRef[] = [];
  for (const hit of strong) {
    const aliasText =
      hit.aliases && hit.aliases.length > 0
        ? `（别名：${hit.aliases.join(" / ")}）`
        : "";
    lines.push(
      `- [${hit.vault}] ${hit.title || hit.path}${aliasText}：${hit.summary.replaceAll("\n", " ")}`,
    );
    if (hit.fullPath && hit.vault) {
      refs.push({
        vault: hit.vault,
        path: hit.path,
        fullPath: hit.fullPath,
        title: hit.title || path.basename(hit.path, ".md"),
      });
    }
  }

  return {
    promptBlock: lines.join("\n"),
    refs,
  };
}

export function readWikiPage(
  root: string,
  rel: string,
  options?: { section?: string; offset?: number; maxChars?: number },
): string {
  const file = resolveUnderWiki(root, rel);
  if (!file.toLowerCase().endsWith(".md")) throw new Error("只能阅读 .md 页面");
  if (!fs.existsSync(file)) throw new Error(`找不到 ${rel}`);
  let body = fs.readFileSync(file, "utf8");

  if (options?.section?.trim()) {
    const needle = options.section.trim().toLowerCase();
    const lines = body.replaceAll("\r\n", "\n").split("\n");
    let startIdx = -1;
    let startLevel = 0;
    for (let i = 0; i < lines.length; i++) {
      const m = lines[i].match(/^(#{1,6})\s+(.+)$/);
      if (!m) continue;
      if (startIdx < 0) {
        if (m[2].toLowerCase().includes(needle)) {
          startIdx = i;
          startLevel = m[1].length;
        }
      } else if (m[1].length <= startLevel) {
        body = lines.slice(startIdx, i).join("\n");
        startIdx = -2;
        break;
      }
    }
    if (startIdx >= 0) {
      body = lines.slice(startIdx).join("\n");
    }
  }

  const maxChars = Math.max(500, Math.min(options?.maxChars ?? MAX_READ, 20000));
  const offset = Math.max(0, options?.offset ?? 0);
  if (offset > 0) body = body.slice(offset);
  if (body.length <= maxChars) return body;
  return `${body.slice(0, maxChars)}\n\n[截断，总长剩余 ${body.length - maxChars} 字符，可传 offset=${offset + maxChars} 继续读取]`;
}

function resolvePageAcrossRoots(
  roots: readonly string[],
  rawSpec: string,
): { root: string; vault: string; relPath: string; fullPath: string; title: string } {
  const names = disambiguateVaultNames(roots);
  let targetVault: string | undefined;
  let rel = rawSpec.trim();

  const bracketMatch = rel.match(/^\[([^\]]+)\]\s*(.+)$/);
  if (bracketMatch) {
    targetVault = bracketMatch[1].trim();
    rel = bracketMatch[2].trim();
  } else {
    const colonIdx = rel.indexOf(":");
    if (colonIdx > 1) {
      const prefix = rel.slice(0, colonIdx).trim();
      if ([...names.values()].some((v) => v.toLowerCase() === prefix.toLowerCase())) {
        targetVault = prefix;
        rel = rel.slice(colonIdx + 1).trim();
      }
    }
  }

  const candidates = targetVault
    ? roots.filter(
        (r) => (names.get(r) ?? "").toLowerCase() === targetVault?.toLowerCase(),
      )
    : roots;

  for (const root of candidates.length > 0 ? candidates : roots) {
    const file = resolveUnderWiki(root, rel);
    if (file.toLowerCase().endsWith(".md") && fs.existsSync(file)) {
      const cache = getVaultCache(root);
      const normRel = path.relative(root, file).replaceAll(path.sep, "/");
      const page = cache.pages.get(normRel);
      return {
        root,
        vault: names.get(root) ?? cache.name,
        relPath: normRel,
        fullPath: file,
        title: page?.title || path.basename(file, ".md"),
      };
    }
  }

  // Also allow wikilink-style bare page name without folder/extension
  const slug = rel.replace(/\.md$/i, "").toLowerCase();
  for (const root of candidates.length > 0 ? candidates : roots) {
    const cache = getVaultCache(root);
    for (const page of cache.pages.values()) {
      const base = path.basename(page.relPath, ".md").toLowerCase();
      if (base === slug || page.titleLower === slug) {
        return {
          root,
          vault: names.get(root) ?? cache.name,
          relPath: page.relPath,
          fullPath: page.fullPath,
          title: page.title,
        };
      }
    }
  }

  if (roots.length > 0) {
    // Trigger standard validation errors (extension / traversal / not found)
    readWikiPage(roots[0], rel);
  }
  throw new Error(`找不到 ${rawSpec}`);
}

export function createWikiTools(
  getRoots: () => string[],
  onCite?: (ref: WikiRef) => void,
) {
  const wikiIndex = defineTool({
    name: "wiki_index",
    label: "Wiki 目录",
    description:
      "查看已挂载的本地 llm-wiki 目录索引（优先返回 wiki/index.md，若无则列出词条概览）。",
    promptSnippet: "wiki_index: 查看本地 wiki 目录总览",
    executionMode: "parallel",
    parameters: Type.Object({}),
    async execute() {
      const roots = getRoots();
      if (roots.length === 0) {
        return {
          content: [{ type: "text" as const, text: "未配置 wiki 目录" }],
          details: {},
        };
      }
      const names = disambiguateVaultNames(roots);
      const blocks: string[] = [];
      for (const root of roots) {
        const cache = getVaultCache(root);
        const label = names.get(root) ?? cache.name;
        if (cache.indexMdPath && fs.existsSync(cache.indexMdPath)) {
          const raw = fs.readFileSync(cache.indexMdPath, "utf8").slice(0, 5000);
          blocks.push(`### [${label}] index.md\n${raw}`);
        } else {
          const sample = [...cache.pages.values()]
            .slice(0, 40)
            .map((p) => `- ${p.relPath}: ${p.title} — ${p.summary.slice(0, 80)}`)
            .join("\n");
          blocks.push(
            `### [${label}] 共 ${cache.pages.size} 篇\n${sample || "（空）"}`,
          );
        }
      }
      return {
        content: [{ type: "text" as const, text: blocks.join("\n\n") }],
        details: {},
      };
    },
  });

  const wikiSearch = defineTool({
    name: "wiki_search",
    label: "Wiki 检索",
    description:
      "在用户本地多个 llm-wiki 里按中英文关键词、别名或概念检索页面。返回库名、相对路径、标题、关联双链和摘要。需要正文时调用 wiki_read。",
    promptSnippet: "wiki_search: 可多次检索本地多库 wiki",
    executionMode: "parallel",
    parameters: Type.Object({
      query: Type.String({ description: "检索词，支持中文短语、英文术语或别名" }),
      limit: Type.Optional(Type.Number({ description: "最多返回几条，默认 6" })),
    }),
    async execute(_id, params) {
      const roots = getRoots();
      if (roots.length === 0) {
        return {
          content: [{ type: "text" as const, text: "未配置 wiki 目录" }],
          details: {},
        };
      }
      try {
        const hits = searchWikiMulti(roots, params.query, params.limit ?? 6);
        if (hits.length === 0) {
          return {
            content: [{ type: "text" as const, text: "没有命中。可换关键词，或先用 wiki_index 查看目录。" }],
            details: {},
          };
        }
        const text = hits
          .map((hit) => {
            const links =
              hit.links && hit.links.length > 0
                ? `\n  关联: ${hit.links.slice(0, 6).map((l) => `[[${l}]]`).join(", ")}`
                : "";
            return `- [${hit.vault}] ${hit.path} (${hit.title}, score ${hit.score})${links}\n  ${hit.snippet.replaceAll("\n", " ")}`;
          })
          .join("\n");
        return { content: [{ type: "text" as const, text }], details: {} };
      } catch (error) {
        const message = error instanceof Error ? error.message : String(error);
        return {
          content: [{ type: "text" as const, text: `检索失败：${message}` }],
          details: {},
        };
      }
    },
  });

  const wikiRead = defineTool({
    name: "wiki_read",
    label: "Wiki 阅读",
    description:
      "阅读 wiki 中的一篇 Markdown。path 可用 wiki_search 返回的相对路径（多库时可用 [库名] path 或直接传双链词条名）。支持 section 按章节读取或 offset 分段读取长文。",
    promptSnippet: "wiki_read: 阅读 wiki 页面正文或指定章节",
    executionMode: "parallel",
    parameters: Type.Object({
      path: Type.String({ description: "相对于 wiki 根目录的 .md 路径或双链页面名" }),
      section: Type.Optional(Type.String({ description: "可选：只读取匹配的章节标题" })),
      offset: Type.Optional(Type.Number({ description: "可选：字符偏移量，用于分段续读长文" })),
    }),
    async execute(_id, params) {
      const roots = getRoots();
      if (roots.length === 0) {
        return {
          content: [{ type: "text" as const, text: "未配置 wiki 目录" }],
          details: {},
        };
      }
      try {
        const resolved = resolvePageAcrossRoots(roots, params.path);
        const text = readWikiPage(resolved.root, resolved.relPath, {
          section: params.section,
          offset: params.offset,
        });
        onCite?.({
          vault: resolved.vault,
          path: resolved.relPath,
          fullPath: resolved.fullPath,
          title: resolved.title,
        });
        return { content: [{ type: "text" as const, text }], details: {} };
      } catch (error) {
        const message = error instanceof Error ? error.message : String(error);
        return {
          content: [{ type: "text" as const, text: `阅读失败：${message}` }],
          details: {},
        };
      }
    },
  });

  return [wikiIndex, wikiSearch, wikiRead];
}

export interface VaultCaptureContext {
  vaultRoot: string;
  vaultName: string;
  hasWikiSubdir: boolean;
  schemaDoc: string;
  indexMd: string;
  recentLog: string;
  existingMatches: { path: string; title: string; content: string }[];
}

export function loadVaultContextForCapture(
  vaultRootInput: string,
  query: string,
): VaultCaptureContext {
  const vaultRoot = path.resolve(expandHome(vaultRootInput));
  if (!isDirectory(vaultRoot)) {
    throw new Error(`默认 Wiki 目录不存在：${vaultRoot}`);
  }
  const hasWikiSubdir = isDirectory(path.join(vaultRoot, "wiki"));
  const wikiDir = hasWikiSubdir ? path.join(vaultRoot, "wiki") : vaultRoot;

  let schemaDoc = "";
  for (const name of ["CLAUDE.md", "AGENTS.md", "SCHEMA.md", "README.md"]) {
    const p = path.join(vaultRoot, name);
    if (fs.existsSync(p)) {
      try {
        schemaDoc = fs.readFileSync(p, "utf8").slice(0, 3500);
        break;
      } catch {
        // ignore
      }
    }
  }

  let indexMd = "";
  const indexPath = path.join(wikiDir, "index.md");
  if (fs.existsSync(indexPath)) {
    try {
      indexMd = fs.readFileSync(indexPath, "utf8").slice(0, 4500);
    } catch {
      // ignore
    }
  }

  let recentLog = "";
  const logPath = path.join(wikiDir, "log.md");
  if (fs.existsSync(logPath)) {
    try {
      const rawLog = fs.readFileSync(logPath, "utf8");
      recentLog = rawLog.slice(-1200);
    } catch {
      // ignore
    }
  }

  const hits = searchWiki(vaultRoot, query, 2).filter((h) => h.score >= 4.0);
  const existingMatches = hits.map((h) => ({
    path: h.path,
    title: h.title || path.basename(h.path, ".md"),
    content: readWikiPage(vaultRoot, h.path, { maxChars: 5000 }),
  }));

  return {
    vaultRoot,
    vaultName: path.basename(vaultRoot) || "wiki",
    hasWikiSubdir,
    schemaDoc,
    indexMd,
    recentLog,
    existingMatches,
  };
}

function atomicWriteUtf8(targetPath: string, content: string): void {
  const dir = path.dirname(targetPath);
  fs.mkdirSync(dir, { recursive: true });
  const tmp = path.join(dir, `.liuli-tmp-${process.pid}-${randomUUID()}`);
  fs.writeFileSync(tmp, content, "utf8");
  fs.renameSync(tmp, targetPath);
}

export function applyWikiCapture(
  vaultRootInput: string,
  spec: {
    relativePath: string;
    title: string;
    summary: string;
    markdown: string;
    logEntry?: string;
  },
): WikiCaptureResult {
  const vaultRoot = path.resolve(expandHome(vaultRootInput));
  if (!isDirectory(vaultRoot)) {
    throw new Error(`Wiki 目录不存在：${vaultRoot}`);
  }
  const hasWikiSubdir = isDirectory(path.join(vaultRoot, "wiki"));
  const wikiDir = hasWikiSubdir ? path.join(vaultRoot, "wiki") : vaultRoot;

  let rel = spec.relativePath
    .trim()
    .replace(/\\/g, "/")
    .replace(/^\/+/, "");
  if (!rel.toLowerCase().endsWith(".md")) rel = `${rel}.md`;
  if (
    hasWikiSubdir &&
    !rel.startsWith("wiki/") &&
    !rel.includes("/")
  ) {
    rel = `wiki/${rel}`;
  }
  const lowerBase = path.basename(rel).toLowerCase();
  if (lowerBase === "index.md" || lowerBase === "log.md") {
    throw new Error("目标词条不能直接覆盖 index.md 或 log.md");
  }

  const fullPath = resolveUnderWiki(vaultRoot, rel);
  const existed = fs.existsSync(fullPath);
  const cleanMarkdown = `${spec.markdown.trim()}\n`;
  atomicWriteUtf8(fullPath, cleanMarkdown);

  const normRel = path.relative(vaultRoot, fullPath).replaceAll(path.sep, "/");
  const linkRel = hasWikiSubdir && normRel.startsWith("wiki/")
    ? normRel.slice("wiki/".length)
    : normRel;
  const title = spec.title.trim() || path.basename(normRel, ".md");
  const summary = spec.summary.trim().replace(/\r?\n/g, " ");

  // Synchronously update index.md in wikiDir (supports both wiki/ layout and flat vaults)
  const indexPath = path.join(wikiDir, "index.md");
  let currentIndex = fs.existsSync(indexPath)
    ? fs.readFileSync(indexPath, "utf8").replaceAll("\r\n", "\n")
    : "# Wiki Index\n\n";
  const entryLine = `- [${title}](${linkRel}) — ${summary}`;
  const escapedLink = linkRel.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const lineRe = new RegExp(`^-\\s*\\[[^\\]]+\\]\\((?:\\.\\/)?(?:wiki\\/)?${escapedLink}\\).*$`, "m");
  if (lineRe.test(currentIndex)) {
    currentIndex = currentIndex.replace(lineRe, entryLine);
  } else {
    currentIndex = `${currentIndex.trimEnd()}\n${entryLine}\n`;
  }
  atomicWriteUtf8(indexPath, currentIndex);

  // Synchronously append to log.md in wikiDir
  const logPath = path.join(wikiDir, "log.md");
  const today = new Date().toISOString().slice(0, 10);
  const verb = existed ? "update" : "ingest";
  const note = (spec.logEntry?.trim() || `${title} (${linkRel}) — ${summary}`).replace(/\r?\n/g, " ");
  const logHeader = `## [${today}] ${verb} | ${title}`;
  const logLine = `${logHeader}\n\n- ${note}\n`;
  const prevLog = fs.existsSync(logPath)
    ? fs.readFileSync(logPath, "utf8").replaceAll("\r\n", "\n")
    : "# Wiki Log\n";
  atomicWriteUtf8(logPath, `${prevLog.trimEnd()}\n\n${logLine}`);

  invalidateVaultCache(vaultRoot);

  return {
    ok: true,
    action: existed ? "updated" : "created",
    vault: path.basename(vaultRoot) || "wiki",
    path: normRel,
    fullPath,
    title,
    summary,
  };
}
