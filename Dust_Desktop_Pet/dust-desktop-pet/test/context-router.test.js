"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { DustStateMachine } = require("../src/core/DustStateMachine");
const { DustContextRouter } = require("../src/core/DustContextRouter");
const { DustActionRouter } = require("../src/core/DustActionRouter");

test("Claude failure action resolves to exact originating task focus", () => {
  const machine = new DustStateMachine({ now: () => 1000 });
  machine.apply({
    source: "claude",
    state: "Planning",
    phase: "Plan",
    taskId: "claude-task-1",
    sessionId: "claude-session-1",
    focus: { bundleId: "com.mitchellh.ghostty", windowTitle: "Claude task #1" },
  });
  machine.apply({
    source: "claude",
    state: "Error",
    phase: "Failed",
    taskId: "claude-task-1",
    sessionId: "claude-session-1",
    message: "Claude test failed",
    focus: { bundleId: "com.mitchellh.ghostty", windowTitle: "Claude task #1" },
    blocking: true,
  });

  const command = route(machine, {
    type: "focusWindow",
    label: "Open Result",
    target: "claude",
  }, {
    source: "claude",
    taskId: "claude-task-1",
  });

  assert.equal(command.action.taskId, "claude-task-1");
  assert.equal(command.action.sessionId, "claude-session-1");
  assert.equal(command.action.bundleId, "com.mitchellh.ghostty");
  assert.equal(command.action.windowTitle, "Claude task #1");
  assert.equal(command.context.failurePoint.phase, "Failed");
  machine.dispose();
});

test("Codex approval action resolves to exact Codex session", () => {
  const machine = new DustStateMachine({ now: () => 2000 });
  machine.apply({
    source: "codex",
    state: "Warning",
    phase: "Running",
    taskId: "codex-task-9",
    sessionId: "codex-session-9",
    message: "Codex approval required",
    focus: { bundleId: "com.apple.Terminal", windowTitle: "codex-session-9" },
    blocking: true,
  });

  const command = route(machine, {
    type: "focusWindow",
    label: "Approval Required",
    target: "codex",
  }, {
    source: "codex",
    sessionId: "codex-session-9",
  });

  assert.equal(command.action.taskId, "codex-task-9");
  assert.equal(command.action.sessionId, "codex-session-9");
  assert.equal(command.action.bundleId, "com.apple.Terminal");
  assert.equal(command.context.taskId, "codex-task-9");
  machine.dispose();
});

test("Workspace failure action resolves failed workspace item", () => {
  const machine = new DustStateMachine({ now: () => 3000 });
  machine.apply({
    source: "workspace",
    state: "Error",
    phase: "Failed",
    taskId: "restore-latest",
    workspaceId: "investing",
    message: "Restore failed",
    workspaceContext: {
      name: "Investment Agent",
      items: ["Safari", "Claude", "Investment Agent"],
      failedItems: [{ id: "safari", name: "Safari", bundleId: "com.apple.Safari" }],
    },
    blocking: true,
  });

  const command = route(machine, {
    type: "retryOperation",
    label: "Retry Failed Item",
    operation: "workspaceRestore",
  }, {
    source: "workspace",
    taskId: "restore-latest",
  });

  assert.equal(command.action.workspaceId, "investing");
  assert.equal(command.action.itemId, "safari");
  assert.equal(command.action.bundleId, "com.apple.Safari");
  assert.equal(command.context.workspaceContext.failedItems[0].name, "Safari");
  machine.dispose();
});

test("Display failure action preserves related panel focus", () => {
  const machine = new DustStateMachine({ now: () => 4000 });
  machine.apply({
    source: "display",
    state: "Error",
    phase: "Failed",
    taskId: "display-sidecar",
    message: "Sidecar connection failed",
    blocking: true,
  });

  const command = route(machine, {
    type: "openPanel",
    label: "Open Display Panel",
    target: "display",
    panel: "settings",
  }, {
    source: "display",
    taskId: "display-sidecar",
  });

  assert.equal(command.action.panel, "settings");
  assert.equal(command.context.source, "display");
  assert.equal(command.context.taskId, "display-sidecar");
  machine.dispose();
});

function route(machine, action, context) {
  const sent = [];
  const contextRouter = new DustContextRouter({ getSnapshot: () => machine.getSnapshot() });
  const actionRouter = new DustActionRouter({
    contextRouter,
    bridge: { send: (message) => sent.push(message) },
    now: () => 9999,
  });
  const command = actionRouter.route(action, context);
  assert.equal(sent.length, 1);
  return command;
}
