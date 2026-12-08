"use strict";

const EventEmitter = require("events");
const { normalizeDustEvent } = require("./DustRuntimeEvent");
const { DustTaskTimeline } = require("./DustTaskTimeline");

const STATE_PRIORITY = Object.freeze({
  Sleep: 0,
  Idle: 1,
  Monitoring: 2,
  Success: 3,
  Listening: 4,
  Planning: 5,
  Executing: 6,
  Restoring: 7,
  Warning: 8,
  Error: 9,
});

const TRANSIENT_STATES = new Set(["Success", "Warning", "Error", "Listening"]);

class DustStateMachine extends EventEmitter {
  constructor(options = {}) {
    super();
    this.now = typeof options.now === "function" ? options.now : Date.now;
    this.idleState = options.idleState || "Idle";
    this.maxActiveEvents = options.maxActiveEvents || 500;
    this.activeEvents = new Map();
    this.timeline = options.timeline || new DustTaskTimeline(options.timelineOptions || options);
    this.current = this.buildSnapshot();
    this.timer = null;
  }

  apply(input) {
    const event = normalizeDustEvent(input, { now: this.now });
    this.timeline.ingest(event);
    const key = eventKey(event);
    const expiresAt = event.ttlMs === null ? null : event.timestamp + event.ttlMs;
    this.activeEvents.set(key, { event, expiresAt });
    this.pruneActiveEvents();
    this.recompute();
    return event;
  }

  clear(source, sessionId = null) {
    let removed = 0;
    for (const [key, entry] of this.activeEvents.entries()) {
      if (entry.event.source !== source) continue;
      if (sessionId && entry.event.sessionId !== sessionId) continue;
      this.activeEvents.delete(key);
      removed += 1;
    }
    if (removed > 0) this.recompute();
    return removed;
  }

  getSnapshot() {
    return this.current;
  }

  dispose() {
    if (this.timer) clearTimeout(this.timer);
    this.timer = null;
    this.removeAllListeners();
  }

  recompute() {
    this.dropExpired();
    const snapshot = this.buildSnapshot();
    const changed = snapshot.state !== this.current.state
      || snapshot.message !== this.current.message
      || snapshot.source !== this.current.source
      || snapshot.events.length !== this.current.events.length;
    this.current = snapshot;
    this.scheduleExpiry();
    if (changed) this.emit("snapshot", snapshot);
    return snapshot;
  }

  dropExpired() {
    const now = this.now();
    for (const [key, entry] of this.activeEvents.entries()) {
      if (entry.expiresAt !== null && entry.expiresAt <= now) {
        this.activeEvents.delete(key);
      }
    }
  }

  pruneActiveEvents() {
    if (this.activeEvents.size <= this.maxActiveEvents) return;
    const stale = Array.from(this.activeEvents.entries())
      .sort((left, right) => left[1].event.timestamp - right[1].event.timestamp)
      .slice(0, this.activeEvents.size - this.maxActiveEvents);
    for (const [key] of stale) this.activeEvents.delete(key);
  }

  buildSnapshot() {
    const entries = Array.from(this.activeEvents.values())
      .map((entry) => entry.event)
      .sort(compareDustEvents);
    const top = entries[0] || null;
    const blockingEvent = entries.find((event) => event.blocking || event.state === "Warning" || event.state === "Error") || null;
    const completionEvent = entries.find((event) => event.completed || event.state === "Success") || null;
    const activeTasks = entries.filter(isActiveTask);
    const tasks = this.timeline.getTasks();
    return {
      state: top ? top.state : this.idleState,
      source: top ? top.source : "system",
      severity: top ? top.severity : "info",
      message: top ? top.message : "",
      detail: top ? top.detail : "",
      updatedAt: top ? top.timestamp : this.now(),
      visualHint: top ? top.state.toLowerCase() : this.idleState.toLowerCase(),
      events: entries,
      sessions: entries.filter((event) => event.sessionId),
      activeTaskCount: Math.max(activeTasks.length, tasks.filter((task) => !task.completed).length),
      lastEvent: entries[0] || null,
      tasks,
      taskTimeline: tasks.slice(0, 4),
      runtime: {
        observerCount: 0,
        activeEventCacheSize: this.activeEvents.size,
        timelineSize: this.timeline.size(),
      },
      blockingState: blockingEvent ? {
        source: blockingEvent.source,
        state: blockingEvent.state,
        message: blockingEvent.message,
        taskId: blockingEvent.taskId,
        sessionId: blockingEvent.sessionId,
        workspaceId: blockingEvent.workspaceId,
        actions: blockingEvent.actions,
      } : null,
      completionState: completionEvent ? {
        source: completionEvent.source,
        state: completionEvent.state,
        message: completionEvent.message,
        taskId: completionEvent.taskId,
        sessionId: completionEvent.sessionId,
        workspaceId: completionEvent.workspaceId,
        actions: completionEvent.actions,
      } : null,
    };
  }

  scheduleExpiry() {
    if (this.timer) clearTimeout(this.timer);
    this.timer = null;
    const now = this.now();
    const expiries = Array.from(this.activeEvents.values())
      .map((entry) => entry.expiresAt)
      .filter((value) => value !== null && value > now);
    if (expiries.length === 0) return;
    const delay = Math.max(1, Math.min(...expiries) - now);
    this.timer = setTimeout(() => this.recompute(), delay);
    if (typeof this.timer.unref === "function") this.timer.unref();
  }
}

function compareDustEvents(left, right) {
  const byPriority = (STATE_PRIORITY[right.state] || 0) - (STATE_PRIORITY[left.state] || 0);
  if (byPriority !== 0) return byPriority;
  const leftTransient = TRANSIENT_STATES.has(left.state) ? 1 : 0;
  const rightTransient = TRANSIENT_STATES.has(right.state) ? 1 : 0;
  if (rightTransient !== leftTransient) return rightTransient - leftTransient;
  return right.timestamp - left.timestamp;
}

function eventKey(event) {
  return [event.source, event.taskId || event.sessionId || event.workspaceId || event.displayId || "global", event.state].join(":");
}

function isActiveTask(event) {
  if (!event) return false;
  if (event.completed) return false;
  return ["Listening", "Planning", "Executing", "Restoring", "Monitoring", "Warning", "Error"].includes(event.state);
}

module.exports = {
  DustStateMachine,
  STATE_PRIORITY,
};
