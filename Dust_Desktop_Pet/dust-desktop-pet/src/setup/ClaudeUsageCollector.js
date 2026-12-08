"use strict";

const fs = require("node:fs");
const path = require("node:path");
const { spawnSync } = require("node:child_process");

// 이 파일은 HookInstaller가 단일 파일로 ~/.dust/bin/claude-usage-collector.js에 복사해
// statusline에서 독립 실행한다. 상대 경로 require를 쓰면 배포본이 MODULE_NOT_FOUND로
// 조용히 죽어 사용량 수집이 멈추므로, 외부 모듈 없이 자체 완결로 유지해야 한다.
// Claude Code statusline의 used_percentage는 "사용된 비율(0-100)"이다(공식 스키마).
// statusline은 세션 활동 중에만 갱신되는 push 방식이라 30초 기준 대신 5분을 신선 기준으로 쓴다.
const CLAUDE_QUOTA_FRESH_MS = 5 * 60 * 1000;

function normalizeQuotaWindow(input = {}) {
  const numeric = Number(input.usedPercent);
  if (input.usedPercent === null || input.usedPercent === undefined || !Number.isFinite(numeric)) return null;
  const usedPercent = Math.min(100, Math.max(0, numeric));
  return {
    ...input,
    usedPercent,
    remainingPercent: 100 - usedPercent,
  };
}

function normalizeClaudeUsage(input = {}, now = Date.now()) {
  const window = input.context_window || {};
  const limit = finite(window.context_window_size);
  const usedPercent = finite(window.used_percentage);
  const remainingPercent = finite(window.remaining_percentage);
  const usedTokens = contextUsedTokens(window, limit, usedPercent);
  return {
    tool: "claude",
    sessionId: safeText(input.session_id, "unknown"),
    workspace: safeText(input.workspace?.current_dir || input.cwd),
    model: safeText(input.model?.display_name || input.model?.id),
    updatedAt: now,
    status: "recent",
    source: "claude-statusline",
    confidence: 1,
    context: {
      usedTokens,
      limitTokens: limit,
      remainingTokens: limit === null || usedTokens === null ? null : Math.max(0, limit - usedTokens),
      usedPercent,
      remainingPercent,
      approximate: false,
    },
    quota: normalizeQuota(input.rate_limits, now),
  };
}

function contextUsedTokens(window, limit, usedPercent) {
  if (limit !== null && usedPercent !== null) return Math.round(limit * usedPercent / 100);
  const current = window.current_usage || {};
  const values = ["input_tokens", "output_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"];
  const tokens = values.reduce((sum, key) => sum + (finite(current[key]) || 0), 0);
  return tokens > 0 ? tokens : null;
}

function normalizeQuota(rateLimits = {}, now = Date.now()) {
  return {
    fiveHour: quotaWindow(rateLimits.five_hour, 300, now),
    sevenDay: quotaWindow(rateLimits.seven_day, 10080, now),
    additionalWindows: additionalQuotaWindows(rateLimits, now),
  };
}

const ADDITIONAL_LIMITS = Object.freeze({
  seven_day_sonnet: { label: "Sonnet", windowMinutes: 10080 },
  seven_day_opus: { label: "Opus", windowMinutes: 10080 },
  seven_day_oauth_apps: { label: "OAuth Apps", windowMinutes: 10080 },
});

function additionalQuotaWindows(rateLimits, now) {
  return Object.entries(ADDITIONAL_LIMITS).flatMap(([id, config]) => {
    const value = rateLimits[id];
    const window = quotaWindow(value, config.windowMinutes, now);
    if (!window) return [];
    return [{ id, label: limitLabel(value, config.label), window }];
  });
}

function limitLabel(value, fallback) {
  const supplied = safeText(value?.label || value?.display_name);
  if (supplied) return supplied;
  return fallback;
}

function quotaWindow(value, windowMinutes, now) {
  const usedPercent = finite(value?.used_percentage);
  return normalizeQuotaWindow({
    usedPercent,
    resetsAt: epochMillis(value?.resets_at),
    windowMinutes,
    observedAt: now,
    freshForMs: CLAUDE_QUOTA_FRESH_MS,
  });
}

function writeSnapshot(snapshot, outputDir) {
  fs.mkdirSync(outputDir, { recursive: true, mode: 0o700 });
  const name = `${snapshot.sessionId.replace(/[^a-zA-Z0-9._-]/g, "_")}.json`;
  const target = path.join(outputDir, name);
  const temporary = `${target}.${process.pid}.tmp`;
  fs.writeFileSync(temporary, `${JSON.stringify(snapshot)}\n`, { mode: 0o600 });
  fs.renameSync(temporary, target);
  try { fs.chmodSync(target, 0o600); } catch (_error) { /* best effort */ }
  return target;
}

function runDelegate(command, input) {
  if (!command) return;
  const result = spawnSync("/bin/sh", ["-lc", command], { input, encoding: "utf8" });
  if (result.stdout) process.stdout.write(result.stdout);
  if (result.stderr) process.stderr.write(result.stderr);
  process.exitCode = result.status || 0;
}

function parseArgs(argv) {
  const valueAfter = (flag) => {
    const index = argv.indexOf(flag);
    return index >= 0 ? argv[index + 1] : null;
  };
  const encoded = valueAfter("--delegate-base64");
  return {
    outputDir: valueAfter("--output-dir"),
    delegate: encoded ? Buffer.from(encoded, "base64").toString("utf8") : null,
  };
}

function finite(value) {
  if (value === null || value === undefined || value === "") return null;
  const number = Number(value);
  return Number.isFinite(number) ? number : null;
}

function epochMillis(value) {
  const number = finite(value);
  return number === null ? null : number * 1000;
}

function safeText(value, fallback = "") {
  return typeof value === "string" && value ? value.slice(0, 500) : fallback;
}

if (require.main === module) {
  let input = "";
  process.stdin.setEncoding("utf8");
  process.stdin.on("data", (chunk) => { input += chunk; });
  process.stdin.on("end", () => {
    const args = parseArgs(process.argv.slice(2));
    try {
      if (args.outputDir) writeSnapshot(normalizeClaudeUsage(JSON.parse(input)), args.outputDir);
    } catch (error) {
      process.stderr.write(`Dust usage collector: ${error.message}\n`);
    }
    runDelegate(args.delegate, input);
  });
}

module.exports = { normalizeClaudeUsage, writeSnapshot };
