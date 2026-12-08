"use strict";

// Pixel-theme avatar adapter (renderer global). Lets avatars be swapped by
// editing the theme manifest, not runtime code. Four cooperating classes:
//   DustAnimationManifest  — normalises a theme manifest into accessors
//   DustAvatarTheme        — a selectable theme (id/label/manifest/master)
//   DustAnimationPlayer    — plays frames; falls back to static master, then CSS
//   DustVisualStateResolver — runtime state → animation + overlay metadata
(function attachDustTheme(global) {
  const DEFAULT_FPS = 8;

  // Runtime DustStateMachine states → manifest stateVisuals token. Mirrors
  // core/DustAnimationResolver STATE_TO_ASSET so the renderer stays standalone.
  const STATE_TO_TOKEN = {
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
  };

  class DustAnimationManifest {
    constructor(manifest, baseUrl) {
      this.manifest = manifest || {};
      this.baseUrl = baseUrl || "";
    }

    getCurrentDefaultAnimation() {
      return this.manifest.currentDefaultAnimation || this.manifest.defaultAnimation || "default";
    }

    getAvailableAnimations() {
      if (Array.isArray(this.manifest.availableAnimations)) return this.manifest.availableAnimations;
      return Object.keys(this.manifest.animations || {});
    }

    getMasterUrl() {
      return this.manifest.master ? this.baseUrl + this.manifest.master : null;
    }

    getAnimation(name) {
      const anims = this.manifest.animations || {};
      const entry = anims[name] || anims[this.getCurrentDefaultAnimation()] || null;
      if (!entry) return { name, frames: [], fps: DEFAULT_FPS, loop: true, anchor: "bottom-center", fallbackToMaster: true };
      return {
        name,
        frames: (entry.frames || []).map((p) => this.baseUrl + p),
        fps: entry.fps || DEFAULT_FPS,
        loop: entry.loop !== false,
        anchor: entry.anchor || "bottom-center",
        fallbackToMaster: entry.fallbackToMaster !== false,
      };
    }

    // The single base animation actually played — independent of runtime state.
    getDefaultClip() {
      return this.getAnimation(this.getCurrentDefaultAnimation());
    }

    getStateVisual(token) {
      const visuals = this.manifest.stateVisuals || {};
      return visuals[token] || visuals.idle || { animation: this.getCurrentDefaultAnimation(), color: "neutral", icon: null };
    }

    hasState(token) {
      return !!(this.manifest.stateVisuals && this.manifest.stateVisuals[token]);
    }
  }

  class DustAvatarTheme {
    constructor({ id, label, manifest, baseUrl }) {
      this.id = id;
      this.label = label || id;
      this.manifest = new DustAnimationManifest(manifest, baseUrl);
      this.masterUrl = this.manifest.getMasterUrl();
      this.currentDefaultAnimation = this.manifest.getCurrentDefaultAnimation();
    }

    getStateVisual(token) { return this.manifest.getStateVisual(token); }
    getAnimation(name) { return this.manifest.getAnimation(name); }
    getDefaultClip() { return this.manifest.getDefaultClip(); }
    getAvailableAnimations() { return this.manifest.getAvailableAnimations(); }
    hasState(token) { return this.manifest.hasState(token); }
  }

  // Plays an explicit animation on the shared <img> overlay. Fallback chain:
  // frames → static master image → CSS avatar.
  class DustAnimationPlayer {
    constructor(avatarEl, imgEl) {
      this.avatarEl = avatarEl;
      this.imgEl = imgEl;
      this.timer = null;
      this.frames = [];
      this.frameIndex = 0;
      this.currentKey = null;
      this.speedFactor = 1;
      this._anim = null;
    }

    // Playback speed multiplier (Settings → Avatar → Animation Speed).
    setSpeed(factor) {
      this.speedFactor = factor > 0 ? factor : 1;
      if (this.timer !== null && this._anim) this.startFrames(this._anim, true);
    }

    intervalFor(anim) {
      return Math.max(1, Math.round(1000 / ((anim.fps || DEFAULT_FPS) * this.speedFactor)));
    }

    // animation: { frames:[url], fps, loop, anchor }; masterUrl: static fallback.
    playAnimation(animation, masterUrl) {
      const anim = animation || { frames: [] };
      if (anim.frames && anim.frames.length > 0) return this.startFrames(anim);
      if (masterUrl) return this.showStatic(masterUrl, anim.anchor);
      return this.showCssAvatar();
    }

    startFrames(anim, restart) {
      const key = `frames:${anim.frames[0]}:${anim.frames.length}`;
      if (!restart && this.currentKey === key && this.timer !== null) return true;
      const keepIndex = restart ? this.frameIndex : 0;
      this.stopTimer();
      this.currentKey = key;
      this._anim = anim;
      this.frames = anim.frames;
      this.frameIndex = keepIndex < anim.frames.length ? keepIndex : 0;
      this.applyAnchor(anim.anchor);
      this.avatarEl.classList.add("sprite-active");
      this.showFrame(this.frameIndex);
      if (anim.frames.length <= 1) return true;
      this.timer = global.setInterval(() => this.advance(anim), this.intervalFor(anim));
      return true;
    }

    advance(anim) {
      const next = this.frameIndex + 1;
      if (next >= this.frames.length) {
        if (anim.loop === false) { this.stopTimer(); return; }
        this.frameIndex = 0;
      } else {
        this.frameIndex = next;
      }
      this.showFrame(this.frameIndex);
    }

    showStatic(masterUrl, anchor) {
      this.stopTimer();
      this.currentKey = `static:${masterUrl}`;
      this._anim = null;
      this.frames = [];
      this.applyAnchor(anchor);
      this.avatarEl.classList.add("sprite-active");
      this.imgEl.setAttribute("src", masterUrl);
      return "static";
    }

    showFrame(i) {
      const url = this.frames[i];
      if (url) this.imgEl.setAttribute("src", url);
    }

    applyAnchor(anchor) {
      this.imgEl.setAttribute("data-anchor", anchor || "bottom-center");
    }

    showCssAvatar() {
      this.stopTimer();
      this.currentKey = null;
      this._anim = null;
      this.frames = [];
      this.avatarEl.classList.remove("sprite-active");
      this.imgEl.removeAttribute("src");
      return false;
    }

    stopTimer() {
      if (this.timer !== null) { global.clearInterval(this.timer); this.timer = null; }
    }
  }

  class DustVisualStateResolver {
    constructor(theme) {
      this.theme = theme;
    }

    tokenFor(runtimeState) {
      return STATE_TO_TOKEN[runtimeState] || "idle";
    }

    // Resolve a runtime state (Idle/Executing/…) or direct token (idle/working/…)
    // to OVERLAY metadata only. The base animation is intentionally NOT chosen
    // here — state never switches the character animation. Unknown → idle.
    resolve(runtimeState) {
      let token = "idle";
      if (STATE_TO_TOKEN[runtimeState]) token = STATE_TO_TOKEN[runtimeState];
      else if (this.theme.hasState(runtimeState)) token = runtimeState;
      const visual = this.theme.getStateVisual(token);
      return {
        token,
        color: visual.color || "neutral",
        icon: visual.icon || null,
      };
    }
  }

  global.DustAnimationManifest = DustAnimationManifest;
  global.DustAvatarTheme = DustAvatarTheme;
  global.DustAnimationPlayer = DustAnimationPlayer;
  global.DustVisualStateResolver = DustVisualStateResolver;
})(window);
