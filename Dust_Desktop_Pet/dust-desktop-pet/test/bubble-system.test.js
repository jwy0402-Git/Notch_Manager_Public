"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { DustBubbleSystem, classifyScenario } = require("../src/ui/DustBubbleSystem");

function snap(overrides) {
  return {
    source: "system",
    state: "Idle",
    severity: "info",
    message: "",
    updatedAt: Date.now(),
    lastEvent: null,
    ...overrides,
  };
}

test("classifyScenario maps the six supported bubble scenarios", () => {
  assert.equal(classifyScenario("workspace", "Restoring"), "restore-started");
  assert.equal(classifyScenario("workspace", "Success"), "restore-completed");
  assert.equal(classifyScenario("workspace", "Error"), "restore-failed");
  assert.equal(classifyScenario("display", "Error"), "display-failed");
  assert.equal(classifyScenario("claude", "Warning"), "claude-waiting");
  assert.equal(classifyScenario("codex", "Warning"), "codex-waiting");
});

test("classifyScenario detects restore from notch-source message keyword", () => {
  assert.equal(classifyScenario("notch", "Restoring", "Restoring workspace"), "restore-started");
  assert.equal(classifyScenario("notch", "Success", "Workspace restored"), "restore-completed");
  // 복원과 무관한 notch Success는 generic
  assert.equal(classifyScenario("notch", "Success", "Automation command completed"), "generic");
});

test("DustBubbleSystem creates a bubble for restore started (Restoring)", () => {
  const bubbles = new DustBubbleSystem();
  const items = bubbles.update(snap({ source: "workspace", state: "Restoring", severity: "info" }));
  assert.equal(items.length, 1);
  assert.equal(items[0].scenario, "restore-started");
  assert.ok(items[0].message.length > 0);
});

test("DustBubbleSystem ignores non-bubble states", () => {
  const bubbles = new DustBubbleSystem();
  assert.equal(bubbles.update(snap({ state: "Idle" })).length, 0);
  assert.equal(bubbles.update(snap({ state: "Executing" })).length, 0);
});

test("DustBubbleSystem falls back to scenario message when snapshot has none", () => {
  const bubbles = new DustBubbleSystem();
  const items = bubbles.update(snap({ source: "claude", state: "Warning", message: "" }));
  assert.equal(items[0].scenario, "claude-waiting");
  assert.equal(items[0].message, "Claude가 입력을 기다리고 있습니다");
});

test("DustBubbleSystem caps items at maxItems and dedupes by id", () => {
  const bubbles = new DustBubbleSystem({ maxItems: 2 });
  bubbles.update(snap({ source: "workspace", state: "Error", updatedAt: 1 }));
  bubbles.update(snap({ source: "display", state: "Error", updatedAt: 2 }));
  const items = bubbles.update(snap({ source: "claude", state: "Warning", updatedAt: 3 }));
  assert.equal(items.length, 2);
  // 같은 스냅샷 재적용은 중복 생성하지 않는다
  const again = bubbles.update(snap({ source: "claude", state: "Warning", updatedAt: 3 }));
  assert.equal(again.length, 2);
});

test("DustBubbleSystem assigns severity TTLs", () => {
  const bubbles = new DustBubbleSystem({ now: () => 1000 });
  const info = bubbles.update(snap({ state: "Success", severity: "info", updatedAt: 1000 }))[0];
  const warning = bubbles.update(snap({ state: "Warning", severity: "warning", updatedAt: 2000 }))[0];
  const error = bubbles.update(snap({ state: "Error", severity: "error", updatedAt: 3000 }))[0];

  assert.equal(info.expiresAt - info.createdAt, 5000);
  assert.equal(warning.expiresAt - warning.createdAt, 10000);
  assert.equal(error.expiresAt - error.createdAt, 15000);
});

test("DustBubbleSystem prunes expired bubbles and allows click dismissal", () => {
  let now = 1000;
  const bubbles = new DustBubbleSystem({ now: () => now });
  const item = bubbles.update(snap({ source: "display", state: "Error", updatedAt: 1000 }))[0];
  assert.equal(bubbles.dismiss(item.id).length, 0);

  bubbles.update(snap({ source: "display", state: "Warning", message: "warn", updatedAt: 2000 }));
  now = 13000;
  assert.equal(bubbles.getItems().length, 0);
});

test("DustBubbleSystem suppresses duplicate spam and caps history", () => {
  const bubbles = new DustBubbleSystem({ historyMaxItems: 2 });
  bubbles.update(snap({ source: "display", state: "Error", message: "same", updatedAt: 1 }));
  bubbles.update(snap({ source: "display", state: "Error", message: "same", updatedAt: 2 }));
  assert.equal(bubbles.getItems().length, 1);

  bubbles.update(snap({ source: "claude", state: "Warning", message: "second", updatedAt: 3 }));
  bubbles.update(snap({ source: "codex", state: "Warning", message: "third", updatedAt: 4 }));
  assert.equal(bubbles.getStats().historySize, 2);
});

test("DustBubbleSystem preserves quota metadata for renderer emphasis", () => {
  const bubbles = new DustBubbleSystem();
  const items = bubbles.update(snap({
    source: "claude",
    state: "Warning",
    scenario: "quota-low",
    quotaLevel: "critical",
    message: "Claude quota 15% 남음",
  }));
  assert.equal(items[0].scenario, "quota-low");
  assert.equal(items[0].quotaLevel, "critical");
});
