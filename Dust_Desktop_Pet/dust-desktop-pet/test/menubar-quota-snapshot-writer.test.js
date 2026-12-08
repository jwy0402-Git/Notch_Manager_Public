"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { MenubarQuotaSnapshotWriter } = require("../src/core/MenubarQuotaSnapshotWriter");

function tempFilePath() {
  return path.join(fs.mkdtempSync(path.join(os.tmpdir(), "dust-menubar-quota-")), "menubar-quota.json");
}

test("writes claude and codex five-hour/seven-day quota to a single JSON file", () => {
  const filePath = tempFilePath();
  const writer = new MenubarQuotaSnapshotWriter({ filePath, now: () => 123456 });
  writer.write({
    claude: { quota: { fiveHour: { remainingPercent: 80 }, sevenDay: { remainingPercent: 60 } } },
    codex: { quota: { fiveHour: { remainingPercent: 40 }, sevenDay: null } },
  });

  const written = JSON.parse(fs.readFileSync(filePath, "utf8"));
  assert.equal(written.updatedAt, 123456);
  assert.equal(written.claude.fiveHour.remainingPercent, 80);
  assert.equal(written.claude.sevenDay.remainingPercent, 60);
  assert.equal(written.codex.fiveHour.remainingPercent, 40);
  assert.equal(written.codex.sevenDay, null);
});

test("treats missing tool usage as null quota windows instead of throwing", () => {
  const filePath = tempFilePath();
  const writer = new MenubarQuotaSnapshotWriter({ filePath, now: () => 1 });
  writer.write({});

  const written = JSON.parse(fs.readFileSync(filePath, "utf8"));
  assert.deepEqual(written.claude, { fiveHour: null, sevenDay: null, additionalWindows: [] });
  assert.deepEqual(written.codex, { fiveHour: null, sevenDay: null });
});

test("preserves last known Claude windows when idle status input expires", () => {
  const filePath = tempFilePath();
  let now = 1000;
  const writer = new MenubarQuotaSnapshotWriter({ filePath, now: () => now });
  writer.write({
    claude: { quota: {
      fiveHour: { usedPercent: 40, remainingPercent: 60, resetsAt: 900 },
      sevenDay: { usedPercent: 20, remainingPercent: 80, resetsAt: 9000 },
    } },
  });

  now = 2000;
  writer.write({ claude: { quota: { fiveHour: null, sevenDay: null } } });
  const written = JSON.parse(fs.readFileSync(filePath, "utf8"));
  assert.equal(written.claude.fiveHour.remainingPercent, 100);
  assert.equal(written.claude.fiveHour.usedPercent, 0);
  assert.equal(written.claude.sevenDay.remainingPercent, 80);
  assert.equal(written.claude.fiveHour.stale, true);
  assert.equal(written.claude.fiveHour.source, "claude-statusline-reset-inferred");
  assert.equal(written.claude.fiveHour.resetsAt, null);
});

test("preserves model-specific Claude windows independently", () => {
  const filePath = tempFilePath();
  let now = 1000;
  const writer = new MenubarQuotaSnapshotWriter({ filePath, now: () => now });
  writer.write({ claude: { quota: {
    fiveHour: null, sevenDay: null,
    additionalWindows: [{
      id: "weekly-model:fable", label: "Fable",
      window: { usedPercent: 47, remainingPercent: 53, resetsAt: 9000 },
    }],
  } } });
  now = 2000;
  writer.write({ claude: { quota: { fiveHour: null, sevenDay: null, additionalWindows: [] } } });

  const item = JSON.parse(fs.readFileSync(filePath, "utf8")).claude.additionalWindows[0];
  assert.equal(item.id, "weekly-model:fable");
  assert.equal(item.window.remainingPercent, 53);
  assert.equal(item.window.stale, true);
});

test("replaces preserved Claude window as soon as fresh status data arrives", () => {
  const filePath = tempFilePath();
  const writer = new MenubarQuotaSnapshotWriter({ filePath, now: () => 1000 });
  writer.write({ claude: { quota: { fiveHour: { remainingPercent: 60 }, sevenDay: null } } });
  writer.write({ claude: { quota: { fiveHour: { remainingPercent: 90, stale: false }, sevenDay: null } } });

  const written = JSON.parse(fs.readFileSync(filePath, "utf8"));
  assert.equal(written.claude.fiveHour.remainingPercent, 90);
  assert.equal(written.claude.fiveHour.stale, false);
});

test("creates the destination directory and writes with owner-only permissions", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "dust-menubar-quota-"));
  const filePath = path.join(dir, "nested", "menubar-quota.json");
  const writer = new MenubarQuotaSnapshotWriter({ filePath, now: () => 1 });
  writer.write({});

  const mode = fs.statSync(filePath).mode & 0o777;
  assert.equal(mode, 0o600);
});
