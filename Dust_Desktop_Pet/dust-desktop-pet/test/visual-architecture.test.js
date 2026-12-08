"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const { DustThemeRegistry } = require("../src/core/DustThemeRegistry");

global.window = global;
require("../src/renderer/dust-v3-state-profile.js");
require("../src/renderer/visual-runtime.js");

test("Dust v3 theme descriptor is feature-gated and points to the master reference", () => {
  const registry = new DustThemeRegistry({ themes: [{ id: "dust-3d", label: "Dust 3D" }] });

  assert.equal(registry.list().some((theme) => theme.id === "dust-v3"), false);

  const v3 = registry.list({ includeV3: true }).find((theme) => theme.id === "dust-v3");
  assert.equal(v3.label, "Dust v3");
  assert.equal(v3.engine, "cognition-v3");
  assert.equal(v3.master, "master.png");
  assert.match(v3.masterUrl, /Cosmic-dust\/master\.png$/);
  assert.deepEqual(v3.sheet, { columns: 3, rows: 2, cell: 4 });
  assert.equal("manifest" in v3, false);
});

test("DustVisualStateAdapter exposes abstract cognition modes only", () => {
  const adapter = new DustVisualStateAdapter();
  const target = adapter.fromSnapshot({ state: "Planning", source: "codex", activeTaskCount: 2 });

  assert.equal(target.schemaVersion, 1);
  assert.equal(target.family, "cognition");
  assert.equal(target.mode, "organizing");
  assert.equal(target.state, "Planning");
  assert.equal(target.visualState, "Thinking");
  assert.equal(target.profile.state, "Thinking");
  assert.equal(target.severity, "info");
  assert.equal(target.source, "codex");
  assert.equal(target.activeTaskCount, 2);
  assert.equal(target.blocking, false);
  assert.equal(target.completed, false);
  assert.equal("particles" in adapter.fromSnapshot({ state: "Executing" }), false);
  assert.equal("color" in adapter.fromSnapshot({ state: "Executing" }), false);
  assert.equal("animation" in adapter.fromSnapshot({ state: "Executing" }), false);
});

test("DustVisualPluginRegistry routes abstract targets to active plugin", () => {
  const registry = new DustVisualPluginRegistry();
  const plugin = new DustV3ArchitecturePlugin();
  const avatarEl = { dataset: {} };

  registry.register(plugin);
  assert.equal(registry.activate("dust-v3", { avatarEl }), true);
  assert.equal(avatarEl.dataset.visualPlugin, "dust-v3");
  assert.equal(registry.update({ state: "Error", severity: "error" }, { avatarEl }), true);
  assert.equal(plugin.lastTarget.mode, "faulted");
  assert.equal(plugin.lastTarget.severity, "error");

  registry.deactivate({ avatarEl });
  assert.equal(plugin.lastTarget, null);
  assert.equal(avatarEl.dataset.visualPlugin, undefined);
});

test("Dust v3 particle field stays bound and changes density by state", () => {
  const previousDocument = global.document;
  global.document = { createElement: (tag) => fakeEl(tag) };
  try {
    const plugin = new DustV3ArchitecturePlugin({ masterUrl: "file:///Cosmic-dust/master.png" });
    const avatarEl = fakeEl("button");

    plugin.activate({ avatarEl });
    assert.equal(plugin.particles.length, 44);
    assert.equal(avatarEl.querySelectorAll(".dust-v3-particle").length, 44);
    assert.equal(avatarEl.querySelector(".dust-v3-core").style.get("--dust-v3-master"), 'url("file:///Cosmic-dust/master.png")');

    plugin.update(new DustVisualStateAdapter().fromSnapshot({ state: "Idle" }));
    assert.equal(visibleParticleCount(plugin), 31);
    assert.equal(plugin.particleLayer.style.get("--dust-p-duration"), "5.5s");
    assert.equal(plugin.particleLayer.style.get("--dust-p-cluster-scale"), "0.92");
    assert.equal(plugin.particleLayer.style.get("--dust-p-brightness"), "0.78");

    plugin.update(new DustVisualStateAdapter().fromSnapshot({ state: "Planning" }));
    assert.equal(visibleParticleCount(plugin), 37);
    assert.equal(plugin.particleLayer.style.get("--dust-p-duration"), "4.3s");
    assert.equal(plugin.particleLayer.style.get("--dust-p-cluster-scale"), "0.76");
    assert.equal(plugin.particleLayer.style.get("--dust-p-brightness"), "0.95");

    plugin.update(new DustVisualStateAdapter().fromSnapshot({ state: "Executing" }));
    assert.equal(visibleParticleCount(plugin), 44);
    assert.equal(plugin.particleLayer.style.get("--dust-p-duration"), "2.9s");
    assert.equal(plugin.particleLayer.style.get("--dust-p-cluster-scale"), "0.68");
    assert.equal(plugin.particleLayer.style.get("--dust-p-brightness"), "1.18");
  } finally {
    global.document = previousDocument;
  }
});

function visibleParticleCount(plugin) {
  return plugin.particles.filter((particle) => particle.hidden !== true).length;
}

function fakeEl(tag) {
  const el = {
    tag,
    className: "",
    dataset: {},
    hidden: false,
    parentNode: null,
    children: [],
    style: {
      values: new Map(),
      setProperty(name, value) { this.values.set(name, value); },
      get(name) { return this.values.get(name); },
    },
    setAttribute(name, value) {
      this[name] = value;
    },
    appendChild(child) {
      child.parentNode = this;
      this.children.push(child);
      return child;
    },
    removeChild(child) {
      this.children = this.children.filter((item) => item !== child);
      child.parentNode = null;
      return child;
    },
    querySelector(selector) {
      return this.querySelectorAll(selector)[0] || null;
    },
    querySelectorAll(selector) {
      const className = selector.startsWith(".") ? selector.slice(1) : "";
      const result = [];
      const visit = (node) => {
        if (className && String(node.className || "").split(/\s+/).includes(className)) result.push(node);
        for (const child of node.children || []) visit(child);
      };
      visit(this);
      return result;
    },
  };
  return el;
}
