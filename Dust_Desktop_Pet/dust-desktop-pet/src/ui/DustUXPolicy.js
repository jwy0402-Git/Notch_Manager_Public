"use strict";

const INACTIVE_BEHAVIORS = Object.freeze([
  "normal",
  "compact",
  "translucent",
  "compact-translucent",
]);

const DASHBOARD_MODES = Object.freeze([
  "manual",
  "important",
  "warning-error",
  "always",
]);

const EVENT_THRESHOLDS = Object.freeze(["important", "warning", "error"]);
const IDEA_PROVIDERS = Object.freeze(["auto", "ollama", "lmstudio", "openai-compatible"]);
const AVATAR_THEMES = Object.freeze(["dust-v3", "dust-3d", "dust-pixel"]);
const EXPERIMENTAL_AVATAR_THEMES = Object.freeze([]);
const ANIMATION_SPEEDS = Object.freeze(["slow", "normal", "fast"]);
const AVATAR_SCALES = Object.freeze(["small", "medium", "large"]);
const DUST_V3_RENDERERS = Object.freeze(["canvas", "css"]);
const DUST_V3_MODES     = Object.freeze(["idle", "thinking", "executing"]);

const DEFAULT_UX_SETTINGS = Object.freeze({
  inactiveWindowBehavior: "compact-translucent",
  activeOpacity: 1,
  inactiveOpacity: 0.62,
  compactScale: 0.78,
  dashboardMode: "manual",
  autoCollapseTimeoutMs: 6000,
  eventThreshold: "warning",
  ideaClassificationEnabled: true,
  ideaAutoClassification: true,
  ideaLearningMode: true,
  ideaProvider: "auto",
  ideaModel: "",
  ideaCustomEndpoint: "",
  avatarTheme: "dust-v3",
  avatarAnimationPreset: "default",
  avatarAnimationSpeed: "normal",
  avatarScale: "medium",
  dustV3Enabled: true,
  dustV3Renderer: "canvas",
  dustV3Mode: "idle",
  dustV3ParticleScale: 100,
  dustV3WaveScale: 50,
  dustV3HazeScale: 50,
  aiUsageManual: {
    claude: { remainingPercent: null, resetAt: null },
    codex: { remainingPercent: null, resetAt: null },
  },
  developerMode: false,
});

function normalizeUXSettings(input = {}) {
  const settings = { ...DEFAULT_UX_SETTINGS, ...(input || {}) };
  const dustV3Enabled = settings.dustV3Enabled !== false;
  const avatarThemes = dustV3Enabled ? AVATAR_THEMES : AVATAR_THEMES.filter((theme) => theme !== "dust-v3");
  const avatarThemeFallback = dustV3Enabled ? DEFAULT_UX_SETTINGS.avatarTheme : "dust-3d";
  return {
    inactiveWindowBehavior: pick(settings.inactiveWindowBehavior, INACTIVE_BEHAVIORS, DEFAULT_UX_SETTINGS.inactiveWindowBehavior),
    activeOpacity:   clampNumber(settings.activeOpacity,   0.25, 1, DEFAULT_UX_SETTINGS.activeOpacity),
    inactiveOpacity: clampNumber(settings.inactiveOpacity, 0.25,
      clampNumber(settings.activeOpacity, 0.25, 1, DEFAULT_UX_SETTINGS.activeOpacity),
      DEFAULT_UX_SETTINGS.inactiveOpacity),
    compactScale: clampNumber(settings.compactScale, 0.55, 1, DEFAULT_UX_SETTINGS.compactScale),
    dashboardMode: pick(settings.dashboardMode, DASHBOARD_MODES, DEFAULT_UX_SETTINGS.dashboardMode),
    autoCollapseTimeoutMs: clampInteger(settings.autoCollapseTimeoutMs, 1500, 30000, DEFAULT_UX_SETTINGS.autoCollapseTimeoutMs),
    eventThreshold: pick(settings.eventThreshold, EVENT_THRESHOLDS, DEFAULT_UX_SETTINGS.eventThreshold),
    ideaClassificationEnabled: settings.ideaClassificationEnabled !== false,
    ideaAutoClassification: settings.ideaAutoClassification !== false,
    ideaLearningMode: settings.ideaLearningMode !== false,
    ideaProvider: pick(settings.ideaProvider, IDEA_PROVIDERS, DEFAULT_UX_SETTINGS.ideaProvider),
    ideaModel: cleanString(settings.ideaModel, 160),
    ideaCustomEndpoint: cleanString(settings.ideaCustomEndpoint, 240),
    avatarTheme: pick(settings.avatarTheme, avatarThemes, avatarThemeFallback),
    avatarAnimationPreset: cleanString(settings.avatarAnimationPreset, 64) || DEFAULT_UX_SETTINGS.avatarAnimationPreset,
    avatarAnimationSpeed: pick(settings.avatarAnimationSpeed, ANIMATION_SPEEDS, DEFAULT_UX_SETTINGS.avatarAnimationSpeed),
    avatarScale: pick(settings.avatarScale, AVATAR_SCALES, DEFAULT_UX_SETTINGS.avatarScale),
    dustV3Enabled,
    dustV3Renderer: pick(settings.dustV3Renderer, DUST_V3_RENDERERS, DEFAULT_UX_SETTINGS.dustV3Renderer),
    dustV3Mode: pick(settings.dustV3Mode, DUST_V3_MODES, DEFAULT_UX_SETTINGS.dustV3Mode),
    dustV3ParticleScale: clampInteger(settings.dustV3ParticleScale, 0, 200, DEFAULT_UX_SETTINGS.dustV3ParticleScale),
    dustV3WaveScale:     clampInteger(settings.dustV3WaveScale,     0, 100, DEFAULT_UX_SETTINGS.dustV3WaveScale),
    dustV3HazeScale:     clampInteger(settings.dustV3HazeScale,     0, 100, DEFAULT_UX_SETTINGS.dustV3HazeScale),
    aiUsageManual: normalizeAIUsageManual(settings.aiUsageManual),
    developerMode: settings.developerMode === true,
  };
}

function inactivePresenceStyle(settings, isDustFocused) {
  const normalized = normalizeUXSettings(settings);
  if (isDustFocused) return { scale: 1, opacity: normalized.activeOpacity ?? 1 };
  const mode = normalized.inactiveWindowBehavior;
  return {
    scale: mode.includes("compact") ? normalized.compactScale : 1,
    opacity: mode.includes("translucent") ? normalized.inactiveOpacity : 1,
  };
}

function shouldAutoOpenDashboard(snapshot, settings, previousEventId = null) {
  const normalized = normalizeUXSettings(settings);
  if (normalized.dashboardMode === "manual") return false;
  if (normalized.dashboardMode === "always") return true;

  const event = snapshot && snapshot.lastEvent;
  if (!event) return false;
  const eventId = dashboardEventId(event);
  if (eventId && eventId === previousEventId) return false;

  const level = eventLevel(event);
  if (normalized.dashboardMode === "warning-error") return level >= levelForThreshold("warning");
  return level >= levelForThreshold(normalized.eventThreshold);
}

function dashboardEventId(event) {
  if (!event) return "";
  return [
    event.source || "system",
    event.taskId || event.sessionId || event.workspaceId || event.displayId || "global",
    event.state || "Idle",
    event.timestamp || 0,
  ].join(":");
}

function eventLevel(event) {
  if (!event) return 1;
  if (event.severity === "error" || event.state === "Error") return 4;
  if (event.severity === "warning" || event.state === "Warning") return 3;
  if (event.state === "Restoring" || event.state === "Executing" || event.state === "Success") return 2;
  return 1;
}

function levelForThreshold(threshold) {
  return { important: 2, warning: 3, error: 4 }[threshold] || 3;
}

function pick(value, allowed, fallback) {
  return allowed.includes(value) ? value : fallback;
}

function clampNumber(value, min, max, fallback) {
  const number = Number(value);
  if (!Number.isFinite(number)) return fallback;
  return Math.min(max, Math.max(min, number));
}

function clampInteger(value, min, max, fallback) {
  return Math.trunc(clampNumber(value, min, max, fallback));
}

function cleanString(value, maxLength) {
  if (typeof value !== "string") return "";
  const text = value.replace(/\s+/g, " ").trim();
  return text.length > maxLength ? text.slice(0, maxLength) : text;
}

function normalizeAIUsageManual(input = {}) {
  return {
    claude: normalizeManualQuota(input.claude),
    codex: normalizeManualQuota(input.codex),
  };
}

function normalizeManualQuota(input = {}) {
  const remaining = input.remainingPercent === null || input.remainingPercent === undefined || input.remainingPercent === ""
    ? NaN
    : Number(input.remainingPercent);
  const resetAt = Number(input.resetAt);
  return {
    remainingPercent: Number.isFinite(remaining) ? clampNumber(remaining, 0, 100, null) : null,
    resetAt: Number.isFinite(resetAt) && resetAt > 0 ? Math.trunc(resetAt) : null,
  };
}

module.exports = {
  DEFAULT_UX_SETTINGS,
  INACTIVE_BEHAVIORS,
  DASHBOARD_MODES,
  EVENT_THRESHOLDS,
  IDEA_PROVIDERS,
  AVATAR_THEMES,
  EXPERIMENTAL_AVATAR_THEMES,
  ANIMATION_SPEEDS,
  AVATAR_SCALES,
  DUST_V3_RENDERERS,
  DUST_V3_MODES,
  normalizeUXSettings,
  inactivePresenceStyle,
  shouldAutoOpenDashboard,
  dashboardEventId,
  eventLevel,
};
