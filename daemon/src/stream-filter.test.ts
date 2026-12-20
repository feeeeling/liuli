import assert from "node:assert/strict";
import test from "node:test";
import { parseVocabJson, VOCAB_DELIMITER, VocabStreamFilter } from "./stream-filter.ts";

test("VocabStreamFilter streams pure translation live even when delimiter splits across chunks", () => {
  const chunks: string[] = [];
  const filter = new VocabStreamFilter((c) => chunks.push(c));

  const streamParts = [
    "短暂",
    "的，转瞬即",
    "逝的\n<<",
    "<词",
    "典>>",
    '>\n[{"source":"ephemeral","target":"短暂的","phonetic":"/ɪˈfem.ər.əl/","pos":["adj. 短暂的"],"contextMeaning":"临时存在","example":"ephemeral keys","exampleTranslation":"临时密钥"}]',
  ];
  for (const part of streamParts) filter.push(part);
  const result = filter.finish();

  assert.equal(chunks.join(""), "短暂的，转瞬即逝的");
  assert.equal(result.text, "短暂的，转瞬即逝的");
  assert.equal(result.vocab.length, 1);
  assert.equal(result.vocab[0].source, "ephemeral");
  assert.equal(result.vocab[0].target, "短暂的");
  assert.equal(result.vocab[0].phonetic, "/ɪˈfem.ər.əl/");
  assert.deepEqual(result.vocab[0].pos, ["adj. 短暂的"]);
});

test("VocabStreamFilter preserves normal < characters when not followed by delimiter", () => {
  const chunks: string[] = [];
  const filter = new VocabStreamFilter((c) => chunks.push(c));
  filter.push("当 x <");
  filter.push("< y 时成立");
  const result = filter.finish();
  assert.equal(chunks.join(""), "当 x << y 时成立");
  assert.equal(result.text, "当 x << y 时成立");
  assert.deepEqual(result.vocab, []);
});

test("parseVocabJson tolerates code fences and deduplicates entries", () => {
  const items = parseVocabJson(`\`\`\`json
[
  {"source": "Oracle", "target": "随机谕示机", "pos": "n. 预言机"},
  {"source": "oracle", "target": "重复项"},
  {"invalid": true}
]
\`\`\`${VOCAB_DELIMITER}`);
  assert.equal(items.length, 1);
  assert.equal(items[0].source, "Oracle");
  assert.deepEqual(items[0].pos, ["n. 预言机"]);
});
