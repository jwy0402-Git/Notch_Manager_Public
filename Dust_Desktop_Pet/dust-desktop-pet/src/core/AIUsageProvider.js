"use strict";

const DAY_MS = 24 * 60 * 60 * 1000;

class AIUsageProvider {
  constructor(options = {}) {
    this.now = typeof options.now === "function" ? options.now : Date.now;
    this.sources = options.sources || [];
    this.retentionMs = options.retentionMs || DAY_MS;
  }

  summary(snapshot = {}, settings = {}) {
    const automatic = this.readSources();
    return {
      claude: this.usageForTool("claude", automatic.claude, snapshot, settings),
      codex: this.usageForTool("codex", automatic.codex, snapshot, settings),
      updatedAt: this.now(),
    };
  }

  readSources() {
    return this.sources.reduce((result, source) => {
      let value = {};
      try { value = source.read() || {}; } catch (_error) { /* source isolation */ }
      for (const tool of ["claude", "codex"]) {
        if (Array.isArray(value[tool])) result[tool].push(...value[tool]);
      }
      return result;
    }, { claude: [], codex: [] });
  }

  usageForTool(tool, items = [], snapshot = {}, settings = {}) {
    const cutoff = this.now() - this.retentionMs;
    const candidates = dedupeSessions(items)
      .filter((item) => Number(item.updatedAt) >= cutoff)
      .sort((left, right) => right.updatedAt - left.updatedAt)
      .map((item) => decorateSession(item, this.now()));
    const quota = latestQuota(candidates, this.now()) || manualQuota(settings, tool, this.now());
    const sessions = candidates.filter((item) => item.quotaOnly !== true);
    const activity = activityForTool(tool, snapshot);
    const primary = quota.fiveHour || quota.sevenDay;
    return {
      tool,
      sessions,
      quota,
      activityState: activity.state,
      activityDetail: activity.detail,
      usagePercent: primary?.usedPercent ?? null,
      remainingPercent: primary?.remainingPercent ?? null,
      remainingEstimate: primary ? `${Math.round(primary.remainingPercent)}% remaining` : "Unavailable",
      resetAt: primary?.resetsAt ?? null,
      resetCountdownMs: primary?.resetsAt ? Math.max(0, primary.resetsAt - this.now()) : null,
      resetCountdown: primary?.resetsAt ? formatCountdown(primary.resetsAt - this.now()) : "Unavailable",
      source: primary?.source || "unavailable",
      confidence: primary?.confidence ?? activity.confidence,
    };
  }
}

class ManualQuotaUsageProvider extends AIUsageProvider {
  constructor(options = {}) {
    super({ ...options, sources: [] });
  }
}

function latestQuota(sessions, now) {
  const fiveHour = bestCurrentWindow(sessions, "fiveHour", now);
  const sevenDay = bestCurrentWindow(sessions, "sevenDay", now);
  const additionalWindows = bestAdditionalWindows(sessions, now);
  return fiveHour || sevenDay || additionalWindows.length
    ? { fiveHour, sevenDay, additionalWindows }
    : null;
}

function bestCurrentWindow(sessions, windowName, now) {
  const candidates = sessions.map((source) => ({
    source,
    window: currentWindow(source.quota?.[windowName], now),
    priority: Number(source.quotaPriority || 0),
  })).filter((candidate) => candidate.window);
  const selected = selectCandidate(candidates);
  return selected ? enrichWindow(selected.window, selected.source) : null;
}

function bestAdditionalWindows(sessions, now) {
  const ids = new Set(sessions.flatMap((source) =>
    (source.quota?.additionalWindows || []).map((item) => item.id)));
  return [...ids].flatMap((id) => {
    const candidates = sessions.flatMap((source) => {
      const item = (source.quota?.additionalWindows || []).find((value) => value.id === id);
      const window = currentWindow(item?.window, now);
      return window ? [{ source, item, window, priority: Number(source.quotaPriority || 0) }] : [];
    });
    const selected = selectCandidate(candidates);
    if (!selected) return [];
    return [{
      id,
      label: selected.item.label || id,
      window: enrichWindow(selected.window, selected.source),
    }];
  });
}

// 창 앵커(resetsAt) 비교 시 반올림 오차를 흡수하는 허용치.
const ANCHOR_TOLERANCE_MS = 60000;

function selectCandidate(candidates) {
  if (candidates.length === 0) return null;
  const priority = Math.max(...candidates.map((candidate) => candidate.priority));
  const eligible = candidates.filter((candidate) => candidate.priority === priority);
  const preferred = preferFresh(withinLatestAnchor(eligible));
  return preferred.reduce((best, candidate) => {
    if (!best) return candidate;
    const usageDelta = windowUsedPercent(candidate.window) - windowUsedPercent(best.window);
    if (usageDelta !== 0) return usageDelta > 0 ? candidate : best;
    return observedTimestamp(candidate) > observedTimestamp(best) ? candidate : best;
  }, null);
}

// 요금제 변경 등으로 창 앵커가 재설정되면 옛 창(resetsAt이 아직 미래)과 새 창이 함께 관측된다.
// 5시간 창은 재설정될수록 resetsAt이 뒤로 밀리므로 최댓값이 곧 현재 창이다.
function withinLatestAnchor(candidates) {
  const anchors = candidates
    .map((candidate) => Number(candidate.window.resetsAt))
    .filter((value) => Number.isFinite(value));
  if (anchors.length === 0) return candidates;
  const latest = Math.max(...anchors);
  return candidates.filter((candidate) => {
    const resetsAt = Number(candidate.window.resetsAt);
    return !Number.isFinite(resetsAt) || resetsAt >= latest - ANCHOR_TOLERANCE_MS;
  });
}

// 한도 기준이 바뀌면(Pro→Max 등) 같은 창 안에서도 사용률이 하향 조정된다.
// 신선한 관측값이 하나라도 있으면 오래된 관측값이 "높은 값 우선" 규칙으로 이기지 못하게 한다.
// 전부 오래됐을 때는 표시가 비지 않도록 후보를 그대로 둔다.
function preferFresh(candidates) {
  const fresh = candidates.filter((candidate) => candidate.window.stale !== true);
  return fresh.length > 0 ? fresh : candidates;
}

// 창 단위 관측 시각을 우선한다. 세션 단위 시각(quotaTimestamp)과 섞지 않기 위함.
function observedTimestamp(candidate) {
  const observedAt = Number(candidate.window.observedAt);
  return Number.isFinite(observedAt) ? observedAt : quotaTimestamp(candidate.source);
}

function windowUsedPercent(window) {
  if (Number.isFinite(window.usedPercent)) return window.usedPercent;
  if (Number.isFinite(window.remainingPercent)) return 100 - window.remainingPercent;
  return -1;
}

function quotaTimestamp(source) {
  return Number(source.quotaUpdatedAt || source.updatedAt || 0);
}

function currentWindow(window, now) {
  if (!window) return null;
  if (Number.isFinite(window.expiresAt) && window.expiresAt <= now) return null;
  if (Number.isFinite(window.resetsAt) && window.resetsAt <= now) return null;
  // freshForMs: 소스별 신선 기준(예: claude statusline 5분, codex 폴링 기본 30초).
  const freshForMs = Number.isFinite(window.freshForMs) ? window.freshForMs : 30000;
  const stale = window.stale === true
    || (Number.isFinite(window.observedAt) && now - window.observedAt > freshForMs);
  return stale === window.stale ? window : { ...window, stale };
}

function enrichWindow(window, session) {
  if (!window) return null;
  return { ...window, source: session.source, confidence: session.confidence };
}

function manualQuota(settings, tool, now) {
  const manual = settings?.aiUsageManual?.[tool] || {};
  if (!Number.isFinite(manual.remainingPercent)) return { fiveHour: null, sevenDay: null };
  const remainingPercent = clamp(manual.remainingPercent, 0, 100);
  return {
    fiveHour: {
      usedPercent: 100 - remainingPercent,
      remainingPercent,
      resetsAt: Number.isFinite(manual.resetAt) && manual.resetAt > 0 ? manual.resetAt : null,
      windowMinutes: null,
      source: "manual",
      confidence: 0.4,
    },
    sevenDay: null,
    additionalWindows: [],
    updatedAt: now,
  };
}

function dedupeSessions(items) {
  const byId = new Map();
  for (const item of items) {
    if (!item || !item.sessionId) continue;
    const current = byId.get(item.sessionId);
    if (!current || Number(item.updatedAt) > Number(current.updatedAt)) byId.set(item.sessionId, item);
  }
  return [...byId.values()];
}

function decorateSession(item, now) {
  const ageMs = Math.max(0, now - Number(item.updatedAt || 0));
  return {
    ...item,
    status: ageMs < 2 * 60 * 1000 ? "active" : "recent",
    stale: ageMs > 5 * 60 * 1000,
    ageMs,
  };
}

function activityForTool(tool, snapshot = {}) {
  const events = Array.isArray(snapshot.events) ? snapshot.events.filter((event) => event.source === tool) : [];
  const diagnostics = snapshot.observerDiagnostics?.[tool] || {};
  const latest = events.reduce((current, next) => !current || (next.timestamp || 0) > (current.timestamp || 0) ? next : current, null);
  if (latest) return activityFromState(latest.state, latest.message || latest.phase || latest.state, 0.9);
  if (diagnostics.lastState) return activityFromState(diagnostics.lastState, diagnostics.lastMessage || diagnostics.visibilityReason, 0.75);
  if (diagnostics.processRunning) return { state: "Monitoring", detail: diagnostics.visibilityReason || `${tool} process detected`, confidence: 0.45 };
  if (diagnostics.eventStreamActive) return { state: "Idle", detail: diagnostics.visibilityReason || `${tool} stream available`, confidence: 0.55 };
  return { state: "Waiting", detail: `Waiting for ${tool} activity`, confidence: 0.2 };
}

function activityFromState(state, detail, confidence) {
  if (["Executing", "Restoring"].includes(state)) return { state: "Executing", detail, confidence };
  if (["Planning", "Listening", "Warning"].includes(state)) return { state: "Thinking", detail, confidence };
  if (state === "Error") return { state: "Needs Attention", detail, confidence };
  if (state === "Success") return { state: "Idle", detail, confidence };
  return { state: state || "Idle", detail: detail || "Idle", confidence };
}

function formatCountdown(ms) {
  if (ms <= 0) return "Reset due";
  const totalMinutes = Math.ceil(ms / 60000);
  const days = Math.floor(totalMinutes / 1440);
  const hours = Math.floor((totalMinutes % 1440) / 60);
  const minutes = totalMinutes % 60;
  if (days > 0) return `${days}d ${hours}h`;
  if (hours > 0) return `${hours}h ${minutes}m`;
  return `${minutes}m`;
}

function clamp(value, min, max) { return Math.min(max, Math.max(min, value)); }

module.exports = { AIUsageProvider, ManualQuotaUsageProvider, activityForTool, formatCountdown };
