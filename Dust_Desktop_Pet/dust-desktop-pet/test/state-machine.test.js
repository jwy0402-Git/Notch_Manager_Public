"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { DustStateMachine } = require("../src/core/DustStateMachine");

test("DustStateMachine prioritizes errors over lower states", () => {
  let now = 1000;
  const machine = new DustStateMachine({ now: () => now });
  machine.apply({ source: "codex", state: "Executing", message: "running" });
  machine.apply({ source: "display", state: "Error", message: "display failed", ttlMs: 6000 });

  const snapshot = machine.getSnapshot();
  assert.equal(snapshot.state, "Error");
  assert.equal(snapshot.source, "display");
  assert.equal(snapshot.message, "display failed");
  assert.equal(snapshot.activeTaskCount, 2);
  assert.equal(snapshot.blockingState.state, "Error");
  machine.dispose();
});

test("DustStateMachine expires transient states back to persistent state", () => {
  let now = 1000;
  const machine = new DustStateMachine({ now: () => now });
  machine.apply({ source: "workspace", state: "Monitoring", message: "watching" });
  machine.apply({ source: "claude", state: "Success", message: "done", ttlMs: 100 });

  assert.equal(machine.getSnapshot().state, "Success");
  now = 1200;
  machine.recompute();

  assert.equal(machine.getSnapshot().state, "Monitoring");
  assert.equal(machine.getSnapshot().message, "watching");
  machine.dispose();
});

test("DustStateMachine clears source events", () => {
  const machine = new DustStateMachine({ now: () => 1000 });
  machine.apply({ source: "claude", state: "Executing" });
  machine.apply({ source: "codex", state: "Planning" });

  assert.equal(machine.clear("claude"), 1);
  assert.equal(machine.getSnapshot().state, "Planning");
  machine.dispose();
});

test("DustStateMachine exposes completion state and default actions", () => {
  const machine = new DustStateMachine({ now: () => 1000 });
  machine.apply({ source: "codex", state: "Success", message: "done", ttlMs: 2500 });

  const snapshot = machine.getSnapshot();
  assert.equal(snapshot.completionState.state, "Success");
  assert.deepEqual(snapshot.lastEvent.actions, []);
  machine.dispose();
});

test("DustStateMachine records task phase timeline and failure point", () => {
  let now = 1000;
  const machine = new DustStateMachine({ now: () => now });
  machine.apply({ source: "claude", state: "Planning", phase: "Plan", taskId: "task-1", sessionId: "s1" });
  now = 1500;
  machine.apply({ source: "claude", state: "Executing", phase: "Edit", taskId: "task-1", sessionId: "s1" });
  now = 2200;
  machine.apply({ source: "claude", state: "Error", phase: "Test", taskId: "task-1", sessionId: "s1", message: "tests failed" });

  const task = machine.getSnapshot().tasks[0];
  assert.equal(task.taskId, "task-1");
  assert.deepEqual(task.transitions.map((transition) => transition.phase), ["Plan", "Edit", "Test"]);
  assert.equal(task.failurePoint.phase, "Test");
  assert.equal(task.durationMs, 1200);
  machine.dispose();
});

test("DustStateMachine caps event cache and task timeline", () => {
  const machine = new DustStateMachine({
    now: () => 1000,
    maxActiveEvents: 3,
    timelineOptions: { maxTasks: 2 },
  });

  for (let i = 0; i < 5; i += 1) {
    machine.apply({
      source: "codex",
      state: "Executing",
      taskId: `task-${i}`,
      message: `task ${i}`,
      ttlMs: null,
      timestamp: 1000 + i,
    });
  }

  const snapshot = machine.getSnapshot();
  assert.equal(snapshot.events.length, 3);
  assert.equal(snapshot.tasks.length, 2);
  assert.equal(snapshot.runtime.activeEventCacheSize, 3);
  assert.equal(snapshot.runtime.timelineSize, 2);
  machine.dispose();
});
