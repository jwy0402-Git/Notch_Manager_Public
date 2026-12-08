"use strict";

class DustHUD {
  build(snapshot) {
    const events = Array.isArray(snapshot && snapshot.events) ? snapshot.events : [];
    const visible = events.slice(0, 4).map((event) => ({
      source: event.source,
      state: event.state,
      message: event.message,
      sessionId: event.sessionId,
      taskId: event.taskId,
      workspaceId: event.workspaceId,
      severity: event.severity,
      actions: event.actions,
      updatedAt: event.timestamp,
    }));
    return {
      state: snapshot.state,
      source: snapshot.source,
      message: snapshot.message,
      activeTaskCount: snapshot.activeTaskCount || 0,
      blockingState: snapshot.blockingState,
      completionState: snapshot.completionState,
      taskTimeline: Array.isArray(snapshot.taskTimeline) ? snapshot.taskTimeline : [],
      visible,
      hiddenCount: Math.max(0, events.length - visible.length),
    };
  }
}

module.exports = {
  DustHUD,
};
