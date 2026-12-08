"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("fs");
const path = require("path");

// theme.js is a browser-global module: `(function (global) {...})(window)`.
// Provide a minimal window + capture timers to drive playback headlessly.
let capturedTick = null;
global.window = global;
global.setInterval = (fn) => { capturedTick = fn; return 1; };
global.clearInterval = () => { capturedTick = null; };
require("../src/renderer/theme.js");
const { DustAnimationManifest, DustAvatarTheme, DustAnimationPlayer, DustVisualStateResolver } = global;

const PIXEL_MANIFEST = JSON.parse(
  fs.readFileSync(path.join(__dirname, "..", "assets", "dust-pixel", "dust-pixel.manifest.json"), "utf8"),
);
const BASE = "file:///px/";

function fakeEl() {
  const classes = new Set();
  return {
    attrs: {},
    hidden: false,
    textContent: "",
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

function themeFrom(manifest, baseUrl = BASE) {
  return new DustAvatarTheme({ id: "dust-pixel", label: "Pixel Dust", manifest, baseUrl });
}

test("manifest exposes the single default animation + available list", () => {
  const m = new DustAnimationManifest(PIXEL_MANIFEST, BASE);
  assert.equal(m.getCurrentDefaultAnimation(), "default");
  assert.deepEqual(m.getAvailableAnimations(), ["default"]);
  assert.equal(m.getMasterUrl(), "file:///px/master/master.png");
  const clip = m.getDefaultClip();
  assert.deepEqual(clip.frames, []);
  assert.equal(clip.fps, 8);
  assert.equal(clip.loop, true);
  assert.equal(clip.anchor, "bottom-center");
  assert.equal(clip.fallbackToMaster, true);
});

test("stateVisuals carry overlay metadata only (no per-state animation switching)", () => {
  const m = new DustAnimationManifest(PIXEL_MANIFEST, BASE);
  assert.deepEqual(m.getStateVisual("working"), { animation: "default", color: "orange", icon: "gear" });
  assert.equal(m.getStateVisual("idle").color, "neutral");
  assert.equal(m.getStateVisual("nonexistent").color, "neutral"); // → idle fallback
  // Every state points at the same single animation.
  for (const token of ["idle", "thinking", "working", "waiting", "success", "error"]) {
    assert.equal(m.getStateVisual(token).animation, "default");
  }
});

test("resolver maps state to overlay color/icon only — never the base animation", () => {
  const resolver = new DustVisualStateResolver(themeFrom(PIXEL_MANIFEST));
  assert.deepEqual(resolver.resolve("Idle"), { token: "idle", color: "neutral", icon: null });
  assert.equal(resolver.resolve("Executing").color, "orange");
  assert.equal(resolver.resolve("Executing").icon, "gear");
  assert.equal(resolver.resolve("Warning").token, "error");
  assert.equal(resolver.resolve("Warning").color, "red");
  assert.equal(resolver.resolve("Nonexistent").token, "idle"); // unknown → idle
  assert.equal(resolver.resolve("working").token, "working");   // direct token passthrough
  // The resolver result has no animation field — animation is state-independent.
  assert.equal("animation" in resolver.resolve("Executing"), false);
});

test("base default clip is identical across all states", () => {
  const theme = themeFrom(PIXEL_MANIFEST);
  const a = theme.getDefaultClip();
  const b = theme.getDefaultClip();
  assert.deepEqual(a, b);
  // The default clip does not depend on any state argument — there is no such argument.
  assert.equal(theme.getDefaultClip.length, 0);
});

test("switching currentDefaultAnimation in the manifest changes playback", () => {
  const base = {
    theme: "dust-pixel",
    master: "master/master.png",
    availableAnimations: ["default", "bounce"],
    animations: {
      default: { frames: ["animations/default/frame_01.png"], fps: 8, loop: true, anchor: "bottom-center" },
      bounce: { frames: ["animations/bounce/frame_01.png", "animations/bounce/frame_02.png"], fps: 12, loop: true, anchor: "center" },
    },
    stateVisuals: { idle: { animation: "default", color: "neutral", icon: null } },
  };
  const asDefault = themeFrom({ ...base, currentDefaultAnimation: "default" });
  const asBounce = themeFrom({ ...base, currentDefaultAnimation: "bounce" });
  assert.deepEqual(asDefault.getDefaultClip().frames, ["file:///px/animations/default/frame_01.png"]);
  assert.equal(asBounce.getDefaultClip().name, "bounce");
  assert.equal(asBounce.getDefaultClip().fps, 12);
  assert.equal(asBounce.getDefaultClip().frames.length, 2);
});

test("player plays the default animation frames when present", () => {
  const theme = themeFrom({
    theme: "dust-pixel",
    currentDefaultAnimation: "default",
    animations: { default: { frames: ["animations/default/frame_01.png", "animations/default/frame_02.png"], fps: 8, loop: true } },
    stateVisuals: { idle: { animation: "default", color: "neutral", icon: null } },
  });
  const avatar = fakeEl();
  const img = fakeEl();
  const player = new DustAnimationPlayer(avatar, img);
  const clip = theme.getDefaultClip();
  player.playAnimation(clip, clip.fallbackToMaster ? theme.masterUrl : null);
  assert.equal(avatar.has("sprite-active"), true);
  assert.equal(img.attrs.src, "file:///px/animations/default/frame_01.png");
  capturedTick();
  assert.equal(img.attrs.src, "file:///px/animations/default/frame_02.png");
});

test("player falls back to the static master when default frames are absent", () => {
  const theme = themeFrom(PIXEL_MANIFEST); // default.frames = []
  const avatar = fakeEl();
  const img = fakeEl();
  const player = new DustAnimationPlayer(avatar, img);
  capturedTick = null;
  const clip = theme.getDefaultClip();
  const result = player.playAnimation(clip, clip.fallbackToMaster ? theme.masterUrl : null);
  assert.equal(result, "static");
  assert.equal(img.attrs.src, "file:///px/master/master.png");
  assert.equal(capturedTick, null); // static image, no timer
});

test("player speed factor scales the frame interval", () => {
  const player = new DustAnimationPlayer(fakeEl(), fakeEl());
  assert.equal(player.intervalFor({ fps: 8 }), 125); // normal
  player.setSpeed(1.6); // fast
  assert.equal(player.intervalFor({ fps: 8 }), Math.round(1000 / (8 * 1.6)));
  player.setSpeed(0.6); // slow
  assert.equal(player.intervalFor({ fps: 8 }), Math.round(1000 / (8 * 0.6)));
});

test("player falls back to the CSS avatar when frames absent and fallbackToMaster is false", () => {
  const theme = themeFrom({
    theme: "dust-pixel",
    master: "master/master.png",
    currentDefaultAnimation: "default",
    animations: { default: { frames: [], fps: 8, loop: true, fallbackToMaster: false } },
    stateVisuals: { idle: { animation: "default", color: "neutral", icon: null } },
  });
  const avatar = fakeEl();
  const img = fakeEl();
  const clip = theme.getDefaultClip();
  assert.equal(clip.fallbackToMaster, false);
  const result = new DustAnimationPlayer(avatar, img).playAnimation(clip, clip.fallbackToMaster ? theme.masterUrl : null);
  assert.equal(result, false);
  assert.equal(avatar.has("sprite-active"), false);
  assert.equal(img.attrs.src, undefined);
});
