"use strict";

// DustSprite plays manifest-driven frame sequences on an <img> overlaid on the
// CSS avatar. When a state has no ready frames it hides the sprite so the CSS
// avatar (and its blink) keeps showing. Runs in the renderer as a global.
(function attachDustSprite(global) {
  const DEFAULT_FPS = 8;

  class DustSprite {
    constructor(avatarEl, imgEl) {
      this.avatarEl = avatarEl;
      this.imgEl = imgEl;
      this.manifest = null;
      this.baseUrl = "";
      this.cache = new Map(); // assetState -> resolved { frames(urls), fps, loop, ready }
      this.timer = null;
      this.currentState = null;
      this.frameUrls = [];
      this.frameIndex = 0;
      this.speedFactor = 1;
      this._anim = null;
    }

    // Playback speed multiplier (Settings → Avatar → Animation Speed).
    setSpeed(factor) {
      this.speedFactor = factor > 0 ? factor : 1;
      if (this.timer !== null && this._anim) {
        this.stopTimer();
        this.timer = global.setInterval(() => this.advance(this._anim), this.intervalFor(this._anim));
      }
    }

    intervalFor(anim) {
      return Math.max(1, Math.round(1000 / ((anim.fps || DEFAULT_FPS) * this.speedFactor)));
    }

    configure(manifest, baseUrl) {
      this.manifest = manifest || null;
      this.baseUrl = baseUrl || "";
      this.cache.clear();
      if (this.currentState) {
        const state = this.currentState;
        this.currentState = null;
        this.play(state);
      }
    }

    // Resolve an asset state to a playable animation, following manifest
    // `fallback` (default → idle) until a ready state with frames is found.
    resolve(assetState) {
      if (!this.manifest || !this.manifest.states) return null;
      if (this.cache.has(assetState)) return this.cache.get(assetState);
      const visited = new Set();
      let current = assetState;
      let result = { assetState, frames: [], fps: 0, loop: "static", ready: false };
      while (current && !visited.has(current)) {
        visited.add(current);
        const entry = this.manifest.states[current];
        if (!entry) { current = "idle"; continue; }
        const frames = this.framesFor(entry);
        if (entry.ready && frames.length > 0) {
          result = { assetState: current, frames, fps: entry.fps || DEFAULT_FPS, loop: entry.loop || "loop", ready: true };
          break;
        }
        const next = entry.fallback;
        if (!next || next === current) break;
        current = next;
      }
      this.cache.set(assetState, result);
      return result;
    }

    framesFor(entry) {
      let rel = [];
      if (Array.isArray(entry.frames)) rel = entry.frames;
      else if (entry.compose && entry.compose.base) {
        const base = this.manifest.base && this.manifest.base[entry.compose.base];
        rel = base && base.ready && Array.isArray(base.frames) ? base.frames : [];
      } else if (entry.ref) {
        const [group, name] = entry.ref.split("/");
        const overlay = this.manifest[group] && this.manifest[group][name];
        rel = overlay && Array.isArray(overlay.frames) ? overlay.frames : [];
      }
      return rel.map((p) => this.baseUrl + p);
    }

    play(assetState) {
      if (!assetState) return this.showCssAvatar();
      const anim = this.resolve(assetState);
      if (!anim || !anim.ready || anim.frames.length === 0) return this.showCssAvatar();
      // Already playing this resolved state — don't restart the loop.
      if (this.currentState === anim.assetState && this.timer !== null) return true;
      if (this.currentState === anim.assetState && anim.loop !== "loop") return true;
      this.start(anim);
      return true;
    }

    start(anim) {
      this.stopTimer();
      this.currentState = anim.assetState;
      this._anim = anim;
      this.frameUrls = anim.frames;
      this.frameIndex = 0;
      this.avatarEl.classList.add("sprite-active");
      this.showFrame(0);
      if (anim.frames.length <= 1 || anim.loop === "static") return;
      this.timer = global.setInterval(() => this.advance(anim), this.intervalFor(anim));
    }

    advance(anim) {
      const next = this.frameIndex + 1;
      if (next >= this.frameUrls.length) {
        if (anim.loop === "once") { this.stopTimer(); return; }
        this.frameIndex = 0;
      } else {
        this.frameIndex = next;
      }
      this.showFrame(this.frameIndex);
      // For a one-shot, stop as soon as the final frame is on screen.
      if (anim.loop === "once" && this.frameIndex === this.frameUrls.length - 1) {
        this.stopTimer();
      }
    }

    showFrame(i) {
      const url = this.frameUrls[i];
      if (url) this.imgEl.setAttribute("src", url);
    }

    showCssAvatar() {
      this.stopTimer();
      this.currentState = null;
      this._anim = null;
      this.frameUrls = [];
      this.avatarEl.classList.remove("sprite-active");
      this.imgEl.removeAttribute("src");
      return false;
    }

    stopTimer() {
      if (this.timer !== null) { global.clearInterval(this.timer); this.timer = null; }
    }
  }

  global.DustSprite = DustSprite;
})(window);
