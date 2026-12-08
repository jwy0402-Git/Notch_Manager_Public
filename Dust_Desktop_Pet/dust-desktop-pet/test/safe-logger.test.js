"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const EventEmitter = require("node:events");
const {
  createSafeLogger,
  installBrokenPipeGuards,
  installUncaughtExceptionGuard,
  isBrokenPipeError,
} = require("../src/runtime/SafeLogger");

test("safe logger never propagates a logger write failure", () => {
  const failure = Object.assign(new Error("write EPIPE"), { code: "EPIPE" });
  const logger = createSafeLogger({
    log: () => { throw failure; },
    warn: () => { throw failure; },
    error: () => { throw failure; },
  });

  assert.doesNotThrow(() => logger.log("blur"));
  assert.doesNotThrow(() => logger.warn("warning"));
  assert.doesNotThrow(() => logger.error("error"));
});

test("stdout and stderr guards consume EPIPE stream errors", () => {
  const stdout = new EventEmitter();
  const stderr = new EventEmitter();
  const unexpected = [];
  const removeGuards = installBrokenPipeGuards({
    stdout,
    stderr,
    onUnexpectedError: (error) => unexpected.push(error),
  });

  stdout.emit("error", Object.assign(new Error("write EPIPE"), { code: "EPIPE" }));
  stderr.emit("error", Object.assign(new Error("broken pipe"), { code: "EPIPE" }));

  assert.deepEqual(unexpected, []);
  removeGuards();
});

test("uncaught exception guard ignores only broken pipes", () => {
  const processObject = new EventEmitter();
  const fatalErrors = [];
  const removeGuard = installUncaughtExceptionGuard({
    processObject,
    onFatal: (error) => fatalErrors.push(error),
  });

  processObject.emit("uncaughtException", Object.assign(new Error("write EPIPE"), { code: "EPIPE" }));
  const fatal = new Error("state corruption");
  processObject.emit("uncaughtException", fatal);

  assert.deepEqual(fatalErrors, [fatal]);
  removeGuard();
});

test("broken pipe detection handles wrapped errors", () => {
  const error = new Error("console failed", {
    cause: Object.assign(new Error("write EPIPE"), { code: "EPIPE" }),
  });

  assert.equal(isBrokenPipeError(error), true);
  assert.equal(isBrokenPipeError(new Error("other failure")), false);
});
