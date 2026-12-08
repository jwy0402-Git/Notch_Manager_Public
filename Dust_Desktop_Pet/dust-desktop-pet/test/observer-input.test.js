"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { JsonlTailSource } = require("../src/observers/JsonlTailSource");
const { filterCliLines, ProcessProbe } = require("../src/observers/ProcessProbe");
const { ClaudeObserver } = require("../src/observers/ClaudeObserver");
const { CodexObserver } = require("../src/observers/CodexObserver");

test("JsonlTailSource.emitLine parses JSON and ignores junk", () => {
  const seen = [];
  const tail = new JsonlTailSource(null, { onObject: (o) => seen.push(o) });
  assert.equal(tail.emitLine('{"event":"PreToolUse"}').event, "PreToolUse");
  assert.equal(tail.emitLine("not json"), null);
  assert.equal(tail.emitLine("   "), null);
  assert.equal(seen.length, 1);
});

test("filterCliLines excludes desktop apps and pgrep itself", () => {
  const stdout = [
    "123 node /usr/local/bin/claude",
    "456 /Applications/Claude.app/Contents/MacOS/Claude",
    "789 pgrep -fl claude",
  ].join("\n");
  const lines = filterCliLines(stdout);
  assert.equal(lines.length, 1);
  assert.match(lines[0], /bin\/claude/);
});

test("ProcessProbe relays running state via injected runner", () => {
  const results = [];
  const probe = new ProcessProbe({
    pattern: "claude",
    runner: (_p, cb) => cb(true, 2),
    onResult: (running, count) => results.push([running, count]),
  });
  probe.check();
  assert.deepEqual(results[0], [true, 2]);
});

test("ClaudeObserver.ingest maps real hook events to Dust state", () => {
  const obs = new ClaudeObserver({ enableProbe: false });
  const emitted = [];
  obs.emit = (e) => emitted.push(e);
  obs.ingest({ event: "PreToolUse", sessionId: "s1" });
  assert.equal(emitted.length, 1);
  assert.equal(emitted[0].state, "Executing");
  assert.equal(emitted[0].source, "claude");
});

test("ClaudeObserver diagnostics track hook stream and parsed events", () => {
  let now = 100000;
  const obs = new ClaudeObserver({ enableProbe: false, now: () => now });
  const emitted = [];
  obs.emit = (e) => emitted.push(e);

  obs.ingest({ event: "UserPromptSubmit", sessionId: "s1" });
  now += 50;
  obs.ingest({ event: "PreToolUse", sessionId: "s1", tool: "Edit" });
  obs.ingest({ event: "UnknownEvent", sessionId: "s1" });

  const diag = obs.getDiagnostics();
  assert.equal(diag.source, "claude");
  assert.equal(diag.rawObjectCount, 3);
  assert.equal(diag.parsedEventCount, 2);
  assert.equal(diag.sessionCount, 1);
  assert.equal(diag.lastEventName, "PreToolUse");
  assert.equal(diag.lastState, "Executing");
  assert.equal(diag.visibilityLevel, "connected");
  assert.match(diag.visibilityReason, /parsed hook events/);
});

test("ClaudeObserver diagnostics explain process-only fallback", () => {
  let now = 100000;
  const obs = new ClaudeObserver({ enableProbe: false, now: () => now });
  obs.emit = () => {};
  obs.onProbe(true, 2);

  const diag = obs.getDiagnostics();
  assert.equal(diag.processRunning, true);
  assert.equal(diag.processCount, 2);
  assert.equal(diag.visibilityLevel, "limited");
  assert.match(diag.visibilityReason, /process probe/);
});

test("ClaudeObserver.onProbe never fakes idle: silent when not running", () => {
  let now = 100000;
  const obs = new ClaudeObserver({ enableProbe: false, now: () => now });
  const emitted = [];
  obs.emit = (e) => emitted.push(e);

  obs.onProbe(false, 0); // 미실행 → 무신호
  assert.equal(emitted.length, 0);

  obs.onProbe(true, 1); // 실행 중 + 최근 실신호 없음 → limited visibility
  assert.equal(emitted.length, 1);
  assert.equal(emitted[0].state, "Monitoring");
  assert.match(emitted[0].message, /limited visibility/);
  assert.equal(emitted[0].taskId, "claude:probe");
});

test("ClaudeObserver.onProbe stays silent right after a real event (real signal wins)", () => {
  let now = 100000;
  const obs = new ClaudeObserver({ enableProbe: false, now: () => now });
  const emitted = [];
  obs.emit = (e) => emitted.push(e);
  obs.ingest({ event: "PreToolUse", sessionId: "s1" }); // sets lastRealEventAt
  emitted.length = 0;
  obs.onProbe(true, 1); // within quiet window → silent
  assert.equal(emitted.length, 0);
});

test("CodexObserver.ingest maps real JSONL events", () => {
  const obs = new CodexObserver({ enableProbe: false });
  const emitted = [];
  obs.emit = (e) => emitted.push(e);
  obs.ingest({ event: "event_msg:task_started", sessionId: "c1" });
  assert.equal(emitted[0].state, "Executing");
  assert.equal(emitted[0].source, "codex");
});

test("JsonlTailSource reads appended lines from a real file (offset tracking)", () => {
  const os = require("node:os");
  const fs = require("node:fs");
  const path = require("node:path");
  const file = path.join(os.tmpdir(), `dust-tail-${process.pid}-${Date.now()}.jsonl`);
  fs.writeFileSync(file, '{"event":"SessionStart"}\n'); // 기존 내용 — start()가 건너뛴다
  const seen = [];
  const tail = new JsonlTailSource(file, { onObject: (o) => seen.push(o) });
  tail.start();
  // append 후 readNew()가 새 라인만 읽어야 한다
  fs.appendFileSync(file, '{"event":"UserPromptSubmit"}\n{"event":"PreToolUse"}\n');
  tail.readNew();
  tail.stop();
  fs.unlinkSync(file);
  assert.deepEqual(seen.map((o) => o.event), ["UserPromptSubmit", "PreToolUse"]);
});
