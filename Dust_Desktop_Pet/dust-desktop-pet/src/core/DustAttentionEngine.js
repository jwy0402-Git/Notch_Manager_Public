"use strict";

const { priorityScore } = require("./DustActionInbox");

const EXTERNAL_OPEN_TYPES = new Set(["focusWindow", "openPanel", "openApp"]);

class DustAttentionEngine {
  evaluate(input = {}) {
    const snapshot = input.snapshot || {};
    const candidates = [
      ...runtimeCandidates(snapshot, input.runtimeStats || {}),
      ...inboxCandidates(input.inboxItems || []),
      ...queueCandidates(input.queueItems || []),
    ];
    const recommendation = pickHighest(candidates) || nothingUrgent();
    return {
      question: "What needs me?",
      nextQuestion: "What should I do next?",
      recommendation,
      activeItem: recommendation.priority === "Informational" ? null : recommendation,
      candidates: candidates.slice(0, 8),
      generatedAt: Date.now(),
    };
  }

  runtimeActionItems(snapshot = {}, runtimeStats = {}) {
    return runtimeCandidates(snapshot, runtimeStats)
      .filter((item) => priorityScore(item.priority) >= priorityScore("Action Recommended"));
  }
}

function runtimeCandidates(snapshot, runtimeStats) {
  const candidates = [];
  const events = Array.isArray(snapshot.events) ? snapshot.events : [];
  for (const event of events) {
    const candidate = candidateFromEvent(event);
    if (candidate) candidates.push(candidate);
  }
  const memory = memoryCandidate(runtimeStats);
  if (memory) candidates.push(memory);
  return candidates;
}

function inboxCandidates(items) {
  return items.map((item) => ({
    id: item.id,
    source: "action_inbox",
    title: item.title,
    description: item.description,
    priority: item.priority,
    timestamp: item.updatedAt || item.createdAt,
    actionTarget: item.actionTarget || { type: "view", view: "inbox" },
    dedupeKey: item.dedupeKey || `inbox:${item.id}`,
  }));
}

function queueCandidates(items) {
  if (!items.length) return [];
  const item = items[0];
  return [{
    id: item.id,
    source: "handoff_queue",
    title: "Queued work is ready",
    description: item.title,
    priority: "Action Recommended",
    timestamp: item.updatedAt || item.createdAt,
    actionTarget: { type: "view", view: "queue" },
    dedupeKey: `queue:${item.id}`,
  }];
}

function candidateFromEvent(event) {
  if (!event || event.state === "Idle") return null;
  const priority = priorityForEvent(event);
  if (!priority) return null;
  return {
    id: event.taskId || event.sessionId || event.workspaceId || `${event.source}-${event.timestamp}`,
    source: event.source,
    title: titleForEvent(event),
    description: event.message || descriptionForEvent(event),
    priority,
    timestamp: event.timestamp || Date.now(),
    actionTarget: actionTargetForEvent(event),
    dedupeKey: `${event.source}:${event.taskId || event.sessionId || event.workspaceId || event.displayId || event.state}`,
  };
}

function priorityForEvent(event) {
  if (event.state === "Error" || event.severity === "error") return "Critical";
  if (event.state === "Warning" || event.severity === "warning" || event.blocking) return "Attention Needed";
  if (event.state === "Success" && ["claude", "codex"].includes(event.source)) return "Action Recommended";
  if (["Restoring", "Executing", "Planning"].includes(event.state) && event.blocking) return "Action Recommended";
  return null;
}

function titleForEvent(event) {
  if (event.source === "codex" && event.state === "Warning") return "Codex approval required";
  if (event.source === "claude" && event.state === "Warning") return "Claude requires input";
  if (event.source === "workspace" && event.state === "Error") return "Workspace restore failed";
  if (event.source === "display" && ["Warning", "Error"].includes(event.state)) return "Display setup incomplete";
  if (event.source === "claude" && event.state === "Success") return "Claude task completed";
  if (event.source === "codex" && event.state === "Success") return "Codex task completed";
  return event.message || `${sourceName(event.source)} ${event.state}`;
}

function descriptionForEvent(event) {
  return `${sourceName(event.source)} reported ${event.state}`;
}

function actionTargetForEvent(event) {
  const actions = Array.isArray(event.actions) ? event.actions : [];
  return actions.find((action) => action && !EXTERNAL_OPEN_TYPES.has(action.type)) || defaultTarget(event);
}

function defaultTarget(event) {
  if (event.source === "claude" || event.source === "codex") return { type: "view", view: "home" };
  if (event.source === "workspace" || event.source === "display") return { type: "view", view: "inbox" };
  return { type: "view", view: "home" };
}

function memoryCandidate(stats) {
  if (!stats || !stats.memoryThresholdExceeded) return null;
  const memory = Number(stats.dustMemoryMB) || 0;
  const threshold = Number(stats.memoryWarningMB) || 512;
  return {
    id: "dust-runtime-memory",
    source: "dust_runtime",
    title: "Dust memory requires attention",
    description: `${memory} MB RSS exceeds ${threshold} MB · ${stats.suspectedMemoryComponent || "unknown source"}`,
    priority: memory >= threshold * 1.5 ? "Critical" : "Attention Needed",
    timestamp: stats.sampledAt || Date.now(),
    actionTarget: { type: "view", view: "diagnostics" },
    dedupeKey: "dust_runtime:memory",
  };
}

function pickHighest(candidates) {
  return candidates
    .slice()
    .sort((left, right) => {
      const byPriority = priorityScore(right.priority) - priorityScore(left.priority);
      if (byPriority !== 0) return byPriority;
      return (right.timestamp || 0) - (left.timestamp || 0);
    })[0] || null;
}

function nothingUrgent() {
  return {
    id: "nothing-urgent",
    source: "dust",
    title: "Nothing urgent.",
    description: "No approvals, failures, or queued work need attention right now.",
    priority: "Informational",
    timestamp: Date.now(),
    actionTarget: { type: "view", view: "capture" },
  };
}

function sourceName(source) {
  return {
    claude: "Claude Code",
    codex: "Codex",
    workspace: "Workspace Restore",
    display: "Display Preparation",
    dust_runtime: "Dust Runtime",
  }[source] || "Dust";
}

module.exports = {
  DustAttentionEngine,
  runtimeCandidates,
};
