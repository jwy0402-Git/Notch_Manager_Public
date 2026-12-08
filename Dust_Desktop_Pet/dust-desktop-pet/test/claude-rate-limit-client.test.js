"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { EventEmitter } = require("node:events");
const {
  ClaudeRateLimitClient,
  normalizeUsageResponse,
} = require("../src/observers/ClaudeRateLimitClient");

function usageResponse(overrides = {}) {
  return {
    subscription_type: "max",
    rate_limits_available: true,
    rate_limits: {
      model_scoped: [{
        display_name: "Fable",
        utilization: 47,
        resets_at: "2026-08-07T09:00:00.000Z",
      }],
      ...overrides,
    },
  };
}

function fakeChild() {
  const child = new EventEmitter();
  child.stdout = new EventEmitter();
  child.stderr = new EventEmitter();
  child.stdin = { writes: [], write(value) { this.writes.push(value); } };
  child.kill = () => { child.killed = true; };
  return child;
}

test("normalizeUsageResponse exposes Fable as a model-scoped weekly quota", () => {
  const value = normalizeUsageResponse(usageResponse(), 1000);
  const item = value.quota.additionalWindows[0];

  assert.equal(item.id, "weekly-model:fable");
  assert.equal(item.label, "Fable");
  assert.equal(item.window.usedPercent, 47);
  assert.equal(item.window.remainingPercent, 53);
  assert.equal(item.window.resetsAt, Date.parse("2026-08-07T09:00:00.000Z"));
  assert.equal(item.window.windowMinutes, 10080);
  assert.equal(value.quotaOnly, true);
});

test("normalizeUsageResponse falls back to weekly_scoped limits", () => {
  const value = normalizeUsageResponse(usageResponse({
    model_scoped: undefined,
    limits: [{
      kind: "weekly_scoped", percent: 12, resets_at: "2026-08-08T09:00:00Z",
      scope: { model: { display_name: "Mythos" } },
    }],
  }), 2000);

  assert.equal(value.quota.additionalWindows[0].id, "weekly-model:mythos");
  assert.equal(value.quota.additionalWindows[0].window.remainingPercent, 88);
});

test("normalizeUsageResponse ignores credits and malformed model limits", () => {
  const value = normalizeUsageResponse(usageResponse({
    model_scoped: [
      { display_name: "", utilization: 10, resets_at: "2026-08-08T09:00:00Z" },
      { display_name: "Fable", utilization: null, resets_at: "2026-08-08T09:00:00Z" },
    ],
    cinder_cove: { utilization: 50, resets_at: "2026-08-08T09:00:00Z" },
  }), 2000);

  assert.equal(value, null);
});

test("ClaudeRateLimitClient sends get_usage without loading user settings", () => {
  const child = fakeChild();
  let spawnArgs;
  // 고정 시각을 주입한다. 실제 시각을 쓰면 픽스처의 resets_at이 지나는 순간
  // read()가 창을 리셋된 것으로 버려 테스트가 날짜에 따라 깨진다.
  // 픽스처의 리셋(08-07)에서 3일 앞선 시점 — 7일(10080분) 창 안쪽이라
  // windowMinutes와 resetsAt이 서로 모순되지 않는다.
  const client = new ClaudeRateLimitClient({
    now: () => Date.parse("2026-08-04T09:00:00.000Z"),
    spawn: (_binary, args, options) => { spawnArgs = { args, options }; return child; },
    pollIntervalMs: 600000,
    requestTimeoutMs: 600000,
  });

  client.start();
  const request = JSON.parse(child.stdin.writes[0]);
  assert.equal(request.type, "control_request");
  assert.equal(request.request.subtype, "get_usage");
  assert.deepEqual(spawnArgs.args.slice(-2), ["--setting-sources", ""]);
  assert.equal(spawnArgs.args.includes("--no-session-persistence"), true);

  child.stdout.emit("data", `${JSON.stringify({
    type: "control_response",
    response: { subtype: "success", request_id: request.request_id,
      response: usageResponse() },
  })}\n`);
  assert.equal(client.read().claude[0].quota.additionalWindows[0].label, "Fable");
  client.stop();
  assert.equal(child.killed, true);
});
