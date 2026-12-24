const $ = (id) => document.getElementById(id);
const api = window.liuli;
const SVG_NS = "http://www.w3.org/2000/svg";

let mode = "translate",
  image,
  busy = false,
  stopping = false,
  cancelled = false,
  hasResult = false,
  recognizingLocalOCR = false;
let followupOpen = false;
let health = { ok: false };
let configuringModel = false,
  refreshGeneration = 0;
let shared = {
  preferences: {
    targetLang: "zh",
    panelFontScale: "standard",
    enableDictionaryHighlight: true,
    enableContextAwareness: true,
    wikiRoot: "",
    wikiRoots: [],
    defaultWikiRoot: "",
  },
  pinned: false,
  taskRunning: false,
  loginRunning: false,
};
let preferencesKey;
let canContinueSession = false;
let conversationId = crypto.randomUUID();
let renderAsLatex = false;
let activeRequestId;
let activeAction = "task";
let responseElement = $("primary-result");
let activeAssistantRefsBar = null;
let rawTaskStream = "";
let rawFollowupStream = "";
let primaryResultText = "";
let vocabItems = [];
let primaryWikiRefs = [];
let sourceEditing = false;
let activeVocabId = null;
let popoverCloseTimer = null;
let currentReading = null;
let contextDismissed = false;
let capturingWiki = false;
const capturedWikiKeys = new Set();
let speakingTag = null;
let noticeOpenPath = null;
let lockedStreamWidth = null;

const COMPACT_PANEL_WIDTH = 348;
const STANDARD_PANEL_WIDTH = 440;
const WIDE_PANEL_WIDTH = 540;

function computeSmartAutoWidth() {
  if (followupOpen || mode === "latex") return WIDE_PANEL_WIDTH;
  if (lockedStreamWidth) return lockedStreamWidth;
  const src = String($("source").value || "").trim();
  const res = busy ? "" : String(primaryResultText || "").trim();
  const srcLines = src ? src.split(/\r?\n/).length : 0;
  const resLines = res ? res.split(/\r?\n/).length : 0;
  if (src.length > 160 || srcLines >= 4 || res.length > 260 || resLines >= 6) {
    return WIDE_PANEL_WIDTH;
  }
  const editing = sourceEditing || !$("source").classList.contains("captured");
  if (!editing && !image && mode === "translate" && src && srcLines <= 1 && !/\s/.test(src)) {
    const hasCJK = /[\u3040-\u9fff\uac00-\ud7af\uf900-\ufaff]/.test(src);
    const maxCompact = hasCJK ? 8 : 20;
    if (src.length <= maxCompact && res.length <= 120 && resLines <= 3) {
      return COMPACT_PANEL_WIDTH;
    }
  }
  return STANDARD_PANEL_WIDTH;
}

function svgEl(tag, attrs = {}) {
  const el = document.createElementNS(SVG_NS, tag);
  for (const [k, v] of Object.entries(attrs)) el.setAttribute(k, v);
  return el;
}

function createActionIconButton({ title, iconPaths, checkable = false, speakable = false }) {
  const btn = document.createElement("button");
  btn.type = "button";
  btn.className = `inline-icon${checkable ? " checkable" : ""}`;
  btn.title = title;
  btn.setAttribute("aria-label", title);

  const mainSvg = svgEl("svg", {
    viewBox: "0 0 16 16",
    class: speakable ? "icon-speak" : "icon-main",
  });
  for (const spec of iconPaths) {
    mainSvg.append(svgEl(spec.tag || "path", spec.attrs));
  }
  btn.append(mainSvg);

  if (checkable) {
    const checkSvg = svgEl("svg", { viewBox: "0 0 16 16", class: "icon-check" });
    checkSvg.append(svgEl("path", { d: "m3 8.5 3.2 3.2L13 4.8" }));
    btn.append(checkSvg);
  }
  if (speakable) {
    const stopSvg = svgEl("svg", { viewBox: "0 0 16 16", class: "icon-stop" });
    stopSvg.append(svgEl("rect", { x: "4", y: "4", width: "8", height: "8", rx: "1.2", fill: "currentColor" }));
    btn.append(stopSvg);
  }
  return btn;
}

function flashCheck(btn) {
  if (!btn) return;
  btn.classList.add("checked");
  clearTimeout(btn._checkTimer);
  btn._checkTimer = setTimeout(() => {
    btn.classList.remove("checked");
  }, 1300);
}

function stopSpeech() {
  try {
    if (window.speechSynthesis) window.speechSynthesis.cancel();
  } catch {}
  speakingTag = null;
  syncSpeechButtons();
}

function detectSpeechLang(text) {
  if (/[\u3040-\u30ff]/.test(text)) return "ja-JP";
  if (/[\uac00-\ud7af]/.test(text)) return "ko-KR";
  if (/[\u4e00-\u9fff]/.test(text)) return $("target").value === "zh-TW" ? "zh-TW" : "zh-CN";
  if (/[\u0400-\u04ff]/.test(text)) return "ru-RU";
  return "en-US";
}

function syncSpeechButtons() {
  $("speak-source").classList.toggle("speaking", speakingTag === "source");
  $("speak-source").title = speakingTag === "source" ? "停止朗读" : "朗读原文";
  $("speak-result").classList.toggle("speaking", speakingTag === "result");
  $("speak-result").title = speakingTag === "result" ? "停止朗读" : "朗读译文";
  for (const el of document.querySelectorAll("[data-speak-tag]")) {
    const active = speakingTag === el.dataset.speakTag;
    el.classList.toggle("speaking", active);
  }
}

function toggleSpeak(text, tag) {
  const clean = String(text || "").trim();
  if (!clean || !window.speechSynthesis || typeof window.SpeechSynthesisUtterance !== "function") {
    return;
  }
  if (speakingTag === tag) {
    stopSpeech();
    return;
  }
  try {
    window.speechSynthesis.cancel();
    const utter = new window.SpeechSynthesisUtterance(clean);
    const lang = detectSpeechLang(clean);
    utter.lang = lang;
    const prefix = lang.split("-")[0].toLowerCase();
    const voices = window.speechSynthesis.getVoices?.() || [];
    const matched =
      voices.find((v) => v.lang?.toLowerCase() === lang.toLowerCase()) ||
      voices.find((v) => v.lang?.toLowerCase().startsWith(prefix));
    if (matched) utter.voice = matched;
    speakingTag = tag;
    syncSpeechButtons();
    const finish = () => {
      if (speakingTag === tag) {
        speakingTag = null;
        syncSpeechButtons();
      }
    };
    utter.onend = finish;
    utter.onerror = finish;
    window.speechSynthesis.speak(utter);
  } catch {
    speakingTag = null;
    syncSpeechButtons();
  }
}

function activeWikiConfig() {
  const prefs = shared.preferences || {};
  const roots =
    Array.isArray(prefs.wikiRoots) && prefs.wikiRoots.length > 0
      ? prefs.wikiRoots.filter(Boolean)
      : prefs.wikiRoot
        ? [prefs.wikiRoot]
        : [];
  const def =
    prefs.defaultWikiRoot && roots.includes(prefs.defaultWikiRoot)
      ? prefs.defaultWikiRoot
      : roots[0] || "";
  return {
    wikiRoot: def || undefined,
    wikiRoots: roots.length > 0 ? roots : undefined,
    defaultWikiRoot: def || undefined,
  };
}

function activeReading() {
  if (shared.preferences?.enableContextAwareness === false || contextDismissed) return undefined;
  return currentReading?.formatted || undefined;
}

function syncContextBadge() {
  const showBadge =
    shared.preferences?.enableContextAwareness !== false &&
    !contextDismissed &&
    Boolean(currentReading?.badge);
  $("context-badge").hidden = !showBadge;
  $("context-badge-text").textContent = showBadge ? `✦ ${currentReading.badge}` : "";
}

$("dismiss-context").addEventListener("click", () => {
  contextDismissed = true;
  syncContextBadge();
});

function hideVocabPopover() {
  clearTimeout(popoverCloseTimer);
  popoverCloseTimer = null;
  $("vocab-popover").hidden = true;
  $("vocab-popover").replaceChildren();
  setActiveVocab(null);
}

function scheduleHideVocabPopover() {
  clearTimeout(popoverCloseTimer);
  popoverCloseTimer = setTimeout(() => {
    hideVocabPopover();
  }, 220);
}

function setActiveVocab(id) {
  activeVocabId = id;
  for (const span of document.querySelectorAll(".vocab-term")) {
    span.classList.toggle("vocab-active", Boolean(id) && span.dataset.vocabId === id);
  }
}

function vocabIdFor(item) {
  return String(item?.source || "").trim().toLowerCase();
}

function formatVocabCaptureBody(item) {
  const lines = [`${item.source}${item.target ? ` — ${item.target}` : ""}`];
  if (item.phonetic) lines.push(`音标：${item.phonetic}`);
  if (Array.isArray(item.pos) && item.pos.length) {
    lines.push("释义：\n" + item.pos.map((p) => `- ${p}`).join("\n"));
  }
  if (item.contextMeaning) lines.push(`当前语境义：${item.contextMeaning}`);
  if (item.example) {
    lines.push(`例句：${item.example}${item.exampleTranslation ? `\n译文：${item.exampleTranslation}` : ""}`);
  }
  return lines.join("\n");
}

function showVocabPopover(item, anchorEl) {
  clearTimeout(popoverCloseTimer);
  const id = vocabIdFor(item);
  setActiveVocab(id);
  const pop = $("vocab-popover");
  pop.replaceChildren();

  const head = document.createElement("div");
  head.className = "vocab-head";
  const word = document.createElement("span");
  word.className = "vocab-word";
  word.textContent = item.source;
  head.append(word);
  if (item.phonetic) {
    const phon = document.createElement("span");
    phon.className = "vocab-phonetic";
    phon.textContent = item.phonetic;
    head.append(phon);
  }

  const actions = document.createElement("div");
  actions.className = "vocab-actions";
  const speakTag = `vocab:${id}`;
  const speakBtn = createActionIconButton({
    title: "朗读词汇",
    speakable: true,
    iconPaths: [
      { attrs: { d: "M2.5 6.2h2.6L8.5 3v10L5.1 9.8H2.5z" } },
      { attrs: { d: "M11 5.5a3.6 3.6 0 0 1 0 5M12.8 3.8a6 6 0 0 1 0 8.4" } },
    ],
  });
  speakBtn.dataset.speakTag = speakTag;
  speakBtn.classList.toggle("speaking", speakingTag === speakTag);
  speakBtn.addEventListener("click", (e) => {
    e.stopPropagation();
    toggleSpeak(item.source, speakTag);
  });

  const copyBtn = createActionIconButton({
    title: "拷贝释义",
    checkable: true,
    iconPaths: [
      { tag: "rect", attrs: { x: "5", y: "5", width: "8", height: "9", rx: "1.4" } },
      { attrs: { d: "M10 5V2H2v9h3" } },
    ],
  });
  copyBtn.addEventListener("click", (e) => {
    e.stopPropagation();
    const copyVal = item.target || item.contextMeaning || item.source;
    api.copy(copyVal).then(() => flashCheck(copyBtn)).catch(fail);
  });
  actions.append(speakBtn, copyBtn);

  const { defaultWikiRoot } = activeWikiConfig();
  if (defaultWikiRoot) {
    const capKey = `vocab:${id}`;
    const wikiBtn = createActionIconButton({
      title: "一键记入默认 llm-wiki",
      checkable: true,
      iconPaths: [{ attrs: { d: "M4 2.5h8a1 1 0 0 1 1 1v10l-5-3-5 3v-10a1 1 0 0 1 1-1Z" } }],
    });
    if (capturedWikiKeys.has(capKey)) wikiBtn.classList.add("captured");
    wikiBtn.disabled = capturingWiki;
    wikiBtn.addEventListener("click", (e) => {
      e.stopPropagation();
      void captureToWiki({
        term: item.source,
        content: formatVocabCaptureBody(item),
        feedbackKey: capKey,
        button: wikiBtn,
      });
    });
    actions.append(wikiBtn);
  }
  head.append(actions);
  pop.append(head);

  if (item.target) {
    const target = document.createElement("div");
    target.className = "vocab-target";
    target.textContent = item.target;
    pop.append(target);
  }
  if (item.contextMeaning) {
    const row = document.createElement("div");
    row.className = "vocab-ctx-row";
    const tag = document.createElement("span");
    tag.className = "vocab-ctx-tag";
    tag.textContent = "语境";
    const val = document.createElement("span");
    val.textContent = item.contextMeaning;
    row.append(tag, val);
    pop.append(row);
  }
  if (Array.isArray(item.pos) && item.pos.length) {
    const posBox = document.createElement("div");
    posBox.className = "vocab-pos-list";
    for (const line of item.pos) {
      const p = document.createElement("div");
      p.textContent = line;
      posBox.append(p);
    }
    pop.append(posBox);
  }
  if (item.example) {
    const exBox = document.createElement("div");
    exBox.className = "vocab-example";
    const exSrc = document.createElement("div");
    exSrc.className = "vocab-example-src";
    exSrc.textContent = item.example;
    exBox.append(exSrc);
    if (item.exampleTranslation) {
      const exTr = document.createElement("div");
      exTr.className = "vocab-example-tr";
      exTr.textContent = item.exampleTranslation;
      exBox.append(exTr);
    }
    pop.append(exBox);
  }

  pop.style.maxHeight = "";
  pop.hidden = false;
  const anchor = anchorEl.getBoundingClientRect();
  const popRect = pop.getBoundingClientRect();
  let left = Math.round(anchor.left);
  left = Math.max(10, Math.min(left, innerWidth - popRect.width - 10));
  const spaceBelow = innerHeight - anchor.bottom - 14;
  const spaceAbove = anchor.top - 14;
  let top;
  if (spaceBelow >= popRect.height || spaceBelow >= spaceAbove) {
    top = Math.round(anchor.bottom + 8);
    pop.style.maxHeight = `${Math.max(84, Math.floor(innerHeight - top - 8))}px`;
  } else {
    const maxH = Math.max(84, Math.floor(anchor.top - 16));
    pop.style.maxHeight = `${maxH}px`;
    top = Math.max(8, Math.round(anchor.top - Math.min(popRect.height, maxH) - 8));
  }
  pop.style.left = `${left}px`;
  pop.style.top = `${top}px`;
}

$("vocab-popover").addEventListener("pointerenter", () => {
  clearTimeout(popoverCloseTimer);
});
$("vocab-popover").addEventListener("pointerleave", () => {
  scheduleHideVocabPopover();
});

function buildHighlightedNodes(text, role) {
  const frag = document.createDocumentFragment();
  if (!text) return frag;
  const highlightOn =
    !busy &&
    shared.preferences?.enableDictionaryHighlight !== false &&
    vocabItems.length > 0 &&
    (mode === "translate" || mode === "ocr-translate");
  if (!highlightOn) {
    frag.append(document.createTextNode(text));
    return frag;
  }
  const segments = window.resultFormat.matchVocabSegments(text, vocabItems, role);
  for (const seg of segments) {
    if (!seg.item) {
      frag.append(document.createTextNode(seg.text));
    } else {
      const span = document.createElement("span");
      const id = vocabIdFor(seg.item);
      span.className = "vocab-term";
      if (activeVocabId && activeVocabId === id) span.classList.add("vocab-active");
      span.dataset.vocabId = id;
      span.textContent = seg.text;
      span.addEventListener("pointerenter", () => showVocabPopover(seg.item, span));
      span.addEventListener("pointerleave", () => scheduleHideVocabPopover());
      frag.append(span);
    }
  }
  return frag;
}

function renderPrimaryResult() {
  const container = $("primary-result");
  container.replaceChildren(buildHighlightedNodes(primaryResultText, "target"));
}

function syncSourceDisplay() {
  const sourceVal = $("source").value;
  const showRich =
    !busy &&
    !recognizingLocalOCR &&
    !sourceEditing &&
    shared.preferences?.enableDictionaryHighlight !== false &&
    vocabItems.length > 0 &&
    (mode === "translate" || mode === "ocr-translate") &&
    Boolean(sourceVal.trim());

  $("source-skeleton").hidden = !(recognizingLocalOCR && !sourceVal.trim());
  $("edit-source").hidden = !showRich;
  if (showRich) {
    $("source-rich").replaceChildren(buildHighlightedNodes(sourceVal, "source"));
    $("source-rich").hidden = false;
    $("source").hidden = true;
  } else {
    $("source-rich").hidden = true;
    $("source-rich").replaceChildren();
    $("source").hidden = Boolean(recognizingLocalOCR && !sourceVal.trim());
  }
}

function enterSourceEditMode() {
  hideVocabPopover();
  sourceEditing = true;
  syncSourceDisplay();
  resizeSource();
  $("source").focus();
}

$("source-rich").addEventListener("click", () => {
  if (window.getSelection()?.toString()) return;
  enterSourceEditMode();
});
$("edit-source").addEventListener("click", enterSourceEditMode);
document.querySelector('label[for="source"]')?.addEventListener("click", (event) => {
  if ($("source").hidden && !recognizingLocalOCR) {
    event.preventDefault();
    enterSourceEditMode();
  }
});

function renderWikiRefs(container, refs) {
  if (!container) return;
  container.replaceChildren();
  if (!Array.isArray(refs) || refs.length === 0) {
    container.hidden = true;
    return;
  }
  const seen = new Set();
  for (const ref of refs) {
    if (!ref || !ref.title) continue;
    const key = ref.fullPath || `${ref.vault}:${ref.path}`;
    if (seen.has(key)) continue;
    seen.add(key);
    const pill = document.createElement("button");
    pill.type = "button";
    pill.className = "wiki-pill";
    pill.title = `在默认编辑器中打开 [${ref.vault || "wiki"}] ${ref.path || ref.title}`;
    const label = document.createElement("span");
    label.className = "wiki-pill-label";
    label.textContent = `📖 ${ref.title}`;
    pill.append(label);
    pill.addEventListener("click", () => {
      if (ref.fullPath) api.openPath(ref.fullPath).catch(fail);
    });
    container.append(pill);
  }
  container.hidden = container.childElementCount === 0;
}

async function captureToWiki({ term, content, feedbackKey, button }) {
  if (capturingWiki) return;
  const clean = String(content || "").trim();
  if (!clean) return;
  const wikiCfg = activeWikiConfig();
  if (!wikiCfg.defaultWikiRoot) {
    message("error", "请先到「设置 → 通用 → 知识库」添加本地 Wiki 目录。");
    return;
  }
  capturingWiki = true;
  updateControls();
  try {
    const res = await api.wikiCapture({
      term: term || undefined,
      content: clean,
      context: conversationContext($("source").value.trim()),
      reading: activeReading(),
      ...wikiCfg,
      targetLang: $("target").value,
    });
    capturedWikiKeys.add(feedbackKey);
    if (button) {
      button.classList.add("captured");
      flashCheck(button);
    }
    if (res?.fullPath && res?.title) {
      primaryWikiRefs = [...primaryWikiRefs, {
        vault: res.vault || "",
        path: res.path || "",
        fullPath: res.fullPath,
        title: res.title,
      }];
      renderWikiRefs($("primary-wiki-refs"), primaryWikiRefs);
    }
    const verb = res?.action === "updated" ? "已合并更新" : "已新建词条";
    showNotice(`${verb}：${res?.title || ""}（${res?.path || "点击打开"}）`, res?.fullPath || null);
  } catch (error) {
    fail(error);
  } finally {
    capturingWiki = false;
    updateControls();
  }
}

function renderInlineTokensTo(parent, tokens) {
  for (const tok of tokens) {
    if (tok.type === "bold") {
      const strong = document.createElement("strong");
      strong.textContent = tok.value;
      parent.append(strong);
    } else if (tok.type === "code") {
      const code = document.createElement("code");
      code.className = "md-inline-code";
      code.textContent = tok.value;
      parent.append(code);
    } else if (tok.type === "math") {
      const span = document.createElement(tok.display ? "div" : "span");
      if (tok.display) span.className = "md-math-block";
      try {
        window.katex.render(tok.value, span, {
          displayMode: Boolean(tok.display),
          throwOnError: true,
          trust: false,
          maxExpand: 1000,
          maxSize: 20,
          strict: "ignore",
        });
        parent.append(span);
      } catch {
        parent.append(document.createTextNode(tok.display ? `$$${tok.value}$$` : `$${tok.value}$`));
      }
    } else {
      parent.append(document.createTextNode(tok.value));
    }
  }
}

function renderAssistantMarkdown(container, rawText) {
  const raw = String(rawText || "");
  container.dataset.raw = raw;
  if (!raw) {
    container.classList.remove("rich-markdown");
    container.replaceChildren();
    return;
  }
  const blocks = window.resultFormat.parseMarkdownBlocks(raw);
  if (
    blocks.length <= 1 &&
    blocks.every(
      (b) => b.type === "paragraph" && b.tokens.every((t) => t.type === "text"),
    )
  ) {
    container.classList.remove("rich-markdown");
    container.textContent = raw;
    return;
  }
  container.classList.add("rich-markdown");
  const frag = document.createDocumentFragment();
  for (const block of blocks) {
    if (block.type === "paragraph") {
      const p = document.createElement("p");
      p.className = "md-paragraph";
      renderInlineTokensTo(p, block.tokens);
      frag.append(p);
    } else if (block.type === "list-item") {
      const item = document.createElement("div");
      item.className = "md-list-item";
      const bullet = document.createElement("span");
      bullet.className = "md-bullet";
      bullet.textContent = block.bullet;
      const body = document.createElement("div");
      body.className = "md-list-body";
      renderInlineTokensTo(body, block.tokens);
      item.append(bullet, body);
      frag.append(item);
    } else if (block.type === "code") {
      const card = document.createElement("div");
      card.className = "md-code-card";
      const header = document.createElement("div");
      header.className = "md-code-header";
      const lang = document.createElement("span");
      lang.textContent = block.language || "code";
      const copyBtn = createActionIconButton({
        title: "拷贝代码",
        checkable: true,
        iconPaths: [
          { tag: "rect", attrs: { x: "5", y: "5", width: "8", height: "9", rx: "1.4" } },
          { attrs: { d: "M10 5V2H2v9h3" } },
        ],
      });
      copyBtn.addEventListener("click", () => {
        api.copy(block.code).then(() => flashCheck(copyBtn)).catch(fail);
      });
      header.append(lang, copyBtn);
      const pre = document.createElement("pre");
      pre.className = "md-code-pre";
      const code = document.createElement("code");
      code.textContent = block.code;
      pre.append(code);
      card.append(header, pre);
      frag.append(card);
    } else if (block.type === "math") {
      const mathDiv = document.createElement("div");
      mathDiv.className = "md-math-block";
      try {
        window.katex.render(block.value, mathDiv, {
          displayMode: true,
          throwOnError: true,
          trust: false,
          maxExpand: 1000,
          maxSize: 20,
          strict: "ignore",
        });
      } catch {
        mathDiv.textContent = block.value;
      }
      frag.append(mathDiv);
    }
  }
  container.replaceChildren(frag);
}

function resetConversation() {
  conversationId = crypto.randomUUID();
  canContinueSession = false;
  lockedStreamWidth = null;
  $("conversation").replaceChildren();
  $("conversation").hidden = true;
  followupOpen = false;
  $("followup-form").hidden = true;
  $("panel").classList.remove("conversation-open");
  responseElement = $("primary-result");
  activeAssistantRefsBar = null;
}

function appendMessage(role, text = "", label = role === "user" ? "你" : "回答") {
  const row = document.createElement("section");
  row.className = `chat-message ${role}`;
  row.dataset.role = role;

  const body = document.createElement("div");
  body.className = "chat-text";

  if (role === "user") {
    const heading = document.createElement("div");
    heading.className = "chat-label";
    heading.textContent = label;
    body.textContent = text;
    body.dataset.raw = text;
    row.append(heading, body);
    $("conversation").append(row);
    return { body, refsBar: null };
  }

  const msgId = crypto.randomUUID();
  const heading = document.createElement("div");
  heading.className = "chat-heading";
  const lbl = document.createElement("span");
  lbl.className = "chat-label";
  lbl.textContent = label;
  heading.append(lbl);

  const speakTag = `chat:${msgId}`;
  const speakBtn = createActionIconButton({
    title: "朗读回答",
    speakable: true,
    iconPaths: [
      { attrs: { d: "M2.5 6.2h2.6L8.5 3v10L5.1 9.8H2.5z" } },
      { attrs: { d: "M11 5.5a3.6 3.6 0 0 1 0 5M12.8 3.8a6 6 0 0 1 0 8.4" } },
    ],
  });
  speakBtn.dataset.speakTag = speakTag;
  speakBtn.addEventListener("click", () => {
    toggleSpeak(body.dataset.raw || body.textContent, speakTag);
  });

  const copyBtn = createActionIconButton({
    title: "拷贝回答",
    checkable: true,
    iconPaths: [
      { tag: "rect", attrs: { x: "5", y: "5", width: "8", height: "9", rx: "1.4" } },
      { attrs: { d: "M10 5V2H2v9h3" } },
    ],
  });
  copyBtn.addEventListener("click", () => {
    const val = body.dataset.raw || body.textContent;
    if (val) api.copy(val).then(() => flashCheck(copyBtn)).catch(fail);
  });
  heading.append(speakBtn, copyBtn);

  if (activeWikiConfig().defaultWikiRoot) {
    const capKey = `chat:${msgId}`;
    const wikiBtn = createActionIconButton({
      title: "记入默认 llm-wiki",
      checkable: true,
      iconPaths: [{ attrs: { d: "M4 2.5h8a1 1 0 0 1 1 1v10l-5-3-5 3v-10a1 1 0 0 1 1-1Z" } }],
    });
    wikiBtn.addEventListener("click", () => {
      const val = body.dataset.raw || body.textContent;
      if (val) {
        void captureToWiki({
          content: val,
          feedbackKey: capKey,
          button: wikiBtn,
        });
      }
    });
    heading.append(wikiBtn);
  }

  const refsBar = document.createElement("div");
  refsBar.className = "wiki-refs-bar";
  refsBar.hidden = true;

  renderAssistantMarkdown(body, text);
  row.append(heading, body, refsBar);
  $("conversation").append(row);
  return { body, refsBar };
}

function conversationContext(source) {
  const messages = [...$("conversation").children].map((row) => {
    const textEl = row.querySelector(".chat-text");
    const content = textEl?.dataset?.raw ?? textEl?.textContent ?? "";
    return `${row.dataset.role === "user" ? "用户" : "助手"}：\n${content}`;
  });
  return [`原文：\n${source}`, `结果：\n${primaryResultText || $("primary-result").textContent}`, ...messages].join("\n\n");
}

function fitContent() {
  $("panel").classList.remove("held-height");
}

function showNotice(text, openPath = null) {
  noticeOpenPath = openPath;
  $("notice").textContent = text || "";
  $("notice").hidden = !text;
  $("notice").classList.toggle("clickable", Boolean(openPath));
  $("notice").title = openPath ? "点击打开写入的 Wiki 页面" : "";
}

$("notice").addEventListener("click", () => {
  if (noticeOpenPath) api.openPath(noticeOpenPath).catch(fail);
});

$("error").addEventListener("click", () => {
  if ($("error").classList.contains("clickable")) {
    api.showSettings("accounts").catch(fail);
  }
});

function message(id, text, clickable = false) {
  if (id === "notice") {
    showNotice(text, null);
    return;
  }
  $(id).textContent = text || "";
  $(id).hidden = !text;
  if (id === "error") {
    $(id).classList.toggle("clickable", Boolean(text && clickable));
  }
}

function fail(error) {
  message(
    "error",
    String(error.message || error).replace(
      /^Error invoking remote method '[^']+': Error: /,
      "",
    ),
  );
}

function updateControls() {
  const blocked = busy || stopping || configuringModel || shared.taskRunning || shared.loginRunning;
  const hasSource = Boolean($("source").value.trim());
  const defaultVault = activeWikiConfig().defaultWikiRoot;
  $("translate").disabled = blocked || !health.ok;
  $("stop").hidden = !busy;
  $("model-label").disabled = blocked;
  $("copy").disabled = !hasResult;
  $("copy-source").disabled = !$("source").value;
  $("speak-source").disabled = !hasSource;
  $("speak-result").hidden = mode === "latex";
  $("speak-result").disabled = !hasResult;
  $("retry").disabled = blocked || !hasResult;
  $("capture-wiki").hidden = !defaultVault;
  $("capture-wiki").disabled = blocked || !hasResult || capturingWiki;
  $("ask").disabled = blocked;
  $("pin").setAttribute("aria-pressed", String(shared.pinned));
  $("panel").classList.toggle("running", busy);
}

function applyState(value) {
  shared = value;
  const key = JSON.stringify(value.preferences);
  if (key !== preferencesKey) {
    $("target").value = value.preferences.targetLang;
    preferencesKey = key;
    syncContextBadge();
    syncSourceDisplay();
    renderPrimaryResult();
  }
  updateControls();
}

async function refresh() {
  const generation = ++refreshGeneration;
  try {
    const [currentHealth, catalog] = await Promise.all([api.health(), api.models()]);
    if (generation !== refreshGeneration) return;
    health = currentHealth;
    $("status").textContent = health.ok ? "已就绪" : "未登录";
    $("status").classList.toggle("ready", health.ok);
    const select = $("model-label");
    select.replaceChildren();
    const groups = new Map();
    for (const model of catalog.models) {
      if (!groups.has(model.provider)) {
        const group = document.createElement("optgroup");
        group.label = model.provider;
        groups.set(model.provider, group);
        select.append(group);
      }
      groups.get(model.provider).append(
        new Option(`${model.name}${model.vision ? " · 视觉" : ""}`, `${model.provider}/${model.id}`),
      );
    }
    if (!catalog.models.length) {
      select.append(new Option(health.ok ? health.model : "添加账号…", catalog.current || ""));
    }
    select.append(new Option("设置…", "__settings__"));
    select.value = catalog.current || "";
    select.title = health.ok ? `${health.provider} / ${health.model} · 切换模型` : "选择模型或添加账号";
  } catch (error) {
    if (generation !== refreshGeneration) return;
    fail(error);
    $("status").textContent = "连接失败";
  }
  updateControls();
}

function resizeSource() {
  if (!$("source").hidden) {
    $("source").style.height = "0px";
    $("source").style.height = `${Math.max(
      $("source").classList.contains("captured") ? 22 : 48,
      Math.min($("source").scrollHeight, 120),
    )}px`;
  }
  $("source-count").textContent = $("source").value ? `${$("source").value.length} 字` : "";
}

function setMode(value) {
  mode = value;
  if (!busy) lockedStreamWidth = null;
  renderAsLatex = value === "latex";
  $("panel").classList.toggle("latex-view", value === "latex");
  $("panel").classList.toggle("ocr-view", value === "ocr");
  $("target").hidden = !["translate", "ocr-translate"].includes(value);
  $("formula-preview").hidden = $("formula-hint").hidden = true;
  $("result-label").textContent = {
    translate: "译文",
    ocr: "识别结果",
    "ocr-translate": "原文与译文",
    latex: "LaTeX",
  }[mode];
  $("mode-label").textContent = { "ocr-translate": "图译", ocr: "OCR", latex: "LaTeX" }[mode] || "";
  $("mode-label").hidden = mode === "translate";
}

function capturedSource(value) {
  $("source").classList.toggle("captured", value);
  $("panel").classList.toggle("captured-view", value);
}

function setImage(value) {
  if (!value) return;
  fitContent();
  if (!busy) lockedStreamWidth = null;
  image = value;
  document.querySelector(".source-section").classList.toggle(
    "image-only",
    !$("source").value.trim() && !recognizingLocalOCR,
  );
  $("image-preview").src = `data:${value.mimeType};base64,${value.imageBase64}`;
  $("image-area").hidden = false;
  if (mode === "translate") setMode("ocr-translate");
  scheduleFit();
}

let formulaTimer;
function renderFormula(final = false) {
  clearTimeout(formulaTimer);
  if (mode !== "latex") return;
  const text = window.resultFormat.unwrapLatex(primaryResultText || $("primary-result").textContent);
  $("formula-preview").hidden = !text;
  $("formula-hint").hidden = true;
  if (!text) return;
  try {
    window.katex.render(text, $("formula-preview"), {
      displayMode: true,
      throwOnError: true,
      trust: false,
      maxExpand: 1000,
      maxSize: 20,
      strict: "ignore",
      macros: {},
    });
  } catch {
    $("formula-preview").hidden = true;
    if (final) message("formula-hint", "此公式暂时无法预览，仍可复制下方 LaTeX 源码。");
  }
}

async function run(action = "task", text, options = {}) {
  if (busy || stopping || shared.taskRunning || shared.loginRunning) return;
  stopSpeech();
  hideVocabPopover();
  fitContent();
  message("error", "");
  message("notice", "");
  if (!health.ok) {
    message("error", "请先在「设置 → 账号」中登录供应商（点击前往）", true);
    return;
  }
  const source = $("source").value.trim();
  const context = action === "task" ? undefined : conversationContext(source);
  if (action === "task" && !source && !image) {
    message("error", "请输入文字或选择图片。");
    sourceEditing = true;
    syncSourceDisplay();
    $("source").focus();
    return;
  }
  if (action === "task" && mode !== "translate" && !image) {
    message("error", "请粘贴截图或选择图片。");
    return;
  }
  if (action === "task" && image && !health.vision) {
    message("error", "当前模型不支持图片，请切换到视觉模型。");
    return;
  }
  busy = true;
  activeAction = action;
  const requestId = crypto.randomUUID();
  activeRequestId = requestId;
  cancelled = false;
  hasResult = action !== "task" && Boolean(primaryResultText);
  renderAsLatex = mode === "latex" && action === "task";
  $("panel").classList.toggle("latex-view", mode === "latex");
  $("result-section").hidden = false;

  if (action === "task") {
    resetConversation();
    const taskSrc = source;
    const taskSrcLines = taskSrc ? taskSrc.split(/\r?\n/).length : 0;
    if (mode === "latex" || taskSrc.length > 160 || taskSrcLines >= 4) {
      lockedStreamWidth = WIDE_PANEL_WIDTH;
    } else if (!image && mode === "translate" && taskSrc && taskSrcLines <= 1 && !/\s/.test(taskSrc)) {
      const hasCJK = /[\u3040-\u9fff\uac00-\ud7af\uf900-\ufaff]/.test(taskSrc);
      lockedStreamWidth = taskSrc.length <= (hasCJK ? 8 : 20) ? COMPACT_PANEL_WIDTH : STANDARD_PANEL_WIDTH;
    } else {
      lockedStreamWidth = STANDARD_PANEL_WIDTH;
    }
    rawTaskStream = "";
    primaryResultText = "";
    vocabItems = [];
    primaryWikiRefs = [];
    capturedWikiKeys.clear();
    $("capture-wiki").classList.remove("captured");
    renderWikiRefs($("primary-wiki-refs"), []);
    $("primary-result").textContent = "";
    $("formula-preview").hidden = $("formula-hint").hidden = true;
    $("result-skeleton").hidden = true;
    syncSourceDisplay();
  } else {
    rawFollowupStream = "";
    followupOpen = true;
    lockedStreamWidth = WIDE_PANEL_WIDTH;
    $("panel").classList.add("conversation-open");
    $("conversation").hidden = false;
    if (action === "followup") appendMessage("user", text);
    const created = appendMessage("assistant", "", action === "explain" ? "解释" : "回答");
    responseElement = created.body;
    activeAssistantRefsBar = created.refsBar;
    $("followup-form").hidden = false;
  }

  responseElement.classList.add("streaming-response");
  $("result").scrollTop = $("result").scrollHeight;
  updateControls();
  scheduleFit();

  const wikiCfg = activeWikiConfig();
  const wantVocab =
    action === "task" &&
    shared.preferences?.enableDictionaryHighlight !== false &&
    (mode === "translate" || mode === "ocr-translate");

  try {
    const completed = await api.task({
      requestId,
      conversationId,
      mode,
      action,
      keepSession: action !== "task" && canContinueSession,
      context,
      reading: activeReading(),
      text: action === "followup" ? text : source || undefined,
      ...(action === "task" ? image : undefined),
      targetLang: $("target").value,
      includeVocab: wantVocab,
      noCache: Boolean(options.noCache),
      ...wikiCfg,
    });
    // The invoke response is authoritative even when queued stream events have
    // not reached a background renderer yet.
    const finalText =
      typeof completed === "string"
        ? completed
        : completed && typeof completed.text === "string"
          ? completed.text
          : null;
    if (!cancelled && finalText !== null) {
      const following = $("result").scrollHeight - $("result").scrollTop - $("result").clientHeight < 36;
      if (action === "task") {
        rawTaskStream = finalText;
        primaryResultText = finalText;
        if (Array.isArray(completed?.vocab)) vocabItems = completed.vocab;
        if (Array.isArray(completed?.wikiRefs)) primaryWikiRefs = completed.wikiRefs;
        $("primary-result").textContent = finalText;
      } else {
        rawFollowupStream = finalText;
        renderAssistantMarkdown(responseElement, finalText);
        if (Array.isArray(completed?.wikiRefs) && activeAssistantRefsBar) {
          renderWikiRefs(activeAssistantRefsBar, completed.wikiRefs);
        }
      }
      if (following) $("result").scrollTop = $("result").scrollHeight;
    }
    canContinueSession = !cancelled;
  } catch (error) {
    canContinueSession = false;
    if (!cancelled) fail(error);
    else message("notice", "已停止生成。");
  } finally {
    activeRequestId = undefined;
    busy = false;
    $("result-skeleton").hidden = true;
    responseElement.classList.remove("streaming-response");

    if (action !== "task" && !(responseElement.dataset.raw || responseElement.textContent)) {
      const fallback = cancelled ? "已停止生成。" : "未生成回复，请重试。";
      renderAssistantMarkdown(responseElement, fallback);
    }

    if (action === "task" && !cancelled) {
      if (mode === "latex") {
        primaryResultText = window.resultFormat.unwrapLatex(primaryResultText);
        $("primary-result").textContent = primaryResultText;
        renderFormula(true);
      } else if (mode === "ocr-translate") {
        const split = window.resultFormat.splitTranslation(rawTaskStream || primaryResultText);
        if (split) {
          if (split.source) {
            $("source").value = split.source;
            document.querySelector(".source-section").classList.remove("image-only");
          }
          primaryResultText = split.translation || primaryResultText;
          $("result-label").textContent = "译文";
          capturedSource(true);
        }
      }
      sourceEditing = false;
      renderPrimaryResult();
      syncSourceDisplay();
      resizeSource();
      renderWikiRefs($("primary-wiki-refs"), primaryWikiRefs);
    }

    hasResult = Boolean(primaryResultText);
    $("followup-form").hidden = !hasResult;
    if (hasResult && !sourceEditing) $("followup").focus();
    updateControls();
    scheduleFit();
  }
}

api.onTask(({ event, data, requestId }) => {
  if (!busy || requestId !== activeRequestId) return;
  const result = $("result");
  const following = result.scrollHeight - result.scrollTop - result.clientHeight < 36;

  if (event === "delta") {
    $("result-skeleton").hidden = true;
    if (activeAction === "task") {
      rawTaskStream += data.text;
      if (mode === "ocr-translate") {
        const live = window.resultFormat.splitStreamingTranslation(rawTaskStream);
        if (live.source) {
          $("source").value = live.source;
          document.querySelector(".source-section").classList.remove("image-only");
          capturedSource(true);
          resizeSource();
        }
        primaryResultText = live.translation;
        $("primary-result").textContent = live.translation;
        if (live.source || live.translation) $("result-label").textContent = "译文";
      } else {
        primaryResultText = rawTaskStream;
        $("primary-result").textContent = rawTaskStream;
      }
    } else {
      rawFollowupStream += data.text;
      renderAssistantMarkdown(responseElement, rawFollowupStream);
    }
  } else if (event === "vocab" && Array.isArray(data?.items)) {
    vocabItems = data.items;
  } else if (event === "wiki_refs" && Array.isArray(data?.refs)) {
    if (activeAction === "task") {
      primaryWikiRefs = data.refs;
      renderWikiRefs($("primary-wiki-refs"), primaryWikiRefs);
    } else if (activeAssistantRefsBar) {
      renderWikiRefs(activeAssistantRefsBar, data.refs);
    }
  } else if (event === "done") {
    if (activeAction === "task") {
      if (!primaryResultText && data?.text) {
        rawTaskStream = data.text;
        if (mode === "ocr-translate") {
          const live = window.resultFormat.splitStreamingTranslation(data.text);
          if (live.source) {
            $("source").value = live.source;
            document.querySelector(".source-section").classList.remove("image-only");
            capturedSource(true);
            resizeSource();
          }
          primaryResultText = live.translation;
          $("primary-result").textContent = live.translation;
          if (live.source || live.translation) $("result-label").textContent = "译文";
        } else {
          primaryResultText = data.text;
          $("primary-result").textContent = data.text;
        }
      }
      if (Array.isArray(data?.vocab)) vocabItems = data.vocab;
      if (Array.isArray(data?.wikiRefs)) primaryWikiRefs = data.wikiRefs;
    } else if (!rawFollowupStream && data?.text) {
      rawFollowupStream = data.text;
      renderAssistantMarkdown(responseElement, data.text);
    }
  } else if (event === "error" && !cancelled) {
    message("error", data.message);
  }

  if (renderAsLatex) {
    clearTimeout(formulaTimer);
    formulaTimer = setTimeout(() => renderFormula(), 120);
  }
  if (following) result.scrollTop = result.scrollHeight;
});

api.onState(applyState);
api.onChanged(() => void refresh());

function applyUpdater(status) {
  const btn = $("panel-upgrade");
  if (!btn || !status) return;
  const ringBar = $("upgrade-ring-bar");
  const circumference = 40.84;
  if (status.phase === "downloading") {
    const pct = Math.min(100, Math.max(5, Number(status.progress) || 5));
    btn.hidden = false;
    btn.disabled = true;
    btn.classList.add("is-downloading");
    btn.classList.remove("is-installing");
    if (ringBar) ringBar.setAttribute("stroke-dashoffset", (circumference * (1 - pct / 100)).toFixed(2));
    btn.title = status.message || `正在下载（${Math.round(pct)}%）…`;
    return;
  }
  if (status.phase === "verifying" || status.phase === "ready-to-restart") {
    btn.hidden = false;
    btn.disabled = true;
    btn.classList.remove("is-downloading");
    btn.classList.add("is-installing");
    if (ringBar) ringBar.setAttribute("stroke-dashoffset", "11.4");
    btn.title = status.message || "正在安装并重启琉璃…";
    return;
  }
  btn.classList.remove("is-downloading", "is-installing");
  if (ringBar) ringBar.setAttribute("stroke-dashoffset", String(circumference));
  if (status.hasUpdate && status.latestVersion) {
    btn.hidden = false;
    btn.disabled = false;
    btn.title = `升级到 v${status.latestVersion}`;
    return;
  }
  btn.hidden = true;
}

api.onUpdater(applyUpdater);
$("panel-upgrade")?.addEventListener("click", async () => {
  try {
    const res = await api.installUpdate();
    if (res?.phase === "error" && res.message) {
      message("error", res.message);
    }
  } catch (error) {
    fail(error);
  }
});

$("target").addEventListener("change", () => {
  if (
    !busy &&
    !stopping &&
    !configuringModel &&
    !shared.taskRunning &&
    !shared.loginRunning &&
    hasResult &&
    (Boolean($("source").value.trim()) || Boolean(image))
  ) {
    void run("task");
  }
});

$("model-label").addEventListener("change", async () => {
  const id = $("model-label").value;
  if (id === "__settings__" || !id) {
    await refresh();
    return api.showSettings(health.ok ? "models" : "accounts").catch(fail);
  }
  configuringModel = true;
  updateControls();
  message("error", "");
  try {
    await api.setModel(id);
  } catch (error) {
    fail(error);
  } finally {
    await refresh();
    configuringModel = false;
    updateControls();
  }
});

$("hide-panel").addEventListener("click", () => {
  stopSpeech();
  hideVocabPopover();
  api.hidePanel().catch(fail);
});
$("pin").addEventListener("click", () => api.pin(!shared.pinned).catch(fail));

$("source").addEventListener("input", () => {
  fitContent();
  lockedStreamWidth = null;
  sourceEditing = true;
  vocabItems = [];
  hideVocabPopover();
  document.querySelector(".source-section").classList.toggle("image-only", false);
  capturedSource(false);
  syncSourceDisplay();
  resizeSource();
  updateControls();
  scheduleFit();
});

$("copy-source").addEventListener("click", () => {
  api.copy($("source").value).then(() => flashCheck($("copy-source"))).catch(fail);
  if (!sourceEditing && !$("followup-form").hidden) $("followup").focus();
});
$("speak-source").addEventListener("click", () => {
  toggleSpeak($("source").value, "source");
  if (!sourceEditing && !$("followup-form").hidden) $("followup").focus();
});
$("speak-result").addEventListener("click", () => {
  toggleSpeak(primaryResultText || $("primary-result").textContent, "result");
  if (!sourceEditing && !$("followup-form").hidden) $("followup").focus();
});
$("retry").addEventListener("click", () => void run("task", undefined, { noCache: true }));
$("translate").addEventListener("click", () => void run());

$("capture-wiki").addEventListener("click", () => {
  const src = $("source").value.trim();
  const res = primaryResultText || $("primary-result").textContent;
  if (!res) return;
  const body = src ? `原文：${src}\n\n译文：${res}` : res;
  void captureToWiki({
    term: src && src.length <= 40 ? src : undefined,
    content: body,
    feedbackKey: `primary:${res}`,
    button: $("capture-wiki"),
  });
});

$("stop").addEventListener("click", async () => {
  cancelled = true;
  stopping = true;
  stopSpeech();
  updateControls();
  try {
    await api.abort();
  } catch (error) {
    fail(error);
  } finally {
    stopping = false;
    updateControls();
  }
});

$("copy").addEventListener("click", async () => {
  try {
    await api.copy(primaryResultText || $("primary-result").textContent);
    $("copy").title = "已复制";
    flashCheck($("copy"));
    if (!sourceEditing && !$("followup-form").hidden) $("followup").focus();
    setTimeout(() => {
      $("copy").title = "拷贝译文";
    }, 1600);
  } catch (error) {
    fail(error);
  }
});

async function chooseImage() {
  try {
    setImage(await api.chooseImage());
  } catch (error) {
    fail(error);
  }
}
async function pasteImage() {
  try {
    setImage(await api.clipboardImage());
  } catch (error) {
    fail(error);
  }
}

$("remove-image").addEventListener("click", () => {
  fitContent();
  if (!busy) lockedStreamWidth = null;
  image = undefined;
  document.querySelector(".source-section").classList.remove("image-only");
  $("image-area").hidden = true;
  $("image-preview").removeAttribute("src");
  scheduleFit();
});

function clearSource() {
  stopSpeech();
  hideVocabPopover();
  vocabItems = [];
  sourceEditing = true;
  $("source").value = "";
  $("remove-image").click();
  fitContent();
  capturedSource(false);
  syncSourceDisplay();
  resizeSource();
  updateControls();
  $("source").focus();
}

async function panelAction(action, value) {
  if (action === "mode") {
    if (!busy) setMode(value);
  }
  if (action === "choose-image") await chooseImage();
  if (action === "paste-image") await pasteImage();
  if (action === "clear") clearSource();
  if (action === "followup" && hasResult) {
    $("followup-form").hidden = false;
    $("followup").focus();
  }
}

$("followup-form").addEventListener("submit", (event) => {
  event.preventDefault();
  const text = $("followup").value.trim();
  if (text && !busy) {
    $("followup").value = "";
    void run("followup", text);
  }
});

document.addEventListener("keydown", (event) => {
  if (event.key === "ContextMenu" || (event.shiftKey && event.key === "F10")) {
    event.preventDefault();
    void api.panelMenu().catch(fail);
  }
  if (event.key === "Escape") {
    event.preventDefault();
    stopSpeech();
    hideVocabPopover();
    void api.hidePanel().catch(fail);
  }
  if (event.ctrlKey && event.key === "Enter") {
    event.preventDefault();
    void run();
  }
  if (event.ctrlKey && event.shiftKey && event.code === "KeyV") {
    event.preventDefault();
    void pasteImage();
  }
});

document.addEventListener("paste", (event) => {
  if ([...(event.clipboardData?.items || [])].some((item) => item.type.startsWith("image/"))) {
    event.preventDefault();
    void pasteImage();
  }
});

const initialized = (async () => {
  applyState(await api.state());
  void api.updaterStatus().then(applyUpdater).catch(() => {});
  await refresh();
})();

api.onCommand(async (command) => {
  if (command.type === "panel-action") {
    await panelAction(command.action, command.value);
    return;
  }
  if (command.type === "error" || command.type === "notice") {
    recognizingLocalOCR = false;
    $("result-skeleton").hidden = true;
    syncSourceDisplay();
    message(command.type, command.message);
    return;
  }
  if (command.type === "reading-context") {
    if (!contextDismissed && !currentReading && command.readingInfo) {
      currentReading = command.readingInfo;
      syncContextBadge();
    }
    return;
  }
  if (command.type === "input") {
    if (busy || shared.taskRunning) return;
    stopSpeech();
    hideVocabPopover();
    recognizingLocalOCR = false;
    currentReading = command.readingInfo || null;
    contextDismissed = false;
    syncContextBadge();
    fitContent();
    capturedSource(false);
    canContinueSession = false;
    resetConversation();
    primaryResultText = "";
    vocabItems = [];
    primaryWikiRefs = [];
    renderWikiRefs($("primary-wiki-refs"), []);
    $("primary-result").textContent = "";
    hasResult = false;
    sourceEditing = true;
    setMode("translate");
    $("source").value = "";
    $("remove-image").click();
    $("result-section").hidden = true;
    $("result-skeleton").hidden = true;
    syncSourceDisplay();
    resizeSource();
    updateControls();
    scheduleFit();
    $("source").focus();
    return;
  }
  if (command.type === "history") {
    if (busy || shared.taskRunning) return;
    stopSpeech();
    hideVocabPopover();
    recognizingLocalOCR = false;
    currentReading = null;
    contextDismissed = false;
    syncContextBadge();
    fitContent();
    capturedSource(true);
    canContinueSession = false;
    resetConversation();
    vocabItems = [];
    primaryWikiRefs = [];
    renderWikiRefs($("primary-wiki-refs"), []);
    sourceEditing = false;
    setMode(command.entry.mode);
    $("source").value = command.entry.source;
    $("remove-image").click();
    primaryResultText = command.entry.result;
    $("primary-result").textContent = command.entry.result;
    hasResult = true;
    $("result-section").hidden = false;
    $("result-skeleton").hidden = true;
    $("followup-form").hidden = false;
    syncSourceDisplay();
    resizeSource();
    renderFormula(true);
    updateControls();
    scheduleFit();
    $("followup").focus();
    return;
  }
  if (command.type === "capture-pending") {
    stopSpeech();
    hideVocabPopover();
    recognizingLocalOCR = Boolean(command.recognizing);
    currentReading = command.readingInfo || null;
    contextDismissed = false;
    syncContextBadge();
    fitContent();
    capturedSource(true);
    resetConversation();
    primaryResultText = "";
    vocabItems = [];
    primaryWikiRefs = [];
    renderWikiRefs($("primary-wiki-refs"), []);
    $("primary-result").textContent = "";
    hasResult = false;
    sourceEditing = false;
    setMode(command.mode);
    $("source").value = "";
    setImage(command.image);
    $("result-section").hidden = false;
    $("result-skeleton").hidden = false;
    syncSourceDisplay();
    resizeSource();
    updateControls();
    return;
  }
  if (command.type === "capture") {
    recognizingLocalOCR = false;
    if (command.readingInfo !== undefined) {
      currentReading = command.readingInfo || null;
      contextDismissed = false;
      syncContextBadge();
    }
    fitContent();
    capturedSource(true);
    sourceEditing = false;
    syncSourceDisplay();
    resizeSource();
    $("source").focus();
    await initialized;
    setMode(command.mode);
    $("source").value = command.text || "";
    setImage(command.image);
    syncSourceDisplay();
    resizeSource();
    await run();
    return;
  }
  if (!["clipboard", "selection"].includes(command.type)) return;
  await initialized;
  if (busy || shared.taskRunning || shared.loginRunning) {
    message("notice", "请先完成当前任务。");
    return;
  }
  stopSpeech();
  hideVocabPopover();
  recognizingLocalOCR = false;
  currentReading = command.readingInfo || null;
  contextDismissed = false;
  syncContextBadge();
  fitContent();
  capturedSource(true);
  sourceEditing = false;
  vocabItems = [];
  syncSourceDisplay();
  resizeSource();
  $("source").focus();
  try {
    $("source").value = command.type === "selection" ? command.text : await api.clipboardText();
    resizeSource();
    $("remove-image").click();
    setMode("translate");
    await run();
  } catch (error) {
    fail(error);
  }
});

api.onLayout(({ maxHeight, userSized, liveResize, heldHeight }) => {
  $("panel").classList.toggle("user-sized", Boolean(userSized));
  $("panel").classList.toggle("live-resizing", Boolean(liveResize));
  if (Number.isFinite(heldHeight)) {
    document.documentElement.style.setProperty("--panel-held-height", `${heldHeight}px`);
    $("panel").classList.add("held-height");
  }
  const value = `${maxHeight}px`;
  if (document.documentElement.style.getPropertyValue("--panel-max-height") !== value) {
    document.documentElement.style.setProperty("--panel-max-height", value);
    resizeSource();
  }
  if (!liveResize) scheduleFit();
});

let resizePointer;
let resizeGeneration = 0;
let resizeFrame,
  resizePoint,
  resizeWriting = false;
let resizeWrite = Promise.resolve();
function scheduleDrag() {
  if (resizeFrame || resizeWriting || !resizePoint) return;
  resizeFrame = requestAnimationFrame(() => {
    resizeFrame = undefined;
    void flushDrag().finally(() => {
      if (resizePointer !== undefined) scheduleDrag();
    });
  });
}
function flushDrag() {
  if (!resizePoint) return resizeWrite;
  const point = resizePoint;
  resizePoint = undefined;
  resizeWriting = true;
  resizeWrite = resizeWrite
    .then(() => api.dragPanelResize(point))
    .catch(fail)
    .finally(() => {
      resizeWriting = false;
    });
  return resizeWrite;
}
let lastHandleTap = { handle: null, time: 0, x: 0, y: 0 };
let activeTapStart = null;

function triggerManualSizeReset() {
  resizePointer = undefined;
  resizeGeneration++;
  cancelAnimationFrame(resizeFrame);
  resizeFrame = undefined;
  resizePoint = undefined;
  $("panel").classList.remove("moving");
  resizeWrite = resizeWrite
    .then(async () => {
      fitContent();
      $("panel").classList.remove("user-sized");
      previousFitHeight = undefined;
      previousFitWidth = undefined;
      await api.resetPanelSize?.(computeSmartAutoWidth());
      scheduleFit();
    })
    .catch(fail);
}

for (const handle of document.querySelectorAll("[data-resize], .panel-header")) {
  handle.addEventListener("pointerdown", (event) => {
    if (event.button !== 0) return;
    if (handle.classList.contains("panel-header") && event.target.closest("button")) return;
    event.preventDefault();
    hideVocabPopover();
    const now = performance.now();
    if (
      lastHandleTap.handle === handle &&
      now - lastHandleTap.time < 420 &&
      Math.hypot(event.clientX - lastHandleTap.x, event.clientY - lastHandleTap.y) <= 10
    ) {
      lastHandleTap = { handle: null, time: 0, x: 0, y: 0 };
      activeTapStart = null;
      triggerManualSizeReset();
      return;
    }
    activeTapStart = { handle, x: event.clientX, y: event.clientY, moved: false };
    resizePointer = event.pointerId;
    resizeGeneration++;
    handle.setPointerCapture(event.pointerId);
    resizePoint = undefined;
    const edge = handle.dataset.resize || "move";
    $("panel").classList.toggle("moving", edge === "move");
    resizeWrite = api.beginPanelResize(edge, { x: event.screenX, y: event.screenY }).catch(fail);
  });
  handle.addEventListener("pointermove", (event) => {
    if (activeTapStart && Math.hypot(event.clientX - activeTapStart.x, event.clientY - activeTapStart.y) > 5) {
      activeTapStart.moved = true;
    }
    if (resizePointer === event.pointerId) {
      resizePoint = { x: event.screenX, y: event.screenY };
      scheduleDrag();
    }
  });
  const end = async (event) => {
    if (event.type === "pointerup" && activeTapStart && !activeTapStart.moved) {
      lastHandleTap = {
        handle: activeTapStart.handle,
        time: performance.now(),
        x: activeTapStart.x,
        y: activeTapStart.y,
      };
    }
    activeTapStart = null;
    if (resizePointer !== event.pointerId) return;
    const generation = resizeGeneration;
    resizePointer = undefined;
    if (event.type === "pointerup") resizePoint = { x: event.screenX, y: event.screenY };
    cancelAnimationFrame(resizeFrame);
    resizeFrame = undefined;
    await resizeWrite;
    if (generation !== resizeGeneration) return;
    await flushDrag();
    if (generation !== resizeGeneration) return;
    await api.endPanelResize().catch(fail);
    if (generation === resizeGeneration) $("panel").classList.remove("moving");
  };
  handle.addEventListener("pointerup", end);
  handle.addEventListener("pointercancel", end);
  handle.addEventListener("lostpointercapture", end);
  handle.addEventListener("dblclick", (event) => {
    if (handle.classList.contains("panel-header") && event.target.closest("button")) return;
    event.preventDefault();
    lastHandleTap = { handle: null, time: 0, x: 0, y: 0 };
    triggerManualSizeReset();
  });
}

$("resize-grip").addEventListener("keydown", (event) => {
  const amount = event.shiftKey ? 50 : 10;
  const step = {
    ArrowLeft: [-amount, 0],
    ArrowRight: [amount, 0],
    ArrowUp: [0, -amount],
    ArrowDown: [0, amount],
  }[event.key];
  if (step) {
    event.preventDefault();
    void api.stepPanelResize(...step).catch(fail);
  }
});

let panelWidth;
let fitFrame, previousFitHeight, previousFitWidth;
function scheduleFit() {
  if (fitFrame || $("panel").classList.contains("live-resizing")) return;
  fitFrame = requestAnimationFrame(() => {
    fitFrame = undefined;
    if ($("panel").classList.contains("live-resizing")) return;
    const height = Math.ceil($("panel").getBoundingClientRect().height);
    const autoWidth = computeSmartAutoWidth();
    const userSized = $("panel").classList.contains("user-sized");
    const expectedWidth = userSized ? innerWidth : autoWidth;
    if (
      height === previousFitHeight &&
      autoWidth === previousFitWidth &&
      Math.abs(innerHeight - height) <= 2 &&
      Math.abs(innerWidth - expectedWidth) <= 2
    ) {
      return;
    }
    previousFitHeight = height;
    previousFitWidth = autoWidth;
    void api.resizePanel(height, autoWidth).catch(() => {});
  });
}
new ResizeObserver(() => {
  const content = document.querySelector(".card-content");
  content.classList.toggle("fitted", content.scrollHeight <= content.clientHeight + 3);
  const width = $("panel").getBoundingClientRect().width;
  if (width !== panelWidth) {
    panelWidth = width;
    resizeSource();
  }
  scheduleFit();
}).observe($("panel"));
new ResizeObserver(() => {
  const content = document.querySelector(".card-content");
  content.classList.toggle("fitted", content.scrollHeight <= content.clientHeight + 3);
}).observe(document.querySelector(".card-content"));
