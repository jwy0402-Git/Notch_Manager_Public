"use strict";

class ClaudeTaskLocator {
  resolve(action, context, snapshot) {
    const task = findTask(snapshot, "claude", context);
    if (!task) return null;
    return {
      action: {
        ...action,
        target: action.target || "claude",
        taskId: task.taskId,
        sessionId: task.sessionId,
        bundleId: action.bundleId || task.focus?.bundleId,
        appName: action.appName || task.focus?.appName,
        windowTitle: action.windowTitle || task.focus?.windowTitle,
        sourcePath: action.sourcePath || task.focus?.sourcePath,
      },
      context: enrichContext(context, task),
    };
  }
}

function findTask(snapshot, source, context = {}) {
  const tasks = Array.isArray(snapshot && snapshot.tasks) ? snapshot.tasks : [];
  return tasks.find((task) => task.source === source && context.taskId && task.taskId === context.taskId)
    || tasks.find((task) => task.source === source && context.sessionId && task.sessionId === context.sessionId)
    || tasks.find((task) => task.source === source && !task.completed)
    || tasks.find((task) => task.source === source)
    || null;
}

function enrichContext(context, task) {
  return {
    ...context,
    source: task.source,
    taskId: task.taskId,
    sessionId: task.sessionId || context.sessionId || null,
    workspaceId: task.workspaceId || context.workspaceId || null,
    phase: task.phase,
    failurePoint: task.failurePoint,
  };
}

module.exports = {
  ClaudeTaskLocator,
  findTask,
  enrichContext,
};
