"use strict";

// 버블을 만드는 상태. 기존(Success/Warning/Error)에 더해 복원 시작(Restoring)도 포함한다.
const BUBBLE_STATES = new Set(["Restoring", "Success", "Warning", "Error"]);
const TTL_BY_SEVERITY = Object.freeze({
  info: 5000,
  success: 5000,
  warning: 10000,
  error: 15000,
});

class DustBubbleSystem {
  constructor(options = {}) {
    this.now = typeof options.now === "function" ? options.now : Date.now;
    this.maxItems = options.maxItems || 3;
    this.historyMaxItems = options.historyMaxItems || 50;
    this.items = [];
    this.history = [];
  }

  update(snapshot) {
    this.pruneExpired();
    if (!snapshot || !BUBBLE_STATES.has(snapshot.state)) {
      return this.items;
    }
    const scenario = snapshot.scenario || classifyScenario(snapshot.source, snapshot.state, snapshot.message);
    const severity = snapshot.severity || severityForScenario(scenario);
    const eventAt = snapshot.updatedAt || this.now();
    const createdAt = this.now();
    const item = {
      id: `${snapshot.source}:${eventAt}:${snapshot.state}:${scenario}`,
      scenario,
      state: snapshot.state,
      severity,
      quotaLevel: snapshot.quotaLevel || null,
      threshold: snapshot.threshold || null,
      message: snapshot.message || messageForScenario(scenario),
      source: snapshot.source,
      taskId: snapshot.lastEvent ? snapshot.lastEvent.taskId : null,
      sessionId: snapshot.lastEvent ? snapshot.lastEvent.sessionId : null,
      workspaceId: snapshot.lastEvent ? snapshot.lastEvent.workspaceId : null,
      actions: Array.isArray(snapshot.lastEvent && snapshot.lastEvent.actions)
        ? snapshot.lastEvent.actions
        : [],
      createdAt,
      eventAt,
      expiresAt: createdAt + ttlForSeverity(severity),
    };
    item.signature = bubbleSignature(item);
    if (this.isDuplicate(item)) return this.items;

    this.items = [item, ...this.items.filter((existing) => existing.id !== item.id)]
      .slice(0, this.maxItems);
    this.recordHistory(item);
    return this.items;
  }

  getItems() {
    this.pruneExpired();
    return this.items;
  }

  dismiss(id) {
    this.items = this.items.filter((item) => item.id !== id);
    return this.items;
  }

  pruneExpired() {
    const now = this.now();
    this.items = this.items.filter((item) => !item.expiresAt || item.expiresAt > now);
    return this.items;
  }

  nextExpiryDelay() {
    this.pruneExpired();
    const now = this.now();
    const next = this.items
      .map((item) => item.expiresAt)
      .filter((value) => Number.isFinite(value) && value > now)
      .sort((left, right) => left - right)[0];
    return next ? Math.max(1, next - now) : null;
  }

  getStats() {
    this.pruneExpired();
    return {
      visibleCount: this.items.length,
      historySize: this.history.length,
    };
  }

  isDuplicate(item) {
    return this.items.some((existing) => existing.signature === item.signature)
      || this.history.some((existing) => existing.signature === item.signature);
  }

  recordHistory(item) {
    this.history = [
      { signature: item.signature, id: item.id, createdAt: item.createdAt },
      ...this.history.filter((existing) => existing.signature !== item.signature),
    ].slice(0, this.historyMaxItems);
  }
}

function ttlForSeverity(severity) {
  return TTL_BY_SEVERITY[String(severity || "info").toLowerCase()] || TTL_BY_SEVERITY.info;
}

function bubbleSignature(item) {
  return [
    item.source || "system",
    item.taskId || item.sessionId || item.workspaceId || "global",
    item.state || "Idle",
    item.scenario || "generic",
    item.message || "",
  ].join(":");
}

// (source, state) → 시나리오 분류. notch가 보내는 복원 이벤트는 source="notch"이므로
// 메시지 키워드로 복원 여부를 추가 판별한다.
function classifyScenario(source, state, message = "") {
  const src = String(source || "").toLowerCase();
  const looksRestore = src === "workspace" || /restore|workspace|복원|작업\s*공간/i.test(message || "");

  if (src === "display" && (state === "Error" || state === "Warning")) return "display-failed";
  if (src === "claude" && state === "Warning") return "claude-waiting";
  if (src === "codex" && state === "Warning") return "codex-waiting";

  if (looksRestore) {
    if (state === "Restoring") return "restore-started";
    if (state === "Success") return "restore-completed";
    if (state === "Error") return "restore-failed";
  }
  return "generic";
}

function severityForScenario(scenario) {
  return {
    "restore-started": "info",
    "restore-completed": "success",
    "restore-failed": "error",
    "display-failed": "error",
    "claude-waiting": "warning",
    "codex-waiting": "warning",
  }[scenario] || "info";
}

function messageForScenario(scenario) {
  return {
    "restore-started": "작업 공간 복원을 시작했습니다",
    "restore-completed": "작업 공간 복원이 완료됐습니다",
    "restore-failed": "작업 공간 복원에 실패했습니다",
    "display-failed": "디스플레이 준비에 실패했습니다",
    "claude-waiting": "Claude가 입력을 기다리고 있습니다",
    "codex-waiting": "Codex가 입력을 기다리고 있습니다",
    generic: "확인이 필요합니다",
  }[scenario] || "";
}

module.exports = {
  DustBubbleSystem,
  classifyScenario,
  ttlForSeverity,
};
