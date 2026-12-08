"use strict";

const path = require("path");
const { BrowserWindow, screen } = require("electron");
const {
  defaultBounds,
  boundsForPointerDrag,
  boundsForSummaryHeight,
  DEFAULT_SIZE,
  DEFAULT_ANCHOR_OFFSET,
  anchorOffsetForPopupLayout,
  expandedBoundsForAnchor,
  panelSideForAnchor,
  popupLayoutForAnchorPoint,
} = require("./DustWindowGeometry");

// 대시보드 펼침 시 사용하는 확장 크기.
const EXPANDED_SIZE = Object.freeze({ width: 320, height: 460 });
const SCREEN_EVENTS = ["display-metrics-changed", "display-added", "display-removed"];

class DustAvatarWindow {
  constructor(options = {}) {
    this.window = null;
    this.bounds = options.bounds || null;
    this.size = options.size || DEFAULT_SIZE;
    this.expanded = false;
    this.settings = options.settings || null;
    this.dragOffset = null;
    this.anchorOffset = options.anchorOffset || DEFAULT_ANCHOR_OFFSET;
    this.dragAnchorDelta = null;
    this.collapsedBounds = null;
    this.collapsedLayout = null;
    this.panelSide = "left";
    this.popupX = "left";
    this.popupY = "top";
    this.onWindowBlur = null;
    this.mouseIgnore = false; // false = whole window interactive (BrowserWindow default)
    this.screen = options.screen || screen;
    this.screenListener = null;
  }

  // Toggle OS-level click-through. When ignored, clicks over the (transparent)
  // window pass through to apps behind; `forward: true` still delivers mousemove
  // so the renderer can re-enable capture when the cursor returns to the avatar.
  setMouseIgnore(ignore) {
    if (!this.window || this.window.isDestroyed()) return;
    const next = ignore === true;
    if (this.mouseIgnore === next) return;
    this.mouseIgnore = next;
    this.window.setIgnoreMouseEvents(next, { forward: true });
  }

  create() {
    if (this.window && !this.window.isDestroyed()) return this.window;
    const display = screen.getPrimaryDisplay();
    const bounds = this.bounds || defaultBounds(display.workArea, this.size);
    this.window = new BrowserWindow({
      ...bounds,
      frame: false,
      transparent: true,
      resizable: false,
      hasShadow: false,
      skipTaskbar: true,
      alwaysOnTop: true,
      title: "Dust",
      webPreferences: {
        preload: path.join(__dirname, "..", "preload.js"),
        contextIsolation: true,
        nodeIntegration: false,
      },
    });
    const created = this.window;
    created.on("closed", () => { if (this.window === created) this.window = null; });
    this.window.setVisibleOnAllWorkspaces(true, { visibleOnFullScreen: true });
    this.window.setAlwaysOnTop(true, "floating");
    this.window.on("focus", () => this.sendPresence(true));
    this.window.on("blur", () => {
      this.sendPresence(false);
      if (typeof this.onWindowBlur === "function") this.onWindowBlur();
    });
    this.window.webContents.once("did-finish-load", () => {
      if (created.isDestroyed() || this.window !== created) return;
      this.sendPresence(created.isFocused());
      this.sendLayout();
      if (this.settings) this.sendSettings(this.settings);
    });
    this.window.loadFile(path.join(__dirname, "..", "renderer", "index.html"));

    this.attachScreenListeners();
    return this.window;
  }

  attachScreenListeners() {
    if (this.screenListener || !this.screen || typeof this.screen.on !== "function") return;
    this.screenListener = () => this.reclamp();
    for (const event of SCREEN_EVENTS) this.screen.on(event, this.screenListener);
  }

  detachScreenListeners() {
    if (!this.screenListener) return;
    for (const event of SCREEN_EVENTS) this.screen.removeListener(event, this.screenListener);
    this.screenListener = null;
  }

  sendSnapshot(snapshot) {
    if (!this.window || this.window.isDestroyed()) return;
    this.window.webContents.send("dust:snapshot", snapshot);
  }

  setSettings(settings) {
    this.settings = settings;
  }

  sendSettings(settings) {
    if (!this.window || this.window.isDestroyed()) return;
    this.window.webContents.send("dust:settings", settings);
  }

  sendPresence(focused) {
    if (!this.window || this.window.isDestroyed()) return;
    this.window.webContents.send("dust:presence", { focused: focused === true });
  }

  sendLayout() {
    if (!this.window || this.window.isDestroyed()) return;
    this.window.webContents.send("dust:layout", {
      panelSide: this.panelSide,
      popupX: this.popupX,
      popupY: this.popupY,
      expanded: this.expanded,
    });
  }

  applyPopupLayoutForPoint(point, workArea) {
    if (!this.window || this.window.isDestroyed()) return;
    const layout = popupLayoutForAnchorPoint(point, workArea);
    this.popupX = layout.popupX;
    this.popupY = layout.popupY;
    this.panelSide = layout.popupX;
    this.anchorOffset = anchorOffsetForPopupLayout(layout, this.size, this.dragAnchorDelta);
    this.sendLayout();
  }

  reclamp() {
    if (!this.window || this.window.isDestroyed()) return;
    const current = this.window.getBounds();
    const display = screen.getDisplayMatching(current);
    const point = {
      x: current.x + this.anchorOffset.x,
      y: current.y + this.anchorOffset.y,
    };
    const next = boundsForPointerDrag(current, point, this.anchorOffset, display.workArea);
    this.window.setBounds(next);
  }

  // 대시보드 펼침/접힘에 따라 아바타 기준점 반대 방향으로 패널을 배치한다.
  setExpanded(expanded) {
    if (!this.window || this.window.isDestroyed()) return;
    if (this.expanded === expanded) return;
    const b = this.window.getBounds();
    const display = screen.getDisplayMatching(b);
    let next;
    if (expanded) {
      this.collapsedBounds = b;
      this.collapsedLayout = {
        anchorOffset: this.anchorOffset,
        popupX: this.popupX,
        popupY: this.popupY,
      };
      const layout = expandedBoundsForAnchor(b, display.workArea, this.anchorOffset, EXPANDED_SIZE);
      this.panelSide = layout.side;
      this.popupX = layout.side;
      next = layout.bounds;
    } else {
      const restore = this.collapsedBounds || {
        x: b.x + b.width - this.size.width,
        y: b.y + b.height - this.size.height,
        width: this.size.width,
        height: this.size.height,
      };
      if (this.collapsedLayout) {
        this.anchorOffset = this.collapsedLayout.anchorOffset;
        this.popupX = this.collapsedLayout.popupX;
        this.popupY = this.collapsedLayout.popupY;
      }
      next = boundsForPointerDrag(
        { width: this.size.width, height: this.size.height },
        { x: restore.x + this.anchorOffset.x, y: restore.y + this.anchorOffset.y },
        this.anchorOffset,
        display.workArea,
      );
      this.collapsedBounds = null;
      this.collapsedLayout = null;
      this.panelSide = panelSideForAnchor(next, display.workArea, this.anchorOffset);
    }
    this.expanded = expanded;
    this.window.setBounds(next);
    this.sendLayout();
  }

  setSummaryHeight(requestedHeight) {
    if (!this.window || this.window.isDestroyed() || this.expanded) return false;
    const current = this.window.getBounds();
    const height = Math.max(DEFAULT_SIZE.height, Math.ceil(Number(requestedHeight) || 0));
    if (Math.abs(current.height - height) < 2) return false;
    const display = screen.getDisplayMatching(current);
    const result = boundsForSummaryHeight(
      current,
      display.workArea,
      this.anchorOffset,
      { popupX: this.popupX, popupY: this.popupY },
      height,
    );
    this.size = { width: result.bounds.width, height: result.bounds.height };
    this.anchorOffset = result.anchorOffset;
    this.window.setBounds(result.bounds);
    this.sendLayout();
    return true;
  }

  beginDrag(point) {
    if (!this.window || this.window.isDestroyed() || !point) return false;
    const bounds = this.window.getBounds();
    this.dragOffset = {
      x: Math.round(point.x - bounds.x),
      y: Math.round(point.y - bounds.y),
    };
    const baseOffset = anchorOffsetForPopupLayout({ popupX: this.popupX, popupY: this.popupY }, this.size);
    this.dragAnchorDelta = {
      x: this.dragOffset.x - baseOffset.x,
      y: this.dragOffset.y - baseOffset.y,
    };
    this.anchorOffset = this.dragOffset;
    return true;
  }

  moveDrag(point, startPoint) {
    if (!this.window || this.window.isDestroyed() || !point) return false;
    if (!this.dragOffset && startPoint) this.beginDrag(startPoint);
    if (!this.dragOffset) return false;
    const bounds = this.window.getBounds();
    const display = screen.getDisplayNearestPoint
      ? screen.getDisplayNearestPoint({ x: Math.round(point.x), y: Math.round(point.y) })
      : screen.getDisplayMatching(bounds);
    this.applyPopupLayoutForPoint(point, display.workArea);
    const next = boundsForPointerDrag(bounds, point, this.anchorOffset, display.workArea);
    this.window.setBounds(next);
    return true;
  }

  endDrag() {
    this.dragOffset = null;
    this.dragAnchorDelta = null;
  }

  bringToFront() {
    if (!this.window || this.window.isDestroyed()) return;
    this.window.show();
    this.window.setAlwaysOnTop(true, "floating");
    this.window.moveTop();
  }

  show() {
    if (!this.window || this.window.isDestroyed()) return;
    this.window.show();
    this.window.setAlwaysOnTop(true, "floating");
  }

  hide() {
    if (!this.window || this.window.isDestroyed()) return;
    this.window.hide();
  }

  // Restart Dust: 프로세스를 다시 띄우면 Notch_Manager와의 stdio 브리지가 끊기므로,
  // 프로세스는 유지한 채 렌더러만 리로드한다.
  reload(snapshot) {
    if (!this.window || this.window.isDestroyed()) return;
    this.window.show();
    this.window.webContents.once("did-finish-load", () => {
      if (snapshot) this.sendSnapshot(snapshot);
    });
    this.window.webContents.reload();
  }

  close() {
    this.detachScreenListeners();
    if (!this.window || this.window.isDestroyed()) return;
    this.window.close();
    this.window = null;
  }

  destroy() {
    this.detachScreenListeners();
    const win = this.window;
    this.window = null;
    if (win && !win.isDestroyed()) {
      this.bounds = this.expanded && this.collapsedBounds ? this.collapsedBounds : win.getBounds();
      win.destroy();
    }
    this.expanded = false;
    this.collapsedBounds = null;
    this.collapsedLayout = null;
    this.dragOffset = null;
    this.dragAnchorDelta = null;
    this.mouseIgnore = false;
  }
}

module.exports = {
  DustAvatarWindow,
};
