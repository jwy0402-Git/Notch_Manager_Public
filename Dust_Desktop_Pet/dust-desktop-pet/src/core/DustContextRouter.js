"use strict";

const { ClaudeTaskLocator } = require("./ClaudeTaskLocator");
const { CodexTaskLocator } = require("./CodexTaskLocator");

class DustContextRouter {
  constructor(options = {}) {
    this.getSnapshot = options.getSnapshot || (() => ({}));
    this.claudeLocator = options.claudeLocator || new ClaudeTaskLocator();
    this.codexLocator = options.codexLocator || new CodexTaskLocator();
  }

  resolve(action, context = {}) {
    const snapshot = this.getSnapshot() || {};
    const source = (context.source || action.target || "").toLowerCase();
    if (source === "claude") {
      return this.claudeLocator.resolve(action, context, snapshot) || { action, context };
    }
    if (source === "codex") {
      return this.codexLocator.resolve(action, context, snapshot) || { action, context };
    }
    if (source === "workspace" || action.operation === "workspaceRestore") {
      return resolveWorkspace(action, context, snapshot);
    }
    return { action, context };
  }
}

function resolveWorkspace(action, context, snapshot) {
  const tasks = Array.isArray(snapshot.tasks) ? snapshot.tasks : [];
  const task = tasks.find((candidate) => context.taskId && candidate.taskId === context.taskId)
    || tasks.find((candidate) => candidate.source === "workspace" && !candidate.completed)
    || tasks.find((candidate) => candidate.source === "workspace")
    || null;
  if (!task) return { action, context };
  const failedItem = task.workspaceContext?.failedItems?.[0] || null;
  return {
    action: {
      ...action,
      taskId: task.taskId,
      workspaceId: task.workspaceId,
      itemId: action.itemId || failedItem?.id || null,
      bundleId: action.bundleId || failedItem?.bundleId || null,
      windowTitle: action.windowTitle || failedItem?.windowTitle || null,
    },
    context: {
      ...context,
      source: "workspace",
      taskId: task.taskId,
      workspaceId: task.workspaceId,
      workspaceContext: task.workspaceContext,
      failurePoint: task.failurePoint,
    },
  };
}

module.exports = {
  DustContextRouter,
};
