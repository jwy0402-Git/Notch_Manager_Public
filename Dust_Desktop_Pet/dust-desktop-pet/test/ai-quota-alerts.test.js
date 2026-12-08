"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { AIQuotaAlertEngine, quotaLevelForRemaining } = require("../src/core/AIQuotaAlerts");

function usage(remainingPercent, resetsAt = 200000) {
  return {
    claude: {
      quota: {
        fiveHour: { remainingPercent, usedPercent: 100 - remainingPercent, resetsAt },
        sevenDay: null,
      },
    },
    codex: { quota: { fiveHour: null, sevenDay: null } },
  };
}

test("quota levels map remaining percentages to four escalating stages", () => {
  assert.equal(quotaLevelForRemaining(51), null);
  assert.equal(quotaLevelForRemaining(50).threshold, 50);
  assert.equal(quotaLevelForRemaining(30).threshold, 30);
  assert.equal(quotaLevelForRemaining(15).severity, "error");
  assert.equal(quotaLevelForRemaining(5).name, "exhausting");
});

test("AIQuotaAlertEngine emits once per crossed stage and reset window", () => {
  const engine = new AIQuotaAlertEngine({ now: () => 100000 });
  const first = engine.evaluate(usage(50));
  assert.equal(first.length, 1);
  assert.match(first[0].message, /Claude.*50%/);
  assert.equal(engine.evaluate(usage(49)).length, 0);

  const next = engine.evaluate(usage(30));
  assert.equal(next.length, 1);
  assert.equal(next[0].quotaLevel, "warning");
  assert.equal(engine.evaluate(usage(30)).length, 0);

  assert.equal(engine.evaluate(usage(30, 300000)).length, 1);
});

test("AIQuotaAlertEngine emits only the most urgent stage on first observation", () => {
  const engine = new AIQuotaAlertEngine({ now: () => 100000 });
  const alerts = engine.evaluate(usage(4));
  assert.equal(alerts.length, 1);
  assert.equal(alerts[0].threshold, 5);
  assert.equal(alerts[0].severity, "error");
});

test("AIQuotaAlertEngine ignores expired automatic quota snapshots", () => {
  const engine = new AIQuotaAlertEngine({ now: () => 300000 });
  assert.equal(engine.evaluate(usage(5, 200000)).length, 0);
});

test("AIQuotaAlertEngine ignores stale quota snapshots", () => {
  const engine = new AIQuotaAlertEngine({ now: () => 100000 });
  const value = usage(5);
  value.claude.quota.fiveHour.stale = true;
  assert.equal(engine.evaluate(value).length, 0);
});

test("AIQuotaAlertEngine persists dedupe state across app restarts", () => {
  let saved = {};
  const store = {
    load: () => saved,
    save: (value) => { saved = JSON.parse(JSON.stringify(value)); },
  };
  const firstRun = new AIQuotaAlertEngine({ now: () => 100000, store });
  assert.equal(firstRun.evaluate(usage(50)).length, 1);

  const restarted = new AIQuotaAlertEngine({ now: () => 100001, store });
  assert.equal(restarted.evaluate(usage(49)).length, 0);
  assert.equal(restarted.evaluate(usage(30)).length, 1);
});

test("AIQuotaAlertEngine evaluates and deduplicates Fable model quota", () => {
  const value = usage(80);
  value.claude.quota.additionalWindows = [{
    id: "weekly-model:fable",
    label: "Fable",
    window: { remainingPercent: 15, usedPercent: 85, resetsAt: 300000 },
  }];
  const engine = new AIQuotaAlertEngine({ now: () => 100000 });

  const alerts = engine.evaluate(value);
  assert.equal(alerts.length, 1);
  assert.equal(alerts[0].quotaWindow, "weekly-model:fable");
  assert.match(alerts[0].message, /Claude Fable quota.*15%/);
  assert.equal(engine.evaluate(value).length, 0);
});
