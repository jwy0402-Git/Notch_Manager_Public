"use strict";

const fs = require("node:fs");
const path = require("node:path");
const { defaultSessionsDir } = require("./CodexSessionLog");

const DAY_MS = 24 * 60 * 60 * 1000;
const MAX_TAIL_BYTES = 512 * 1024;

class CodexUsageScanner {
  constructor(options = {}) {
    this.sessionsDir = options.sessionsDir || defaultSessionsDir();
    this.now = options.now || Date.now;
    this.retentionMs = options.retentionMs || DAY_MS;
    this.cache = new Map();
  }

  read() {
    const files = recentFiles(this.sessionsDir, this.now() - this.retentionMs);
    const live = new Set(files);
    const sessions = files.map((file) => this.readCached(file)).filter(Boolean);
    for (const file of this.cache.keys()) if (!live.has(file)) this.cache.delete(file);
    return { codex: sessions };
  }

  readCached(file) {
    let mtimeMs;
    try { mtimeMs = fs.statSync(file).mtimeMs; } catch (_error) { return null; }
    const cached = this.cache.get(file);
    if (cached?.mtimeMs === mtimeMs) return cached.value;
    const value = readCodexSession(file);
    this.cache.set(file, { mtimeMs, value });
    return value;
  }
}

function normalizeCodexUsage(raw = {}, metadata = {}) {
  if (raw.type !== "event_msg" || raw.payload?.type !== "token_count") return null;
  const info = raw.payload.info || {};
  const used = finite(info.last_token_usage?.total_tokens);
  const limit = finite(info.model_context_window);
  const quotaUpdatedAt = timestampMillis(raw.timestamp) || metadata.quotaUpdatedAt || metadata.updatedAt || Date.now();
  const usedPercent = used === null || limit === null ? null : Math.min(100, used / limit * 100);
  return {
    tool: "codex",
    sessionId: metadata.sessionId || "unknown",
    workspace: metadata.cwd || "",
    model: metadata.model || "",
    updatedAt: metadata.updatedAt || Date.now(),
    quotaUpdatedAt,
    status: "recent",
    source: "codex-session-log",
    confidence: 0.85,
    quotaPriority: 10,
    context: {
      usedTokens: used,
      limitTokens: limit,
      remainingTokens: used === null || limit === null ? null : Math.max(0, limit - used),
      usedPercent,
      remainingPercent: usedPercent === null ? null : Math.max(0, 100 - usedPercent),
      approximate: true,
    },
    quota: normalizeRateLimits(raw.payload.rate_limits, quotaUpdatedAt),
  };
}

function readCodexSession(file) {
  let content;
  try { content = readTail(file); } catch (_error) { return null; }
  const lines = `${readHead(file)}\n${content}`.trim().split("\n");
  const metadata = { updatedAt: fs.statSync(file).mtimeMs };
  let usageLine = null;
  for (const line of lines) {
    let item;
    try { item = JSON.parse(line); } catch (_error) { continue; }
    if (item.type === "session_meta") {
      metadata.sessionId = item.payload?.id || metadata.sessionId;
      metadata.cwd = item.payload?.cwd || metadata.cwd;
      metadata.model = item.payload?.model || metadata.model;
    }
    if (item.type === "turn_context") metadata.model = item.payload?.model || metadata.model;
    if (item.type === "event_msg" && item.payload?.type === "token_count") usageLine = item;
  }
  metadata.sessionId ||= path.basename(file, ".jsonl");
  return usageLine ? normalizeCodexUsage(usageLine, metadata) : null;
}

function readTail(file) {
  const stat = fs.statSync(file);
  const start = Math.max(0, stat.size - MAX_TAIL_BYTES);
  const fd = fs.openSync(file, "r");
  const buffer = Buffer.alloc(stat.size - start);
  try { fs.readSync(fd, buffer, 0, buffer.length, start); } finally { fs.closeSync(fd); }
  const text = buffer.toString("utf8");
  return start === 0 ? text : text.slice(text.indexOf("\n") + 1);
}

function readHead(file) {
  const stat = fs.statSync(file);
  const length = Math.min(stat.size, 64 * 1024);
  const fd = fs.openSync(file, "r");
  const buffer = Buffer.alloc(length);
  try { fs.readSync(fd, buffer, 0, length, 0); } finally { fs.closeSync(fd); }
  const text = buffer.toString("utf8");
  return length === stat.size ? text : text.slice(0, text.lastIndexOf("\n"));
}

function recentFiles(root, cutoff) {
  const files = [];
  const stack = [root];
  while (stack.length) {
    const dir = stack.pop();
    let entries = [];
    try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch (_error) { continue; }
    for (const entry of entries) {
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) stack.push(full);
      else if (entry.isFile() && full.endsWith(".jsonl")) {
        try { if (fs.statSync(full).mtimeMs >= cutoff) files.push(full); } catch (_error) { /* skip */ }
      }
    }
  }
  return files;
}

function normalizeRateLimits(limits = {}, observedAt) {
  return {
    fiveHour: rateWindow(limits.primary, observedAt),
    sevenDay: rateWindow(limits.secondary, observedAt),
  };
}

function rateWindow(value, observedAt) {
  const usedPercent = finite(value?.used_percent);
  if (usedPercent === null) return null;
  return {
    usedPercent,
    remainingPercent: Math.max(0, 100 - usedPercent),
    resetsAt: finite(value.resets_at) === null ? null : Number(value.resets_at) * 1000,
    windowMinutes: finite(value.window_minutes),
    observedAt,
    expiresAt: observedAt + 60000,
    stale: Date.now() - observedAt > 30000,
  };
}

function timestampMillis(value) {
  if (typeof value !== "string") return null;
  const parsed = Date.parse(value);
  return Number.isFinite(parsed) ? parsed : null;
}

function finite(value) {
  if (value === null || value === undefined || value === "") return null;
  const number = Number(value);
  return Number.isFinite(number) ? number : null;
}

module.exports = { CodexUsageScanner, normalizeCodexUsage, readCodexSession, recentFiles };
