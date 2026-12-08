"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { EventEmitter } = require("node:events");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { ClaudeRateLimitClient, normalizeUsageResponse } = require("../src/observers/ClaudeRateLimitClient");
const { AIUsageProvider } = require("../src/core/AIUsageProvider");
const { MenubarQuotaSnapshotWriter } = require("../src/core/MenubarQuotaSnapshotWriter");
const { normalizeClaudeUsage } = require("../src/setup/ClaudeUsageCollector");

const NOW = Date.parse("2026-10-15T16:16:00Z");
const FIVE_RESET = "2026-10-15T19:10:00.078111Z";
const WEEK_RESET = "2026-10-16T09:00:00.078134Z";

function accountResponse(overrides = {}) {
  return { rate_limits: {
    five_hour: { utilization: 100, resets_at: FIVE_RESET },
    seven_day: { utilization: 30, resets_at: WEEK_RESET },
    model_scoped: [{ display_name: "Fable", utilization: 57, resets_at: WEEK_RESET }],
    ...overrides,
  } };
}

function setupClient(t, response = accountResponse()) {
  const child = new EventEmitter();
  child.stdout = new EventEmitter();
  child.stderr = new EventEmitter();
  child.stdin = { write(line) { child.request = JSON.parse(line); }, end() {} };
  child.kill = () => {};
  const clock = { now: NOW };
  const client = new ClaudeRateLimitClient({
    now: () => clock.now, spawn: () => child,
    pollIntervalMs: 600000, requestTimeoutMs: 600000,
  });
  const respond = (value) => child.stdout.emit("data", JSON.stringify({
    type: "control_response", response: {
      subtype: "success", request_id: child.request.request_id, response: value,
    },
  }) + "\n");
  t.after(() => client.stop());
  client.start();
  respond(response);
  return { client, clock, respond };
}

test("Claude account normalization preserves general and model-scoped quotas together", () => {
  const value = normalizeUsageResponse(accountResponse(), NOW);
  assert.equal(value.quota.fiveHour?.remainingPercent, 0);
  assert.equal(value.quota.fiveHour?.windowMinutes, 300);
  assert.equal(value.quota.sevenDay?.usedPercent, 30);
  assert.equal(value.quota.sevenDay?.remainingPercent, 70);
  assert.equal(value.quota.sevenDay?.resetsAt, Date.parse(WEEK_RESET));
  assert.equal(value.quota.sevenDay?.observedAt, NOW);
  assert.equal(value.quota.sevenDay?.windowMinutes, 10080);
  assert.equal(value.quota.additionalWindows[0].window.remainingPercent, 43);
  assert.equal(value.quotaPriority, 100);
  assert.equal(value.quotaOnly, true);
});

test("Claude account normalization accepts general quotas without scoped models", () => {
  const value = normalizeUsageResponse(accountResponse({ model_scoped: [] }), NOW);
  assert.equal(value?.quota.sevenDay?.remainingPercent, 70);
  assert.deepEqual(value?.quota.additionalWindows, []);
});

test("Claude account normalization preserves an unused weekly quota", () => {
  const value = normalizeUsageResponse(accountResponse({
    seven_day: { utilization: 0, resets_at: WEEK_RESET },
  }), NOW);
  assert.equal(value.quota.sevenDay?.usedPercent, 0);
  assert.equal(value.quota.sevenDay?.remainingPercent, 100);
});

test("Claude account normalization isolates missing or malformed general windows", () => {
  for (const five_hour of [null, {}, { utilization: null, resets_at: FIVE_RESET },
    { utilization: "invalid", resets_at: FIVE_RESET }, { utilization: 10, resets_at: "invalid" }]) {
    const value = normalizeUsageResponse(accountResponse({ five_hour, model_scoped: [] }), NOW);
    assert.equal(value?.quota.fiveHour, null);
    assert.equal(value?.quota.sevenDay?.usedPercent, 30);
  }
  assert.equal(normalizeUsageResponse({ rate_limits: null }, NOW), null);
  assert.equal(normalizeUsageResponse(null, NOW), null);
});

test("Claude account client reads general-only quotas", (t) => {
  const { client } = setupClient(t, accountResponse({ model_scoped: [] }));
  const items = client.read().claude;
  assert.equal(items.length, 1);
  assert.equal(items[0]?.quota.sevenDay?.remainingPercent, 70);
  assert.equal(items[0]?.quota.fiveHour?.stale, false);
});

test("Claude account client expires each quota independently", (t) => {
  const { client, clock } = setupClient(t, accountResponse({ model_scoped: [] }));
  clock.now = Date.parse(FIVE_RESET);
  assert.equal(client.read().claude[0]?.quota.fiveHour, null);
  assert.equal(client.read().claude[0]?.quota.sevenDay?.remainingPercent, 70);
  clock.now = Date.parse(WEEK_RESET);
  assert.deepEqual(client.read(), { claude: [] });
});

test("Claude account client marks every quota stale after freshness expires", (t) => {
  const { client, clock } = setupClient(t);
  clock.now += 6 * 60 * 1000 + 1;
  const quota = client.read().claude[0]?.quota;
  assert.equal(quota?.fiveHour?.stale, true);
  assert.equal(quota?.sevenDay?.stale, true);
  assert.equal(quota?.additionalWindows[0].window.stale, true);
});

test("Claude account client keeps disconnected readings stale and recovers on a new response", (t) => {
  const { client, clock, respond } = setupClient(t);
  client.stop();
  let quota = client.read().claude[0]?.quota;
  assert.equal(quota?.fiveHour?.stale, true);
  assert.equal(quota?.sevenDay?.stale, true);
  assert.equal(quota?.additionalWindows[0].window.stale, true);
  clock.now += 1000;
  client.start();
  respond(accountResponse({ seven_day: { utilization: 20, resets_at: WEEK_RESET } }));
  quota = client.read().claude[0]?.quota;
  assert.equal(quota?.sevenDay?.remainingPercent, 80);
  assert.equal(quota?.sevenDay?.stale, false);
  assert.equal(quota?.sevenDay?.observedAt, clock.now);
});

test("Claude account refresh accepts a lower weekly reading without scoped models", (t) => {
  const { client, clock, respond } = setupClient(t);
  clock.now += 1000;
  client.requestUsage();
  respond(accountResponse({
    seven_day: { utilization: 10, resets_at: WEEK_RESET }, model_scoped: [],
  }));
  assert.equal(client.read().claude[0]?.quota.sevenDay?.remainingPercent, 90);
  assert.deepEqual(client.read().claude[0]?.quota.additionalWindows, []);
});

test("account quota reaches the widget despite repeatedly republished conflicting statuslines", (t) => {
  const { client, clock } = setupClient(t);
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "dust-account-quota-"));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const filePath = path.join(root, "menubar-quota.json");
  const writer = new MenubarQuotaSnapshotWriter({ filePath, now: () => clock.now });
  const provider = new AIUsageProvider({ now: () => clock.now, sources: [client, {
    read: () => ({ claude: [17, 98].map((used) => normalizeClaudeUsage({
      session_id: `cached-${used}`, rate_limits: {
        seven_day: { used_percentage: used, resets_at: Date.parse(WEEK_RESET) / 1000 },
      },
    }, clock.now)) }),
  }] });
  for (const delay of [1000, 30000, 360001]) {
    clock.now = NOW + delay;
    writer.write(provider.summary());
    const written = JSON.parse(fs.readFileSync(filePath, "utf8"));
    assert.equal(written.claude.sevenDay?.remainingPercent, 70);
    assert.equal(written.claude.sevenDay?.source, "claude-get-usage");
    assert.equal(written.claude.sevenDay?.observedAt, NOW);
    assert.equal(written.claude.sevenDay?.stale, delay > 360000);
    assert.equal(written.claude.additionalWindows[0].window.remainingPercent, 43);
  }
});
