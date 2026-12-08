"use strict";

const os = require("os");
const path = require("path");
const fs = require("fs");
const { JsonlTailSource } = require("./JsonlTailSource");
const { ProcessProbe } = require("./ProcessProbe");
const { normalizeCodexRolloutLine, defaultSessionsDir, resolveNewestSession, countSessionFiles } = require("./CodexSessionLog");

const PROBE_QUIET_MS = 12000;
const SESSION_RESCAN_MS = 10000;

class CodexObserver {
  constructor(options = {}) {
    this.now = options.now || Date.now;
    // 명시적 이벤트 파일이 지정되면 그 파일을, 아니면 Codex 세션 디렉터리를 tail한다.
    this.explicitEventsPath = options.eventsPath || process.env.DUST_CODEX_EVENTS || null;
    this.eventsPath = this.explicitEventsPath || path.join(os.homedir(), ".dust", "codex-events.jsonl");
    this.sessionsDir = options.sessionsDir || defaultSessionsDir();
    this.useSessions = options.useSessions !== undefined
      ? options.useSessions
      : (!this.explicitEventsPath && safeIsDir(this.sessionsDir));
    this.probePattern = options.probePattern || process.env.DUST_CODEX_PROCESS || "codex";
    this.enableProbe = options.enableProbe !== false;
    this.tail = options.tail || null;
    this.probe = options.probe || null;
    this.currentSessionFile = null;
    this.sessionCount = 0;
    this.rescanTimer = null;
    this.lastRealEventAt = 0;
    this.eventStreamActive = false;
    this.parsedEventCount = 0;
    this.lastParsedAt = 0;
    this.lastEventName = "";
    this.lastState = "";
    this.lastMessage = "";
    this.lastProbeRunning = false;
    this.lastProbeCount = 0;
    this.emit = null;
  }

  start(emit) {
    this.emit = emit;
    if (this.useSessions && (!this.tail || this.currentSessionFile)) {
      this.startSessionTail();
    } else {
      this.tail = this.tail || new JsonlTailSource(this.eventsPath, { onObject: (raw) => this.ingest(raw) });
      this.tail.start();
    }
    if (this.enableProbe) {
      this.probe = this.probe || new ProcessProbe({ pattern: this.probePattern, onResult: (r, c) => this.onProbe(r, c) });
      this.probe.start();
    }
  }

  // 가장 최근 Codex 세션 .jsonl 을 tail하고, 새 세션이 생기면 전환한다(로테이션 대응).
  startSessionTail() {
    if (this.rescanTimer) return;
    this.switchToNewestSession();
    if (this.tail) this.tail.start();
    this.rescanTimer = setInterval(() => this.switchToNewestSession(), SESSION_RESCAN_MS);
    if (this.rescanTimer && typeof this.rescanTimer.unref === "function") this.rescanTimer.unref();
  }

  switchToNewestSession() {
    this.sessionCount = this.useSessions ? countSessionFiles(this.sessionsDir) : 0;
    const newest = resolveNewestSession(this.sessionsDir);
    if (!newest || newest === this.currentSessionFile) return;
    if (this.tail) this.tail.stop();
    this.currentSessionFile = newest;
    this.tail = new JsonlTailSource(newest, { onObject: (raw) => this.ingest(raw) });
    this.tail.start();
  }

  stop() {
    if (this.tail) this.tail.stop();
    if (this.probe) this.probe.stop();
    if (this.rescanTimer) clearInterval(this.rescanTimer);
    this.rescanTimer = null;
    this.emit = null;
  }

  // 실제 Codex 세션 JSONL(rollout) → 평탄화 → Dust 상태로 매핑해 방출.
  ingest(raw) {
    const flat = normalizeCodexRolloutLine(raw) || raw;
    const event = mapCodexEvent(flat);
    if (event && this.emit) {
      this.lastRealEventAt = this.now();
      this.parsedEventCount += 1;
      this.lastParsedAt = this.lastRealEventAt;
      this.lastEventName = flat.event || raw.event || raw.type || "";
      this.lastState = event.state;
      this.lastMessage = event.message || "";
      this.eventStreamActive = true;
      this.emit(event);
    }
    return event;
  }

  // 미실행 → 무신호(정직), 실행 중 + 상세 신호 없음 → running · limited visibility.
  onProbe(running, count) {
    this.lastProbeRunning = !!running;
    this.lastProbeCount = Number(count) || 0;
    if (!this.emit) return;
    if (this.now() - this.lastRealEventAt < PROBE_QUIET_MS) return;
    if (!running) return;
    this.emit({
      type: "dust.event",
      source: "codex",
      state: "Monitoring",
      phase: "Running",
      taskId: "codex:probe",
      message: `Codex 실행 중 · limited visibility`,
      severity: "info",
      ttlMs: 8000,
      timestamp: this.now(),
    });
  }

  getDiagnostics() {
    const sessionCount = this.sessionCount;
    const sourcePath = this.useSessions ? this.currentSessionFile : this.eventsPath;
    const streamActive = !!sourcePath && safeExists(sourcePath);
    return {
      source: "codex",
      sourceMode: this.useSessions ? "Session Logs" : "Event File",
      sessionPath: this.currentSessionFile,
      eventsPath: this.eventsPath,
      eventStreamActive: this.eventStreamActive || streamActive,
      parsedEventCount: this.parsedEventCount,
      sessionCount,
      lastParsedAt: this.lastParsedAt,
      lastEventName: this.lastEventName,
      lastState: this.lastState,
      lastMessage: this.lastMessage,
      processRunning: this.lastProbeRunning,
      processCount: this.lastProbeCount,
      visibilityReason: codexVisibilityReason({
        useSessions: this.useSessions,
        sessionCount,
        streamActive,
        parsedEventCount: this.parsedEventCount,
        processRunning: this.lastProbeRunning,
      }),
    };
  }
}

function mapCodexEvent(raw = {}) {
  const name = raw.event || raw.type || raw.name;
  const sessionId = raw.sessionId || raw.session_id;
  const base = {
    source: "codex",
    sessionId,
    taskId: raw.taskId || sessionId,
    workspaceId: raw.cwd || raw.workspace || "",
    focus: raw.focus || null,
    message: raw.message || messageForCodexEvent(name),
  };

  switch (name) {
  case "session_meta":
  case "SessionStart":
    return { ...base, state: "Idle", phase: "Analyze", ttlMs: null };
  case "event_msg:user_message":
  case "UserPromptSubmit":
    return { ...base, state: "Listening", phase: "Analyze", ttlMs: 3500 };
  case "event_msg:task_started":
  case "event_msg:exec_command_begin":
  case "event_msg:patch_apply_begin":
  case "event_msg:mcp_tool_call_begin":
  case "response_item:function_call":
  case "response_item:custom_tool_call":
  case "response_item:function_call_output":
  case "event_msg:exec_command_end":
  case "event_msg:patch_apply_end":
  case "event_msg:mcp_tool_call_end":
    return { ...base, state: "Executing", phase: classifyCodexPhase(raw), ttlMs: null };
  case "event_msg:guardian_assessment":
  case "event_msg:plan_update":
  case "response_item:reasoning":
    return { ...base, state: "Planning", phase: "Analyze", ttlMs: null };
  case "PermissionRequest":
  case "codex-permission":
  case "event_msg:approval_request":
    return { ...base, state: "Warning", phase: "Running", severity: "warning", blocking: true, ttlMs: 6000 };
  case "event_msg:task_complete":
  case "Stop":
    return { ...base, state: "Success", phase: "Complete", severity: "success", ttlMs: 2500 };
  case "StopFailure":
  case "error":
  case "event_msg:error":
    return { ...base, state: "Error", phase: "Failed", severity: "error", blocking: true, ttlMs: 6000 };
  default:
    return inferCodexEvent(name, base, raw);
  }
}

function inferCodexEvent(name, base, raw = {}) {
  const text = `${name || ""} ${raw.status || ""} ${raw.toolName || ""} ${raw.message || ""}`.toLowerCase();
  if (!text.trim()) return null;
  if (/approval|permission|confirm|consent/.test(text)) {
    return { ...base, state: "Warning", phase: "Running", severity: "warning", blocking: true, ttlMs: 6000 };
  }
  if (/error|failed|failure|denied/.test(text)) {
    return { ...base, state: "Error", phase: "Failed", severity: "error", blocking: true, ttlMs: 6000 };
  }
  if (/complete|completed|done|stop/.test(text)) {
    return { ...base, state: "Success", phase: "Complete", severity: "success", ttlMs: 2500 };
  }
  if (/plan|reason|think|analysis/.test(text)) {
    return { ...base, state: "Planning", phase: "Analyze", ttlMs: null };
  }
  if (/tool|exec|command|patch|apply|edit|write|read|shell|function_call/.test(text)) {
    return { ...base, state: "Executing", phase: classifyCodexPhase(raw), ttlMs: null };
  }
  return null;
}

function classifyCodexPhase(raw = {}) {
  const text = `${raw.event || ""} ${raw.command || ""} ${raw.message || ""}`.toLowerCase();
  if (/test|xctest|jest|vitest|pytest/.test(text)) return "Test";
  if (/patch|apply|edit|write/.test(text)) return "Edit";
  if (/build|compile|xcodebuild|npm run build|exec/.test(text)) return "Build";
  return "Running";
}

function messageForCodexEvent(name) {
  return {
    session_meta: "Codex session ready",
    SessionStart: "Codex session ready",
    "event_msg:user_message": "Codex received a prompt",
    UserPromptSubmit: "Codex is listening",
    "event_msg:task_started": "Codex task started",
    "event_msg:exec_command_begin": "Codex command started",
    "event_msg:patch_apply_begin": "Codex patch started",
    "response_item:function_call": "Codex is calling a tool",
    "response_item:custom_tool_call": "Codex is calling a tool",
    "response_item:function_call_output": "Codex tool returned",
    "event_msg:exec_command_end": "Codex command finished",
    "event_msg:patch_apply_end": "Codex patch finished",
    "event_msg:guardian_assessment": "Codex is checking the plan",
    "event_msg:plan_update": "Codex updated the plan",
    "response_item:reasoning": "Codex is reasoning",
    PermissionRequest: "Codex needs approval",
    "codex-permission": "Codex needs approval",
    "event_msg:approval_request": "Codex needs approval",
    "event_msg:task_complete": "Codex task complete",
    Stop: "Codex turn complete",
    StopFailure: "Codex turn failed",
    error: "Codex error",
    "event_msg:error": "Codex error",
  }[name] || "Codex event";
}

function codexVisibilityReason(input) {
  if (input.parsedEventCount > 0) return "parsed Codex session events are available";
  if (input.useSessions && input.sessionCount === 0) return "No Codex session JSONL files found";
  if (!input.streamActive) return input.useSessions ? "Waiting for Codex session log file" : "Waiting for Codex event file";
  if (input.processRunning) return "Codex process detected; waiting for a new parseable session event";
  return "Session log exists; waiting for Codex activity";
}

function safeIsDir(dir) {
  try {
    return fs.statSync(dir).isDirectory();
  } catch (_e) {
    return false;
  }
}

function safeExists(filePath) {
  try {
    return !!filePath && fs.existsSync(filePath);
  } catch (_e) {
    return false;
  }
}

module.exports = {
  CodexObserver,
  mapCodexEvent,
  classifyCodexPhase,
};
