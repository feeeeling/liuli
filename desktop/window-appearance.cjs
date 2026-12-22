// Unified floating window options & corner region / DWM chrome wiring
// shared across the Translation Panel and Clipboard History Panel on Windows.

function roundedRegion(width, height, radius = 16) {
  width = Math.max(1, Math.round(width));
  height = Math.max(1, Math.round(height));
  const r = Math.min(radius, Math.floor(width / 2), Math.floor(height / 2));
  const rects = [];
  for (let y = 0; y < r; y++) {
    const inset = Math.max(0, Math.ceil(r - Math.sqrt(r * r - (r - y - 0.5) ** 2) - 0.5));
    rects.push({ x: inset, y, width: width - inset * 2, height: 1 });
    rects.push({ x: inset, y: height - y - 1, width: width - inset * 2, height: 1 });
  }
  if (height > r * 2) rects.push({ x: 0, y: r, width, height: height - r * 2 });
  return rects;
}

function floatingWindowOptions({ title, width, height, minWidth, minHeight, icon, preload }) {
  return {
    title,
    width,
    height,
    ...(Number.isFinite(minWidth) ? { minWidth } : {}),
    ...(Number.isFinite(minHeight) ? { minHeight } : {}),
    ...(icon ? { icon } : {}),
    frame: false,
    transparent: true,
    backgroundColor: "#00000000",
    thickFrame: false,
    hasShadow: false,
    roundedCorners: false,
    // Keep resizable: true permanently on every floating window; toggling setResizable()
    // triggers Win32 SWP_FRAMECHANGED and corrupts DWM / window-region rounded corners.
    resizable: true,
    alwaysOnTop: true,
    skipTaskbar: true,
    show: false,
    webPreferences: {
      preload,
      nodeIntegration: false,
      contextIsolation: true,
      sandbox: true,
    },
  };
}

function attachFloatingChrome(win, { screen, windowChrome, radius = 16, allowUserResize = true, onMoved } = {}) {
  let shapeKey = "";
  let moveTimer;

  // The Windows system Acrylic backdrop has its own rectangular compositor surface
  // that leaks around transparent corners; always disable native backdrop material.
  win.setBackgroundMaterial?.("none");

  const applyShape = (force = false) => {
    if (!win || win.isDestroyed()) return false;
    const bounds = win.getBounds();
    const scale = screen?.getDisplayMatching ? screen.getDisplayMatching(bounds).scaleFactor : 1;
    const key = `${bounds.width}:${bounds.height}:${scale}`;
    if (force !== true && shapeKey === key) return false;
    shapeKey = key;
    win.setShape(roundedRegion(bounds.width, bounds.height, radius));
    windowChrome?.round(win, radius);
    return true;
  };

  const clearMoveTimer = () => {
    if (moveTimer) {
      clearTimeout(moveTimer);
      moveTimer = undefined;
    }
  };

  if (!allowUserResize) {
    win.on("will-resize", (event) => event.preventDefault());
  }
  win.on("show", () => {
    win.setBackgroundMaterial?.("none");
    applyShape(true);
  });
  win.on("resize", () => applyShape());
  win.on("moved", () => {
    clearMoveTimer();
    if (!win.isDestroyed() && win.isVisible()) {
      moveTimer = setTimeout(() => {
        if (!win || win.isDestroyed()) return;
        onMoved?.();
        applyShape();
      }, 100);
    }
  });
  win.on("closed", clearMoveTimer);

  return { applyShape, clearMoveTimer };
}

module.exports = {
  roundedRegion,
  floatingWindowOptions,
  attachFloatingChrome,
};
