const MIN_PANEL_WIDTH = 340;
const COMPACT_PANEL_WIDTH = 348;
const STANDARD_PANEL_WIDTH = 440;
const WIDE_PANEL_WIDTH = 540;

const clamp = (value, min, max) => Math.max(Math.min(min, max), Math.min(Math.round(value), max));

function smartPanelWidth(spec = {}, area) {
  const {
    sourceText = "",
    resultText = "",
    mode = "translate",
    followUpOpen = false,
    editing = false,
    hasImage = false,
  } = spec || {};
  let tier = STANDARD_PANEL_WIDTH;
  const src = String(sourceText || "").trim();
  const res = String(resultText || "").trim();
  const srcLines = src ? src.split(/\r?\n/).length : 0;
  const resLines = res ? res.split(/\r?\n/).length : 0;
  if (
    followUpOpen ||
    mode === "latex" ||
    src.length > 160 ||
    srcLines >= 4 ||
    res.length > 260 ||
    resLines >= 6
  ) {
    tier = WIDE_PANEL_WIDTH;
  } else if (!editing && !hasImage && mode === "translate" && src && srcLines <= 1 && !/\s/.test(src)) {
    const hasCJK = /[\u3040-\u9fff\uac00-\ud7af\uf900-\ufaff]/.test(src);
    const maxCompact = hasCJK ? 8 : 20;
    if (src.length <= maxCompact && res.length <= 120 && resLines <= 3) {
      tier = COMPACT_PANEL_WIDTH;
    }
  }
  if (!area || !Number.isFinite(area.width)) return tier;
  return clamp(tier, MIN_PANEL_WIDTH, Math.min(1000, area.width - 24));
}

function heightLimit(preferredHeight, area) {
  // A dragged height is the preferred reading size, with a little room for
  // incoming text before scrolling. Never grow beyond the monitor's work area.
  const preferred = preferredHeight || 640;
  return Math.min(preferredHeight ? Math.max(preferred, Math.min(preferred + 180, 760)) : preferred, area.height - 24);
}
function constrain(bounds, area) {
  const width = clamp(bounds.width, MIN_PANEL_WIDTH, Math.min(1000, area.width - 24));
  const height = clamp(bounds.height, 140, area.height - 24);
  return { x: clamp(bounds.x, area.x + 12, area.x + area.width - width - 12),
    y: clamp(bounds.y, area.y + 12, area.y + area.height - height - 12), width, height };
}
function fromEdge(start, edge, delta, area) {
  const next = { ...start };
  const right = start.x + start.width, bottom = start.y + start.height;
  // Limit only the edge being dragged. Repositioning the whole rectangle here
  // makes the opposite edge jump when the cursor reaches a screen boundary.
  if (edge.includes("e") || edge.includes("w")) {
    const west = edge.includes("w");
    const maximum = Math.min(1000, west ? right - area.x - 12 : area.x + area.width - 12 - start.x);
    next.width = clamp(start.width + (west ? -delta.x : delta.x), MIN_PANEL_WIDTH, maximum);
    if (west) next.x = right - next.width;
  }
  if (edge.includes("n") || edge.includes("s")) {
    const north = edge.includes("n");
    const maximum = north ? bottom - area.y - 12 : area.y + area.height - 12 - start.y;
    next.height = clamp(start.height + (north ? -delta.y : delta.y), 140, maximum);
    if (north) next.y = bottom - next.height;
  }
  return next;
}
module.exports = {
  MIN_PANEL_WIDTH,
  COMPACT_PANEL_WIDTH,
  STANDARD_PANEL_WIDTH,
  WIDE_PANEL_WIDTH,
  smartPanelWidth,
  constrain,
  fromEdge,
  heightLimit,
};
