"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { DustSettingsStore } = require("../src/ui/DustSettingsStore");

test("DustSettingsStore persists normalized UX settings", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "dust-settings-"));
  const settingsPath = path.join(dir, "dust-ux-settings.json");

  try {
    const store = new DustSettingsStore({ path: settingsPath });
    const initial = store.load();
    assert.equal(initial.dashboardMode, "manual");

    const saved = store.update({
      dashboardMode: "warning-error",
      inactiveOpacity: 0.45,
      compactScale: 0.65,
      autoCollapseTimeoutMs: 3500,
    });
    assert.equal(saved.dashboardMode, "warning-error");
    assert.equal(saved.inactiveOpacity, 0.45);
    assert.equal(saved.compactScale, 0.65);
    assert.equal(saved.autoCollapseTimeoutMs, 3500);

    const reloaded = new DustSettingsStore({ path: settingsPath }).load();
    assert.deepEqual(reloaded, saved);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
