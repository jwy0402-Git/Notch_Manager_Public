"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { mapClaudeEvent } = require("../src/observers/ClaudeObserver");
const { mapCodexEvent } = require("../src/observers/CodexObserver");
const { mapWorkspaceEvent } = require("../src/observers/WorkspaceObserver");
const { mapDisplayEvent } = require("../src/observers/DisplayObserver");

test("Claude observer maps hook events to Dust states", () => {
  assert.equal(mapClaudeEvent({ event: "UserPromptSubmit" }).state, "Listening");
  assert.equal(mapClaudeEvent({ event: "PreToolUse" }).state, "Executing");
  assert.equal(mapClaudeEvent({ event: "StopFailure" }).state, "Error");
});

test("Codex observer maps JSONL events to Dust states", () => {
  assert.equal(mapCodexEvent({ event: "event_msg:task_started" }).state, "Executing");
  assert.equal(mapCodexEvent({ event: "event_msg:guardian_assessment" }).state, "Planning");
  assert.equal(mapCodexEvent({ event: "event_msg:task_complete" }).state, "Success");
});

test("Workspace and display observers map future integration events", () => {
  assert.equal(mapWorkspaceEvent({ phase: "restore-start" }).state, "Restoring");
  assert.equal(mapWorkspaceEvent({ phase: "restore-error" }).state, "Error");
  assert.equal(mapDisplayEvent({ event: "prepare-start" }).state, "Planning");
  assert.equal(mapDisplayEvent({ event: "prepare-success" }).state, "Success");
});
