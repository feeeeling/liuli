(function (root) {
  function hasUnescaped(value, token) {
    let index = value.indexOf(token);
    while (index >= 0) {
      let slashes = 0;
      for (let i = index - 1; i >= 0 && value[i] === "\\"; i -= 1) slashes += 1;
      if (slashes % 2 === 0) return true;
      index = value.indexOf(token, index + token.length);
    }
    return false;
  }

  function unwrapLatex(raw) {
    let value = String(raw || "")
      .trim()
      .replace(/^```[^\n]*\n([\s\S]*?)\n?```\s*$/, "$1")
      .trim();
    let previous;
    do {
      previous = value;
      for (const [start, end] of [
        ["$$", "$$"],
        ["\\[", "\\]"],
        ["\\(", "\\)"],
        ["$", "$"],
      ]) {
        if (
          value.startsWith(start) &&
          value.endsWith(end) &&
          value.length >= start.length + end.length
        ) {
          const inner = value.slice(start.length, -end.length);
          if (hasUnescaped(inner, end)) continue;
          value = inner.trim();
          break;
        }
      }
    } while (previous !== value);
    return value;
  }

  function splitTranslation(raw) {
    const clean = String(raw || "").replace(/<<<词典>>>[\s\S]*$/, "");
    const marked = clean.match(/<<<原文>>>\s*([\s\S]*?)\s*<<<译文>>>\s*([\s\S]*)/);
    if (marked) return { source: marked[1].trim(), translation: marked[2].trim() };
    const lines = clean.trim().split(/\r?\n/);
    const index = lines.findIndex((line) => line.trim() === "译文");
    if (index < 0) return null;
    if (lines[0].trim() === "原文") lines.shift();
    const divider = lines.findIndex((line) => line.trim() === "译文");
    return {
      source: lines.slice(0, divider).join("\n").trim(),
      translation: lines.slice(divider + 1).join("\n").trim(),
    };
  }

  function splitStreamingTranslation(raw) {
    const text = String(raw || "");
    const trimmed = text.trim();
    if (!trimmed) return { source: null, translation: "", transcribing: false };

    const transIdx = text.indexOf("<<<译文>>>");
    if (transIdx >= 0) {
      const srcIdx = text.indexOf("<<<原文>>>");
      let source = null;
      if (srcIdx >= 0 && srcIdx + 8 <= transIdx) {
        const s = text.slice(srcIdx + 8, transIdx).trim();
        if (s) source = s;
      }
      const translation = text
        .slice(transIdx + 8)
        .replace(/<<<词典>>>[\s\S]*$/, "")
        .trim();
      return { source, translation, transcribing: false };
    }

    const srcIdx = text.indexOf("<<<原文>>>");
    if (srcIdx >= 0) {
      let partial = text.slice(srcIdx + 8);
      const marker = "<<<译文>>>";
      for (let len = Math.min(marker.length - 1, partial.length); len >= 1; len--) {
        if (partial.endsWith(marker.slice(0, len))) {
          partial = partial.slice(0, -len);
          break;
        }
      }
      const clean = partial.trim();
      return { source: clean || null, translation: "", transcribing: true };
    }

    if ("<<<原文>>>".startsWith(trimmed)) {
      return { source: null, translation: "", transcribing: true };
    }
    return { source: null, translation: text, transcribing: false };
  }

  function isAsciiWordChar(ch) {
    if (!ch) return false;
    const c = ch.charCodeAt(0);
    return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
  }

  function matchVocabSegments(text, vocab, role) {
    const str = String(text || "");
    if (!str || !Array.isArray(vocab) || vocab.length === 0) {
      return str ? [{ text: str }] : [];
    }
    const lower = str.toLowerCase();
    const candidates = vocab
      .map((item) => {
        const needle = String(
          role === "target" ? item.target || item.source || "" : item.source || "",
        ).trim();
        return { item, needle, needleLower: needle.toLowerCase() };
      })
      .filter((c) => c.needle.length > 0)
      .sort((a, b) => b.needle.length - a.needle.length);

    const matches = [];
    const occupied = new Uint8Array(str.length);

    for (const { item, needle, needleLower } of candidates) {
      let pos = 0;
      while (pos < lower.length) {
        const idx = lower.indexOf(needleLower, pos);
        if (idx < 0) break;
        const end = idx + needle.length;
        pos = end;

        if (isAsciiWordChar(str[idx]) && idx > 0 && isAsciiWordChar(str[idx - 1])) continue;
        if (isAsciiWordChar(str[end - 1]) && end < str.length && isAsciiWordChar(str[end])) continue;

        let conflict = false;
        for (let k = idx; k < end; k++) {
          if (occupied[k]) {
            conflict = true;
            break;
          }
        }
        if (conflict) continue;
        for (let k = idx; k < end; k++) occupied[k] = 1;
        matches.push({ start: idx, end, item });
      }
    }

    if (matches.length === 0) return [{ text: str }];
    matches.sort((a, b) => a.start - b.start);

    const segments = [];
    let cursor = 0;
    for (const m of matches) {
      if (m.start > cursor) segments.push({ text: str.slice(cursor, m.start) });
      segments.push({ text: str.slice(m.start, m.end), item: m.item });
      cursor = m.end;
    }
    if (cursor < str.length) segments.push({ text: str.slice(cursor) });
    return segments;
  }

  function parseInlineTokens(text) {
    const tokens = [];
    const pattern = /(\$\$[\s\S]+?\$\$|\\\[[\s\S]+?\\\]|\\\([^\n]+?\\\)|`[^`\n]+`|\*\*[^*\n]+\*\*|\$(?!\s)([^$\n]+?)(?<!\s)\$(?!\d))/g;
    let last = 0;
    let match;
    while ((match = pattern.exec(text)) !== null) {
      if (match.index > last) {
        tokens.push({ type: "text", value: text.slice(last, match.index) });
      }
      const raw = match[0];
      if ((raw.startsWith("$$") && raw.endsWith("$$")) || (raw.startsWith("\\[") && raw.endsWith("\\]"))) {
        tokens.push({ type: "math", display: true, value: raw.slice(2, -2).trim() });
      } else if (raw.startsWith("\\(") && raw.endsWith("\\)")) {
        tokens.push({ type: "math", display: false, value: raw.slice(2, -2).trim() });
      } else if (raw.startsWith("`") && raw.endsWith("`")) {
        tokens.push({ type: "code", value: raw.slice(1, -1) });
      } else if (raw.startsWith("**") && raw.endsWith("**")) {
        tokens.push({ type: "bold", value: raw.slice(2, -2) });
      } else if (raw.startsWith("$") && raw.endsWith("$")) {
        tokens.push({ type: "math", display: false, value: raw.slice(1, -1).trim() });
      }
      last = match.index + raw.length;
    }
    if (last < text.length) {
      tokens.push({ type: "text", value: text.slice(last) });
    }
    return tokens;
  }

  function parseMarkdownBlocks(raw) {
    const lines = String(raw || "").replace(/\r\n/g, "\n").split("\n");
    const blocks = [];
    let para = [];
    let i = 0;

    const flush = () => {
      const text = para.join("\n").trim();
      para = [];
      if (text) blocks.push({ type: "paragraph", tokens: parseInlineTokens(text) });
    };

    while (i < lines.length) {
      const line = lines[i];
      const trimmed = line.trim();

      if (trimmed.startsWith("```")) {
        flush();
        const language = trimmed.slice(3).trim();
        const codeLines = [];
        i += 1;
        while (i < lines.length && !lines[i].trim().startsWith("```")) {
          codeLines.push(lines[i]);
          i += 1;
        }
        if (i < lines.length) i += 1;
        blocks.push({ type: "code", language, code: codeLines.join("\n") });
        continue;
      }

      if (
        (trimmed.startsWith("$$") && trimmed.endsWith("$$") && trimmed.length > 4) ||
        (trimmed.startsWith("\\[") && trimmed.endsWith("\\]") && trimmed.length > 4)
      ) {
        flush();
        blocks.push({ type: "math", value: trimmed.slice(2, -2).trim() });
        i += 1;
        continue;
      }

      if (trimmed === "$$" || trimmed === "\\[") {
        flush();
        const endMark = trimmed === "$$" ? "$$" : "\\]";
        const mathLines = [];
        i += 1;
        while (i < lines.length && lines[i].trim() !== endMark) {
          mathLines.push(lines[i]);
          i += 1;
        }
        if (i < lines.length) i += 1;
        blocks.push({ type: "math", value: mathLines.join("\n").trim() });
        continue;
      }

      if (/^[-*•]\s+/.test(trimmed)) {
        flush();
        blocks.push({
          type: "list-item",
          bullet: "•",
          tokens: parseInlineTokens(trimmed.replace(/^[-*•]\s+/, "")),
        });
        i += 1;
        continue;
      }

      const ordered = trimmed.match(/^(\d+\.)\s+(.+)$/);
      if (ordered) {
        flush();
        blocks.push({
          type: "list-item",
          bullet: ordered[1],
          tokens: parseInlineTokens(ordered[2]),
        });
        i += 1;
        continue;
      }

      const heading = trimmed.match(/^#{1,4}\s+(.+)$/);
      if (heading) {
        flush();
        blocks.push({
          type: "paragraph",
          tokens: [{ type: "bold", value: heading[1] }],
        });
        i += 1;
        continue;
      }

      if (!trimmed) flush();
      else para.push(line);
      i += 1;
    }
    flush();
    return blocks;
  }

  const api = {
    unwrapLatex,
    splitTranslation,
    splitStreamingTranslation,
    matchVocabSegments,
    parseMarkdownBlocks,
  };
  if (typeof module === "object") module.exports = api;
  else root.resultFormat = api;
})(globalThis);
