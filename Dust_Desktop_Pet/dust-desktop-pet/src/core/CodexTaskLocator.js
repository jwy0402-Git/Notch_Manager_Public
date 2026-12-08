"use strict";

const { findTask, enrichContext } = require("./ClaudeTaskLocator");

class CodexTaskLocator {
  resolve(action, context, snapshot) {
    const task = findTask(snapshot, "codex", context);
    if (!task) return null;
    return {
      action: {
        ...action,
        target: action.target || "codex",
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

module.exports = {
  CodexTaskLocator,
};
