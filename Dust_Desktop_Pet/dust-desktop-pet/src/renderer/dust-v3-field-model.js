"use strict";

// Dust v3 canvas cognition field — pure, DOM-free motion model.
// Shared by the browser canvas engine (visual-runtime.js) and node:test.
// It only computes positions/alpha/size from a seed + time + cognition profile.
// It intentionally has NO randomness in the per-frame path (smooth + deterministic),
// NO boundary reflection, NO color, NO explosion/collapse.
(function attachDustV3FieldModel(root) {
  const stateProfileApi = resolveStateProfileApi(root);
  const TWO_PI = Math.PI * 2;
  const GOLDEN_ANGLE = 2.399963229728653;
  const RADIUS_MAX = 82;   // hard outer bound: particles stay bound to the core
  const RADIUS_MIN = 10;   // inner bound near the cognition core
  const VERTICAL_SQUASH = 0.82; // matches the core's elliptical mask aesthetic

  // Three cognition energy tiers. Each profile fully describes field behavior.
  const PROFILES = Object.freeze({
    idle: Object.freeze({
      energy: 0.3, meanRadius: 50, radiusJitter: 9, angularSpeed: 0.14,
      radialFlow: 0.5, driftAmp: 3, count: 34, lifePeriod: 7.5, dotSize: 2.2, maxRadius: 78,
    }),
    thinking: Object.freeze({
      energy: 0.58, meanRadius: 38, radiusJitter: 16, angularSpeed: 0.3,
      radialFlow: 1.1, driftAmp: 5, count: 46, lifePeriod: 5.2, dotSize: 2.4, maxRadius: 74,
    }),
    executing: Object.freeze({
      energy: 0.92, meanRadius: 46, radiusJitter: 20, angularSpeed: 0.6,
      radialFlow: 1.8, driftAmp: 8, count: 58, lifePeriod: 3.4, dotSize: 2.6, maxRadius: 82,
    }),
  });

  // Cognition mode (from the visual adapter) → energy tier.
  const MODE_TO_TIER = Object.freeze({
    quiescent: "idle", observing: "idle", resolved: "idle",
    sensing: "thinking", organizing: "thinking", unstable: "thinking", faulted: "thinking",
    processing: "executing", reconstructing: "executing",
  });

  function canvasFieldProfile(mode, visualProfile = null) {
    const tier = MODE_TO_TIER[mode] || "idle";
    return fieldProfileFromVisual(PROFILES[tier], visualProfile || stateProfileApi.visualStateProfileFor(mode));
  }

  function fieldProfileFromVisual(base, visual) {
    const density = clamp01(visual.particleDensity);
    const pulse = clamp01(visual.pulseSpeed);
    const cluster = clamp01(visual.clusterStrength);
    const drift = clamp01(visual.driftAmplitude);
    const propagation = clamp01(visual.propagationIntensity);
    const brightness = Math.max(0.2, Number(visual.brightnessMultiplier) || 1);
    return {
      ...base,
      visualState: visual.state,
      visualProfile: visual,
      energy: 0.22 + pulse * 0.74,
      meanRadius: Math.max(24, base.meanRadius - cluster * 12 + propagation * 7),
      radiusJitter: 7 + propagation * 16,
      angularSpeed: 0.10 + pulse * 0.52,
      radialFlow: 0.35 + propagation * 1.65,
      driftAmp: 2 + drift * 8,
      count: Math.round(24 + density * 34),
      lifePeriod: 8.6 - pulse * 5.1,
      dotSize: 1.9 + density * 0.8,
      maxRadius: Math.min(RADIUS_MAX, 70 + propagation * 14),
      brightnessMultiplier: brightness,
      propagationIntensity: propagation,
    };
  }

  // Deterministic per-particle seed. Golden-angle spiral keeps the cluster even.
  function seedParticle(i, n) {
    const total = Math.max(1, n || 1);
    return {
      baseAngle: i * GOLDEN_ANGLE,
      band: Math.sqrt((i + 0.5) / total),        // 0..1, denser near center
      phase: (i * 1.7) % TWO_PI,
      freq: 0.6 + (((i * 7) % 9) / 9) * 0.8,      // 0.6..1.4 per-particle angular variation
      lifeOffset: (i % 17) / 17,                  // staggers appearance/disappearance
    };
  }

  // Bind a radius to the core. Hard clamp (no bounce/reflection) keeps particles
  // from ever free-floating away from the cognition core.
  function clampRadius(radius, profile) {
    const max = (profile && profile.maxRadius) || RADIUS_MAX;
    if (radius > max) return max;
    if (radius < RADIUS_MIN) return RADIUS_MIN;
    return radius;
  }

  // Smooth (overshoot-free) convergence toward a target energy for state transitions.
  function lerpEnergy(current, target, dtSeconds) {
    const k = Math.max(0, Math.min(1, (dtSeconds || 0) * 2.2));
    return current + (target - current) * k;
  }

  // Compute one particle's core-local state at time t. `energy` (optional) is the
  // engine's smoothed scalar; falls back to the profile's nominal energy.
  function stepParticle(seed, t, profile, energy) {
    const e = clamp01(energy == null ? profile.energy : energy);
    const ang = seed.baseAngle + t * profile.angularSpeed * seed.freq;
    const flow = Math.sin(t * profile.radialFlow + seed.phase);          // inward↔outward
    const wobble = Math.cos(t * 0.9 + seed.phase * 1.3) * profile.driftAmp;
    let radius = profile.meanRadius + flow * profile.radiusJitter * (0.5 + 0.5 * seed.band) + wobble * 0.5;

    const life = frac(t / profile.lifePeriod + seed.lifeOffset);
    const env = Math.sin(life * Math.PI);                                // 0→1→0 fade
    const attach = (1 - env) * (1 - env);                                // pull to core at edges
    radius = clampRadius(radius * (1 - attach) + RADIUS_MIN * 1.3 * attach, profile);

    return {
      x: Math.cos(ang) * radius,
      y: Math.sin(ang) * radius * VERTICAL_SQUASH,
      radius,
      alpha: clamp01(env * (0.35 + 0.55 * e)),
      size: profile.dotSize * (0.7 + 0.6 * seed.band) * (0.6 + 0.4 * env),
    };
  }

  function frac(x) { return x - Math.floor(x); }
  function clamp01(x) { return x < 0 ? 0 : x > 1 ? 1 : x; }

  function resolveStateProfileApi(rootRef) {
    if (rootRef && rootRef.DustVisualStateProfile) return rootRef.DustVisualStateProfile;
    if (typeof require === "function") {
      try {
        return require("./dust-v3-state-profile.js");
      } catch (_error) {
        // fall through to the local fallback for isolated test environments
      }
    }
    return {
      visualStateProfileFor(mode) {
        const tier = MODE_TO_TIER[mode] || "idle";
        if (tier === "executing") {
          return { state: "Executing", particleDensity: 1, pulseSpeed: 1, clusterStrength: 0.88, driftAmplitude: 0.9, propagationIntensity: 0.85, brightnessMultiplier: 1.18 };
        }
        if (tier === "thinking") {
          return { state: "Thinking", particleDensity: 0.68, pulseSpeed: 0.7, clusterStrength: 0.72, driftAmplitude: 0.52, propagationIntensity: 0.42, brightnessMultiplier: 0.95 };
        }
        return { state: "Idle", particleDensity: 0.45, pulseSpeed: 0.45, clusterStrength: 0.35, driftAmplitude: 0.3, propagationIntensity: 0.15, brightnessMultiplier: 0.78 };
      },
    };
  }

  const api = {
    RADIUS_MAX, RADIUS_MIN, VERTICAL_SQUASH,
    PROFILES, canvasFieldProfile, fieldProfileFromVisual, seedParticle, clampRadius, lerpEnergy, stepParticle,
  };

  if (typeof module !== "undefined" && module.exports) module.exports = api;
  if (root) root.DustV3FieldModel = api;
})(typeof window !== "undefined" ? window : typeof globalThis !== "undefined" ? globalThis : null);
