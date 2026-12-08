"use strict";

function normalizeQuotaWindow(input = {}) {
  const numeric = Number(input.usedPercent);
  if (input.usedPercent === null || input.usedPercent === undefined || !Number.isFinite(numeric)) return null;
  const usedPercent = clamp(numeric, 0, 100);
  return {
    ...input,
    usedPercent,
    remainingPercent: 100 - usedPercent,
  };
}

function clamp(value, min, max) {
  return Math.min(max, Math.max(min, value));
}

module.exports = { normalizeQuotaWindow };
