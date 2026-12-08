"use strict";

class DisplayObserver {
  start(emit) {
    this.emit = emit;
  }

  stop() {
    this.emit = null;
  }

  ingest(raw) {
    const event = mapDisplayEvent(raw);
    if (event && this.emit) this.emit(event);
    return event;
  }
}

function mapDisplayEvent(raw = {}) {
  const name = raw.event || raw.phase || raw.name;
  const base = {
    source: "display",
    taskId: raw.taskId || raw.displayId || raw.screen || "display:preparation",
    displayId: raw.displayId || raw.screen || "",
    message: raw.message || messageForDisplayEvent(name),
  };

  switch (name) {
  case "display-monitoring":
  case "display-changed":
    return { ...base, state: "Monitoring", phase: "Running", ttlMs: 4000 };
  case "prepare-start":
  case "prepare-progress":
    return { ...base, state: "Planning", phase: "Prepare", ttlMs: null };
  case "prepare-success":
    return { ...base, state: "Success", phase: "Complete", severity: "success", ttlMs: 2500 };
  case "prepare-warning":
    return { ...base, state: "Warning", phase: "Failed", severity: "warning", blocking: true, ttlMs: 6000 };
  case "prepare-error":
    return { ...base, state: "Error", phase: "Failed", severity: "error", blocking: true, ttlMs: 6000 };
  default:
    return null;
  }
}

function messageForDisplayEvent(name) {
  return {
    "display-monitoring": "Display is being monitored",
    "display-changed": "Display layout changed",
    "prepare-start": "Display preparation started",
    "prepare-progress": "Display preparation in progress",
    "prepare-success": "Display is ready",
    "prepare-warning": "Display preparation warning",
    "prepare-error": "Display preparation failed",
  }[name] || "Display event";
}

module.exports = {
  DisplayObserver,
  mapDisplayEvent,
};
