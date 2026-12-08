"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");

// sprite.js is a browser global module: `(function (global) {...})(window)`.
// Provide a minimal window + capture timers so we can drive playback headlessly.
let capturedTick = null;
global.window = global;
global.setInterval = (fn) => { capturedTick = fn; return 1; };
global.clearInterval = () => { capturedTick = null; };
require("../src/renderer/sprite.js");
const DustSprite = global.DustSprite;

function fakeEl() {
  const classes = new Set();
  return {
    attrs: {},
    classList: {
      add: (c) => classes.add(c),
      remove: (c) => classes.delete(c),
      contains: (c) => classes.has(c),
      toggle: (c, on) => (on ? classes.add(c) : classes.delete(c)),
    },
    setAttribute(k, v) { this.attrs[k] = v; },
    removeAttribute(k) { delete this.attrs[k]; },
    has: (c) => classes.has(c),
  };
}

const MANIFEST = {
  base: { master: { frames: [], ready: false } },
  overlays: { blink: { frames: ["overlays/blink/frame-000.png"], ready: true } },
  states: {
    idle: { compose: { base: "master", overlays: ["blink"] }, fallback: null, ready: false },
    thinking: { frames: [], fps: 6, loop: "loop", fallback: "idle", ready: false },
    working: { frames: ["states/working/frame-000.png", "states/working/frame-001.png", "states/working/frame-002.png"], fps: 8, loop: "loop", fallback: "idle", ready: true },
    success: { frames: ["states/success/frame-000.png", "states/success/frame-001.png"], fps: 8, loop: "once", fallback: "idle", ready: true },
  },
};

function makeSprite() {
  const avatar = fakeEl();
  const img = fakeEl();
  const sprite = new DustSprite(avatar, img);
  sprite.configure(MANIFEST, "file:///root/");
  return { sprite, avatar, img };
}

test("plays a ready state: shows sprite, sets first frame with base URL", () => {
  const { sprite, avatar, img } = makeSprite();
  capturedTick = null;
  assert.equal(sprite.play("working"), true);
  assert.equal(avatar.has("sprite-active"), true);
  assert.equal(img.attrs.src, "file:///root/states/working/frame-000.png");
  assert.ok(typeof capturedTick === "function");
});

test("loop=loop cycles frames and wraps back to the first", () => {
  const { sprite, img } = makeSprite();
  sprite.play("working");
  capturedTick(); // -> frame 1
  assert.equal(img.attrs.src, "file:///root/states/working/frame-001.png");
  capturedTick(); // -> frame 2
  assert.equal(img.attrs.src, "file:///root/states/working/frame-002.png");
  capturedTick(); // wrap -> frame 0
  assert.equal(img.attrs.src, "file:///root/states/working/frame-000.png");
});

test("loop=once stops on the last frame", () => {
  const { sprite, img } = makeSprite();
  sprite.play("success");
  assert.equal(img.attrs.src, "file:///root/states/success/frame-000.png");
  capturedTick(); // -> last frame
  assert.equal(img.attrs.src, "file:///root/states/success/frame-001.png");
  assert.equal(capturedTick, null); // timer cleared after final frame
});

test("not-ready state falls back; with no ready fallback shows CSS avatar", () => {
  const { sprite, avatar, img } = makeSprite();
  assert.equal(sprite.play("thinking"), false); // thinking->idle, neither ready
  assert.equal(avatar.has("sprite-active"), false);
  assert.equal(img.attrs.src, undefined);
});

test("play(null) returns to the CSS avatar", () => {
  const { sprite, avatar } = makeSprite();
  sprite.play("working");
  assert.equal(avatar.has("sprite-active"), true);
  sprite.play(null);
  assert.equal(avatar.has("sprite-active"), false);
});
