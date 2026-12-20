import type { VocabEntry } from "./types.ts";

export const VOCAB_DELIMITER = "<<<词典>>>";

function cleanString(value: unknown, maxLen = 400): string | undefined {
  if (typeof value !== "string") return undefined;
  const trimmed = value.trim();
  if (!trimmed) return undefined;
  return trimmed.slice(0, maxLen);
}

export function parseVocabJson(raw: string): VocabEntry[] {
  const cleaned = raw
    .trim()
    .replace(/^```(?:json)?\s*/i, "")
    .replace(/\s*```\s*$/, "")
    .trim();
  if (!cleaned) return [];

  let parsed: unknown;
  try {
    parsed = JSON.parse(cleaned);
  } catch {
    const start = cleaned.indexOf("[");
    const end = cleaned.lastIndexOf("]");
    if (start >= 0 && end > start) {
      try {
        parsed = JSON.parse(cleaned.slice(start, end + 1));
      } catch {
        return [];
      }
    } else {
      return [];
    }
  }

  if (!Array.isArray(parsed)) return [];
  const entries: VocabEntry[] = [];
  const seen = new Set<string>();

  for (const item of parsed) {
    if (!item || typeof item !== "object") continue;
    const obj = item as Record<string, unknown>;
    const source = cleanString(obj.source ?? obj.term ?? obj.word, 120);
    if (!source) continue;
    const key = source.toLowerCase();
    if (seen.has(key)) continue;
    seen.add(key);

    const posRaw = obj.pos ?? obj.definitions ?? obj.meanings;
    let pos: string[] | undefined;
    if (Array.isArray(posRaw)) {
      const list = posRaw
        .filter((p): p is string => typeof p === "string")
        .map((p) => p.trim().slice(0, 200))
        .filter(Boolean)
        .slice(0, 6);
      if (list.length > 0) pos = list;
    } else if (typeof posRaw === "string" && posRaw.trim()) {
      pos = [posRaw.trim().slice(0, 200)];
    }

    entries.push({
      source,
      target: cleanString(obj.target ?? obj.translation, 120),
      phonetic: cleanString(obj.phonetic ?? obj.ipa, 80),
      pos,
      contextMeaning: cleanString(
        obj.contextMeaning ?? obj.context ?? obj.meaning,
        240,
      ),
      example: cleanString(obj.example, 260),
      exampleTranslation: cleanString(
        obj.exampleTranslation ?? obj.exampleZh,
        260,
      ),
    });
    if (entries.length >= 8) break;
  }
  return entries;
}

/**
 * Intercepts a trailing `<<<词典>>>` JSON block from a live text delta stream
 * without delaying normal tokens or leaking delimiter characters into the UI.
 */
export class VocabStreamFilter {
  private readonly onDelta: (chunk: string) => void;
  private pending = "";
  private inVocab = false;
  private emittedText = "";
  private vocabRaw = "";

  constructor(onDelta: (chunk: string) => void) {
    this.onDelta = onDelta;
  }

  push(delta: string): void {
    if (!delta) return;
    if (this.inVocab) {
      this.vocabRaw += delta;
      return;
    }

    this.pending += delta;
    const markerIdx = this.pending.indexOf(VOCAB_DELIMITER);
    if (markerIdx >= 0) {
      const before = this.pending.slice(0, markerIdx).replace(/\r?\n$/, "");
      if (before) {
        this.emittedText += before;
        this.onDelta(before);
      }
      this.vocabRaw = this.pending.slice(markerIdx + VOCAB_DELIMITER.length);
      this.pending = "";
      this.inVocab = true;
      return;
    }

    // Hold back any suffix of `pending` that could be the start of `\n<<<词典>>>` or `<<<词典>>>`
    const holdLen = this.partialSuffixLength(this.pending);
    const safeLen = this.pending.length - holdLen;
    if (safeLen > 0) {
      const safe = this.pending.slice(0, safeLen);
      this.pending = this.pending.slice(safeLen);
      this.emittedText += safe;
      this.onDelta(safe);
    }
  }

  finish(): { text: string; vocab: VocabEntry[] } {
    if (!this.inVocab && this.pending) {
      this.emittedText += this.pending;
      this.onDelta(this.pending);
      this.pending = "";
    }
    return {
      text: this.emittedText,
      vocab: this.inVocab ? parseVocabJson(this.vocabRaw) : [],
    };
  }

  private partialSuffixLength(input: string): number {
    const candidates = [VOCAB_DELIMITER, `\n${VOCAB_DELIMITER}`, `\r\n${VOCAB_DELIMITER}`];
    let maxHold = 0;
    for (const marker of candidates) {
      const upper = Math.min(input.length, marker.length - 1);
      for (let len = upper; len >= 1; len--) {
        if (input.endsWith(marker.slice(0, len))) {
          if (len > maxHold) maxHold = len;
          break;
        }
      }
    }
    return maxHold;
  }
}
