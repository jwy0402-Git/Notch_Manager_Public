"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const {
  DUST_VISUAL_STATE_PROFILES,
  visualStateProfileFor,
  visualTierForMode,
} = require("../src/renderer/dust-v3-state-profile.js");

test("DustVisualStateProfile defines all visual dimensions for each Dust state", () => {
  for (const state of ["Idle", "Thinking", "Executing"]) {
    const profile = DUST_VISUAL_STATE_PROFILES[state];
    assert.equal(profile.state, state);
    for (const key of [
      "particleDensity",
      "pulseSpeed",
      "clusterStrength",
      "driftAmplitude",
      "propagationIntensity",
      "brightnessMultiplier",
    ]) {
      assert.equal(typeof profile[key], "number", `${state}.${key} should be numeric`);
    }
  }
});

test("DustVisualStateProfile makes state intensity visually distinguishable", () => {
  const { Idle, Thinking, Executing } = DUST_VISUAL_STATE_PROFILES;
  assert.ok(Idle.particleDensity < Thinking.particleDensity && Thinking.particleDensity < Executing.particleDensity);
  assert.ok(Idle.pulseSpeed < Thinking.pulseSpeed && Thinking.pulseSpeed < Executing.pulseSpeed);
  assert.ok(Idle.driftAmplitude < Thinking.driftAmplitude && Thinking.driftAmplitude < Executing.driftAmplitude);
  assert.ok(Idle.propagationIntensity < Thinking.propagationIntensity && Thinking.propagationIntensity < Executing.propagationIntensity);
  assert.ok(Idle.brightnessMultiplier < Thinking.brightnessMultiplier && Thinking.brightnessMultiplier < Executing.brightnessMultiplier);
  assert.ok(Idle.clusterStrength < Thinking.clusterStrength && Thinking.clusterStrength <= Executing.clusterStrength);
});

test("visualStateProfileFor maps runtime states and modes to canonical profiles", () => {
  assert.equal(visualStateProfileFor("Idle").state, "Idle");
  assert.equal(visualStateProfileFor("Planning").state, "Thinking");
  assert.equal(visualStateProfileFor("organizing").state, "Thinking");
  assert.equal(visualStateProfileFor("Executing").state, "Executing");
  assert.equal(visualStateProfileFor("processing").state, "Executing");
  assert.equal(visualStateProfileFor("unknown").state, "Idle");
  assert.equal(visualTierForMode("reconstructing"), "Executing");
});
