"use strict";

const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { EventEmitter } = require("node:events");
const { spawn: spawnProcess } = require("node:child_process");
const { normalizeQuotaWindow } = require("../core/QuotaNormalizer");

const FRESH_MS = 30000;
const EXPIRE_MS = 60000;
const RETRY_DELAYS = [5000, 15000, 30000, 60000];
const DAY_MINUTES = 24 * 60;

class CodexRateLimitClient extends EventEmitter {
  constructor(options = {}) {
    super();
    this.now = options.now || Date.now;
    this.spawn = options.spawn || spawnProcess;
    this.binary = options.binary || resolveCodexBinary();
    this.pollIntervalMs = options.pollIntervalMs || 15000;
    this.requestTimeoutMs = options.requestTimeoutMs || 8000;
    this.onDiagnostic = options.onDiagnostic || (() => {});
    this.child = null;
    this.buffer = "";
    this.nextId = 1;
    this.pending = new Map();
    this.latest = null;
    this.connected = false;
    this.stopped = true;
    this.retryAttempt = 0;
    this.pollTimer = null;
    this.retryTimer = null;
  }

  start() {
    if (!this.stopped) return;
    this.stopped = false;
    this.launch();
  }

  stop() {
    this.stopped = true;
    this.clearTimers();
    this.clearPending();
    terminateChild(this.child);
    this.child = null;
    this.connected = false;
  }

  read() {
    if (!this.latest) return { codex: [] };
    const age = Math.max(0, this.now() - this.latest.updatedAt);
    const current = withCurrentWindows(this.latest, this.now());
    if (!current.quota.fiveHour && !current.quota.sevenDay) return { codex: [] };
    const stale = !this.connected || age > FRESH_MS;
    return { codex: [withStale(current, stale)] };
  }

  launch() {
    if (this.stopped || this.child) return;
    try {
      this.child = this.spawn(this.binary, ["app-server", "--stdio"], spawnOptions());
      this.bindChild(this.child);
      this.request("initialize", {
        clientInfo: { name: "dust-avatar", version: "0.1.0" },
      }, "initialize");
    } catch (error) {
      this.fail(error);
    }
  }

  bindChild(child) {
    child.stdout?.on("data", (chunk) => this.ingest(chunk));
    child.stderr?.on("data", (chunk) => this.onDiagnostic(String(chunk).trim()));
    child.on?.("error", (error) => this.fail(error));
    child.on?.("exit", () => this.fail(new Error("Codex app-server exited")));
  }

  ingest(chunk) {
    this.buffer += String(chunk || "");
    let newline;
    while ((newline = this.buffer.indexOf("\n")) >= 0) {
      const line = this.buffer.slice(0, newline).trim();
      this.buffer = this.buffer.slice(newline + 1);
      if (line) this.handleLine(line);
    }
  }

  handleLine(line) {
    let message;
    try { message = JSON.parse(line); } catch (_error) { return; }
    if (message.method === "account/rateLimits/updated") {
      this.requestRateLimits();
      return;
    }
    if (message.id === undefined) return;
    const pending = this.pending.get(String(message.id));
    if (!pending) return;
    clearTimeout(pending.timer);
    this.pending.delete(String(message.id));
    if (message.error) return this.fail(new Error(message.error.message || "Codex request failed"));
    if (pending.kind === "initialize") this.didInitialize();
    if (pending.kind === "rateLimits") this.acceptRateLimits(message.result);
  }

  didInitialize() {
    this.send({ method: "initialized" });
    this.connected = true;
    this.requestRateLimits();
    this.pollTimer = setInterval(() => this.requestRateLimits(), this.pollIntervalMs);
    this.pollTimer.unref?.();
  }

  requestRateLimits() {
    if (this.stopped || hasPendingKind(this.pending, "rateLimits")) return;
    this.request("account/rateLimits/read", null, "rateLimits");
  }

  acceptRateLimits(result) {
    const value = normalizeRateLimitResponse(result, this.now());
    if (!value) return;
    this.latest = stabilizeSnapshot(this.latest, value);
    this.connected = true;
    this.retryAttempt = 0;
    this.emit("update", value);
  }

  request(method, params, kind) {
    const id = this.nextId++;
    const timer = setTimeout(() => this.fail(new Error(`${method} timed out`)), this.requestTimeoutMs);
    timer.unref?.();
    this.pending.set(String(id), { kind, timer });
    this.send({ id, method, params });
  }

  send(message) {
    if (!this.child?.stdin?.write) throw new Error("Codex app-server stdin unavailable");
    this.child.stdin.write(`${JSON.stringify(message)}\n`);
  }

  fail(error) {
    if (this.stopped) return;
    this.onDiagnostic(error?.message || String(error));
    this.connected = false;
    this.emit("update", null);
    this.clearPending();
    if (this.pollTimer) clearInterval(this.pollTimer);
    this.pollTimer = null;
    const child = this.child;
    this.child = null;
    terminateChild(child);
    this.scheduleRetry();
  }

  scheduleRetry() {
    if (this.stopped || this.retryTimer) return;
    const delay = RETRY_DELAYS[Math.min(this.retryAttempt++, RETRY_DELAYS.length - 1)];
    this.retryTimer = setTimeout(() => {
      this.retryTimer = null;
      this.launch();
    }, delay);
    this.retryTimer.unref?.();
  }

  clearPending() {
    for (const item of this.pending.values()) clearTimeout(item.timer);
    this.pending.clear();
  }

  clearTimers() {
    if (this.pollTimer) clearInterval(this.pollTimer);
    if (this.retryTimer) clearTimeout(this.retryTimer);
    this.pollTimer = null;
    this.retryTimer = null;
  }
}

function stabilizeSnapshot(previous, current) {
  if (!previous) return current;
  return {
    ...current,
    quota: {
      fiveHour: stabilizeWindow(previous.quota?.fiveHour, current.quota?.fiveHour),
      sevenDay: stabilizeWindow(previous.quota?.sevenDay, current.quota?.sevenDay),
    },
  };
}

function stabilizeWindow(previous, current) {
  if (!previous || !current) return current;
  const sameReset = Number.isFinite(previous.resetsAt)
    && previous.resetsAt === current.resetsAt;
  if (!sameReset || current.usedPercent >= previous.usedPercent) return current;
  return { ...previous, observedAt: current.observedAt, stale: false };
}

function normalizeRateLimitResponse(result = {}, now = Date.now()) {
  const snapshot = result.rateLimitsByLimitId?.codex || result.rateLimits;
  if (!snapshot) return null;
  const { short, weekly } = classifyWindows(snapshot);
  return {
    tool: "codex",
    sessionId: "codex:account",
    updatedAt: now,
    quotaUpdatedAt: now,
    source: "codex-app-server",
    confidence: 1,
    quotaPriority: 100,
    quotaOnly: true,
    quota: {
      fiveHour: normalizeWindow(short, now),
      sevenDay: normalizeWindow(weekly, now),
    },
  };
}

// Codex는 단기(5시간)·주간 창을 primary/secondary 슬롯에 담아 보내지만 슬롯 순서를
// 보장하지 않는다. 위치 대신 windowDurationMins로 분류해야 슬롯이 뒤바뀌거나 한쪽이
// 사라졌다 돌아와도 창을 잘못 읽지 않는다.
function classifyWindows(snapshot) {
  const short = pickWindow(snapshot, (minutes) => minutes < DAY_MINUTES);
  const weekly = pickWindow(snapshot, (minutes) => minutes >= DAY_MINUTES);
  if (short || weekly) return { short, weekly };
  // 창 길이를 알 수 없는 응답에서만 기존 슬롯 규약(primary=단기, secondary=주간)으로 되돌린다.
  return { short: snapshot.primary || null, weekly: snapshot.secondary || null };
}

function pickWindow(snapshot, matches) {
  return [snapshot.primary, snapshot.secondary].find((window) => window
    && Number.isFinite(window.windowDurationMins)
    && matches(window.windowDurationMins)) || null;
}

function normalizeWindow(value, now) {
  const resetsAt = Number.isFinite(value?.resetsAt) ? value.resetsAt * 1000 : null;
  const duration = Number.isFinite(value?.windowDurationMins)
    ? value.windowDurationMins * 60000
    : EXPIRE_MS;
  return normalizeQuotaWindow({
    usedPercent: value?.usedPercent,
    resetsAt,
    windowMinutes: Number.isFinite(value?.windowDurationMins) ? value.windowDurationMins : null,
    observedAt: now,
    expiresAt: resetsAt ?? now + duration,
    stale: false,
  });
}

function withCurrentWindows(item, now) {
  return {
    ...item,
    quota: {
      fiveHour: currentWindow(item.quota.fiveHour, now),
      sevenDay: currentWindow(item.quota.sevenDay, now),
    },
  };
}

function currentWindow(window, now) {
  if (!window) return null;
  if (Number.isFinite(window.expiresAt) && window.expiresAt <= now) return null;
  if (Number.isFinite(window.resetsAt) && window.resetsAt <= now) return null;
  return window;
}

function withStale(item, stale) {
  return {
    ...item,
    quota: {
      fiveHour: item.quota.fiveHour ? { ...item.quota.fiveHour, stale } : null,
      sevenDay: item.quota.sevenDay ? { ...item.quota.sevenDay, stale } : null,
    },
  };
}

function hasPendingKind(pending, kind) {
  return [...pending.values()].some((item) => item.kind === kind);
}

function resolveCodexBinary() {
  if (process.env.DUST_CODEX_BIN && safeExists(process.env.DUST_CODEX_BIN)) {
    return process.env.DUST_CODEX_BIN;
  }
  const launchers = [
    "/opt/homebrew/bin/codex",
    "/usr/local/bin/codex",
    path.join(os.homedir(), ".local", "bin", "codex"),
  ].filter(Boolean);
  for (const launcher of launchers) {
    const native = nativeBinaryForLauncher(launcher);
    if (native) return native;
  }
  return launchers.find((candidate) => safeExists(candidate)) || "codex";
}

function nativeBinaryForLauncher(launcher) {
  if (!safeExists(launcher)) return null;
  const target = targetTriple();
  if (!target) return null;
  let packageRoot;
  try { packageRoot = path.resolve(path.dirname(fs.realpathSync(launcher)), ".."); }
  catch (_error) { return null; }
  const platformPackage = `codex-${process.platform === "darwin" ? "darwin" : process.platform}-${process.arch}`;
  const roots = [
    path.join(packageRoot, "node_modules", "@openai", platformPackage),
    path.join(path.dirname(packageRoot), platformPackage),
  ];
  const binaries = roots.map((root) => path.join(root, "vendor", target, "bin", process.platform === "win32" ? "codex.exe" : "codex"));
  return binaries.find((candidate) => safeExists(candidate)) || null;
}

function targetTriple() {
  if (process.platform === "darwin" && process.arch === "arm64") return "aarch64-apple-darwin";
  if (process.platform === "darwin" && process.arch === "x64") return "x86_64-apple-darwin";
  if (process.platform === "linux" && process.arch === "arm64") return "aarch64-unknown-linux-musl";
  if (process.platform === "linux" && process.arch === "x64") return "x86_64-unknown-linux-musl";
  return null;
}

function safeExists(file) {
  try { return fs.existsSync(file); } catch (_error) { return false; }
}

function spawnOptions() {
  const pathValue = ["/opt/homebrew/bin", "/usr/local/bin", process.env.PATH || ""].join(":");
  return { stdio: ["pipe", "pipe", "pipe"], env: { ...process.env, PATH: pathValue } };
}

function terminateChild(child) {
  if (!child) return;
  try { child.stdin?.end?.(); } catch (_error) { /* best effort */ }
  try { child.kill?.("SIGTERM"); } catch (_error) { /* best effort */ }
  const hardKill = setTimeout(() => {
    try { child.kill?.("SIGKILL"); } catch (_error) { /* best effort */ }
  }, 1000);
  hardKill.unref?.();
  child.once?.("exit", () => clearTimeout(hardKill));
}

module.exports = { CodexRateLimitClient, normalizeRateLimitResponse, resolveCodexBinary };
