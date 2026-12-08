"use strict";

const os = require("os");
const path = require("path");
const { JsonlTailSource } = require("./JsonlTailSource");
const { ProcessProbe } = require("./ProcessProbe");

const PROBE_QUIET_MS = 12000;

class ClaudeObserver {
  constructor(options = {}) {
    this.now = options.now || Date.now;
    this.eventsPath = options.eventsPath
      || process.env.DUST_CLAUDE_EVENTS
      || path.join(os.homedir(), ".dust", "claude-events.jsonl");
    this.probePattern = options.probePattern || process.env.DUST_CLAUDE_PROCESS || "claude";
    this.enableProbe = options.enableProbe !== false;
    this.tail = options.tail || null;
    this.probe = options.probe || null;
    this.lastRealEventAt = 0;
    this.rawObjectCount = 0;
    this.parsedEventCount = 0;
    this.sessionIds = new Set();
    this.lastRawAt = 0;
    this.lastParsedAt = 0;
    this.lastEventName = null;
    this.lastState = null;
    this.lastMessage = "";
    this.lastProcessRunning = false;
    this.lastProcessCount = 0;
    this.emit = null;
  }

  start(emit) {
    this.emit = emit;
    this.tail = this.tail || new JsonlTailSource(this.eventsPath, { onObject: (raw) => this.ingest(raw) });
    this.tail.start();
    if (this.enableProbe) {
      this.probe = this.probe || new ProcessProbe({ pattern: this.probePattern, onResult: (r, c) => this.onProbe(r, c) });
      this.probe.start();
    }
  }

  stop() {
    if (this.tail) this.tail.stop();
    if (this.probe) this.probe.stop();
    this.emit = null;
  }

  // 실제 Claude Code 훅 이벤트(JSONL) → Dust 상태로 매핑해 방출.
  ingest(raw) {
    this.rawObjectCount += 1;
    this.lastRawAt = this.now();
    const event = mapClaudeEvent(raw);
    if (event && this.emit) {
      this.lastRealEventAt = this.now();
      this.recordParsedEvent(raw, event);
      this.emit(event);
    } else if (event) {
      this.recordParsedEvent(raw, event);
    }
    return event;
  }

  // 프로세스 프로브 결과. 실신호 우선 — 최근 훅 이벤트가 있으면 침묵.
  // 미실행이면 무신호(정직), 실행 중이면 "running · limited visibility"만 알린다(가짜 idle 금지).
  onProbe(running, count) {
    if (!this.emit) return;
    this.lastProcessRunning = running === true;
    this.lastProcessCount = count || 0;
    if (this.now() - this.lastRealEventAt < PROBE_QUIET_MS) return;
    if (!running) return;
    this.emit({
      type: "dust.event",
      source: "claude",
      state: "Monitoring",
      phase: "Running",
      taskId: "claude:probe",
      message: `Claude Code 실행 중 · limited visibility`,
      severity: "info",
      ttlMs: 8000,
      timestamp: this.now(),
    });
  }

  recordParsedEvent(raw, event) {
    this.parsedEventCount += 1;
    this.lastParsedAt = this.now();
    this.lastEventName = raw.event || raw.hookEventName || raw.name || null;
    this.lastState = event.state;
    this.lastMessage = event.message || "";
    if (event.sessionId) this.sessionIds.add(event.sessionId);
  }

  getDiagnostics() {
    const visibility = this.visibility();
    return {
      source: "claude",
      signalSource: "Hook Events",
      eventStreamActive: this.rawObjectCount > 0 || this.lastParsedAt > 0,
      rawObjectCount: this.rawObjectCount,
      parsedEventCount: this.parsedEventCount,
      sessionCount: this.sessionIds.size,
      lastRawAt: this.lastRawAt || null,
      lastParsedAt: this.lastParsedAt || null,
      lastEventName: this.lastEventName,
      lastState: this.lastState,
      lastMessage: this.lastMessage,
      processRunning: this.lastProcessRunning,
      processCount: this.lastProcessCount,
      visibilityLevel: visibility.level,
      visibilityReason: visibility.reason,
    };
  }

  visibility() {
    if (this.parsedEventCount > 0) {
      return { level: "connected", reason: "parsed hook events are available" };
    }
    if (this.rawObjectCount > 0) {
      return { level: "active", reason: "hook stream active, waiting for parseable Claude event" };
    }
    if (this.lastProcessRunning) {
      return { level: "limited", reason: "Claude process probe only; no hook event parsed yet" };
    }
    return { level: "waiting", reason: "waiting for Claude hook event" };
  }
}

function mapClaudeEvent(raw = {}) {
  const name = raw.event || raw.hookEventName || raw.name;
  const sessionId = raw.sessionId || raw.session_id;
  const cwd = raw.cwd || raw.workspace || "";
  const base = {
    source: "claude",
    sessionId,
    taskId: raw.taskId || sessionId,
    workspaceId: cwd,
    focus: raw.focus || null,
    message: raw.message || messageForClaudeEvent(name),
  };

  switch (name) {
  case "SessionStart":
    return { ...base, state: "Idle", phase: "Plan", ttlMs: null };
  case "UserPromptSubmit":
    return { ...base, state: "Listening", phase: "Plan", ttlMs: 3500 };
  case "PreToolUse":
  case "ToolUse":
  case "PostToolUse":
    return { ...base, state: "Executing", phase: classifyClaudePhase(raw), ttlMs: null };
  case "PreCompact":
  case "PreCompress":
    return { ...base, state: "Planning", phase: "Plan", ttlMs: null };
  case "SubagentStop":
    return { ...base, state: "Monitoring", phase: "Running", ttlMs: 3000 };
  case "Stop":
    return { ...base, state: "Success", phase: "Complete", severity: "success", ttlMs: 2500 };
  case "StopFailure":
  case "ApiError":
    return { ...base, state: "Error", phase: "Failed", severity: "error", blocking: true, ttlMs: 6000 };
  case "PermissionRequest":
  case "Elicitation":
    return { ...base, state: "Warning", phase: "Running", severity: "warning", blocking: true, ttlMs: 6000 };
  default:
    return null;
  }
}

function classifyClaudePhase(raw = {}) {
  const text = `${raw.tool || raw.toolName || ""} ${raw.message || ""}`.toLowerCase();
  if (/test|xctest|jest|vitest|pytest/.test(text)) return "Test";
  if (/build|compile|xcodebuild|npm run build/.test(text)) return "Build";
  if (/edit|write|patch|apply|file/.test(text)) return "Edit";
  return "Running";
}

function messageForClaudeEvent(name) {
  return {
    SessionStart: "Claude session ready",
    UserPromptSubmit: "Claude is listening",
    PreToolUse: "Claude is executing a tool",
    ToolUse: "Claude is executing",
    PostToolUse: "Claude finished a tool",
    PreCompact: "Claude is compacting context",
    PreCompress: "Claude is compressing context",
    SubagentStop: "Claude subtask finished",
    Stop: "Claude completed the turn",
    StopFailure: "Claude turn failed",
    ApiError: "Claude API error",
    PermissionRequest: "Claude needs permission",
    Elicitation: "Claude needs input",
  }[name] || "Claude event";
}

module.exports = {
  ClaudeObserver,
  mapClaudeEvent,
  classifyClaudePhase,
};
