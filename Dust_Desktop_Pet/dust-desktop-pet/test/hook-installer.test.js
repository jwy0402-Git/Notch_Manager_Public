"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const installer = require("../src/setup/HookInstaller");

const EVENTS = "/tmp/dust/claude-code-events.jsonl";

test("buildClaudeHooks tags every entry with the Dust marker and events path", () => {
  const hooks = installer.buildClaudeHooks(EVENTS);
  assert.ok(hooks.PreToolUse && hooks.Stop && hooks.Notification);
  for (const entry of Object.values(hooks)) {
    const cmd = entry.hooks[0].command;
    assert.match(cmd, new RegExp(installer.DUST_MARKER));
    assert.ok(cmd.includes(EVENTS));
  }
});

test("mergeHooks preserves existing settings and other hooks, and is idempotent", () => {
  const original = {
    model: "claude-opus-4-8",
    hooks: {
      PreToolUse: [{ hooks: [{ type: "command", command: "echo user-hook" }] }],
    },
  };
  const once = installer.mergeHooks(original, EVENTS);
  // 기존 최상위 키 보존
  assert.equal(once.model, "claude-opus-4-8");
  // 사용자 PreToolUse 훅 보존 + Dust 훅 추가
  assert.equal(once.hooks.PreToolUse.length, 2);
  assert.equal(once.hooks.PreToolUse[0].hooks[0].command, "echo user-hook");
  assert.ok(installer.isInstalled(once));
  // 멱등: 다시 병합해도 Dust 항목은 하나만
  const twice = installer.mergeHooks(once, EVENTS);
  assert.equal(twice.hooks.PreToolUse.filter(installer.isDustEntry).length, 1);
  assert.equal(twice.hooks.PreToolUse.length, 2);
});

test("removeHooks removes only Dust entries and keeps user hooks", () => {
  const merged = installer.mergeHooks({
    hooks: { PreToolUse: [{ hooks: [{ type: "command", command: "echo keep" }] }] },
  }, EVENTS);
  const removed = installer.removeHooks(merged);
  assert.equal(installer.isInstalled(removed), false);
  assert.equal(removed.hooks.PreToolUse.length, 1);
  assert.equal(removed.hooks.PreToolUse[0].hooks[0].command, "echo keep");
});

test("usage status line wraps and restores an existing command", () => {
  const original = {
    statusLine: { type: "command", command: "echo existing", padding: 2 },
  };
  const merged = installer.mergeUsageStatusLine(original, "/app/collector.js", "/tmp/usage");
  assert.match(merged.statusLine.command, new RegExp(installer.DUST_USAGE_MARKER));
  assert.equal(merged.statusLine.padding, 2);
  assert.equal(installer.mergeUsageStatusLine(merged, "/app/collector.js", "/tmp/usage").statusLine.command,
    merged.statusLine.command);

  const restored = installer.removeUsageStatusLine(merged);
  assert.deepEqual(restored.statusLine, original.statusLine);
});

test("usage status line is removed when Dust installed it without a predecessor", () => {
  const merged = installer.mergeUsageStatusLine({}, "/app/collector.js", "/tmp/usage");
  assert.equal(installer.removeUsageStatusLine(merged).statusLine, undefined);
});

test("refreshInstalledCollector updates an existing Dust collector in place", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "dust-collector-refresh-"));
  const settingsPath = path.join(dir, "settings.json");
  const sourcePath = path.join(dir, "source.js");
  const targetPath = path.join(dir, "installed.js");
  fs.writeFileSync(sourcePath, "new collector");
  fs.writeFileSync(targetPath, "old collector");
  fs.writeFileSync(settingsPath, JSON.stringify({
    statusLine: { type: "command", command: `node '${targetPath}' # ${installer.DUST_USAGE_MARKER}` },
  }));

  const result = installer.refreshInstalledCollector({ settingsPath, sourcePath, targetPath });
  assert.equal(result.updated, true);
  assert.equal(fs.readFileSync(targetPath, "utf8"), "new collector");
});

test("install/status/uninstall roundtrip against a temp settings file", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "dust-hooks-"));
  const settingsPath = path.join(dir, "settings.json");
  const eventsPath = path.join(dir, "events.jsonl");
  fs.writeFileSync(settingsPath, JSON.stringify({ model: "x", theme: "dark" }, null, 2));

  const before = installer.status({ settingsPath, eventsPath });
  assert.equal(before.installed, false);
  assert.equal(before.required, true);
  assert.equal(before.visibility, "limited");

  const res = installer.install({
    settingsPath,
    eventsPath,
    collectorPath: path.join(dir, "collector.js"),
    usageDir: path.join(dir, "usage"),
  });
  assert.equal(res.ok, true);
  assert.ok(res.backupPath && fs.existsSync(res.backupPath)); // 백업 생성
  const written = JSON.parse(fs.readFileSync(settingsPath, "utf8"));
  assert.equal(written.model, "x"); // 기존 키 보존
  assert.equal(written.theme, "dark");
  assert.ok(installer.isInstalled(written));

  // 설치 직후엔 아직 이벤트가 없으므로 active=false (visibility "installed")
  const installedStatus = installer.status({ settingsPath, eventsPath });
  assert.equal(installedStatus.installed, true);
  assert.equal(installedStatus.active, false);
  assert.equal(installedStatus.visibility, "installed");

  // 훅이 한 번 발화(이벤트 기록)하면 active=true (visibility "full")
  fs.writeFileSync(eventsPath, '{"event":"PreToolUse"}\n');
  const activeStatus = installer.status({ settingsPath, eventsPath });
  assert.equal(activeStatus.active, true);
  assert.equal(activeStatus.visibility, "full");
  assert.ok(activeStatus.lastEventTime);

  installer.uninstall({ settingsPath });
  const final = JSON.parse(fs.readFileSync(settingsPath, "utf8"));
  assert.equal(installer.isInstalled(final), false);
  assert.equal(final.model, "x"); // 언인스톨 후에도 사용자 설정 보존

  fs.rmSync(dir, { recursive: true, force: true });
});
