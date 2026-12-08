"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { normalizeQuotaWindow } = require("../src/core/QuotaNormalizer");

test("quota normalization always derives remaining from used", () => {
  const result = normalizeQuotaWindow({
    usedPercent: 25,
    remainingPercent: 25,
    resetsAt: 1000,
    windowMinutes: 300,
  });
  assert.equal(result.usedPercent, 25);
  assert.equal(result.remainingPercent, 75);
});

test("quota normalization clamps provider percentages", () => {
  assert.equal(normalizeQuotaWindow({ usedPercent: 130 }).usedPercent, 100);
  assert.equal(normalizeQuotaWindow({ usedPercent: -4 }).remainingPercent, 100);
  assert.equal(normalizeQuotaWindow({ usedPercent: null }), null);
});
