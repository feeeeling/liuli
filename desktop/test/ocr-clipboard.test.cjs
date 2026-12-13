const test = require("node:test");
const assert = require("node:assert/strict");
const { beginOCRCopy } = require("../ocr-clipboard.cjs");

for (const when of ["local", "model", "never", "no draft"]) {
  test("silent OCR keeps ownership across both phases: user copy " + when, async () => {
    let version = 1, value = "old";
    const copy = await beginOCRCopy(async ([expected], text) => {
      if (!expected) return version;
      if (+expected !== version) return null;
      value = text;
      return ++version;
    });
    if (when === "local") { value = "user"; version++; }
    if (when !== "no draft") assert.equal(await copy("draft"), when !== "local");
    if (when === "model") { value = "user"; version++; }
    const owns = when === "never" || when === "no draft";
    assert.equal(await copy("final"), owns);
    assert.equal(value, owns ? "final" : "user");
  });
}
