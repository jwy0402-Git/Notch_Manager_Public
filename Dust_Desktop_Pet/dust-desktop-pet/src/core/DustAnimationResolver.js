"use strict";

const fs = require("fs");
const path = require("path");

const STATE_VISUALS = Object.freeze({
  Sleep: { className: "dust-sleep", loop: "slow" },
  Idle: { className: "dust-idle", loop: "breath" },
  Listening: { className: "dust-listening", loop: "pulse" },
  Planning: { className: "dust-planning", loop: "orbit" },
  Executing: { className: "dust-executing", loop: "work" },
  Restoring: { className: "dust-restoring", loop: "restore" },
  Monitoring: { className: "dust-monitoring", loop: "scan" },
  Success: { className: "dust-success", loop: "burst" },
  Warning: { className: "dust-warning", loop: "alert" },
  Error: { className: "dust-error", loop: "shake" },
});

// Runtime DustStateMachine states → manifest asset state.
const STATE_TO_ASSET = Object.freeze({
  Sleep: "idle",
  Idle: "idle",
  Listening: "thinking",
  Planning: "thinking",
  Executing: "working",
  Restoring: "working",
  Monitoring: "working",
  Success: "success",
  Warning: "error",
  Error: "error",
});

const MANIFEST_FILE = "dust-assets.json";

class DustAnimationResolver {
  constructor(options = {}) {
    this.assetsDir = options.assetsDir || path.join(__dirname, "..", "..", "assets", "dust");
    this.manifestPath = options.manifestPath || path.join(this.assetsDir, MANIFEST_FILE);
    this._manifest = undefined; // undefined = not loaded yet, null = load failed
  }

  // Lazy-load and cache the manifest. Tolerates a missing/invalid file.
  getManifest() {
    if (this._manifest !== undefined) return this._manifest;
    try {
      this._manifest = JSON.parse(fs.readFileSync(this.manifestPath, "utf8"));
    } catch {
      this._manifest = null;
    }
    return this._manifest;
  }

  assetStateFor(state) {
    return STATE_TO_ASSET[state] || "idle";
  }

  resolve(snapshot) {
    const state = snapshot && snapshot.state ? snapshot.state : "Idle";
    const visual = STATE_VISUALS[state] || STATE_VISUALS.Idle;
    const animation = this.resolveAnimation(this.assetStateFor(state));
    return {
      state,
      className: visual.className,
      loop: visual.loop,
      asset: this.findAsset(state),
      label: labelForState(state),
      assetState: animation.assetState,
      animation,
    };
  }

  // Resolve a manifest asset state to a playable animation, following the
  // `fallback` chain (default → idle) until a ready state with frames is found.
  resolveAnimation(assetState) {
    const manifest = this.getManifest();
    const requested = assetState;
    if (!manifest || !manifest.states) {
      return emptyAnimation(requested);
    }
    const visited = new Set();
    let current = assetState;
    while (current && !visited.has(current)) {
      visited.add(current);
      const entry = manifest.states[current];
      if (!entry) {
        current = "idle";
        continue;
      }
      const frames = framesFor(entry, manifest);
      if (entry.ready && frames.length > 0) {
        return {
          assetState: current,
          requestedState: requested,
          frames,
          fps: entry.fps || 0,
          loop: entry.loop || "loop",
          ready: true,
          fallbackApplied: current !== requested,
        };
      }
      const next = entry.fallback;
      if (!next || next === current) break;
      current = next;
    }
    const reqEntry = manifest.states[requested] || {};
    return {
      assetState: requested,
      requestedState: requested,
      frames: [],
      fps: reqEntry.fps || 0,
      loop: reqEntry.loop || "static",
      ready: false,
      fallbackApplied: current !== requested,
    };
  }

  findAsset(state) {
    const dir = path.join(this.assetsDir, state.toLowerCase());
    for (const ext of [".webp", ".png", ".gif", ".svg"]) {
      const candidate = path.join(dir, `index${ext}`);
      if (fs.existsSync(candidate)) return candidate;
    }
    return null;
  }
}

// Resolve the frame list for a manifest state entry: direct frames, an idle
// `compose` base, or an overlay `ref`.
function framesFor(entry, manifest) {
  if (Array.isArray(entry.frames)) return entry.frames;
  if (entry.compose && entry.compose.base) {
    const base = manifest.base && manifest.base[entry.compose.base];
    return base && base.ready && Array.isArray(base.frames) ? base.frames : [];
  }
  if (entry.ref) {
    const [group, name] = entry.ref.split("/");
    const overlay = manifest[group] && manifest[group][name];
    return overlay && Array.isArray(overlay.frames) ? overlay.frames : [];
  }
  return [];
}

function emptyAnimation(requested) {
  return { assetState: requested, requestedState: requested, frames: [], fps: 0, loop: "static", ready: false, fallbackApplied: false };
}

function labelForState(state) {
  return {
    Sleep: "대기 중",
    Idle: "준비됨",
    Listening: "듣는 중",
    Planning: "계획 중",
    Executing: "실행 중",
    Restoring: "복원 중",
    Monitoring: "관찰 중",
    Success: "완료",
    Warning: "주의",
    Error: "오류",
  }[state] || state;
}

module.exports = {
  DustAnimationResolver,
  STATE_VISUALS,
  STATE_TO_ASSET,
};
