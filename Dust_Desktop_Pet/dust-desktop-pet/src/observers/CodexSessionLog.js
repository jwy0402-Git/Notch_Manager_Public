"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");

// Codex 세션 rollout JSONL 한 줄을 mapCodexEvent가 인식하는 평탄한 형태로 정규화한다.
// rollout 라인 예: {"type":"event_msg","payload":{"type":"task_started",...}}
//                  {"type":"response_item","payload":{"type":"function_call",...}}
//                  {"type":"session_meta","payload":{...}}
function normalizeCodexRolloutLine(raw) {
  if (!raw || typeof raw !== "object") return null;
  if (raw.event) return raw; // 이미 평탄(예: 테스트/포워더가 보낸 형태)
  const type = raw.type;
  if (!type) return null;
  const payload = raw.payload && typeof raw.payload === "object" ? raw.payload : {};
  const sub = payload.type || payload.event || null;
  const sessionId = raw.sessionId
    || raw.session_id
    || payload.session_id
    || (payload.session && payload.session.id)
    || raw.id
    || null;
  return {
    event: sub ? `${type}:${sub}` : type,
    sessionId,
    cwd: payload.cwd || raw.cwd || (payload.session && payload.session.cwd) || "",
    command: payload.command || payload.cmd || "",
    message: payload.message || payload.text || payload.summary || "",
    status: payload.status || raw.status || "",
    toolName: payload.name || payload.tool_name || payload.toolName || "",
  };
}

function defaultSessionsDir() {
  return process.env.DUST_CODEX_SESSIONS_DIR || path.join(os.homedir(), ".codex", "sessions");
}

// 디렉터리 트리에서 가장 최근에 수정된 .jsonl 파일 경로를 반환(없으면 null).
function resolveNewestSession(dir) {
  let newest = null;
  let newestMtime = -1;
  const stack = [dir];
  while (stack.length > 0) {
    const current = stack.pop();
    let entries;
    try {
      entries = fs.readdirSync(current, { withFileTypes: true });
    } catch (_e) {
      continue;
    }
    for (const entry of entries) {
      const full = path.join(current, entry.name);
      if (entry.isDirectory()) {
        stack.push(full);
      } else if (entry.isFile() && full.endsWith(".jsonl")) {
        try {
          const mtime = fs.statSync(full).mtimeMs;
          if (mtime > newestMtime) {
            newestMtime = mtime;
            newest = full;
          }
        } catch (_e) { /* skip */ }
      }
    }
  }
  return newest;
}

function countSessionFiles(dir) {
  let count = 0;
  const stack = [dir];
  while (stack.length > 0) {
    const current = stack.pop();
    let entries;
    try {
      entries = fs.readdirSync(current, { withFileTypes: true });
    } catch (_e) {
      continue;
    }
    for (const entry of entries) {
      const full = path.join(current, entry.name);
      if (entry.isDirectory()) stack.push(full);
      else if (entry.isFile() && full.endsWith(".jsonl")) count += 1;
    }
  }
  return count;
}

module.exports = {
  normalizeCodexRolloutLine,
  defaultSessionsDir,
  resolveNewestSession,
  countSessionFiles,
};
