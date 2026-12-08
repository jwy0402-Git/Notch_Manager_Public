"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { DustActionRouter } = require("../src/core/DustActionRouter");

test("DustActionRouter emits dust.action bridge command", () => {
  const sent = [];
  const router = new DustActionRouter({
    bridge: { send: (message) => sent.push(message) },
    now: () => 123,
  });

  const command = router.route(
    { type: "openPanel", label: "Open Restore Panel", panel: "workspaceRestore" },
    { state: "Error", source: "workspace", taskId: "restore:1" }
  );

  assert.equal(command.type, "dust.action");
  assert.equal(command.action.type, "openPanel");
  assert.equal(command.action.panel, "workspaceRestore");
  assert.equal(command.context.taskId, "restore:1");
  assert.equal(sent.length, 1);
});

test("DustActionRouter rejects unsupported actions", () => {
  const router = new DustActionRouter();
  assert.throws(() => router.route({ type: "deleteEverything", label: "No" }), /invalid Dust action/);
});
