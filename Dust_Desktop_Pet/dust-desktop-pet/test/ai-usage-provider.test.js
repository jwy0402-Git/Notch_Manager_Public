"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const {
  AIUsageProvider,
  ManualQuotaUsageProvider,
  activityForTool,
  formatCountdown,
} = require("../src/core/AIUsageProvider");
const { normalizeClaudeUsage, writeSnapshot } = require("../src/setup/ClaudeUsageCollector");
const { CodexUsageScanner, normalizeCodexUsage } = require("../src/observers/CodexUsageScanner");

test("ManualQuotaUsageProvider combines activity state with persisted manual quota", () => {
  const now = 100000;
  const provider = new ManualQuotaUsageProvider({ now: () => now });
  const usage = provider.summary({
    events: [{ source: "claude", state: "Executing", message: "Claude is editing", timestamp: now - 10 }],
  }, {
    aiUsageManual: {
      claude: { remainingPercent: 64, resetAt: now + 90 * 60000 },
      codex: { remainingPercent: 25, resetAt: now + 2 * 3600000 },
    },
  });

  assert.equal(usage.claude.activityState, "Executing");
  assert.equal(usage.claude.usagePercent, 36);
  assert.equal(usage.claude.remainingEstimate, "64% remaining");
  assert.equal(usage.claude.resetCountdown, "1h 30m");
  assert.equal(usage.codex.usagePercent, 75);
});

test("activityForTool falls back to diagnostics when no event is present", () => {
  const activity = activityForTool("codex", {
    observerDiagnostics: {
      codex: { lastState: "Planning", lastMessage: "Codex updated a plan" },
    },
  });
  assert.equal(activity.state, "Thinking");
  assert.equal(activity.detail, "Codex updated a plan");
});

test("formatCountdown presents useful reset estimates", () => {
  assert.equal(formatCountdown(0), "Reset due");
  assert.equal(formatCountdown(5 * 60000), "5m");
  assert.equal(formatCountdown(65 * 60000), "1h 5m");
  assert.equal(formatCountdown(26 * 3600000), "1d 2h");
});

test("normalizeClaudeUsage keeps only context and subscription quota fields", () => {
  const usage = normalizeClaudeUsage({
    session_id: "claude-1",
    cwd: "/repo",
    model: { id: "claude-fable-5", display_name: "Fable 5" },
    context_window: {
      context_window_size: 200000,
      used_percentage: 25,
      remaining_percentage: 75,
      current_usage: { input_tokens: 45000, output_tokens: 5000 },
    },
    rate_limits: {
      five_hour: { used_percentage: 20, resets_at: 2000 },
      seven_day: { used_percentage: 40, resets_at: 3000 },
      seven_day_sonnet: { used_percentage: 47, resets_at: 3000 },
    },
    secret_prompt: "must not survive",
  }, 1000);

  assert.equal(usage.sessionId, "claude-1");
  assert.equal(usage.context.remainingTokens, 150000);
  assert.equal(usage.quota.fiveHour.remainingPercent, 80);
  assert.equal(usage.quota.additionalWindows[0].id, "seven_day_sonnet");
  assert.equal(usage.quota.additionalWindows[0].label, "Sonnet");
  assert.equal(usage.quota.additionalWindows[0].window.remainingPercent, 53);
  assert.equal(usage.secret_prompt, undefined);
});

test("usage parsers preserve unavailable nullable values", () => {
  const claude = normalizeClaudeUsage({
    session_id: "new", context_window: { context_window_size: null, used_percentage: null },
  }, 1000);
  assert.equal(claude.context.limitTokens, null);
  assert.equal(claude.context.usedTokens, null);
  assert.equal(claude.quota.fiveHour, null);

  const codex = normalizeCodexUsage({
    type: "event_msg", payload: { type: "token_count", info: {
      last_token_usage: { total_tokens: null }, model_context_window: null,
    } },
  }, { sessionId: "new", updatedAt: 1000 });
  assert.equal(codex.context.remainingTokens, null);
});

test("normalizeCodexUsage maps token_count context and rate limit windows", () => {
  const usage = normalizeCodexUsage({
    timestamp: "1970-01-01T00:00:01.000Z",
    type: "event_msg",
    payload: {
      type: "token_count",
      info: {
        last_token_usage: { total_tokens: 50000 },
        model_context_window: 200000,
      },
      rate_limits: {
        primary: { used_percent: 10, window_minutes: 300, resets_at: 2000 },
        secondary: { used_percent: 60, window_minutes: 10080, resets_at: 3000 },
      },
    },
  }, { sessionId: "codex-1", cwd: "/repo", model: "gpt", updatedAt: 1000 });

  assert.equal(usage.context.remainingTokens, 150000);
  assert.equal(usage.context.approximate, true);
  assert.equal(usage.quota.sevenDay.remainingPercent, 40);
  assert.equal(usage.quota.fiveHour.observedAt, 1000);
  assert.equal(usage.quota.fiveHour.expiresAt, 61000);
});

test("AIUsageProvider lists recent sessions and prefers automatic quota", () => {
  const now = 25 * 60 * 60 * 1000;
  const source = {
    read: () => ({
      claude: [
        { tool: "claude", sessionId: "old", updatedAt: 1, context: {} },
        {
          tool: "claude", sessionId: "new", workspace: "/repo", updatedAt: now - 1000,
          context: { remainingTokens: 1000, remainingPercent: 50 },
          quota: { fiveHour: { usedPercent: 20, remainingPercent: 80, resetsAt: now + 60000 } },
        },
      ],
      codex: [],
    }),
  };
  const provider = new AIUsageProvider({ now: () => now, sources: [source] });
  const result = provider.summary({}, {
    aiUsageManual: { claude: { remainingPercent: 10, resetAt: now + 1000 } },
  });

  assert.deepEqual(result.claude.sessions.map((item) => item.sessionId), ["new"]);
  assert.equal(result.claude.quota.fiveHour.remainingPercent, 80);
  assert.equal(result.codex.quota.fiveHour, null);
});

test("AIUsageProvider never exposes an expired quota as currently available", () => {
  const now = 100000;
  const source = { read: () => ({ claude: [{
    tool: "claude", sessionId: "expired", updatedAt: now,
    quota: { fiveHour: { usedPercent: 90, remainingPercent: 10, resetsAt: now - 1 } },
  }] }) };
  const result = new AIUsageProvider({ now: () => now, sources: [source] }).summary();
  assert.equal(result.claude.quota.fiveHour, null);
  assert.equal(result.claude.remainingPercent, null);
});

test("AIUsageProvider merges Claude quota windows across concurrently refreshed sessions", () => {
  const now = 100000;
  const source = { read: () => ({ claude: [
    {
      tool: "claude", sessionId: "sonnet", updatedAt: now,
      quota: {
        fiveHour: { usedPercent: 25, remainingPercent: 75, resetsAt: now - 1 },
        sevenDay: { usedPercent: 2, remainingPercent: 98, resetsAt: now + 10000 },
        additionalWindows: [{
          id: "seven_day_sonnet", label: "Sonnet",
          window: { usedPercent: 30, remainingPercent: 70, resetsAt: now + 10000 },
        }],
      },
    },
    {
      tool: "claude", sessionId: "fable", updatedAt: now - 10,
      quota: {
        fiveHour: { usedPercent: 26, remainingPercent: 74, resetsAt: now + 5000 },
        sevenDay: { usedPercent: 14, remainingPercent: 86, resetsAt: now + 10000 },
        additionalWindows: [{
          id: "seven_day_sonnet", label: "Sonnet",
          window: { usedPercent: 47, remainingPercent: 53, resetsAt: now + 10000 },
        }],
      },
    },
  ] }) };

  const result = new AIUsageProvider({ now: () => now, sources: [source] }).summary();
  assert.equal(result.claude.quota.fiveHour.usedPercent, 26);
  assert.equal(result.claude.quota.sevenDay.usedPercent, 14);
  assert.equal(result.claude.quota.additionalWindows[0].window.usedPercent, 47);
});

// 회귀(2026-08-03): Pro→Max 전환으로 한도 분모가 커지면 같은 7일 창에서도 사용률이 17%→0%로
// 하향 조정된다. "높은 값 우선" 규칙만 있으면 옛 관측값이 창이 리셋될 때까지 며칠간 고정된다.
test("AIUsageProvider prefers a fresh lower reading over a stale higher one in the same window", () => {
  const now = 1785719009047;
  const resetsAt = now + 4 * 24 * 60 * 60 * 1000;
  const source = { read: () => ({ claude: [
    {
      tool: "claude", sessionId: "before-upgrade", updatedAt: now - 15 * 60000,
      quota: { sevenDay: {
        usedPercent: 17, remainingPercent: 83, resetsAt,
        observedAt: now - 15 * 60000, freshForMs: 300000,
      } },
    },
    {
      tool: "claude", sessionId: "after-upgrade", updatedAt: now,
      quota: { sevenDay: {
        usedPercent: 0, remainingPercent: 100, resetsAt,
        observedAt: now, freshForMs: 300000,
      } },
    },
  ] }) };

  const result = new AIUsageProvider({ now: () => now, sources: [source] }).summary();
  assert.equal(result.claude.quota.sevenDay.usedPercent, 0);
});

// 회귀(2026-08-03): 요금제 전환은 5시간 창 앵커도 재설정한다. 옛 창은 resetsAt이 아직 미래라
// 만료 필터를 통과하므로, 앵커가 더 늦은 현재 창만 남겨야 한다.
test("AIUsageProvider ignores the pre-upgrade window anchor after a plan change", () => {
  const now = 1785719009047;
  const oldAnchor = now + 60 * 60000;
  const newAnchor = now + 288 * 60000;
  const sessions = (observedAt) => [
    {
      tool: "claude", sessionId: "before-upgrade", updatedAt: now - 15 * 60000,
      quota: { fiveHour: {
        usedPercent: 32, remainingPercent: 68, resetsAt: oldAnchor,
        observedAt: now - 15 * 60000, freshForMs: 300000,
      } },
    },
    {
      tool: "claude", sessionId: "after-upgrade", updatedAt: observedAt,
      quota: { fiveHour: {
        usedPercent: 2, remainingPercent: 98, resetsAt: newAnchor,
        observedAt, freshForMs: 300000,
      } },
    },
  ];

  const fresh = new AIUsageProvider({
    now: () => now, sources: [{ read: () => ({ claude: sessions(now) }) }],
  }).summary();
  assert.equal(fresh.claude.quota.fiveHour.usedPercent, 2);
  assert.equal(fresh.claude.quota.fiveHour.resetsAt, newAnchor);

  // 모든 관측값이 오래돼 신선도 규칙이 무력화돼도 앵커 규칙만으로 옛 창이 되살아나지 않는다.
  const allStale = new AIUsageProvider({
    now: () => now, sources: [{ read: () => ({ claude: sessions(now - 15 * 60000) }) }],
  }).summary();
  assert.equal(allStale.claude.quota.fiveHour.usedPercent, 2);
  assert.equal(allStale.claude.quota.fiveHour.resetsAt, newAnchor);
});

test("AIUsageProvider keeps higher-priority live account quota per window", () => {
  const now = 100000;
  const source = { read: () => ({ codex: [
    {
      tool: "codex", sessionId: "fallback", updatedAt: now, quotaPriority: 10,
      quota: { sevenDay: { usedPercent: 99, remainingPercent: 1, resetsAt: now + 1000 } },
    },
    {
      tool: "codex", sessionId: "account", updatedAt: now - 100, quotaPriority: 100,
      quota: { sevenDay: { usedPercent: 40, remainingPercent: 60, resetsAt: now + 1000 } },
    },
  ] }) };

  const result = new AIUsageProvider({ now: () => now, sources: [source] }).summary();
  assert.equal(result.codex.quota.sevenDay.usedPercent, 40);
});

test("AIUsageProvider prefers live account quota and hides quota-only rows", () => {
  const now = 100000;
  const source = { read: () => ({ codex: [
    {
      tool: "codex", sessionId: "session", updatedAt: now, quotaPriority: 10,
      quota: { fiveHour: { remainingPercent: 40, usedPercent: 60, resetsAt: now + 1000 } },
    },
    {
      tool: "codex", sessionId: "codex:account", updatedAt: now - 100, quotaPriority: 100, quotaOnly: true,
      quota: { fiveHour: { remainingPercent: 5, usedPercent: 95, resetsAt: now + 1000 } },
    },
  ] }) };
  const result = new AIUsageProvider({ now: () => now, sources: [source] }).summary();
  assert.equal(result.codex.quota.fiveHour.remainingPercent, 5);
  assert.deepEqual(result.codex.sessions.map((item) => item.sessionId), ["session"]);
});

test("AIUsageProvider ages fallback quota from fresh to stale", () => {
  const now = 50000;
  const source = { read: () => ({ codex: [{
    tool: "codex", sessionId: "fallback", updatedAt: now,
    quota: { fiveHour: {
      remainingPercent: 40, usedPercent: 60, observedAt: 1000,
      expiresAt: 61000, resetsAt: 100000,
    } },
  }] }) };
  const result = new AIUsageProvider({ now: () => now, sources: [source] }).summary();
  assert.equal(result.codex.quota.fiveHour.stale, true);
});

test("Claude collector persists only normalized fields with user-only permissions", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "dust-usage-"));
  const snapshot = normalizeClaudeUsage({ session_id: "safe/id", secret_prompt: "hidden" }, 1000);
  const target = writeSnapshot(snapshot, root);
  const persisted = JSON.parse(fs.readFileSync(target, "utf8"));
  assert.equal(persisted.secret_prompt, undefined);
  assert.equal(fs.statSync(target).mode & 0o777, 0o600);
  fs.rmSync(root, { recursive: true, force: true });
});

test("CodexUsageScanner isolates malformed lines and caches a valid session", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "dust-codex-"));
  const session = path.join(root, "session.jsonl");
  const rows = [
    { type: "session_meta", payload: { id: "session-1", cwd: "/repo" } },
    { type: "turn_context", payload: { model: "gpt" } },
    { type: "event_msg", payload: { type: "token_count", info: {
      last_token_usage: { total_tokens: 10 }, model_context_window: 100,
    }, rate_limits: {} } },
  ];
  fs.writeFileSync(session, `${rows.map(JSON.stringify).join("\n")}\n{partial`);
  const scanner = new CodexUsageScanner({ sessionsDir: root, now: () => Date.now() });
  const first = scanner.read().codex[0];
  assert.equal(first.sessionId, "session-1");
  assert.equal(first.workspace, "/repo");
  assert.equal(first.context.remainingTokens, 90);
  assert.strictEqual(scanner.read().codex[0], first);
  fs.rmSync(root, { recursive: true, force: true });
});

test("CodexUsageScanner does not refresh quota age for unrelated file writes", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "dust-codex-age-"));
  const session = path.join(root, "session.jsonl");
  const token = {
    timestamp: "2026-01-01T00:00:00.000Z",
    type: "event_msg",
    payload: { type: "token_count", info: {}, rate_limits: {
      primary: { used_percent: 60, resets_at: 2000000000 },
    } },
  };
  fs.writeFileSync(session, `${JSON.stringify(token)}\n`);
  const scanner = new CodexUsageScanner({ sessionsDir: root });
  const before = scanner.read().codex[0].quota.fiveHour.observedAt;
  fs.appendFileSync(session, `${JSON.stringify({ type: "event_msg", payload: { type: "agent_message" } })}\n`);
  const after = scanner.read().codex[0].quota.fiveHour.observedAt;
  assert.equal(after, before);
  fs.rmSync(root, { recursive: true, force: true });
});
