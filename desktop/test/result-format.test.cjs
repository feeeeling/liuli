const test = require("node:test");
const assert = require("node:assert/strict");
const {
  unwrapLatex,
  splitTranslation,
  splitStreamingTranslation,
  matchVocabSegments,
  parseMarkdownBlocks,
} = require("../renderer/result-format.js");
const katex = require("katex");
test("LaTeX copy removes wrappers and renders aligned equations without trusted HTML", () => {
  const value = unwrapLatex('```latex\n$$\\begin{aligned}a&=\\frac{1}{2}\\\\b&=\\sqrt{x}\\end{aligned}$$\n```');
  assert.ok(value.startsWith("\\begin{aligned}"));
  assert.ok(katex.renderToString(value, { trust: false }).includes("katex-mathml"));
  assert.ok(!katex.renderToString(String.raw`\href{javascript:alert(1)}{x}`, { trust: false, throwOnError: false }).includes('href="javascript:'));
  assert.equal(unwrapLatex("\\[x^2\\]"), "x^2");
  assert.equal(unwrapLatex("$a$ + $b$"), "$a$ + $b$");
  assert.equal(unwrapLatex("$a + \\$5$"), "a + \\$5");
});
test("OCR translation splits both daemon markers and legacy labels", () => {
  assert.deepEqual(splitTranslation("<<<原文>>>\nHello\n<<<译文>>>\n你好"), { source: "Hello", translation: "你好" });
  assert.deepEqual(splitTranslation("原文\r\nHello\r\n译文\r\n你好"), { source: "Hello", translation: "你好" });
  assert.equal(splitTranslation("没有分隔标记的正常结果"), null);
});
test("streaming OCR translation, bidirectional vocab segments, and markdown blocks parse safely", () => {
  assert.deepEqual(splitStreamingTranslation("<<<原文>>>\nHello wor<<<译"), {
    source: "Hello wor",
    translation: "",
    transcribing: true,
  });
  assert.deepEqual(splitStreamingTranslation("<<<原文>>>\nHello\n<<<译文>>>\n你好"), {
    source: "Hello",
    translation: "你好",
    transcribing: false,
  });

  const vocab = [{ source: "oracle", target: "随机谕示机" }];
  const srcSegs = matchVocabSegments("An oracle in oracles and oracle.", vocab, "source");
  assert.equal(srcSegs.filter((s) => s.item).length, 2);
  const tgtSegs = matchVocabSegments("密码学中的随机谕示机模型", vocab, "target");
  assert.equal(tgtSegs.filter((s) => s.item).length, 1);

  const blocks = parseMarkdownBlocks("重点：\n- **核心** `fn main()` 与 $x^2$ 及 \\(y^2\\)\n```rust\nlet x = 1;\n```\n$$a+b$$");
  assert.deepEqual(blocks.map((b) => b.type), ["paragraph", "list-item", "code", "math"]);
  assert.equal(blocks[1].tokens.filter((t) => t.type === "math").length, 2);

  const currency = parseMarkdownBlocks("Prices range from $5-$10 per seat.");
  assert.equal(currency[0].tokens.some((t) => t.type === "math"), false);
});
