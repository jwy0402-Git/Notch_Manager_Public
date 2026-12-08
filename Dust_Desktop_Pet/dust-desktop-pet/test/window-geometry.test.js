"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const {
  anchorOffsetForPopupLayout,
  boundsForPointerDrag,
  boundsForSummaryHeight,
  defaultBounds,
  expandedBoundsForAnchor,
  panelSideForAnchor,
  popupLayoutForAnchorPoint,
} = require("../src/window/DustWindowGeometry");

const workArea = Object.freeze({ x: 0, y: 0, width: 1000, height: 800 });

test("avatar pointer drag moves the whole Dust window by pointer offset", () => {
  const bounds = { x: 700, y: 500, width: 300, height: 260 };
  const offset = { x: 50, y: 40 };
  const next = boundsForPointerDrag(bounds, { x: 620, y: 470 }, offset, workArea);

  assert.equal(next.x, 570);
  assert.equal(next.y, 430);
  assert.equal(next.width, 300);
  assert.equal(next.height, 260);
});

test("avatar pointer drag clamps the avatar anchor, not the transparent window", () => {
  const bounds = { x: 700, y: 500, width: 300, height: 260 };
  const offset = { x: 280, y: 220 };
  const next = boundsForPointerDrag(bounds, { x: 2000, y: 1600 }, offset, workArea);

  assert.equal(next.x + offset.x, workArea.x + workArea.width);
  assert.equal(next.y + offset.y, workArea.y + workArea.height);
  assert.equal(next.x + next.width > workArea.x + workArea.width, true);
});

test("avatar pointer drag can place the avatar anchor on the left screen edge", () => {
  const bounds = { x: 0, y: 200, width: 300, height: 260 };
  const offset = { x: 220, y: 120 };
  const next = boundsForPointerDrag(bounds, { x: -100, y: 240 }, offset, workArea);

  assert.equal(next.x, -220);
  assert.equal(next.x + offset.x, workArea.x);
});

test("panel side flips away from the nearest horizontal screen edge", () => {
  assert.equal(panelSideForAnchor({ x: -220, y: 200, width: 300, height: 260 }, workArea, { x: 220, y: 120 }), "right");
  assert.equal(panelSideForAnchor({ x: 920, y: 200, width: 300, height: 260 }, workArea, { x: 80, y: 120 }), "left");
});

test("popup layout keeps the default diagonal top-left placement away from the avatar", () => {
  const layout = popupLayoutForAnchorPoint({ x: 760, y: 620 }, workArea);
  const offset = anchorOffsetForPopupLayout(layout);

  assert.equal(layout.popupX, "left");
  assert.equal(layout.popupY, "top");
  assert.deepEqual(offset, { x: 213, y: 173 });
});

test("popup layout mirrors diagonally near the top-left corner", () => {
  const layout = popupLayoutForAnchorPoint({ x: 24, y: 28 }, workArea);
  const offset = anchorOffsetForPopupLayout(layout);

  assert.equal(layout.popupX, "right");
  assert.equal(layout.popupY, "bottom");
  assert.deepEqual(offset, { x: 87, y: 87 });
});

test("expanded dashboard bounds stay visible while respecting anchor side", () => {
  const leftLayout = expandedBoundsForAnchor(
    { x: -220, y: 200, width: 300, height: 260 },
    workArea,
    { x: 220, y: 120 },
    { width: 320, height: 460 },
  );
  const rightLayout = expandedBoundsForAnchor(
    { x: 920, y: 200, width: 300, height: 260 },
    workArea,
    { x: 80, y: 120 },
    { width: 320, height: 460 },
  );

  assert.equal(leftLayout.side, "right");
  assert.equal(leftLayout.bounds.x >= workArea.x, true);
  assert.equal(rightLayout.side, "left");
  assert.equal(rightLayout.bounds.x + rightLayout.bounds.width <= workArea.width - 18, true);
});

test("default Dust bounds remain inside the visible work area", () => {
  const next = defaultBounds(workArea);

  assert.equal(next.x + next.width <= workArea.width - 18, true);
  assert.equal(next.y + next.height <= workArea.height - 18, true);
});

test("summary height grows upward and preserves a bottom-anchored avatar point", () => {
  const bounds = { x: 700, y: 500, width: 300, height: 260 };
  const result = boundsForSummaryHeight(
    bounds, workArea, { x: 213, y: 173 }, { popupX: "left", popupY: "top" }, 360,
  );
  assert.equal(result.bounds.height, 360);
  assert.equal(result.bounds.y + result.anchorOffset.y, bounds.y + 173);
  assert.equal(result.anchorOffset.y, 273);
});

test("summary height grows downward near the top edge and preserves the avatar point", () => {
  const bounds = { x: 20, y: 20, width: 300, height: 260 };
  const result = boundsForSummaryHeight(
    bounds, workArea, { x: 87, y: 87 }, { popupX: "right", popupY: "bottom" }, 360,
  );
  assert.equal(result.bounds.height, 360);
  assert.equal(result.bounds.y + result.anchorOffset.y, bounds.y + 87);
  assert.equal(result.anchorOffset.y, 87);
});
