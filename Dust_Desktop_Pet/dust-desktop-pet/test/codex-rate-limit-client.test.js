"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { EventEmitter } = require("node:events");
const { CodexRateLimitClient, normalizeRateLimitResponse } = require("../src/observers/CodexRateLimitClient");

function fakeChild() {
  const child = new EventEmitter();
  child.stdout = new EventEmitter();
  child.stderr = new EventEmitter();
  child.stdin = { writes: [], write(value) { this.writes.push(value); } };
  child.kill = () => { child.killed = true; };
  return child;
}

function emitLine(child, value) {
  child.stdout.emit("data", Buffer.from(`${JSON.stringify(value)}\n`));
}

test("normalizeRateLimitResponse exposes both Codex quota windows", () => {
  const value = normalizeRateLimitResponse({
    rateLimits: { primary: { usedPercent: 10 } },
    rateLimitsByLimitId: {
      codex: {
        primary: { usedPercent: 75, resetsAt: 200, windowDurationMins: 300 },
        secondary: { usedPercent: 40, resetsAt: 300, windowDurationMins: 10080 },
      },
    },
  }, 1000);
  assert.equal(value.quota.fiveHour.remainingPercent, 25);
  assert.equal(value.quota.fiveHour.windowMinutes, 300);
  assert.equal(value.quota.sevenDay.remainingPercent, 60);
  assert.equal(value.quota.sevenDay.windowMinutes, 10080);
  assert.equal(value.quotaPriority, 100);
  assert.equal(value.quotaOnly, true);
});

test("normalizeRateLimitResponse classifies a weekly-only primary by duration", () => {
  const value = normalizeRateLimitResponse({
    rateLimits: {
      primary: { usedPercent: 43, resetsAt: 200, windowDurationMins: 10080 },
      secondary: null,
    },
  }, 1000);

  assert.equal(value.quota.fiveHour, null);
  assert.equal(value.quota.sevenDay.remainingPercent, 57);
  assert.equal(value.quota.sevenDay.windowMinutes, 10080);
});

test("normalizeRateLimitResponse classifies both windows independently of slot order", () => {
  const value = normalizeRateLimitResponse({
    rateLimits: {
      primary: { usedPercent: 20, resetsAt: 300, windowDurationMins: 10080 },
      secondary: { usedPercent: 30, resetsAt: 200, windowDurationMins: 300 },
    },
  }, 1000);

  assert.equal(value.quota.sevenDay.remainingPercent, 80);
  assert.equal(value.quota.sevenDay.windowMinutes, 10080);
  assert.equal(value.quota.fiveHour.remainingPercent, 70);
  assert.equal(value.quota.fiveHour.windowMinutes, 300);
});

test("CodexRateLimitClient rejects quota regression within the same reset window", () => {
  const client = new CodexRateLimitClient({ now: () => 1000 });
  client.latest = normalizeRateLimitResponse({ rateLimits: {
    primary: { usedPercent: 48, resetsAt: 500, windowDurationMins: 300 },
    secondary: { usedPercent: 31, resetsAt: 900, windowDurationMins: 10080 },
  } }, 900);

  client.acceptRateLimits({ rateLimits: {
    primary: { usedPercent: 2, resetsAt: 500, windowDurationMins: 300 },
    secondary: { usedPercent: 0, resetsAt: 900, windowDurationMins: 10080 },
  } });

  assert.equal(client.latest.quota.fiveHour.usedPercent, 48);
  assert.equal(client.latest.quota.fiveHour.remainingPercent, 52);
  assert.equal(client.latest.quota.sevenDay.usedPercent, 31);
  assert.equal(client.latest.quota.sevenDay.remainingPercent, 69);
});

test("CodexRateLimitClient accepts lower weekly usage after a real reset", () => {
  const client = new CodexRateLimitClient({ now: () => 1000 });
  client.latest = normalizeRateLimitResponse({ rateLimits: {
    primary: { usedPercent: 98, resetsAt: 500, windowDurationMins: 10080 },
  } }, 900);

  client.acceptRateLimits({ rateLimits: {
    primary: { usedPercent: 3, resetsAt: 800, windowDurationMins: 10080 },
  } });

  assert.equal(client.latest.quota.fiveHour, null);
  assert.equal(client.latest.quota.sevenDay.remainingPercent, 97);
});

test("CodexRateLimitClient retains stale account quota until its reset", () => {
  let now = 1000;
  const child = fakeChild();
  const client = new CodexRateLimitClient({
    now: () => now,
    spawn: () => child,
    pollIntervalMs: 600000,
    requestTimeoutMs: 600000,
  });
  client.start();
  const initialize = JSON.parse(child.stdin.writes[0]);
  assert.equal(initialize.method, "initialize");

  emitLine(child, { id: initialize.id, result: { userAgent: "codex" } });
  const writes = child.stdin.writes.map((line) => JSON.parse(line));
  assert.ok(writes.some((line) => line.method === "initialized"));
  const read = writes.find((line) => line.method === "account/rateLimits/read");
  emitLine(child, { id: read.id, result: {
    rateLimits: {
      primary: { usedPercent: 80, resetsAt: 500, windowDurationMins: 300 },
      secondary: { usedPercent: 40, resetsAt: 700, windowDurationMins: 10080 },
    },
  } });

  assert.equal(client.read().codex[0].quota.fiveHour.remainingPercent, 20);
  assert.equal(client.read().codex[0].quota.sevenDay.remainingPercent, 60);
  now += 31000;
  assert.equal(client.read().codex[0].quota.fiveHour.stale, true);
  assert.equal(client.read().codex[0].quota.sevenDay.stale, true);
  now += 30001;
  assert.equal(client.read().codex[0].quota.sevenDay.remainingPercent, 60);
  now = 500000;
  // 5시간 창은 resetsAt(500초)을 지나 사라지고 주간 창만 남는다.
  assert.equal(client.read().codex[0].quota.fiveHour, null);
  assert.equal(client.read().codex[0].quota.sevenDay.remainingPercent, 60);
  now = 700000;
  assert.equal(client.read().codex.length, 0);
  client.stop();
  assert.equal(child.killed, true);
});

test("CodexRateLimitClient refetches a full snapshot after sparse update", () => {
  const child = fakeChild();
  const client = new CodexRateLimitClient({
    spawn: () => child,
    pollIntervalMs: 600000,
    requestTimeoutMs: 600000,
  });
  client.start();
  const initialize = JSON.parse(child.stdin.writes[0]);
  emitLine(child, { id: initialize.id, result: {} });
  const initialRead = child.stdin.writes.map((line) => JSON.parse(line))
    .find((line) => line.method === "account/rateLimits/read");
  emitLine(child, { id: initialRead.id, result: {
    rateLimits: { primary: { usedPercent: 10 } },
  } });
  const before = child.stdin.writes.length;
  emitLine(child, { method: "account/rateLimits/updated", params: { rateLimits: {} } });
  assert.equal(child.stdin.writes.length, before + 1);
  assert.equal(JSON.parse(child.stdin.writes.at(-1)).method, "account/rateLimits/read");
  client.stop();
});

// codex-cli 0.149.1이 실제로 돌려준 응답. 주간 창에 5시간 창이 다시 추가된 형태로,
// 슬롯/필드 구성이 바뀌면 이 테스트가 먼저 깨지도록 원문 그대로 고정한다.
test("normalizeRateLimitResponse reads the live codex-cli 0.149.1 payload", () => {
  const value = normalizeRateLimitResponse({
    rateLimits: {
      limitId: "codex",
      limitName: null,
      primary: { usedPercent: 100, windowDurationMins: 300, resetsAt: 1787738477 },
      secondary: { usedPercent: 29, windowDurationMins: 10080, resetsAt: 1788307276 },
      credits: { hasCredits: false, unlimited: false, balance: "0" },
      individualLimit: null,
      spendControlReached: false,
      planType: "plus",
      rateLimitReachedType: "rate_limit_reached",
    },
    rateLimitsByLimitId: {
      codex: {
        primary: { usedPercent: 100, windowDurationMins: 300, resetsAt: 1787738477 },
        secondary: { usedPercent: 29, windowDurationMins: 10080, resetsAt: 1788307276 },
      },
    },
    rateLimitResetCredits: { availableCount: 1, credits: [] },
  }, 1787734851260);

  assert.equal(value.quota.fiveHour.windowMinutes, 300);
  assert.equal(value.quota.fiveHour.usedPercent, 100);
  assert.equal(value.quota.fiveHour.remainingPercent, 0);
  assert.equal(value.quota.fiveHour.resetsAt, 1787738477000);
  assert.equal(value.quota.sevenDay.windowMinutes, 10080);
  assert.equal(value.quota.sevenDay.usedPercent, 29);
  assert.equal(value.quota.sevenDay.resetsAt, 1788307276000);
});

test("normalizeRateLimitResponse falls back to slot order when durations are absent", () => {
  const value = normalizeRateLimitResponse({
    rateLimits: {
      primary: { usedPercent: 12, resetsAt: 400 },
      secondary: { usedPercent: 34, resetsAt: 900 },
    },
  }, 1000);

  assert.equal(value.quota.fiveHour.usedPercent, 12);
  assert.equal(value.quota.sevenDay.usedPercent, 34);
});
