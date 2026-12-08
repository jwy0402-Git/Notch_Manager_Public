"use strict";

class DustTaskTimeline {
  constructor(options = {}) {
    this.maxTransitions = options.maxTransitions || 12;
    this.maxTasks = options.maxTasks || 1000;
    this.tasks = new Map();
  }

  ingest(event) {
    const taskId = stableTaskId(event);
    const existing = this.tasks.get(taskId);
    const task = existing || {
      taskId,
      sessionId: event.sessionId,
      workspaceId: event.workspaceId,
      source: event.source,
      startedAt: event.timestamp,
      updatedAt: event.timestamp,
      state: event.state,
      phase: event.phase,
      message: event.message,
      focus: event.focus,
      workspaceContext: event.workspaceContext,
      failurePoint: null,
      completed: false,
      transitions: [],
    };

    task.sessionId = event.sessionId || task.sessionId;
    task.workspaceId = event.workspaceId || task.workspaceId;
    task.state = event.state;
    task.phase = event.phase || task.phase;
    task.message = event.message || task.message;
    task.updatedAt = event.timestamp;
    task.focus = event.focus || task.focus;
    task.workspaceContext = mergeWorkspaceContext(task.workspaceContext, event.workspaceContext);
    task.completed = event.completed === true;
    if (event.state === "Error" || event.state === "Warning") {
      task.failurePoint = {
        phase: event.phase || task.phase,
        state: event.state,
        message: event.message,
        timestamp: event.timestamp,
      };
    }
    task.transitions = pushTransition(task.transitions, event, this.maxTransitions);
    task.durationMs = Math.max(0, task.updatedAt - task.startedAt);
    this.tasks.set(taskId, task);
    this.pruneTasks();
    return task;
  }

  getTasks() {
    return Array.from(this.tasks.values())
      .sort((left, right) => right.updatedAt - left.updatedAt)
      .map(cloneTask);
  }

  getTask(match = {}) {
    return this.getTasks().find((task) => {
      if (match.taskId && task.taskId === match.taskId) return true;
      if (match.sessionId && task.sessionId === match.sessionId) return true;
      if (match.workspaceId && task.workspaceId === match.workspaceId) return true;
      return false;
    }) || null;
  }

  size() {
    return this.tasks.size;
  }

  pruneTasks() {
    if (this.tasks.size <= this.maxTasks) return;
    const stale = Array.from(this.tasks.values())
      .sort((left, right) => left.updatedAt - right.updatedAt)
      .slice(0, this.tasks.size - this.maxTasks);
    for (const task of stale) this.tasks.delete(task.taskId);
  }
}

function stableTaskId(event) {
  return event.taskId
    || event.sessionId
    || event.workspaceId
    || event.displayId
    || `${event.source}:global`;
}

function pushTransition(transitions, event, maxTransitions) {
  const next = transitions.concat({
    source: event.source,
    state: event.state,
    phase: event.phase,
    message: event.message,
    timestamp: event.timestamp,
  });
  return next.slice(Math.max(0, next.length - maxTransitions));
}

function mergeWorkspaceContext(previous, next) {
  if (!previous) return next || null;
  if (!next) return previous;
  return {
    name: next.name || previous.name,
    items: next.items && next.items.length ? next.items : previous.items,
    failedItems: next.failedItems && next.failedItems.length ? next.failedItems : previous.failedItems,
  };
}

function cloneTask(task) {
  return {
    ...task,
    focus: task.focus ? { ...task.focus } : null,
    workspaceContext: task.workspaceContext ? {
      ...task.workspaceContext,
      items: task.workspaceContext.items.slice(),
      failedItems: task.workspaceContext.failedItems.slice(),
    } : null,
    failurePoint: task.failurePoint ? { ...task.failurePoint } : null,
    transitions: task.transitions.slice(),
  };
}

module.exports = {
  DustTaskTimeline,
  stableTaskId,
};
