"use strict";

class WorkspaceObserver {
  start(emit) {
    this.emit = emit;
  }

  stop() {
    this.emit = null;
  }

  ingest(raw) {
    const event = mapWorkspaceEvent(raw);
    if (event && this.emit) this.emit(event);
    return event;
  }
}

function mapWorkspaceEvent(raw = {}) {
  const phase = raw.phase || raw.event || raw.name;
  const base = {
    source: "workspace",
    taskId: raw.taskId || raw.workspaceId || raw.path || raw.cwd || "workspace:restore",
    workspaceId: raw.workspaceId || raw.path || raw.cwd || "",
    workspaceContext: raw.workspaceContext || null,
    message: raw.message || messageForWorkspacePhase(phase),
  };

  switch (phase) {
  case "restore-start":
  case "restore-progress":
    return { ...base, state: "Restoring", phase: "Restore", ttlMs: null };
  case "restore-success":
    return { ...base, state: "Success", phase: "Complete", severity: "success", ttlMs: 2500 };
  case "restore-warning":
    return { ...base, state: "Warning", phase: "Failed", severity: "warning", blocking: true, ttlMs: 6000 };
  case "restore-error":
    return { ...base, state: "Error", phase: "Failed", severity: "error", blocking: true, ttlMs: 6000 };
  case "monitoring":
    return { ...base, state: "Monitoring", phase: "Running", ttlMs: null };
  default:
    return null;
  }
}

function messageForWorkspacePhase(phase) {
  return {
    "restore-start": "Workspace restore started",
    "restore-progress": "Workspace restore in progress",
    "restore-success": "Workspace restored",
    "restore-warning": "Workspace restore warning",
    "restore-error": "Workspace restore failed",
    monitoring: "Workspace is being monitored",
  }[phase] || "Workspace event";
}

module.exports = {
  WorkspaceObserver,
  mapWorkspaceEvent,
};
