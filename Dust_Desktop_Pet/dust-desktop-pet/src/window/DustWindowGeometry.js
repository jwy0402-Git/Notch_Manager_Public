"use strict";

const DEFAULT_SIZE = Object.freeze({ width: 300, height: 260 });
const EDGE_MARGIN = 18;
const DEFAULT_ANCHOR_OFFSET = Object.freeze({ x: 213, y: 173 });
const AVATAR_CENTER_OFFSET = Object.freeze({
  left: 87,
  right: 213,
  top: 87,
  bottom: 173,
});
const POPUP_EDGE_THRESHOLD = Object.freeze({ x: 210, y: 120 });

function clampBounds(bounds, workArea) {
  const width = Math.max(1, Math.round(bounds.width || DEFAULT_SIZE.width));
  const height = Math.max(1, Math.round(bounds.height || DEFAULT_SIZE.height));
  const minX = Math.round(workArea.x + EDGE_MARGIN);
  const minY = Math.round(workArea.y + EDGE_MARGIN);
  const maxX = Math.round(workArea.x + workArea.width - width - EDGE_MARGIN);
  const maxY = Math.round(workArea.y + workArea.height - height - EDGE_MARGIN);
  return {
    x: clamp(Math.round(bounds.x), minX, Math.max(minX, maxX)),
    y: clamp(Math.round(bounds.y), minY, Math.max(minY, maxY)),
    width,
    height,
  };
}

function defaultBounds(workArea, size = DEFAULT_SIZE) {
  return clampBounds({
    x: workArea.x + workArea.width - size.width - EDGE_MARGIN,
    y: workArea.y + workArea.height - size.height - EDGE_MARGIN,
    width: size.width,
    height: size.height,
  }, workArea);
}

function boundsForPointerDrag(bounds, pointer, offset, workArea) {
  const width = Math.max(1, Math.round(bounds.width || DEFAULT_SIZE.width));
  const height = Math.max(1, Math.round(bounds.height || DEFAULT_SIZE.height));
  const anchor = normalizeOffset(offset);
  const x = clamp(Math.round(pointer.x), workArea.x, workArea.x + workArea.width) - anchor.x;
  const y = clamp(Math.round(pointer.y), workArea.y, workArea.y + workArea.height) - anchor.y;
  return { x, y, width, height };
}

function panelSideForAnchor(bounds, workArea, offset = DEFAULT_ANCHOR_OFFSET) {
  const anchor = normalizeOffset(offset);
  const point = {
    x: Math.round(bounds.x + anchor.x),
    y: Math.round(bounds.y + anchor.y),
  };
  return popupLayoutForAnchorPoint(point, workArea).popupX;
}

function expandedBoundsForAnchor(bounds, workArea, offset, expandedSize) {
  const target = {
    width: Math.max(1, Math.round(expandedSize.width)),
    height: Math.max(1, Math.round(expandedSize.height)),
  };
  const anchor = normalizeOffset(offset);
  const anchorX = clamp(Math.round(bounds.x + anchor.x), workArea.x, workArea.x + workArea.width);
  const anchorY = clamp(Math.round(bounds.y + anchor.y), workArea.y, workArea.y + workArea.height);
  const side = popupLayoutForAnchorPoint({ x: anchorX, y: anchorY }, workArea).popupX;
  const x = side === "right" ? anchorX : anchorX - target.width;
  const y = anchorY - Math.min(anchor.y, target.height - EDGE_MARGIN);
  return {
    bounds: clampBounds({ x, y, width: target.width, height: target.height }, workArea),
    side,
  };
}

function boundsForSummaryHeight(bounds, workArea, offset, layout, requestedHeight) {
  const targetHeight = clamp(
    Math.round(requestedHeight || DEFAULT_SIZE.height),
    DEFAULT_SIZE.height,
    Math.max(DEFAULT_SIZE.height, workArea.height - EDGE_MARGIN * 2),
  );
  const currentSize = { width: bounds.width, height: bounds.height };
  const targetSize = { width: bounds.width, height: targetHeight };
  const baseCurrent = anchorOffsetForPopupLayout(layout, currentSize);
  const delta = { x: offset.x - baseCurrent.x, y: offset.y - baseCurrent.y };
  const nextOffset = anchorOffsetForPopupLayout(layout, targetSize, delta);
  const anchor = { x: bounds.x + offset.x, y: bounds.y + offset.y };
  return {
    bounds: boundsForPointerDrag(targetSize, anchor, nextOffset, workArea),
    anchorOffset: nextOffset,
  };
}

function popupLayoutForAnchorPoint(point, workArea) {
  const x = Math.round(point && Number.isFinite(point.x) ? point.x : workArea.x + workArea.width);
  const y = Math.round(point && Number.isFinite(point.y) ? point.y : workArea.y + workArea.height);
  const rightEdge = workArea.x + workArea.width;
  const bottomEdge = workArea.y + workArea.height;
  return {
    popupX: x - POPUP_EDGE_THRESHOLD.x < workArea.x ? "right" : "left",
    popupY: y - POPUP_EDGE_THRESHOLD.y < workArea.y ? "bottom" : "top",
    nearRight: x + POPUP_EDGE_THRESHOLD.x > rightEdge,
    nearBottom: y + POPUP_EDGE_THRESHOLD.y > bottomEdge,
  };
}

function anchorOffsetForPopupLayout(layout, size = DEFAULT_SIZE, delta = null) {
  const popupX = layout && layout.popupX === "right" ? "right" : "left";
  const popupY = layout && layout.popupY === "bottom" ? "bottom" : "top";
  const base = {
    x: popupX === "right" ? AVATAR_CENTER_OFFSET.left : size.width - (DEFAULT_SIZE.width - AVATAR_CENTER_OFFSET.right),
    y: popupY === "bottom" ? AVATAR_CENTER_OFFSET.top : size.height - (DEFAULT_SIZE.height - AVATAR_CENTER_OFFSET.bottom),
  };
  return normalizeOffset({
    x: base.x + (delta && Number.isFinite(delta.x) ? delta.x : 0),
    y: base.y + (delta && Number.isFinite(delta.y) ? delta.y : 0),
  });
}

function normalizeOffset(offset) {
  return {
    x: Math.max(0, Math.round(offset && Number.isFinite(offset.x) ? offset.x : DEFAULT_ANCHOR_OFFSET.x)),
    y: Math.max(0, Math.round(offset && Number.isFinite(offset.y) ? offset.y : DEFAULT_ANCHOR_OFFSET.y)),
  };
}

function clamp(value, min, max) {
  return Math.max(min, Math.min(value, max));
}

module.exports = {
  DEFAULT_SIZE,
  EDGE_MARGIN,
  DEFAULT_ANCHOR_OFFSET,
  anchorOffsetForPopupLayout,
  boundsForPointerDrag,
  boundsForSummaryHeight,
  clampBounds,
  defaultBounds,
  expandedBoundsForAnchor,
  panelSideForAnchor,
  popupLayoutForAnchorPoint,
};
