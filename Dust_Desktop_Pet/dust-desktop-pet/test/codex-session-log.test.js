"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { normalizeCodexRolloutLine, resolveNewestSession } = require("../src/observers/CodexSessionLog");
const { mapCodexEvent, CodexObserver } = require("../src/observers/CodexObserver");

test("normalizeCodexRolloutLine flattens {type,payload} into mapper-friendly event", () => {
  const flat = normalizeCodexRolloutLine({ type: "event_msg", payload: { type: "task_started" }, session_id: "s1" });
  assert.equal(flat.event, "event_msg:task_started");
  assert.equal(flat.sessionId, "s1");
  // 매퍼가 실제로 Executing으로 인식하는지 확인
  assert.equal(mapCodexEvent(flat).state, "Executing");
});

test("normalizeCodexRolloutLine handles session_meta and passes through flat lines", () => {
  assert.equal(normalizeCodexRolloutLine({ type: "session_meta", payload: {} }).event, "session_meta");
  assert.equal(normalizeCodexRolloutLine({ event: "Stop" }).event, "Stop");
  assert.equal(normalizeCodexRolloutLine({}), null);
});

test("CodexObserver.ingest maps real rollout-shaped lines end to end", () => {
  const obs = new CodexObserver({ enableProbe: false, useSessions: false });
  const emitted = [];
  obs.emit = (e) => emitted.push(e);
  obs.ingest({ type: "event_msg", payload: { type: "task_complete" }, session_id: "c9" });
  assert.equal(emitted[0].state, "Success");
  assert.equal(emitted[0].source, "codex");
  assert.equal(obs.getDiagnostics().parsedEventCount, 1);
  assert.equal(obs.getDiagnostics().lastState, "Success");
});

test("CodexObserver diagnostics distinguish session logs from process-only visibility", () => {
  const obs = new CodexObserver({ enableProbe: false, useSessions: false, eventsPath: "/tmp/missing-codex-events.jsonl" });
  obs.onProbe(true, 1);
  const before = obs.getDiagnostics();
  assert.equal(before.parsedEventCount, 0);
  assert.match(before.visibilityReason, /Waiting|process|event/i);
  obs.emit = () => {};
  obs.ingest({ type: "event_msg", payload: { type: "approval_request" }, session_id: "c10" });
  const after = obs.getDiagnostics();
  assert.equal(after.parsedEventCount, 1);
  assert.equal(after.lastState, "Warning");
  assert.equal(after.visibilityReason, "parsed Codex session events are available");
});

test("resolveNewestSession finds most recently modified .jsonl in a tree", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "codex-sessions-"));
  const sub = path.join(dir, "2026", "06");
  fs.mkdirSync(sub, { recursive: true });
  const older = path.join(sub, "older.jsonl");
  const newer = path.join(sub, "newer.jsonl");
  fs.writeFileSync(older, "{}\n");
  fs.writeFileSync(newer, "{}\n");
  const past = Date.now() - 60000;
  fs.utimesSync(older, new Date(past), new Date(past));
  const found = resolveNewestSession(dir);
  assert.equal(found, newer);
  fs.rmSync(dir, { recursive: true, force: true });
});
