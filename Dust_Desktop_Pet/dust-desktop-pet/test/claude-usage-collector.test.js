"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { spawnSync } = require("node:child_process");
const { normalizeClaudeUsage } = require("../src/setup/ClaudeUsageCollector");

const COLLECTOR_SOURCE = path.join(__dirname, "..", "src", "setup", "ClaudeUsageCollector.js");

const SAMPLE_STATUSLINE_INPUT = {
  session_id: "regression-session",
  model: { id: "claude-fable-5", display_name: "Fable 5" },
  rate_limits: {
    five_hour: { used_percentage: 68, resets_at: 2000 },
    seven_day: { used_percentage: 47, resets_at: 3000 },
  },
};

// 회귀 방지: HookInstaller는 이 파일 하나만 ~/.dust/bin에 복사해 배포한다.
// 상대 경로 require가 생기면 배포본이 MODULE_NOT_FOUND로 죽어 수집이 조용히 멈춘다.
// (2026-07: ../core/QuotaNormalizer require로 실제 장애 발생 — 세션 파일이 12시간 이상 미갱신)
test("Claude collector runs standalone when deployed as a single file", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "dust-collector-standalone-"));
  const deployed = path.join(root, "claude-usage-collector.js");
  const outputDir = path.join(root, "usage");
  fs.copyFileSync(COLLECTOR_SOURCE, deployed);

  const result = spawnSync(process.execPath, [deployed, "--output-dir", outputDir], {
    input: JSON.stringify(SAMPLE_STATUSLINE_INPUT),
    encoding: "utf8",
  });

  assert.equal(result.status, 0, `collector exited with: ${result.stderr}`);
  assert.equal(result.stderr, "");
  const persisted = JSON.parse(
    fs.readFileSync(path.join(outputDir, "regression-session.json"), "utf8"),
  );
  assert.equal(persisted.quota.fiveHour.usedPercent, 68);
  assert.equal(persisted.quota.fiveHour.remainingPercent, 32);
  fs.rmSync(root, { recursive: true, force: true });
});

test("Claude quota windows carry observedAt and a statusline-paced fresh window", () => {
  const usage = normalizeClaudeUsage(SAMPLE_STATUSLINE_INPUT, 5000);

  for (const window of [usage.quota.fiveHour, usage.quota.sevenDay]) {
    assert.equal(window.observedAt, 5000);
    assert.equal(window.freshForMs, 5 * 60 * 1000);
  }
  assert.equal(usage.quota.sevenDay.remainingPercent, 53);
});

test("usage provider keeps claude windows fresh within the statusline pace", () => {
  const { AIUsageProvider } = require("../src/core/AIUsageProvider");
  const observedAt = 1000;
  const readAt = observedAt + 2 * 60 * 1000; // 2분 경과 — 30초 기준이면 stale이 됐을 시점
  const source = { read: () => ({ claude: [{
    tool: "claude", sessionId: "fresh-window", updatedAt: observedAt,
    quota: { sevenDay: {
      usedPercent: 47, remainingPercent: 53, resetsAt: readAt + 10000,
      observedAt, freshForMs: 5 * 60 * 1000,
    } },
  }] }) };

  const result = new AIUsageProvider({ now: () => readAt, sources: [source] }).summary();
  assert.equal(result.claude.quota.sevenDay.stale, false);
  assert.equal(result.claude.quota.sevenDay.observedAt, observedAt);
});

test("statusline-specific Sonnet and credit fields are not relabeled as Fable", () => {
  const usage = normalizeClaudeUsage({
    ...SAMPLE_STATUSLINE_INPUT,
    rate_limits: {
      seven_day_sonnet: { used_percentage: 10, resets_at: 3000 },
      cinder_cove: { used_percentage: 20, resets_at: 3000 },
    },
  }, 5000);

  assert.deepEqual(usage.quota.additionalWindows.map((item) => item.label), ["Sonnet"]);
});
