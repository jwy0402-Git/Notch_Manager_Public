"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { DustCore } = require("../src/core/DustCore");
const { DustStateMachine } = require("../src/core/DustStateMachine");
const { DustBubbleSystem } = require("../src/ui/DustBubbleSystem");
const { DustRuntimeStats, identifyMemoryComponent } = require("../src/core/DustRuntimeStats");

test("long runtime keeps event cache and timeline bounded", () => {
  const before = process.memoryUsage().heapUsed;
  const machine = new DustStateMachine({
    now: () => Date.now(),
    maxActiveEvents: 500,
    timelineOptions: { maxTasks: 1000 },
  });

  for (let i = 0; i < 2500; i += 1) {
    machine.apply({
      source: "codex",
      state: "Executing",
      taskId: `long-task-${i}`,
      message: `long runtime event ${i}`,
      ttlMs: null,
      timestamp: 1000 + i,
    });
  }

  const snapshot = machine.getSnapshot();
  const heapDeltaMB = (process.memoryUsage().heapUsed - before) / 1024 / 1024;
  assert.equal(snapshot.events.length, 500);
  assert.equal(snapshot.tasks.length, 1000);
  assert.ok(heapDeltaMB < 20, `heap delta too high: ${heapDeltaMB.toFixed(2)} MB`);
  machine.dispose();
});

test("observer stress does not duplicate start timers", () => {
  const core = new DustCore();
  let starts = 0;
  let stops = 0;
  core.registerObserver({
    start() { starts += 1; },
    stop() { stops += 1; },
  });

  core.start();
  core.start();
  core.stop();
  assert.equal(starts, 1);
  assert.equal(stops, 1);
});

test("bubble spam is deduped and history remains capped", () => {
  const bubbles = new DustBubbleSystem({ historyMaxItems: 50 });
  for (let i = 0; i < 1000; i += 1) {
    bubbles.update({
      source: "system",
      state: "Warning",
      severity: "warning",
      message: "same warning",
      updatedAt: 1000 + i,
      lastEvent: { taskId: "spam-task", actions: [] },
    });
  }

  assert.equal(bubbles.getItems().length, 1);
  assert.equal(bubbles.getStats().historySize, 1);
});

test("runtime stats reports memory threshold warnings", () => {
  const stats = new DustRuntimeStats({ memoryWarningMB: 1 });
  const sample = stats.sample({
    activeTaskCount: 2,
    runtime: { activeEventCacheSize: 3, timelineSize: 4 },
  }, { getObserverCount: () => 5 }, { getStats: () => ({ visibleCount: 6, historySize: 7 }) });

  assert.equal(sample.observerCount, 5);
  assert.equal(sample.activeTaskCount, 2);
  assert.equal(sample.bubbleCount, 6);
  assert.equal(sample.timelineSize, 4);
  assert.equal(sample.eventCacheSize, 3);
  assert.equal(sample.memoryThresholdExceeded, true);
});

test("runtime stats identifies likely bounded memory component", () => {
  assert.equal(identifyMemoryComponent({ runtime: { timelineSize: 950 } }, { historySize: 0 }), "task-timeline");
  assert.equal(identifyMemoryComponent({ runtime: { activeEventCacheSize: 480 } }, { historySize: 0 }), "event-cache");
  assert.equal(identifyMemoryComponent({ runtime: {} }, { historySize: 49 }), "bubble-history");
  assert.equal(identifyMemoryComponent({ runtime: {} }, { historySize: 1 }), "electron-runtime");
});
