"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const {
  DEFAULT_UX_SETTINGS,
  normalizeUXSettings,
  inactivePresenceStyle,
  shouldAutoOpenDashboard,
  dashboardEventId,
} = require("../src/ui/DustUXPolicy");

function snap(lastEvent) {
  return { state: lastEvent ? lastEvent.state : "Idle", lastEvent };
}

test("normalizeUXSettings clamps invalid values and preserves default manual dashboard mode", () => {
  const settings = normalizeUXSettings({
    inactiveWindowBehavior: "missing",
    inactiveOpacity: 0.05,
    compactScale: 2,
    dashboardMode: "missing",
    autoCollapseTimeoutMs: 100,
    eventThreshold: "missing",
    avatarTheme: "missing",
  });

  assert.equal(settings.inactiveWindowBehavior, DEFAULT_UX_SETTINGS.inactiveWindowBehavior);
  assert.equal(settings.inactiveOpacity, 0.25);
  assert.equal(settings.compactScale, 1);
  assert.equal(settings.dashboardMode, "manual");
  assert.equal(settings.autoCollapseTimeoutMs, 1500);
  assert.equal(settings.eventThreshold, DEFAULT_UX_SETTINGS.eventThreshold);
  assert.equal(settings.ideaClassificationEnabled, true);
  assert.equal(settings.ideaProvider, "auto");
  assert.equal(settings.avatarTheme, "dust-v3"); // invalid → default
  assert.deepEqual(settings.aiUsageManual, {
    claude: { remainingPercent: null, resetAt: null },
    codex: { remainingPercent: null, resetAt: null },
  });
});

test("normalizeUXSettings persists manual AI usage inputs", () => {
  const settings = normalizeUXSettings({
    aiUsageManual: {
      claude: { remainingPercent: 130, resetAt: 1000.8 },
      codex: { remainingPercent: -5, resetAt: -1 },
    },
  });
  assert.equal(settings.aiUsageManual.claude.remainingPercent, 100);
  assert.equal(settings.aiUsageManual.claude.resetAt, 1000);
  assert.equal(settings.aiUsageManual.codex.remainingPercent, 0);
  assert.equal(settings.aiUsageManual.codex.resetAt, null);
});

test("normalizeUXSettings accepts a valid avatarTheme", () => {
  assert.equal(normalizeUXSettings({ avatarTheme: "dust-pixel" }).avatarTheme, "dust-pixel");
  assert.equal(normalizeUXSettings({}).avatarTheme, "dust-v3");
});

test("normalizeUXSettings lets Dust v3 be disabled by feature flag", () => {
  assert.equal(normalizeUXSettings({ avatarTheme: "dust-v3" }).avatarTheme, "dust-v3");
  assert.equal(normalizeUXSettings({ dustV3Enabled: false, avatarTheme: "dust-v3" }).avatarTheme, "dust-3d");
  const enabled = normalizeUXSettings({ dustV3Enabled: true, avatarTheme: "dust-v3" });
  assert.equal(enabled.dustV3Enabled, true);
  assert.equal(enabled.avatarTheme, "dust-v3");
});

test("normalizeUXSettings handles avatar preset/speed/scale/developerMode", () => {
  const def = normalizeUXSettings({});
  assert.equal(def.avatarAnimationPreset, "default");
  assert.equal(def.avatarAnimationSpeed, "normal");
  assert.equal(def.avatarScale, "medium");
  assert.equal(def.developerMode, false);

  const custom = normalizeUXSettings({ avatarAnimationSpeed: "fast", avatarScale: "large", developerMode: true, avatarAnimationPreset: "bounce" });
  assert.equal(custom.avatarAnimationSpeed, "fast");
  assert.equal(custom.avatarScale, "large");
  assert.equal(custom.developerMode, true);
  assert.equal(custom.avatarAnimationPreset, "bounce");

  const invalid = normalizeUXSettings({ avatarAnimationSpeed: "ludicrous", avatarScale: "huge", developerMode: "yes" });
  assert.equal(invalid.avatarAnimationSpeed, "normal"); // invalid → default
  assert.equal(invalid.avatarScale, "medium");          // invalid → default
  assert.equal(invalid.developerMode, false);           // only true enables
});

test("inactivePresenceStyle keeps Dust fully visible when focused and applies compact translucent when inactive", () => {
  const settings = normalizeUXSettings({
    inactiveWindowBehavior: "compact-translucent",
    inactiveOpacity: 0.5,
    compactScale: 0.7,
  });

  assert.deepEqual(inactivePresenceStyle(settings, true), { scale: 1, opacity: 1 });
  assert.deepEqual(inactivePresenceStyle(settings, false), { scale: 0.7, opacity: 0.5 });
});

test("manual dashboard mode never auto-opens for events", () => {
  const event = { source: "display", state: "Error", severity: "error", timestamp: 1 };
  const settings = normalizeUXSettings({ dashboardMode: "manual" });

  assert.equal(shouldAutoOpenDashboard(snap(event), settings), false);
});

test("warning-error mode opens for warning and error but not important info events", () => {
  const settings = normalizeUXSettings({ dashboardMode: "warning-error" });

  assert.equal(shouldAutoOpenDashboard(snap({ state: "Restoring", severity: "info", timestamp: 1 }), settings), false);
  assert.equal(shouldAutoOpenDashboard(snap({ state: "Warning", severity: "warning", timestamp: 2 }), settings), true);
  assert.equal(shouldAutoOpenDashboard(snap({ state: "Error", severity: "error", timestamp: 3 }), settings), true);
});

test("important mode obeys threshold and ignores repeated event ids", () => {
  const event = { source: "workspace", state: "Restoring", severity: "info", taskId: "restore", timestamp: 4 };
  const important = normalizeUXSettings({ dashboardMode: "important", eventThreshold: "important" });
  const warning = normalizeUXSettings({ dashboardMode: "important", eventThreshold: "warning" });

  assert.equal(shouldAutoOpenDashboard(snap(event), important), true);
  assert.equal(shouldAutoOpenDashboard(snap(event), warning), false);
  assert.equal(shouldAutoOpenDashboard(snap(event), important, dashboardEventId(event)), false);
});
