"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { parseBridgeLine, stringifyBridgeEvent } = require("../src/bridge/BridgeProtocol");
const { StdioBridge } = require("../src/bridge/StdioBridge");

test("parseBridgeLine normalizes valid dust events", () => {
  const event = parseBridgeLine(JSON.stringify({
    source: "notch",
    state: "Listening",
    message: " hello\nworld ",
  }), { now: () => 42 });

  assert.equal(event.type, "dust.event");
  assert.equal(event.source, "notch");
  assert.equal(event.state, "Listening");
  assert.equal(event.message, "hello world");
  assert.equal(event.timestamp, 42);
});

test("parseBridgeLine preserves task focus and workspace context", () => {
  const event = parseBridgeLine(JSON.stringify({
    source: "workspace",
    state: "Error",
    taskId: "restore-latest",
    phase: "Failed",
    focus: { bundleId: "com.apple.Safari", windowTitle: "Safari" },
    workspaceContext: {
      name: "Investment Agent",
      items: ["Safari", "Claude"],
      failedItems: [{ id: "safari", name: "Safari", bundleId: "com.apple.Safari" }],
    },
  }));

  assert.equal(event.taskId, "restore-latest");
  assert.equal(event.phase, "Failed");
  assert.equal(event.focus.bundleId, "com.apple.Safari");
  assert.equal(event.workspaceContext.failedItems[0].id, "safari");
});

test("parseBridgeLine rejects unknown states", () => {
  assert.throws(() => parseBridgeLine('{"source":"notch","state":"Busy"}'), /unknown Dust state/);
});

test("parseBridgeLine accepts Dust control messages", () => {
  const control = parseBridgeLine(JSON.stringify({ type: "dust.control", command: "openDashboard" }));
  assert.deepEqual(control, { type: "dust.control", command: "openDashboard", mode: "" });
});

test("parseBridgeLine preserves Dust screenshot capture control mode", () => {
  const control = parseBridgeLine(JSON.stringify({
    type: "dust.control",
    command: "beginScreenshotCapture",
    mode: "includeDust",
  }));
  assert.deepEqual(control, {
    type: "dust.control",
    command: "beginScreenshotCapture",
    mode: "includeDust",
  });
});

test("stringifyBridgeEvent emits JSONL", () => {
  const line = stringifyBridgeEvent({ source: "display", state: "Monitoring" });
  assert.match(line, /\n$/);
  assert.equal(JSON.parse(line).state, "Monitoring");
});

test("stdio bridge treats a synchronous EPIPE write as disconnected output", () => {
  const output = {
    write: () => {
      throw Object.assign(new Error("write EPIPE"), { code: "EPIPE" });
    },
  };
  const bridge = new StdioBridge({ output });

  assert.equal(bridge.send({ type: "dust.action" }), false);
});
