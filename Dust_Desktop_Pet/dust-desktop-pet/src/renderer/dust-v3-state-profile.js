"use strict";

// Dust v3 visual state profiles.
// This is the single source of truth for state-readable visual intensity.
(function attachDustV3StateProfile(root) {
  const DUST_VISUAL_STATE_PROFILES = Object.freeze({
    Idle: Object.freeze({
      state: "Idle",
      particleDensity: 0.45,
      pulseSpeed: 0.45,
      clusterStrength: 0.35,
      driftAmplitude: 0.30,
      propagationIntensity: 0.15,
      brightnessMultiplier: 0.78,
    }),
    Thinking: Object.freeze({
      state: "Thinking",
      particleDensity: 0.68,
      pulseSpeed: 0.70,
      clusterStrength: 0.72,
      driftAmplitude: 0.52,
      propagationIntensity: 0.42,
      brightnessMultiplier: 0.95,
    }),
    Executing: Object.freeze({
      state: "Executing",
      particleDensity: 1.00,
      pulseSpeed: 1.00,
      clusterStrength: 0.88,
      driftAmplitude: 0.90,
      propagationIntensity: 0.85,
      brightnessMultiplier: 1.18,
    }),
  });

  const STATE_TO_TIER = Object.freeze({
    Sleep: "Idle",
    Idle: "Idle",
    Monitoring: "Idle",
    Success: "Idle",
    Listening: "Thinking",
    Planning: "Thinking",
    Thinking: "Thinking",
    Warning: "Thinking",
    Error: "Thinking",
    Executing: "Executing",
    Restoring: "Executing",
  });

  const MODE_TO_TIER = Object.freeze({
    quiescent: "Idle",
    observing: "Idle",
    resolved: "Idle",
    sensing: "Thinking",
    organizing: "Thinking",
    unstable: "Thinking",
    faulted: "Thinking",
    processing: "Executing",
    reconstructing: "Executing",
  });

  function visualTierForMode(mode) {
    return MODE_TO_TIER[mode] || "Idle";
  }

  function visualStateProfileFor(input) {
    const key = typeof input === "string"
      ? (STATE_TO_TIER[input] || MODE_TO_TIER[input] || input)
      : (input && (input.visualState || input.state || input.mode));
    const tier = STATE_TO_TIER[key] || MODE_TO_TIER[key] || key;
    return DUST_VISUAL_STATE_PROFILES[tier] || DUST_VISUAL_STATE_PROFILES.Idle;
  }

  const api = {
    DUST_VISUAL_STATE_PROFILES,
    visualStateProfileFor,
    visualTierForMode,
  };

  if (typeof module !== "undefined" && module.exports) module.exports = api;
  if (root) {
    root.DUST_VISUAL_STATE_PROFILES = DUST_VISUAL_STATE_PROFILES;
    root.DustVisualStateProfile = api;
  }
})(typeof window !== "undefined" ? window : typeof globalThis !== "undefined" ? globalThis : null);
