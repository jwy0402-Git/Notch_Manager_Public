"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const model = require("../src/renderer/dust-v3-field-model.js");

const {
  RADIUS_MAX, canvasFieldProfile, seedParticle, clampRadius, lerpEnergy, stepParticle,
} = model;

test("canvasFieldProfile maps cognition modes to idle/thinking/executing tiers", () => {
  assert.equal(canvasFieldProfile("quiescent").visualState, "Idle");
  assert.equal(canvasFieldProfile("observing").visualState, "Idle");
  assert.equal(canvasFieldProfile("organizing").visualState, "Thinking");
  assert.equal(canvasFieldProfile("sensing").visualState, "Thinking");
  assert.equal(canvasFieldProfile("processing").visualState, "Executing");
  assert.equal(canvasFieldProfile("reconstructing").visualState, "Executing");
  assert.equal(canvasFieldProfile("totally-unknown").visualState, "Idle"); // safe default
});

test("energy and circulation increase idle < thinking < executing", () => {
  const idle = canvasFieldProfile("quiescent");
  const thinking = canvasFieldProfile("organizing");
  const executing = canvasFieldProfile("processing");
  assert.ok(idle.energy < thinking.energy && thinking.energy < executing.energy);
  assert.ok(idle.angularSpeed < thinking.angularSpeed && thinking.angularSpeed < executing.angularSpeed);
  assert.ok(idle.count < thinking.count && thinking.count < executing.count);
  assert.ok(idle.driftAmp < thinking.driftAmp && thinking.driftAmp < executing.driftAmp);
  assert.ok(idle.propagationIntensity < thinking.propagationIntensity && thinking.propagationIntensity < executing.propagationIntensity);
  assert.ok(idle.brightnessMultiplier < thinking.brightnessMultiplier && thinking.brightnessMultiplier < executing.brightnessMultiplier);
});

test("thinking clusters tighter to the core than idle (inward clustering)", () => {
  assert.ok(canvasFieldProfile("organizing").meanRadius < canvasFieldProfile("quiescent").meanRadius);
});

test("canvasFieldProfile consumes an explicit DustVisualStateProfile", () => {
  const profile = canvasFieldProfile("quiescent", {
    state: "Executing",
    particleDensity: 1,
    pulseSpeed: 1,
    clusterStrength: 0.88,
    driftAmplitude: 0.9,
    propagationIntensity: 0.85,
    brightnessMultiplier: 1.18,
  });
  assert.equal(profile.visualState, "Executing");
  assert.equal(profile.count, 58);
  assert.equal(profile.brightnessMultiplier, 1.18);
});

test("clampRadius binds particles to the core (no free-floating, no bounce)", () => {
  const profile = model.PROFILES.executing;
  assert.equal(clampRadius(9999, profile), profile.maxRadius);
  assert.equal(clampRadius(-50, profile), model.RADIUS_MIN);
  assert.equal(clampRadius(40, profile), 40); // in-range untouched
});

test("stepParticle is deterministic for the same seed + time", () => {
  const seed = seedParticle(7, 58);
  const profile = canvasFieldProfile("organizing");
  const a = stepParticle(seed, 3.21, profile, 0.6);
  const b = stepParticle(seed, 3.21, profile, 0.6);
  assert.deepEqual(a, b);
});

test("stepParticle never lets a particle exceed the bound radius over a long sweep", () => {
  const profile = canvasFieldProfile("processing"); // highest energy / widest motion
  for (let i = 0; i < 58; i += 1) {
    const seed = seedParticle(i, 58);
    for (let t = 0; t < 120; t += 0.137) {
      const p = stepParticle(seed, t, profile, 1);
      assert.ok(p.radius <= RADIUS_MAX + 1e-9, `radius ${p.radius} exceeded bound at t=${t}`);
      assert.ok(p.alpha >= 0 && p.alpha <= 1, `alpha out of range: ${p.alpha}`);
    }
  }
});

test("lerpEnergy converges monotonically toward target without overshoot", () => {
  let energy = 0.3;
  const target = 0.92;
  let prev = energy;
  for (let i = 0; i < 200; i += 1) {
    energy = lerpEnergy(energy, target, 1 / 60);
    assert.ok(energy >= prev - 1e-12, "energy decreased while rising");
    assert.ok(energy <= target + 1e-9, "energy overshot target");
    prev = energy;
  }
  assert.ok(Math.abs(energy - target) < 1e-3, "did not converge close to target");
});
