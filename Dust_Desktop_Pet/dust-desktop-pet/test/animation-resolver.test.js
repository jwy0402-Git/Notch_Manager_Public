"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { DustAnimationResolver } = require("../src/core/DustAnimationResolver");

test("DustAnimationResolver returns state visual metadata without assets", () => {
  const resolver = new DustAnimationResolver({ assetsDir: "/path/that/does/not/exist" });
  const visual = resolver.resolve({ state: "Executing" });

  assert.equal(visual.state, "Executing");
  assert.equal(visual.className, "dust-executing");
  assert.equal(visual.asset, null);
});

test("DustAnimationResolver falls back to Idle for unknown state", () => {
  const resolver = new DustAnimationResolver({ assetsDir: "/path/that/does/not/exist" });
  const visual = resolver.resolve({ state: "Unknown" });

  assert.equal(visual.className, "dust-idle");
});
