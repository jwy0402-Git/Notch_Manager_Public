"use strict";

const DUST_STATES = Object.freeze([
  "Sleep",
  "Idle",
  "Listening",
  "Planning",
  "Executing",
  "Restoring",
  "Monitoring",
  "Success",
  "Warning",
  "Error",
]);

const STATE_SET = new Set(DUST_STATES);
const SOURCES = Object.freeze(["notch", "claude", "codex", "workspace", "display", "system"]);
const SOURCE_SET = new Set(SOURCES);
const SEVERITIES = Object.freeze(["info", "success", "warning", "error"]);
const SEVERITY_SET = new Set(SEVERITIES);
const ACTION_TYPES = Object.freeze(["focusWindow", "openApp", "openPanel", "retryOperation", "revealSource"]);
const ACTION_SET = new Set(ACTION_TYPES);
const PHASES = Object.freeze(["Plan", "Analyze", "Edit", "Build", "Test", "Restore", "Prepare", "Running", "Complete", "Failed"]);
const PHASE_SET = new Set(PHASES);

function normalizeDustEvent(input, options = {}) {
  if (!input || typeof input !== "object") {
    throw new Error("dust event must be an object");
  }

  const state = String(input.state || "").trim();
  if (!STATE_SET.has(state)) {
    throw new Error(`unknown Dust state: ${state || "<empty>"}`);
  }

  const source = String(input.source || "system").trim().toLowerCase();
  if (!SOURCE_SET.has(source)) {
    throw new Error(`unknown Dust source: ${source || "<empty>"}`);
  }

  const severity = normalizeSeverity(input.severity, state);
  const timestamp = normalizeTimestamp(input.timestamp, options.now);
  const ttlMs = normalizeTtl(input.ttlMs, state);

  const explicitActions = normalizeActions(input.actions);
  const event = {
    type: input.type === "dust.event" ? "dust.event" : "dust.event",
    source,
    state,
    severity,
    message: clampString(input.message, 160),
    detail: clampString(input.detail, 280),
    ttlMs,
    timestamp,
    sessionId: optionalString(input.sessionId, 96),
    workspaceId: optionalString(input.workspaceId, 160),
    displayId: optionalString(input.displayId, 96),
    taskId: optionalString(input.taskId, 120),
    phase: normalizePhase(input.phase, state),
    focus: normalizeFocus(input.focus),
    workspaceContext: normalizeWorkspaceContext(input.workspaceContext),
    blocking: input.blocking === true,
    completed: input.completed === true || state === "Success",
    actions: explicitActions,
  };
  if (event.actions.length === 0) {
    event.actions = defaultActionsForEvent(event);
  }
  return event;
}

function normalizeSeverity(value, state) {
  const fallback = state === "Error" ? "error" : state === "Warning" ? "warning" : state === "Success" ? "success" : "info";
  const severity = String(value || fallback).trim().toLowerCase();
  return SEVERITY_SET.has(severity) ? severity : fallback;
}

function normalizeTimestamp(value, nowFn) {
  const now = typeof nowFn === "function" ? nowFn() : Date.now();
  const timestamp = Number(value);
  return Number.isFinite(timestamp) && timestamp > 0 ? timestamp : now;
}

function normalizeTtl(value, state) {
  if (value === null) return null;
  const ttl = Number(value);
  if (Number.isFinite(ttl) && ttl >= 0) return Math.min(Math.trunc(ttl), 60 * 60 * 1000);
  if (state === "Success") return 2500;
  if (state === "Warning" || state === "Error") return 6000;
  if (state === "Listening") return 4000;
  return null;
}

function clampString(value, maxLength) {
  if (typeof value !== "string") return "";
  const text = value.replace(/\s+/g, " ").trim();
  return text.length > maxLength ? text.slice(0, maxLength) : text;
}

function optionalString(value, maxLength) {
  const text = clampString(value, maxLength);
  return text || null;
}

function normalizeActions(value) {
  if (!Array.isArray(value)) return [];
  return value
    .map(normalizeAction)
    .filter(Boolean)
    .slice(0, 4);
}

function normalizeAction(input) {
  if (!input || typeof input !== "object") return null;
  const type = String(input.type || "").trim();
  if (!ACTION_SET.has(type)) return null;
  const label = clampString(input.label, 48) || defaultActionLabel(type);
  return {
    id: optionalString(input.id, 96) || `${type}:${label}`,
    type,
    label,
    target: optionalString(input.target, 160),
    bundleId: optionalString(input.bundleId, 160),
    panel: optionalString(input.panel, 80),
    operation: optionalString(input.operation, 120),
    sourcePath: optionalString(input.sourcePath, 500),
    sessionId: optionalString(input.sessionId, 96),
    taskId: optionalString(input.taskId, 120),
    workspaceId: optionalString(input.workspaceId, 160),
    itemId: optionalString(input.itemId, 160),
    windowTitle: optionalString(input.windowTitle, 220),
    appName: optionalString(input.appName, 120),
  };
}

function defaultActionLabel(type) {
  return {
    focusWindow: "Open",
    openApp: "Open App",
    openPanel: "Open Panel",
    retryOperation: "Retry",
    revealSource: "Reveal",
  }[type] || "Open";
}

function defaultActionsForEvent(event) {
  if (!["Warning", "Error", "Success"].includes(event.state)) return [];
  if (event.source === "workspace") {
    return [
      normalizeAction({ type: "retryOperation", label: "Retry", operation: "workspaceRestore" }),
    ];
  }
  if (event.source === "display") {
    return [
      normalizeAction({ type: "retryOperation", label: "Retry", operation: "displayPreparation" }),
    ];
  }
  return [];
}

function normalizePhase(value, state) {
  const phase = optionalString(value, 40);
  if (phase && PHASE_SET.has(phase)) return phase;
  if (state === "Planning") return "Plan";
  if (state === "Executing") return "Running";
  if (state === "Restoring") return "Restore";
  if (state === "Monitoring") return "Running";
  if (state === "Success") return "Complete";
  if (state === "Warning" || state === "Error") return "Failed";
  return null;
}

function normalizeFocus(value) {
  if (!value || typeof value !== "object") return null;
  return {
    bundleId: optionalString(value.bundleId, 160),
    appName: optionalString(value.appName, 120),
    windowTitle: optionalString(value.windowTitle, 220),
    sourcePath: optionalString(value.sourcePath, 500),
    terminalId: optionalString(value.terminalId, 120),
  };
}

function normalizeWorkspaceContext(value) {
  if (!value || typeof value !== "object") return null;
  return {
    name: optionalString(value.name, 160),
    items: normalizeWorkspaceItems(value.items),
    failedItems: normalizeWorkspaceItems(value.failedItems),
  };
}

function normalizeWorkspaceItems(value) {
  if (!Array.isArray(value)) return [];
  return value.map((item) => {
    if (typeof item === "string") return { id: item, name: clampString(item, 120), bundleId: null };
    if (!item || typeof item !== "object") return null;
    const name = clampString(item.name || item.title || item.id, 120);
    if (!name) return null;
    return {
      id: optionalString(item.id, 160) || name,
      name,
      bundleId: optionalString(item.bundleId, 160),
      windowTitle: optionalString(item.windowTitle, 220),
    };
  }).filter(Boolean).slice(0, 12);
}

module.exports = {
  DUST_STATES,
  SOURCES,
  ACTION_TYPES,
  PHASES,
  normalizeDustEvent,
  normalizeActions,
  defaultActionsForEvent,
};
