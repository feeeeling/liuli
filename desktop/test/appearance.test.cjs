const test = require("node:test");
const assert = require("node:assert/strict");
const { EventEmitter } = require("node:events");
const {
  roundedRegion,
  floatingWindowOptions,
  attachFloatingChrome,
} = require("../window-appearance.cjs");

test("native window region excludes all four rectangular corner pixels", () => {
  for (const [width, height] of [[420, 240], [480, 520], [700, 640], [12, 10]]) {
    const region = roundedRegion(width, height);
    assert.ok(region.length);
    assert.ok(region.every((r) => r.x >= 0 && r.y >= 0 && r.x + r.width <= width && r.y + r.height <= height));
    assert.equal(region[0].x, region[1].x);
    assert.equal(region[0].y + region[1].y, height - 1);
    assert.ok(region[0].x > 0);
    assert.ok(region.some((r) => r.x === 0 && r.width === width));
  }
});

test("unified floatingWindowOptions configures identical transparent frameless chrome", () => {
  const panelOpts = floatingWindowOptions({
    title: "琉璃 Liuli",
    width: 420,
    height: 330,
    minWidth: 360,
    minHeight: 140,
    preload: "/tmp/preload.cjs",
  });
  const clipOpts = floatingWindowOptions({
    title: "琉璃 · 剪贴板历史",
    width: 480,
    height: 520,
    preload: "/tmp/preload.cjs",
  });
  for (const opts of [panelOpts, clipOpts]) {
    assert.equal(opts.frame, false);
    assert.equal(opts.transparent, true);
    assert.equal(opts.backgroundColor, "#00000000");
    assert.equal(opts.thickFrame, false);
    assert.equal(opts.hasShadow, false);
    assert.equal(opts.roundedCorners, false);
    assert.equal(opts.resizable, true, "keep resizable true permanently to avoid SWP_FRAMECHANGED corner corruption");
    assert.equal(opts.alwaysOnTop, true);
    assert.equal(opts.skipTaskbar, true);
    assert.equal(opts.show, false);
  }
});

test("attachFloatingChrome disables native acrylic material, rounds corners on show/resize, and blocks user resize when locked", () => {
  class FakeWindow extends EventEmitter {
    constructor(width, height) {
      super();
      this.bounds = { x: 20, y: 30, width, height };
      this.materials = [];
      this.shapes = [];
    }
    isDestroyed() { return false; }
    isVisible() { return true; }
    getBounds() { return { ...this.bounds }; }
    setBackgroundMaterial(material) { this.materials.push(material); }
    setShape(rects) { this.shapes.push(rects); }
  }

  const win = new FakeWindow(480, 260);
  const rounds = [];
  const chrome = attachFloatingChrome(win, {
    screen: { getDisplayMatching: () => ({ scaleFactor: 1.5 }) },
    windowChrome: { round: (_w, radius) => rounds.push({ width: win.bounds.width, height: win.bounds.height, radius }) },
    allowUserResize: false,
  });

  assert.deepEqual(win.materials, ["none"]);
  let prevented = false;
  win.emit("will-resize", { preventDefault: () => { prevented = true; } });
  assert.equal(prevented, true, "non-user-resizable floating panel blocks drag resize without setResizable(false)");

  win.emit("show");
  assert.deepEqual(win.materials, ["none", "none"]);
  assert.equal(win.shapes.length, 1);
  assert.equal(rounds.length, 1);

  // Duplicate resize with unchanged bounds + DPI is deduplicated
  win.emit("resize");
  assert.equal(win.shapes.length, 1);
  assert.equal(rounds.length, 1);

  // Dynamic height fit (e.g. Clipboard History 260 -> 520) updates shape & native WindowChrome
  win.bounds.height = 520;
  win.emit("resize");
  assert.equal(win.shapes.length, 2);
  assert.equal(rounds.length, 2);
  assert.equal(rounds[1].height, 520);

  // Force re-apply works even at same bounds
  assert.equal(chrome.applyShape(true), true);
  assert.equal(win.shapes.length, 3);
  chrome.clearMoveTimer();
});
