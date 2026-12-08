"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");

// Dust 훅임을 식별하는 마커 — 언인스톨/멱등 병합 시 이 토큰으로만 Dust 항목을 찾는다.
const DUST_MARKER = "DUST_OBSERVER_HOOK";
const DUST_USAGE_MARKER = "DUST_USAGE_STATUSLINE";

// Claude Code 훅 이벤트 → Dust 옵저버가 인식하는 이벤트명.
const HOOK_EVENT_MAP = Object.freeze({
  SessionStart: "SessionStart",
  UserPromptSubmit: "UserPromptSubmit",
  PreToolUse: "PreToolUse",
  PostToolUse: "PostToolUse",
  Stop: "Stop",
  SubagentStop: "SubagentStop",
  Notification: "PermissionRequest",
});

function defaultClaudeSettingsPath() {
  return path.join(os.homedir(), ".claude", "settings.json");
}

function defaultEventsPath() {
  return process.env.DUST_CLAUDE_EVENTS || path.join(os.homedir(), ".dust", "claude-events.jsonl");
}

function defaultUsageDir() {
  return path.join(os.homedir(), ".dust", "usage", "claude");
}

function defaultCollectorPath() {
  return path.join(__dirname, "ClaudeUsageCollector.js");
}

function installedCollectorPath() {
  return path.join(os.homedir(), ".dust", "bin", "claude-usage-collector.js");
}

function installCollector(sourcePath, targetPath) {
  fs.mkdirSync(path.dirname(targetPath), { recursive: true, mode: 0o700 });
  fs.copyFileSync(sourcePath, targetPath);
  fs.chmodSync(targetPath, 0o700);
  return targetPath;
}

// 하나의 훅 command 문자열을 만든다. JSON.stringify가 이스케이프를 처리하므로 평문으로 작성.
function buildHookCommand(emittedEvent, eventsPath) {
  const dir = path.dirname(eventsPath);
  // 세션ID는 가능하면 환경변수에서, 없으면 빈 값. 마커로 Dust 훅임을 표시.
  return `mkdir -p '${dir}'; printf '{"event":"${emittedEvent}","sessionId":"%s"}\\n' "\${CLAUDE_SESSION_ID:-}" >> '${eventsPath}' # ${DUST_MARKER}`;
}

// 설치할 Dust 훅 엔트리 묶음 { claudeEventName: entry }.
function buildClaudeHooks(eventsPath) {
  const result = {};
  for (const [hookEvent, emitted] of Object.entries(HOOK_EVENT_MAP)) {
    result[hookEvent] = {
      hooks: [{ type: "command", command: buildHookCommand(emitted, eventsPath) }],
    };
  }
  return result;
}

function isDustEntry(entry) {
  return !!entry
    && Array.isArray(entry.hooks)
    && entry.hooks.some((h) => typeof h.command === "string" && h.command.includes(DUST_MARKER));
}

// 순수 함수: settings에 Dust 훅을 멱등 병합한 새 객체를 반환(기존 훅 보존).
function mergeHooks(settings, eventsPath) {
  const next = { ...(settings || {}) };
  const hooks = { ...(next.hooks || {}) };
  const dustHooks = buildClaudeHooks(eventsPath);
  for (const [event, entry] of Object.entries(dustHooks)) {
    const existing = Array.isArray(hooks[event]) ? hooks[event] : [];
    const withoutDust = existing.filter((e) => !isDustEntry(e)); // 기존 Dust 항목 제거(멱등)
    hooks[event] = [...withoutDust, entry];
  }
  next.hooks = hooks;
  return next;
}

// 순수 함수: Dust 훅만 제거한 새 객체 반환(다른 훅 보존, 빈 배열은 정리).
function removeHooks(settings) {
  const next = { ...(settings || {}) };
  if (!next.hooks || typeof next.hooks !== "object") return next;
  const hooks = {};
  for (const [event, entries] of Object.entries(next.hooks)) {
    if (!Array.isArray(entries)) {
      hooks[event] = entries;
      continue;
    }
    const kept = entries.filter((e) => !isDustEntry(e));
    if (kept.length > 0) hooks[event] = kept;
  }
  if (Object.keys(hooks).length > 0) next.hooks = hooks;
  else delete next.hooks;
  return next;
}

function mergeUsageStatusLine(settings, collectorPath, usageDir) {
  const next = { ...(settings || {}) };
  if (isDustUsageStatusLine(next.statusLine)) return next;
  const previous = next.statusLine && next.statusLine.type === "command" ? next.statusLine : null;
  const encoded = previous?.command ? encode(previous.command) : null;
  const previousConfig = previous ? ` --previous-config-base64 '${encode(JSON.stringify(previous))}'` : "";
  const delegate = encoded ? ` --delegate-base64 '${encoded}'` : "";
  const command = `node '${collectorPath}' --output-dir '${usageDir}'${delegate}${previousConfig} # ${DUST_USAGE_MARKER}`;
  next.statusLine = { ...(previous || {}), type: "command", command, refreshInterval: previous?.refreshInterval || 5 };
  return next;
}

function removeUsageStatusLine(settings) {
  const next = { ...(settings || {}) };
  if (!isDustUsageStatusLine(next.statusLine)) return next;
  const match = next.statusLine.command.match(/--previous-config-base64 '([A-Za-z0-9+/=]+)'/);
  if (!match) {
    delete next.statusLine;
    return next;
  }
  try { next.statusLine = JSON.parse(decode(match[1])); } catch (_error) { delete next.statusLine; }
  return next;
}

function encode(value) { return Buffer.from(value, "utf8").toString("base64"); }
function decode(value) { return Buffer.from(value, "base64").toString("utf8"); }

function isDustUsageStatusLine(statusLine) {
  return statusLine?.type === "command"
    && typeof statusLine.command === "string"
    && statusLine.command.includes(DUST_USAGE_MARKER);
}

function isInstalled(settings) {
  if (!settings || !settings.hooks) return false;
  return Object.values(settings.hooks).some((entries) => Array.isArray(entries) && entries.some(isDustEntry));
}

// ---- FS 연산 ----

function readSettings(settingsPath) {
  try {
    return JSON.parse(fs.readFileSync(settingsPath, "utf8"));
  } catch (_e) {
    return {};
  }
}

function writeSettings(settingsPath, settings) {
  fs.mkdirSync(path.dirname(settingsPath), { recursive: true });
  fs.writeFileSync(settingsPath, `${JSON.stringify(settings, null, 2)}\n`, "utf8");
}

function backup(settingsPath) {
  if (!fs.existsSync(settingsPath)) return null;
  const backupPath = `${settingsPath}.dust-backup-${Date.now()}`;
  fs.copyFileSync(settingsPath, backupPath);
  return backupPath;
}

function install(options = {}) {
  const settingsPath = options.settingsPath || defaultClaudeSettingsPath();
  const eventsPath = options.eventsPath || defaultEventsPath();
  const backupPath = backup(settingsPath);
  const withHooks = mergeHooks(readSettings(settingsPath), eventsPath);
  const collectorPath = options.collectorPath
    || installCollector(defaultCollectorPath(), installedCollectorPath());
  const merged = mergeUsageStatusLine(
    withHooks,
    collectorPath,
    options.usageDir || defaultUsageDir(),
  );
  writeSettings(settingsPath, merged);
  fs.mkdirSync(path.dirname(eventsPath), { recursive: true });
  return { ok: true, settingsPath, eventsPath, backupPath, events: Object.keys(HOOK_EVENT_MAP) };
}

function refreshInstalledCollector(options = {}) {
  const settingsPath = options.settingsPath || defaultClaudeSettingsPath();
  const settings = readSettings(settingsPath);
  if (!isDustUsageStatusLine(settings.statusLine)) return { updated: false, settingsPath };
  const sourcePath = options.sourcePath || defaultCollectorPath();
  const targetPath = options.targetPath || installedCollectorPath();
  installCollector(sourcePath, targetPath);
  return { updated: true, settingsPath, targetPath };
}

function uninstall(options = {}) {
  const settingsPath = options.settingsPath || defaultClaudeSettingsPath();
  if (!fs.existsSync(settingsPath)) return { ok: true, settingsPath, removed: false };
  const backupPath = backup(settingsPath);
  writeSettings(settingsPath, removeUsageStatusLine(removeHooks(readSettings(settingsPath))));
  return { ok: true, settingsPath, backupPath, removed: true };
}

function status(options = {}) {
  const settingsPath = options.settingsPath || defaultClaudeSettingsPath();
  const eventsPath = options.eventsPath || defaultEventsPath();
  const settings = readSettings(settingsPath);
  const hookInstalled = isInstalled(settings);
  const usageInstalled = isDustUsageStatusLine(settings.statusLine);
  const installed = hookInstalled && usageInstalled;
  let eventsExists = false;
  let lastActivityMs = null;
  try {
    const st = fs.statSync(eventsPath);
    eventsExists = true;
    lastActivityMs = st.mtimeMs;
  } catch (_e) { /* no events file yet */ }
  // Hook Active = 설치됨 + 이벤트 파일이 실제로 생성/기록됨(훅이 한 번이라도 발화).
  const active = installed && eventsExists;
  return {
    required: true,
    installed,
    hookInstalled,
    usageInstalled,
    active,
    settingsPath,
    eventsPath,
    eventsExists,
    lastActivityMs,
    lastEventTime: lastActivityMs ? new Date(lastActivityMs).toISOString() : null,
    visibility: active ? "full" : (installed ? "installed" : "limited"),
  };
}

module.exports = {
  DUST_MARKER,
  DUST_USAGE_MARKER,
  HOOK_EVENT_MAP,
  defaultClaudeSettingsPath,
  defaultEventsPath,
  buildClaudeHooks,
  isDustEntry,
  mergeHooks,
  mergeUsageStatusLine,
  removeHooks,
  removeUsageStatusLine,
  isInstalled,
  install,
  refreshInstalledCollector,
  uninstall,
  status,
};
