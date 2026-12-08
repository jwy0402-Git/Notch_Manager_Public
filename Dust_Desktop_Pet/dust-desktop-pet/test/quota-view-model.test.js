"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const {
  weeklyQuotaWindows,
  representativeWeeklyQuota,
} = require("../src/renderer/quota-view-model.js");

function windowQuota(remainingPercent, stale = false) {
  return {
    usedPercent: 100 - remainingPercent,
    remainingPercent,
    resetsAt: 2_000_000,
    observedAt: 1_000_000,
    stale,
  };
}

test("weeklyQuotaWindows returns All models and dynamic model quotas in order", () => {
  const quota = {
    sevenDay: windowQuota(80),
    additionalWindows: [
      { id: "weekly-model:fable", label: "Fable", window: windowQuota(53) },
      { id: "weekly-model:mythos", label: "Mythos", window: windowQuota(68) },
    ],
  };

  assert.deepEqual(weeklyQuotaWindows(quota).map(({ id, label }) => ({ id, label })), [
    { id: "all-models", label: "All models" },
    { id: "weekly-model:fable", label: "Fable" },
    { id: "weekly-model:mythos", label: "Mythos" },
  ]);
});

test("weeklyQuotaWindows ignores malformed model quota entries", () => {
  const quota = {
    additionalWindows: [
      null,
      { id: "missing-window", label: "Broken" },
      { id: "bad-value", label: "Broken", window: { remainingPercent: "53" } },
      { id: "valid", label: "Future model", window: windowQuota(72) },
    ],
  };

  assert.deepEqual(weeklyQuotaWindows(quota).map(({ label }) => label), ["Future model"]);
});

test("representativeWeeklyQuota selects the lowest fresh weekly quota", () => {
  const windows = weeklyQuotaWindows({
    sevenDay: windowQuota(80),
    additionalWindows: [
      { id: "weekly-model:fable", label: "Fable", window: windowQuota(17) },
      { id: "weekly-model:stale", label: "Stale model", window: windowQuota(5, true) },
    ],
  });

  const representative = representativeWeeklyQuota(windows);
  assert.equal(representative.label, "Fable");
  assert.equal(representative.window.remainingPercent, 17);
});

test("representativeWeeklyQuota falls back to stale data when all values are stale", () => {
  const windows = weeklyQuotaWindows({
    sevenDay: windowQuota(24, true),
    additionalWindows: [
      { id: "weekly-model:fable", label: "Fable", window: windowQuota(9, true) },
    ],
  });

  assert.equal(representativeWeeklyQuota(windows).label, "Fable");
});

test("quota helpers remain backward compatible with absent additionalWindows", () => {
  assert.deepEqual(weeklyQuotaWindows({ sevenDay: windowQuota(65) }).map(({ label }) => label), ["All models"]);
  assert.equal(representativeWeeklyQuota([]), null);
  assert.deepEqual(weeklyQuotaWindows(null), []);
});
