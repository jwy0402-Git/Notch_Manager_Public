"use strict";

const BROKEN_PIPE_CODE = "EPIPE";

function isBrokenPipeError(error) {
  let current = error;
  for (let depth = 0; current && depth < 4; depth += 1) {
    if (current.code === BROKEN_PIPE_CODE) return true;
    if (/\bEPIPE\b|broken pipe/i.test(String(current.message || ""))) return true;
    current = current.cause;
  }
  return false;
}

function createSafeLogger(target = console) {
  const call = (level, args) => {
    try {
      const method = target && target[level];
      if (typeof method === "function") method.apply(target, args);
    } catch (_error) {
      // Logging must never interrupt application state transitions.
    }
  };

  return Object.freeze({
    log: (...args) => call("log", args),
    warn: (...args) => call("warn", args),
    error: (...args) => call("error", args),
  });
}

function installBrokenPipeGuards(options = {}) {
  const stdout = options.stdout === undefined ? process.stdout : options.stdout;
  const stderr = options.stderr === undefined ? process.stderr : options.stderr;
  const onUnexpectedError = options.onUnexpectedError || ((error) => {
    queueMicrotask(() => { throw error; });
  });
  const guardedStreams = [stdout, stderr].filter(Boolean);
  const handleError = (error) => {
    if (!isBrokenPipeError(error)) onUnexpectedError(error);
  };

  for (const stream of guardedStreams) stream.on?.("error", handleError);
  return () => {
    for (const stream of guardedStreams) stream.removeListener?.("error", handleError);
  };
}

function installUncaughtExceptionGuard(options = {}) {
  const processObject = options.processObject || process;
  let handleException;
  const onFatal = options.onFatal || ((error) => {
    processObject.removeListener("uncaughtException", handleException);
    throw error;
  });

  handleException = (error) => {
    if (isBrokenPipeError(error)) return;
    onFatal(error);
  };
  processObject.on("uncaughtException", handleException);
  return () => processObject.removeListener("uncaughtException", handleException);
}

module.exports = {
  createSafeLogger,
  installBrokenPipeGuards,
  installUncaughtExceptionGuard,
  isBrokenPipeError,
};
