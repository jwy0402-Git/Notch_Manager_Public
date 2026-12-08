"use strict";

const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { EventEmitter } = require("node:events");
const { spawn: spawnProcess } = require("node:child_process");
const { normalizeQuotaWindow } = require("../core/QuotaNormalizer");

const POLL_MS = 5 * 60 * 1000;
const FRESH_MS = 6 * 60 * 1000;
const RETRY_DELAYS = [5000, 15000, 30000, 60000];

class ClaudeRateLimitClient extends EventEmitter {
  constructor(options = {}) {
    super();
    this.now = options.now || Date.now;
    this.spawn = options.spawn || spawnProcess;
    this.binary = options.binary || resolveClaudeBinary();
    this.pollIntervalMs = options.pollIntervalMs || POLL_MS;
    this.requestTimeoutMs = options.requestTimeoutMs || 8000;
    this.onDiagnostic = options.onDiagnostic || (() => {});
    this.child = null;
    this.buffer = "";
    this.pending = null;
    this.latest = null;
    this.nextId = 1;
    this.stopped = true;
    this.connected = false;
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
    if (!this.latest) return { claude: [] };
    const now = this.now();
    const stale = !this.connected || now - this.latest.updatedAt > FRESH_MS;
    const quota = {
      fiveHour: currentWindow(this.latest.quota.fiveHour, now, stale),
      sevenDay: currentWindow(this.latest.quota.sevenDay, now, stale),
      additionalWindows: currentWindows(this.latest.quota.additionalWindows, now, stale),
    };
    if (!quota.fiveHour && !quota.sevenDay && !quota.additionalWindows.length) return { claude: [] };
    return { claude: [{ ...this.latest, quota }] };
  }

  launch() {
    if (this.stopped || this.child) return;
    try {
      this.child = this.spawn(this.binary, claudeArgs(), spawnOptions());
      this.bindChild(this.child);
      this.connected = true;
      this.requestUsage();
      this.pollTimer = setInterval(() => this.requestUsage(), this.pollIntervalMs);
      this.pollTimer.unref?.();
    } catch (error) {
      this.fail(error);
    }
  }

  bindChild(child) {
    child.stdout?.on("data", (chunk) => this.ingest(chunk));
    child.stderr?.on("data", (chunk) => this.onDiagnostic(String(chunk).trim()));
    child.on?.("error", (error) => this.fail(error));
    child.on?.("exit", () => this.fail(new Error("Claude usage client exited")));
  }

  requestUsage() {
    if (this.stopped || this.pending || !this.child?.stdin?.write) return;
    const requestId = `usage-${this.nextId++}`;
    const timer = setTimeout(
      () => this.fail(new Error("Claude get_usage timed out")),
      this.requestTimeoutMs,
    );
    timer.unref?.();
    this.pending = { requestId, timer };
    this.child.stdin.write(`${JSON.stringify({
      type: "control_request", request_id: requestId, request: { subtype: "get_usage" },
    })}\n`);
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
    const response = message.type === "control_response" ? message.response : null;
    if (!response || response.request_id !== this.pending?.requestId) return;
    this.clearPending();
    if (response.subtype !== "success") {
      this.fail(new Error(response.error || "Claude get_usage failed"));
      return;
    }
    this.latest = normalizeUsageResponse(response.response, this.now());
    this.connected = true;
    this.retryAttempt = 0;
    this.emit("update", this.latest);
  }

  fail(error) {
    if (this.stopped) return;
    this.onDiagnostic(error?.message || String(error));
    this.connected = false;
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
    if (this.pending?.timer) clearTimeout(this.pending.timer);
    this.pending = null;
  }

  clearTimers() {
    if (this.pollTimer) clearInterval(this.pollTimer);
    if (this.retryTimer) clearTimeout(this.retryTimer);
    this.pollTimer = null;
    this.retryTimer = null;
  }
}

function normalizeUsageResponse(response = {}, now = Date.now()) {
  const rateLimits = response?.rate_limits || {};
  const fiveHour = normalizeUsageWindow(rateLimits.five_hour, 300, now);
  const sevenDay = normalizeUsageWindow(rateLimits.seven_day, 10080, now);
  const limits = scopedLimits(rateLimits)
    .flatMap((value) => normalizeScopedLimit(value, now));
  if (!fiveHour && !sevenDay && limits.length === 0) return null;
  return {
    tool: "claude", sessionId: "claude:account", updatedAt: now,
    quotaUpdatedAt: now, source: "claude-get-usage", confidence: 1,
    quotaPriority: 100, quotaOnly: true,
    // 계정 조회를 일반 한도에도 적용해, 새 시각으로 반복되는 statusline 캐시보다 우선한다.
    quota: { fiveHour, sevenDay, additionalWindows: dedupe(limits) },
  };
}

function scopedLimits(rateLimits = {}) {
  if (Array.isArray(rateLimits?.model_scoped) && rateLimits.model_scoped.length) {
    return rateLimits.model_scoped;
  }
  return (rateLimits?.limits || []).filter((item) => item?.kind === "weekly_scoped")
    .map((item) => ({
      display_name: item.scope?.model?.display_name,
      utilization: item.percent,
      resets_at: item.resets_at,
    }));
}

function normalizeScopedLimit(value, now) {
  const label = safeLabel(value?.display_name);
  const window = normalizeUsageWindow(value, 10080, now);
  if (!label || !window) return [];
  return [{ id: `weekly-model:${stableSlug(label)}`, label, window }];
}

function normalizeUsageWindow(value, windowMinutes, now) {
  const resetsAt = Date.parse(value?.resets_at || "");
  if (!Number.isFinite(resetsAt)) return null;
  return normalizeQuotaWindow({
    usedPercent: value?.utilization, resetsAt, windowMinutes,
    observedAt: now, freshForMs: FRESH_MS, stale: false,
  });
}

function dedupe(items) {
  return [...new Map(items.map((item) => [item.id, item])).values()];
}

function currentWindow(window, now, stale) {
  if (!window || window.resetsAt <= now) return null;
  return { ...window, stale };
}

function currentWindows(items, now, stale) {
  return items.flatMap((item) => {
    const window = currentWindow(item.window, now, stale);
    return window ? [{ ...item, window }] : [];
  });
}

function safeLabel(value) {
  return typeof value === "string" ? value.trim().slice(0, 100) : "";
}

function stableSlug(value) {
  const slug = value.toLowerCase().normalize("NFKD")
    .replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");
  return slug || encodeURIComponent(value.toLowerCase());
}

function claudeArgs() {
  return [
    "-p", "--input-format", "stream-json", "--output-format", "stream-json",
    "--verbose", "--no-session-persistence", "--setting-sources", "",
  ];
}

function resolveClaudeBinary() {
  const candidates = [
    process.env.DUST_CLAUDE_BIN,
    "/opt/homebrew/bin/claude",
    "/usr/local/bin/claude",
    path.join(os.homedir(), ".local", "bin", "claude"),
  ].filter(Boolean);
  return candidates.find(safeExists) || "claude";
}

function safeExists(file) {
  try { return fs.existsSync(file); } catch (_error) { return false; }
}

function spawnOptions() {
  const pathValue = ["/opt/homebrew/bin", "/usr/local/bin", process.env.PATH || ""].join(":");
  return { stdio: ["pipe", "pipe", "pipe"], cwd: os.tmpdir(), env: { ...process.env, PATH: pathValue } };
}

function terminateChild(child) {
  if (!child) return;
  try { child.stdin?.end?.(); } catch (_error) { /* best effort */ }
  try { child.kill?.("SIGTERM"); } catch (_error) { /* best effort */ }
}

module.exports = { ClaudeRateLimitClient, normalizeUsageResponse, resolveClaudeBinary };
