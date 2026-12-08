"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { DustAvatarWindow } = require("../src/window/DustAvatarWindow");

// A stub BrowserWindow recording setIgnoreMouseEvents calls.
function stubWindow() {
  const calls = [];
  return {
    calls,
    isDestroyed: () => false,
    setIgnoreMouseEvents: (ignore, opts) => calls.push([ignore, opts]),
  };
}

test("setMouseIgnore forwards click-through with { forward: true } and de-dupes", () => {
  const dw = new DustAvatarWindow();
  const win = stubWindow();
  dw.window = win;

  dw.setMouseIgnore(true);
  dw.setMouseIgnore(true);  // no-op (already ignoring)
  dw.setMouseIgnore(false);
  dw.setMouseIgnore(false); // no-op

  assert.deepEqual(win.calls, [
    [true, { forward: true }],
    [false, { forward: true }],
  ]);
  assert.equal(dw.mouseIgnore, false);
});

test("setMouseIgnore is a no-op without a live window", () => {
  const dw = new DustAvatarWindow();
  assert.doesNotThrow(() => dw.setMouseIgnore(true));
  dw.window = { isDestroyed: () => true, setIgnoreMouseEvents: () => { throw new Error("should not be called"); } };
  assert.doesNotThrow(() => dw.setMouseIgnore(true));
});
