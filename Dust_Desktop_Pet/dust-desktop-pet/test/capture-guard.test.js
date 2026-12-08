"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { DEFAULT_BLUR_GRACE_MS, DustCaptureGuard } = require("../src/ui/DustCaptureGuard");

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const logger = { log: () => {} };

test("default blur grace stays below perceptible outside-click delay", () => {
  const guard = new DustCaptureGuard({ logger });

  assert.equal(DEFAULT_BLUR_GRACE_MS, 120);
  assert.equal(guard.graceMs, 120);
});

test("includeDust begin cancels a blur close that arrived first", async () => {
  const closes = [];
  const guard = new DustCaptureGuard({
    graceMs: 30,
    logger,
    onClose: (reason) => closes.push(reason),
  });

  assert.equal(guard.handleBlur(), "deferred");
  await sleep(5);
  assert.equal(guard.begin("includeDust"), true);
  await sleep(45);

  assert.deepEqual(closes, []);
});

test("blur closes after grace when no includeDust capture starts", async () => {
  const closes = [];
  const guard = new DustCaptureGuard({
    graceMs: 10,
    logger,
    onClose: (reason) => closes.push(reason),
  });

  assert.equal(guard.handleBlur(), "deferred");
  await sleep(25);

  assert.deepEqual(closes, ["blur"]);
});

test("clean capture flushes pending blur close immediately", async () => {
  const closes = [];
  const guard = new DustCaptureGuard({
    graceMs: 50,
    logger,
    onClose: (reason) => closes.push(reason),
  });

  assert.equal(guard.handleBlur(), "deferred");
  guard.begin("clean");
  await sleep(10);

  assert.deepEqual(closes, ["cleanCapture"]);
});

test("active includeDust capture suppresses blur close", async () => {
  const closes = [];
  const guard = new DustCaptureGuard({
    graceMs: 10,
    logger,
    onClose: (reason) => closes.push(reason),
  });

  guard.begin("includeDust");
  assert.equal(guard.handleBlur(), "suppressed");
  await sleep(25);

  assert.deepEqual(closes, []);
});

test("blur handling continues when the logger cannot write", async () => {
  const closes = [];
  const brokenPipe = Object.assign(new Error("write EPIPE"), { code: "EPIPE" });
  const guard = new DustCaptureGuard({
    graceMs: 10,
    logger: { log: () => { throw brokenPipe; } },
    onClose: (reason) => closes.push(reason),
  });

  assert.equal(guard.handleBlur(), "deferred");
  await sleep(25);

  assert.deepEqual(closes, ["blur"]);
});
