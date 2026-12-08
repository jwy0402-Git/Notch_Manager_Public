"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const os = require("os");
const path = require("path");
const { DustAnimationResolver, STATE_TO_ASSET } = require("../src/core/DustAnimationResolver");

const ASSETS_DIR = path.join(__dirname, "..", "assets", "dust");

function resolver() {
  return new DustAnimationResolver({ assetsDir: ASSETS_DIR });
}

test("loads manifest and resolves a ready state to its frame sequence", () => {
  const visual = resolver().resolve({ state: "Executing" });
  assert.equal(visual.assetState, "working");
  assert.equal(visual.animation.ready, true);
  assert.equal(visual.animation.loop, "loop");
  assert.equal(visual.animation.fps, 8);
  assert.ok(visual.animation.frames.length >= 1);
  assert.match(visual.animation.frames[0], /states\/working\/frame-000\.png$/);
});

test("maps runtime states to asset states per the mapping table", () => {
  assert.equal(STATE_TO_ASSET.Planning, "thinking");
  assert.equal(STATE_TO_ASSET.Restoring, "working");
  assert.equal(STATE_TO_ASSET.Monitoring, "working");
  assert.equal(STATE_TO_ASSET.Warning, "error");
  const r = resolver();
  assert.equal(r.resolve({ state: "Warning" }).animation.assetState, "error");
  assert.equal(r.resolve({ state: "Success" }).animation.loop, "once");
});

test("idle, thinking, and waiting are ready in the extracted manifest", () => {
  const m = resolver().getManifest();
  assert.equal(m.base.master.ready, true);
  assert.equal(m.states.idle.ready, true);
  assert.equal(m.states.thinking.ready, true);
  assert.equal(m.states.waiting.ready, true);
});

test("falls back to a ready state when the mapped state has no frames", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "dust-anim-"));
  fs.writeFileSync(path.join(dir, "dust-assets.json"), JSON.stringify({
    frameSize: { width: 512, height: 512 },
    base: { master: { frames: [], ready: false } },
    states: {
      idle: { frames: ["states/idle/frame-000.png"], fps: 0, loop: "static", fallback: null, ready: true },
      thinking: { frames: [], fps: 6, loop: "loop", fallback: "idle", ready: false },
    },
  }));
  const visual = new DustAnimationResolver({ assetsDir: dir }).resolve({ state: "Planning" });
  assert.equal(visual.animation.assetState, "idle"); // thinking (not ready) → idle (ready)
  assert.equal(visual.animation.ready, true);
  assert.equal(visual.animation.fallbackApplied, true);
});

test("unknown runtime state resolves to idle asset state", () => {
  const visual = resolver().resolve({ state: "Nonexistent" });
  assert.equal(visual.assetState, "idle");
  assert.equal(visual.className, "dust-idle");
});

test("missing manifest yields an empty (not-ready) animation without throwing", () => {
  const r = new DustAnimationResolver({ assetsDir: "/no/such/dir" });
  const visual = r.resolve({ state: "Executing" });
  assert.equal(visual.className, "dust-executing");
  assert.equal(visual.asset, null);
  assert.equal(visual.animation.ready, false);
  assert.equal(visual.animation.frames.length, 0);
});
