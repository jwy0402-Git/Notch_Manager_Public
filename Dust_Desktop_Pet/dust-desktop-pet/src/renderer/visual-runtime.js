"use strict";

// Dust v3 visual runtime.
// This first production layer uses a bound reference image as the stable
// cognition core and exposes only pulse parameters. It intentionally does not
// implement free particle simulation, shaders, color propagation, or reflection.
(function attachDustVisualRuntime(global) {
  const stateProfileApi = resolveStateProfileApi(global);
  const STATE_TO_MODE = Object.freeze({
    Sleep: "quiescent",
    Idle: "quiescent",
    Listening: "sensing",
    Planning: "organizing",
    Executing: "processing",
    Restoring: "reconstructing",
    Monitoring: "observing",
    Success: "resolved",
    Warning: "unstable",
    Error: "faulted",
  });

  // ---- Dust v3 Hybrid Grain: per-mode wave + colour config ------------------
  // wA = wave amplitude (px), wS = wave ring speed (cycles/s), wK = wave spatial freq
  // baseHue = anchor hue for radial colour gradient (centre = baseHue, outer = baseHue-120°)
  //
  // Colour story across modes (must feel clearly distinct):
  //   idle      →  185° cyan/aqua  (calm, cool, floating)
  //   thinking  →  238° blue       (focused, concentrating — between idle and executing)
  //   executing →  275° violet     (electric, intense, high-energy — opposite of idle)
  //   warning   →   40° amber      (tension, heat)
  //   error     →   10° red-orange (critical, alarm)
  const GRAIN_CFG = Object.freeze({
    quiescent:      { wA:  9, wS: 0.024, wK: 0.088, baseHue: 185 },  // idle   — cyan/aqua
    observing:      { wA:  9, wS: 0.024, wK: 0.088, baseHue: 192 },
    resolved:       { wA: 11, wS: 0.020, wK: 0.082, baseHue: 160 },
    sensing:        { wA: 18, wS: 0.042, wK: 0.072, baseHue: 238 },  // think  — blue
    organizing:     { wA: 18, wS: 0.042, wK: 0.072, baseHue: 245 },
    processing:     { wA: 30, wS: 0.082, wK: 0.135, baseHue: 275 },  // exec   — violet
    reconstructing: { wA: 28, wS: 0.075, wK: 0.128, baseHue: 288 },
    unstable:       { wA: 20, wS: 0.042, wK: 0.105, baseHue:  40 },  // warn   — amber
    faulted:        { wA: 22, wS: 0.050, wK: 0.118, baseHue:  10 },  // error  — red
  });

  // ── Hybrid cosmic-HUD renderer config (ported from the approved prototype) ──
  // Drives the canvas field: a glassy depth core, a 3D particle cloud with motion
  // trails, a state gauge ring, and consistent per-state glyphs. Rendered additively
  // on a TRANSPARENT canvas so it composites cleanly over the desktop (no panel).
  const FIELD_TAU = Math.PI * 2;
  const FIELD_SQUASH = 0.9;
  const FIELD_HIST = 14;
  const DUST_VIS = Object.freeze({
    idle:      { coh: 0.20, breath: 0.55, glow: 0.50, sw: 0.22, gauge: "idle",  core: [198, 190, 255], mid: [120, 110, 228], part: [156, 176, 255], acc: [120, 140, 255] },
    thinking:  { coh: 0.58, breath: 1.05, glow: 0.80, sw: 0.62, gauge: "sweep", core: [208, 238, 255], mid: [88, 178, 255],  part: [164, 216, 255], acc: [90, 200, 255] },
    executing: { coh: 0.95, breath: 1.80, glow: 1.05, sw: 1.10, gauge: "fill",  core: [255, 236, 206], mid: [255, 176, 86],  part: [255, 208, 148], acc: [255, 184, 72] },
    success:   { coh: 0.80, breath: 0.85, glow: 0.95, sw: 0.40, gauge: "full",  core: [224, 255, 238], mid: [90, 222, 152],  part: [152, 240, 200], acc: [58, 212, 140] },
    warning:   { coh: 0.62, breath: 1.10, glow: 0.90, sw: 0.60, gauge: "sweep", core: [255, 228, 176], mid: [245, 150, 40],  part: [255, 205, 130], acc: [250, 170, 50] },
    error:     { coh: 0.60, breath: 1.20, glow: 0.95, sw: 0.60, gauge: "sweep", core: [255, 206, 206], mid: [235, 72, 72],   part: [255, 150, 150], acc: [235, 85, 85] },
  });
  const MODE_TO_VIS = Object.freeze({
    quiescent: "idle", observing: "idle", resolved: "success",
    sensing: "thinking", organizing: "thinking",
    unstable: "warning", faulted: "error",
    processing: "executing", reconstructing: "executing",
  });
  function fieldRgba(c, a) { const v = a < 0 ? 0 : a > 1 ? 1 : a; return "rgba(" + (c[0] | 0) + "," + (c[1] | 0) + "," + (c[2] | 0) + "," + v + ")"; }
  function fieldLighten(c, a) { return [Math.min(255, c[0] + a), Math.min(255, c[1] + a), Math.min(255, c[2] + a)]; }
  function fieldLerpArr(A, B, t) { for (let i = 0; i < 3; i++) A[i] = A[i] + (B[i] - A[i]) * t; }

  class DustVisualStateAdapter {
    fromSnapshot(snapshot = {}) {
      const state = snapshot.state || "Idle";
      const mode = STATE_TO_MODE[state] || STATE_TO_MODE.Idle;
      const profile = stateProfileApi.visualStateProfileFor({ state, mode });
      return {
        schemaVersion: 1,
        family: "cognition",
        mode,
        state,
        visualState: profile.state,
        profile,
        severity: snapshot.severity || "info",
        source: snapshot.source || "system",
        activeTaskCount: Number(snapshot.activeTaskCount) || 0,
        blocking: !!snapshot.blockingState,
        completed: !!snapshot.completionState,
      };
    }
  }

  class DustVisualPluginRegistry {
    constructor(options = {}) {
      this.adapter = options.adapter || new DustVisualStateAdapter();
      this.plugins = new Map();
      this.active = null;
    }

    register(plugin) {
      if (!plugin || !plugin.id) throw new Error("visual plugin id is required");
      this.plugins.set(plugin.id, plugin);
      return plugin;
    }

    has(id) {
      return this.plugins.has(id);
    }

    activate(id, context = {}) {
      const plugin = this.plugins.get(id);
      if (!plugin) return false;
      if (this.active && this.active !== plugin && typeof this.active.deactivate === "function") {
        this.active.deactivate(context);
      }
      this.active = plugin;
      if (typeof plugin.activate === "function") plugin.activate(context);
      return true;
    }

    update(snapshot, context = {}) {
      if (!this.active || typeof this.active.update !== "function") return false;
      return this.active.update(this.adapter.fromSnapshot(snapshot), snapshot || {}, context);
    }

    deactivate(context = {}) {
      if (this.active && typeof this.active.deactivate === "function") this.active.deactivate(context);
      this.active = null;
    }
  }

  // Canvas + requestAnimationFrame procedural particle engine — Dust v3 Hybrid Grain.
  // Full 4-layer pipeline: nebula haze → wave ring → bloom pass → grain + sub-grain.
  // Position-based HSL colour zones (zH) replace the old monochromatic white dots.
  // Falls back to CSS particles when a 2D context or rAF is unavailable.
  class DustV3CanvasField {
    constructor(options = {}) {
      this.model = options.model || (global && global.DustV3FieldModel) || null;
      this.requestFrame = options.requestFrame
        || (typeof requestAnimationFrame === "function" ? (cb) => requestAnimationFrame(cb) : null);
      this.cancelFrame = options.cancelFrame
        || (typeof cancelAnimationFrame === "function" ? (id) => cancelAnimationFrame(id) : null);
      this.canvas = null;
      this.ctx = null;
      this.profile = this.model ? this.model.canvasFieldProfile("quiescent") : null;
      this.visualProfile = stateProfileApi.visualStateProfileFor("Idle");
      this.energy = this.profile ? this.profile.energy : 0.3;
      this.targetEnergy = this.energy;
      this.grainCfg = GRAIN_CFG.quiescent;
      this.rafId = null;
      this.lastTs = 0;
      this.startTime = 0;
      this.dpr = 1;
      this.cx = 0;
      this.cy = 0;
      this.available = false;
      // User-adjustable params (set via setParams; normalised 0-2 range)
      this.particleScale = 1.0;
      this.waveScale    = 0.5;
      this.hazeScale    = 0.5;
      // Hybrid cosmic-HUD renderer state (ported from approved prototype).
      this.parts = [];
      this.visKey = "idle";
      this.cur = {
        coh: DUST_VIS.idle.coh, breath: DUST_VIS.idle.breath, glow: DUST_VIS.idle.glow, sw: DUST_VIS.idle.sw,
        core: DUST_VIS.idle.core.slice(), mid: DUST_VIS.idle.mid.slice(),
        part: DUST_VIS.idle.part.slice(), acc: DUST_VIS.idle.acc.slice(),
      };
      this.glyphA = { idle: 1, thinking: 0, executing: 0, success: 0, warning: 0, error: 0 };
      this.gphase = 0;
      this.fillp = 0;
      this._lastDraw = 0;
      this.tick = this.tick.bind(this);
    }

    mount(host) {
      if (!this.model || !this.requestFrame || !host) return false;
      if (typeof document === "undefined" || typeof document.createElement !== "function") return false;
      const canvas = document.createElement("canvas");
      if (!canvas || typeof canvas.getContext !== "function") return false;
      const ctx = canvas.getContext("2d");
      if (!ctx) return false;
      canvas.className = "dust-v3-canvas";
      canvas.setAttribute("aria-hidden", "true");
      this.canvas = canvas;
      this.ctx = ctx;
      if (!canvas.parentNode) host.appendChild(canvas);
      this.resize();
      this.buildParticles();
      this.available = true;
      return true;
    }

    // Build the 3D particle cloud (spherical shell, eased radius, motion trails).
    buildParticles() {
      const n = Math.max(24, Math.min(110, Math.round(70 * (this.particleScale || 1))));
      const parts = new Array(n);
      for (let i = 0; i < n; i++) {
        parts[i] = {
          theta: Math.random() * FIELD_TAU,
          phi: Math.asin(Math.random() * 2 - 1),
          r: 0,
          rOut: 70 + Math.random() * 52,
          rIn: 34 + Math.random() * 26,
          dth: (Math.random() - 0.5) * 0.22,
          dphi: (Math.random() - 0.5) * 0.28,
          sz0: 0.55 + Math.random() * 1.4,
          hx: [], hy: [],
          _x: 0, _y: 0, _sz: 0, _s: 1, _a: 0,
        };
      }
      this.parts = parts;
    }

    resize() {
      const dpr = (global && global.devicePixelRatio) || 1;
      const w = this.canvas.clientWidth || 184;
      const h = this.canvas.clientHeight || 184;
      this.dpr = dpr;
      this.canvas.width = Math.round(w * dpr);
      this.canvas.height = Math.round(h * dpr);
      this.cx = this.canvas.width / 2;
      this.cy = this.canvas.height / 2;
    }

    setMode(mode, visualProfile = null) {
      if (!this.model) return;
      this.visualProfile = visualProfile || stateProfileApi.visualStateProfileFor(mode);
      this.profile = this.model.canvasFieldProfile(mode, this.visualProfile);
      this.targetEnergy = this.profile.energy;
      this.grainCfg = GRAIN_CFG[mode] || GRAIN_CFG.quiescent;
      const key = MODE_TO_VIS[mode] || "idle";
      if (key === "executing" && this.visKey !== "executing") this.fillp = 0;
      this.visKey = key;
    }

    // Live-update visual scale params (called by the settings sliders/buttons).
    // All values are a normalised 0-2 multiplier (1.0 = default).
    setParams({ particleScale, waveScale, hazeScale } = {}) {
      if (particleScale != null) this.particleScale = Math.max(0, Math.min(2, particleScale));
      if (waveScale    != null) this.waveScale    = Math.max(0, Math.min(2, waveScale));
      if (hazeScale    != null) this.hazeScale    = Math.max(0, Math.min(2, hazeScale));
    }

    start() {
      if (!this.available || this.rafId !== null) return;
      this.startTime = 0;
      this.lastTs = 0;
      this.rafId = this.requestFrame(this.tick);
    }

    stop() {
      if (this.rafId !== null && this.cancelFrame) this.cancelFrame(this.rafId);
      this.rafId = null;
    }

    tick(ts) {
      this.rafId = this.requestFrame(this.tick);
      if (typeof document !== "undefined" && document.hidden) { this.lastTs = ts; return; }
      if (!this.startTime) { this.startTime = ts; this.lastTs = ts; }
      const dt = Math.min(0.05, (ts - this.lastTs) / 1000) || 0;
      this.lastTs = ts;
      this.energy = this.model.lerpEnergy(this.energy, this.targetEnergy, dt);
      this.draw((ts - this.startTime) / 1000);
    }

    // Hybrid cosmic-HUD renderer. Everything composites additively on a TRANSPARENT
    // canvas, so the avatar floats cleanly over the desktop (no panel / no square).
    //   - glassy depth core with offset highlight + rim light (tamed central glare)
    //   - 3D particle cloud on a spherical shell, with motion trails (no flat axis)
    //   - state gauge ring + consistent per-state glyph (cross-fades on change)
    draw(t) {
      const ctx = this.ctx;
      if (!ctx) return;
      const W = this.canvas.width, H = this.canvas.height;
      const cx = this.cx, cy = this.cy;
      const M = Math.min(cx, cy);
      const s = M / 170;                       // size unit (proportional to canvas)
      const dt = Math.min(0.05, t - (this._lastDraw || t));
      this._lastDraw = t;

      const T = DUST_VIS[this.visKey] || DUST_VIS.idle;
      const cur = this.cur;
      const k = Math.min(1, dt * 2.6);
      cur.coh += (T.coh - cur.coh) * k;
      cur.breath += (T.breath - cur.breath) * k;
      cur.glow += (T.glow - cur.glow) * k;
      cur.sw += (T.sw - cur.sw) * k;
      fieldLerpArr(cur.core, T.core, k);
      fieldLerpArr(cur.mid, T.mid, k);
      fieldLerpArr(cur.part, T.part, k);
      fieldLerpArr(cur.acc, T.acc, k);
      for (const gk in this.glyphA) {
        this.glyphA[gk] += ((this.visKey === gk ? 1 : 0) - this.glyphA[gk]) * Math.min(1, dt * 4);
      }
      this.gphase += dt * 1.25;
      this.fillp += dt * 0.5; if (this.fillp > 1) this.fillp = 0;

      const bright = Math.max(0.4, Number(this.visualProfile && this.visualProfile.brightnessMultiplier) || 1);
      const glow = cur.glow * bright;
      const br = 1 + 0.06 * Math.sin(t * cur.breath * 2.1);
      const coreR = 40 * s * br;

      const parts = this.parts;
      for (let j = 0; j < parts.length; j++) {
        const p = parts[j];
        const tR = (p.rOut + (p.rIn - p.rOut) * cur.coh) * s;
        p.r += (tR - p.r) * Math.min(1, dt * 1.7);
        p.theta += dt * (cur.sw + p.dth);
        p.phi += dt * p.dphi;
        const cphi = Math.cos(p.phi);
        const sx = p.r * cphi * Math.cos(p.theta);
        const sy = p.r * Math.sin(p.phi);
        const sz = p.r * cphi * Math.sin(p.theta);
        const x = cx + sx, y = cy + sy * FIELD_SQUASH;
        const d = (sz / (p.r || 1) + 1) / 2;
        p._x = x; p._y = y; p._sz = sz;
        p._s = (0.55 + 0.9 * d) * p.sz0 * s;
        p._a = (0.28 + 0.72 * d) * (0.5 + 0.45 * cur.coh);
        p.hx.unshift(x); p.hy.unshift(y);
        if (p.hx.length > FIELD_HIST) { p.hx.pop(); p.hy.pop(); }
      }

      ctx.clearRect(0, 0, W, H);
      ctx.globalCompositeOperation = "lighter";

      const gb = ctx.createRadialGradient(cx, cy, 0, cx, cy, coreR * 2.5);
      gb.addColorStop(0, fieldRgba(cur.mid, 0.3 * glow));
      gb.addColorStop(0.5, fieldRgba(cur.mid, 0.1 * glow));
      gb.addColorStop(1, fieldRgba(cur.mid, 0));
      ctx.fillStyle = gb;
      ctx.beginPath(); ctx.arc(cx, cy, coreR * 2.5, 0, FIELD_TAU); ctx.fill();

      const tickR = 95 * s;
      ctx.lineWidth = Math.max(0.5, s);
      ctx.strokeStyle = fieldRgba(cur.acc, 0.2 * Math.min(1.4, glow));
      for (let i = 0; i < 48; i++) {
        const an = i / 48 * FIELD_TAU + this.gphase * 0.3;
        ctx.beginPath();
        ctx.moveTo(cx + Math.cos(an) * (tickR - 3 * s), cy + Math.sin(an) * (tickR - 3 * s));
        ctx.lineTo(cx + Math.cos(an) * tickR, cy + Math.sin(an) * tickR);
        ctx.stroke();
      }

      let gs = -Math.PI / 2, ge = gs, gA = 0.78;
      if (T.gauge === "idle") { gA = 0.12; ge = gs + 0.5; }
      else if (T.gauge === "sweep") { gs = -Math.PI / 2 + this.gphase; ge = gs + Math.PI * 0.5; }
      else if (T.gauge === "fill") { ge = gs + this.fillp * Math.PI * 1.85; }
      else { ge = gs + FIELD_TAU; }
      ctx.strokeStyle = fieldRgba(cur.acc, gA);
      ctx.lineWidth = 2.6 * s; ctx.lineCap = "round";
      ctx.beginPath(); ctx.arc(cx, cy, 84 * s, gs, ge); ctx.stroke();

      for (let j = 0; j < parts.length; j++) if (parts[j]._sz < 0) this.paintParticle(parts[j]);

      const hi = fieldLighten(cur.core, 36);
      const g2 = ctx.createRadialGradient(cx - coreR * 0.3, cy - coreR * 0.32, coreR * 0.08, cx, cy, coreR);
      g2.addColorStop(0, fieldRgba(hi, 0.7 * Math.min(1.3, glow)));
      g2.addColorStop(0.4, fieldRgba(cur.core, 0.44 * glow));
      g2.addColorStop(0.8, fieldRgba(cur.mid, 0.15 * glow));
      g2.addColorStop(1, fieldRgba(cur.mid, 0));
      ctx.fillStyle = g2;
      ctx.beginPath(); ctx.arc(cx, cy, coreR, 0, FIELD_TAU); ctx.fill();
      ctx.strokeStyle = fieldRgba(hi, 0.4);
      ctx.lineWidth = 1.5 * s;
      ctx.beginPath(); ctx.arc(cx, cy, coreR * 0.93, 3.66, 5.76); ctx.stroke();
      ctx.fillStyle = fieldRgba(hi, 0.38);
      ctx.beginPath(); ctx.arc(cx - coreR * 0.34, cy - coreR * 0.36, coreR * 0.12, 0, FIELD_TAU); ctx.fill();

      for (let j = 0; j < parts.length; j++) if (parts[j]._sz >= 0) this.paintParticle(parts[j]);

      this.paintGlyphs(cx, cy, coreR, s, t);
      ctx.globalCompositeOperation = "source-over";
    }

    // One particle: additive motion trail (length = FIELD_HIST) + soft head.
    paintParticle(p) {
      const ctx = this.ctx;
      const L = p.hx.length;
      ctx.lineCap = "round";
      for (let i = 1; i < L; i++) {
        const f = 1 - i / L;
        ctx.strokeStyle = fieldRgba(this.cur.part, p._a * f * 0.55);
        ctx.lineWidth = Math.max(0.4, p._s * f);
        ctx.beginPath();
        ctx.moveTo(p.hx[i - 1], p.hy[i - 1]);
        ctx.lineTo(p.hx[i], p.hy[i]);
        ctx.stroke();
      }
      ctx.fillStyle = fieldRgba(this.cur.part, p._a * 0.24);
      ctx.beginPath(); ctx.arc(p._x, p._y, p._s * 2.5, 0, FIELD_TAU); ctx.fill();
      ctx.fillStyle = fieldRgba(this.cur.part, p._a);
      ctx.beginPath(); ctx.arc(p._x, p._y, p._s, 0, FIELD_TAU); ctx.fill();
    }

    // Consistent per-state glyph in the core; cross-fades between states.
    // idle=ring, thinking=3 dots, executing=chevron, success=check, warning=!, error=x.
    paintGlyphs(cx, cy, coreR, s, t) {
      const ctx = this.ctx;
      const G = this.glyphA;
      const g = coreR * 0.46;
      const col = fieldLighten(this.cur.core, 90);
      ctx.lineCap = "round"; ctx.lineJoin = "round"; ctx.lineWidth = 1.9 * s;
      if (G.idle > 0.01) {
        ctx.strokeStyle = fieldRgba(col, 0.85 * G.idle);
        ctx.beginPath(); ctx.arc(cx, cy, g * 0.5, 0, FIELD_TAU); ctx.stroke();
      }
      if (G.thinking > 0.01) {
        for (let i = 0; i < 3; i++) {
          const pp = 0.35 + 0.65 * Math.max(0, Math.sin(t * 3 - i * 0.95));
          ctx.fillStyle = fieldRgba(col, 0.9 * G.thinking * pp);
          ctx.beginPath(); ctx.arc(cx + (i - 1) * g * 0.62, cy, 2 * s, 0, FIELD_TAU); ctx.fill();
        }
      }
      if (G.executing > 0.01) {
        const nx = Math.sin(t * 3) * g * 0.08;
        ctx.strokeStyle = fieldRgba(col, 0.92 * G.executing);
        ctx.beginPath();
        ctx.moveTo(cx - g * 0.28 + nx, cy - g * 0.55);
        ctx.lineTo(cx + g * 0.42 + nx, cy);
        ctx.lineTo(cx - g * 0.28 + nx, cy + g * 0.55);
        ctx.stroke();
      }
      if (G.success > 0.01) {
        ctx.strokeStyle = fieldRgba(col, 0.92 * G.success);
        ctx.beginPath();
        ctx.moveTo(cx - g * 0.6, cy);
        ctx.lineTo(cx - g * 0.12, cy + g * 0.46);
        ctx.lineTo(cx + g * 0.62, cy - g * 0.5);
        ctx.stroke();
      }
      if (G.warning > 0.01) {
        ctx.strokeStyle = fieldRgba(col, 0.92 * G.warning);
        ctx.beginPath(); ctx.moveTo(cx, cy - g * 0.5); ctx.lineTo(cx, cy + g * 0.16); ctx.stroke();
        ctx.fillStyle = fieldRgba(col, 0.92 * G.warning);
        ctx.beginPath(); ctx.arc(cx, cy + g * 0.46, 1.7 * s, 0, FIELD_TAU); ctx.fill();
      }
      if (G.error > 0.01) {
        ctx.strokeStyle = fieldRgba(col, 0.92 * G.error);
        ctx.beginPath();
        ctx.moveTo(cx - g * 0.45, cy - g * 0.45); ctx.lineTo(cx + g * 0.45, cy + g * 0.45);
        ctx.moveTo(cx + g * 0.45, cy - g * 0.45); ctx.lineTo(cx - g * 0.45, cy + g * 0.45);
        ctx.stroke();
      }
    }

    destroy() {
      this.stop();
      if (this.canvas && this.canvas.parentNode) this.canvas.parentNode.removeChild(this.canvas);
      this.canvas = null;
      this.ctx = null;
      this.available = false;
    }
  }

  class DustV3ArchitecturePlugin {
    constructor(options = {}) {
      this.id = "dust-v3";
      this.label = "Dust v3";
      this.lastTarget = null;
      this.masterUrl = options.masterUrl || "";
      this.engine = options.engine === "css" ? "css" : "canvas"; // canvas is default; css is fallback
      this.host = null;
      this.core = null;
      this.particleLayer = null;
      this.particles = [];
      this.canvasField = null;
      this.pinnedMode = null; // set by setUserMode(); overrides auto-state
    }

    activate(context = {}) {
      this.lastTarget = null;
      const avatar = context.avatarEl;
      if (!avatar) return;
      avatar.dataset.visualPlugin = this.id;
      if (typeof document === "undefined" || typeof avatar.querySelector !== "function") return;
      this.host = avatar.querySelector(".dust-v3-field") || document.createElement("span");
      this.host.className = "dust-v3-field";
      this.host.setAttribute("aria-hidden", "true");
      this.core = this.host.querySelector(".dust-v3-core") || document.createElement("span");
      this.core.className = "dust-v3-core";
      if (this.masterUrl) this.core.style.setProperty("--dust-v3-master", `url("${this.masterUrl}")`);
      this.particleLayer = this.host.querySelector(".dust-v3-particles") || document.createElement("span");
      this.particleLayer.className = "dust-v3-particles";
      if (!this.particles.length) this.buildParticles();
      for (const particle of this.particles) {
        if (!particle.parentNode) this.particleLayer.appendChild(particle);
      }
      if (!this.particleLayer.parentNode) this.host.appendChild(this.particleLayer);
      if (!this.core.parentNode) this.host.appendChild(this.core);
      if (!this.host.parentNode) avatar.appendChild(this.host);
      this.applyEngine();
    }

    // Choose canvas vs CSS. CSS particle substrate is always kept; only visibility
    // (via data-engine) and the canvas rAF loop change. Falls back to CSS if the
    // canvas cannot be created.
    applyEngine() {
      if (!this.host) return;
      if (this.engine === "canvas") {
        if (!this.canvasField) this.canvasField = new DustV3CanvasField({ model: global && global.DustV3FieldModel });
        if (!this.canvasField.available) this.canvasField.mount(this.host);
        if (this.canvasField.available) {
          if (this.lastTarget) this.canvasField.setMode(this.lastTarget.mode, this.lastTarget.profile);
          this.canvasField.start();
          this.host.dataset.engine = "canvas";
          // Canvas renders the core glow additively on a transparent surface —
          // hide the external master.png sprite so it doesn't bleed through.
          if (this.core) this.core.style.display = "none";
          return;
        }
        this.engine = "css"; // automatic fallback when canvas is unavailable
      }
      // CSS engine: release the canvas entirely so the CSS particle layer is the
      // sole, clean fallback. Re-toggling to canvas rebuilds it cheaply.
      if (this.canvasField) { this.canvasField.destroy(); this.canvasField = null; }
      // Restore core sprite for CSS mode.
      if (this.core) this.core.style.display = "";
      this.host.dataset.engine = "css";
    }

    setEngine(engine) {
      this.engine = engine === "css" ? "css" : "canvas";
      this.applyEngine();
    }

    // Proxy visual params (particleScale, waveScale, hazeScale) to the canvas field.
    setParams(params) {
      if (this.canvasField) this.canvasField.setParams(params);
    }

    // Pin a user-chosen mode ("idle"|"thinking"|"executing") that overrides the
    // automatic cognitive state. Maps to the fine-grained mode strings used by
    // DustV3FieldModel.  Pass null/undefined to restore auto-state.
    setUserMode(userMode) {
      const map = { idle: "quiescent", thinking: "sensing", executing: "processing" };
      this.pinnedMode = map[userMode] || null;
      if (this.pinnedMode && this.canvasField) this.canvasField.setMode(this.pinnedMode);
    }

    update(target) {
      this.lastTarget = target;
      if (this.host) this.host.dataset.mode = target.mode;
      if (this.core) applyPulseProfile(this.core, target.profile);
      // Always drive the CSS substrate so it stays a hot fallback (and backs tests).
      if (this.particleLayer) applyParticleProfile(this.particleLayer, this.particles, target.profile);
      if (this.engine === "canvas" && this.canvasField && this.canvasField.available) {
        // Pinned mode overrides the automatic cognitive state mode.
        this.canvasField.setMode(this.pinnedMode || target.mode, this.pinnedMode ? null : target.profile);
      }
      return true;
    }

    buildParticles() {
      this.particles = Array.from({ length: 44 }, (_, index) => createBoundParticle(index));
    }

    deactivate(context = {}) {
      this.lastTarget = null;
      if (context.avatarEl && context.avatarEl.dataset.visualPlugin === this.id) {
        delete context.avatarEl.dataset.visualPlugin;
      }
      if (this.canvasField) { this.canvasField.destroy(); this.canvasField = null; }
      if (this.host && this.host.parentNode) this.host.parentNode.removeChild(this.host);
      this.host = null;
      this.core = null;
      this.particleLayer = null;
    }
  }

  function applyPulseProfile(el, visualProfile) {
    const profile = pulseProfile(visualProfile);
    el.style.setProperty("--dust-v3-pulse-duration", profile.duration);
    el.style.setProperty("--dust-v3-compress-scale", profile.compress);
    el.style.setProperty("--dust-v3-expand-scale", profile.expand);
    el.style.setProperty("--dust-v3-settle-scale", profile.settle);
    el.style.setProperty("--dust-v3-core-opacity", profile.opacity);
    el.style.setProperty("--dust-v3-brightness", profile.brightness);
  }

  function pulseProfile(visualProfile) {
    const profile = visualProfile || stateProfileApi.visualStateProfileFor("Idle");
    const pulse = clamp01(profile.pulseSpeed);
    const brightness = Math.max(0.2, Number(profile.brightnessMultiplier) || 1);
    return {
      duration: `${(7.6 - pulse * 4.7).toFixed(1)}s`,
      compress: String((0.96 - pulse * 0.08).toFixed(3)),
      expand: String((1.02 + pulse * 0.12).toFixed(3)),
      settle: String((1 + pulse * 0.01).toFixed(3)),
      opacity: String(Math.min(1, 0.76 + brightness * 0.18).toFixed(3)),
      brightness: String(brightness.toFixed(2)),
    };
  }

  function createBoundParticle(index) {
    const el = document.createElement("span");
    el.className = "dust-v3-particle";
    el.dataset.index = String(index);
    const seed = seededParticle(index);
    el.__dustSeed = seed;
    el.style.setProperty("--dust-p-home-x", `${seed.homeX}px`);
    el.style.setProperty("--dust-p-home-y", `${seed.homeY}px`);
    el.style.setProperty("--dust-p-drift-x", `${seed.driftX}px`);
    el.style.setProperty("--dust-p-drift-y", `${seed.driftY}px`);
    el.style.setProperty("--dust-p-attach-x", `${seed.attachX}px`);
    el.style.setProperty("--dust-p-attach-y", `${seed.attachY}px`);
    el.style.setProperty("--dust-p-size", `${seed.size}px`);
    el.style.setProperty("--dust-p-delay", `${seed.delay}s`);
    el.style.setProperty("--dust-p-opacity", String(seed.opacity));
    return el;
  }

  function seededParticle(index) {
    const angle = index * 2.399963229728653;
    const band = (index % 11) / 10;
    const radius = 10 + Math.sqrt(band) * 46 + ((index * 7) % 9);
    const homeX = Math.round(Math.cos(angle) * radius);
    const homeY = Math.round(Math.sin(angle) * radius * 0.78);
    const drift = 2 + (index % 5);
    return {
      homeX,
      homeY,
      driftX: Math.round(Math.cos(angle + 1.2) * drift),
      driftY: Math.round(Math.sin(angle - 0.7) * drift),
      attachX: Math.round(homeX * 0.58),
      attachY: Math.round(homeY * 0.58),
      size: 1 + (index % 4) * 0.55,
      delay: -((index % 17) * 0.23),
      opacity: 0.3 + ((index % 6) * 0.07),
    };
  }

  function applyParticleProfile(layer, particles, visualProfile) {
    const profile = particleProfile(visualProfile);
    layer.style.setProperty("--dust-p-duration", profile.duration);
    layer.style.setProperty("--dust-p-cluster-scale", profile.clusterScale);
    layer.style.setProperty("--dust-p-field-opacity", profile.opacity);
    layer.style.setProperty("--dust-p-density-wave", profile.densityWave);
    layer.style.setProperty("--dust-p-brightness", profile.brightness);
    layer.style.setProperty("--dust-p-propagation", profile.propagation);
    particles.forEach((particle, index) => {
      const seed = particle.__dustSeed || { driftX: 0, driftY: 0 };
      particle.style.setProperty("--dust-p-drift-x", `${Math.round(seed.driftX * profile.driftScale)}px`);
      particle.style.setProperty("--dust-p-drift-y", `${Math.round(seed.driftY * profile.driftScale)}px`);
      particle.hidden = index >= profile.count;
    });
  }

  function particleProfile(visualProfile) {
    const profile = visualProfile || stateProfileApi.visualStateProfileFor("Idle");
    const density = clamp01(profile.particleDensity);
    const pulse = clamp01(profile.pulseSpeed);
    const cluster = clamp01(profile.clusterStrength);
    const drift = clamp01(profile.driftAmplitude);
    const propagation = clamp01(profile.propagationIntensity);
    const brightness = Math.max(0.2, Number(profile.brightnessMultiplier) || 1);
    return {
      count: Math.min(44, Math.round(21 + density * 23)),
      duration: `${(7.6 - pulse * 4.7).toFixed(1)}s`,
      clusterScale: String((1.08 - cluster * 0.45).toFixed(2)),
      opacity: String((0.30 + density * 0.38).toFixed(2)),
      densityWave: String((1 + propagation * 0.35).toFixed(2)),
      driftScale: 0.5 + drift * 1.4,
      brightness: String(brightness.toFixed(2)),
      propagation: String(propagation.toFixed(2)),
    };
  }

  function clamp01(value) {
    const number = Number(value);
    if (!Number.isFinite(number)) return 0;
    return Math.max(0, Math.min(1, number));
  }

  function resolveStateProfileApi(rootRef) {
    if (rootRef && rootRef.DustVisualStateProfile) return rootRef.DustVisualStateProfile;
    if (typeof require === "function") {
      try {
        return require("./dust-v3-state-profile.js");
      } catch (_error) {
        // fall through to static fallback
      }
    }
    return {
      visualStateProfileFor(input) {
        const key = typeof input === "string" ? input : (input && (input.state || input.mode));
        if (key === "Executing" || key === "Restoring" || key === "processing" || key === "reconstructing") {
          return { state: "Executing", particleDensity: 1, pulseSpeed: 1, clusterStrength: 0.88, driftAmplitude: 0.9, propagationIntensity: 0.85, brightnessMultiplier: 1.18 };
        }
        if (key === "Planning" || key === "Listening" || key === "sensing" || key === "organizing" || key === "Warning" || key === "Error") {
          return { state: "Thinking", particleDensity: 0.68, pulseSpeed: 0.7, clusterStrength: 0.72, driftAmplitude: 0.52, propagationIntensity: 0.42, brightnessMultiplier: 0.95 };
        }
        return { state: "Idle", particleDensity: 0.45, pulseSpeed: 0.45, clusterStrength: 0.35, driftAmplitude: 0.3, propagationIntensity: 0.15, brightnessMultiplier: 0.78 };
      },
    };
  }

  global.DustVisualStateAdapter = DustVisualStateAdapter;
  global.DustVisualPluginRegistry = DustVisualPluginRegistry;
  global.DustV3ArchitecturePlugin = DustV3ArchitecturePlugin;
  global.DustV3CanvasField = DustV3CanvasField;
})(window);
