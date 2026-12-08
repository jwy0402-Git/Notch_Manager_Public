"use strict";

const fs = require("node:fs");
const path = require("node:path");

const LEVELS = Object.freeze([
  { threshold: 5, name: "exhausting", severity: "error" },
  { threshold: 15, name: "critical", severity: "error" },
  { threshold: 30, name: "warning", severity: "warning" },
  { threshold: 50, name: "caution", severity: "warning" },
]);

class AIQuotaAlertEngine {
  constructor(options = {}) {
    this.now = options.now || Date.now;
    this.store = options.store || null;
    this.windows = new Map(Object.entries(this.store?.load() || {}));
  }

  evaluate(aiUsage = {}) {
    const alerts = [];
    for (const tool of ["claude", "codex"]) {
      const quota = aiUsage[tool]?.quota || {};
      this.evaluateWindow(tool, "fiveHour", quota.fiveHour, alerts);
      this.evaluateWindow(tool, "sevenDay", quota.sevenDay, alerts);
      for (const item of quota.additionalWindows || []) {
        this.evaluateWindow(tool, item.id, item.window, alerts, item.label);
      }
    }
    return alerts;
  }

  evaluateWindow(tool, windowName, quota, alerts, displayName) {
    if (!quota || quota.stale || expired(quota, this.now())) return;
    const level = quotaLevelForRemaining(quota.remainingPercent);
    if (!level) return;
    const key = `${tool}:${windowName}`;
    const resetKey = Number.isFinite(quota.resetsAt) ? quota.resetsAt : "unknown";
    const previous = this.windows.get(key);
    if (previous?.resetKey === resetKey && previous.threshold <= level.threshold) return;
    this.windows.set(key, { resetKey, threshold: level.threshold });
    this.persist();
    alerts.push(buildAlert(tool, windowName, quota, level, this.now(), displayName));
  }

  persist() {
    if (!this.store) return;
    this.store.save(Object.fromEntries(this.windows));
  }
}

class AIQuotaAlertStore {
  constructor(filePath) { this.filePath = filePath; }

  load() {
    try { return JSON.parse(fs.readFileSync(this.filePath, "utf8")); }
    catch (_error) { return {}; }
  }

  save(value) {
    if (!this.filePath) return;
    fs.mkdirSync(path.dirname(this.filePath), { recursive: true });
    const temporary = `${this.filePath}.${process.pid}.tmp`;
    fs.writeFileSync(temporary, `${JSON.stringify(value, null, 2)}\n`, { mode: 0o600 });
    fs.renameSync(temporary, this.filePath);
  }
}

function quotaLevelForRemaining(value) {
  if (!Number.isFinite(value)) return null;
  return LEVELS.find((level) => value <= level.threshold) || null;
}

function buildAlert(tool, windowName, quota, level, now, displayName) {
  const label = tool === "claude" ? "Claude" : "Codex";
  return {
    source: tool,
    state: level.severity === "error" ? "Error" : "Warning",
    severity: level.severity,
    scenario: "quota-low",
    quotaLevel: level.name,
    threshold: level.threshold,
    quotaWindow: windowName,
    remainingPercent: quota.remainingPercent,
    message: quotaMessage(label, windowName, level.threshold, displayName),
    updatedAt: now,
    lastEvent: null,
  };
}

function quotaMessage(tool, windowName, threshold, displayName) {
  const window = displayName || (windowName === "fiveHour" ? "5시간" : "7일");
  const prefix = `${tool} ${window} quota`;
  if (threshold === 50) return `${prefix}가 50% 남았습니다. 예정된 큰 작업의 사용량을 확인하세요.`;
  if (threshold === 30) return `${prefix}가 30% 이하입니다. 중요한 작업을 우선하고 불필요한 요청을 줄이세요.`;
  if (threshold === 15) return `${prefix}가 15% 이하입니다. 새 작업보다 진행 중인 작업을 마무리하세요.`;
  return `${prefix}가 5% 이하로 거의 소진되었습니다. 곧 사용이 제한될 수 있습니다.`;
}

function expired(quota, now) {
  return Number.isFinite(quota.resetsAt) && quota.resetsAt <= now;
}

module.exports = { AIQuotaAlertEngine, AIQuotaAlertStore, quotaLevelForRemaining, quotaMessage };
