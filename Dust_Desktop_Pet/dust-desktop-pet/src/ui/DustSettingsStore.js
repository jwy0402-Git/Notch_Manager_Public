"use strict";

const fs = require("fs");
const path = require("path");
const { DEFAULT_UX_SETTINGS, normalizeUXSettings } = require("./DustUXPolicy");

class DustSettingsStore {
  constructor(options = {}) {
    this.path = options.path;
    this.readFile = options.readFile || fs.readFileSync;
    this.writeFile = options.writeFile || fs.writeFileSync;
    this.mkdir = options.mkdir || fs.mkdirSync;
    this.settings = normalizeUXSettings(options.defaults || DEFAULT_UX_SETTINGS);
  }

  load() {
    if (!this.path) return this.get();
    try {
      const data = JSON.parse(this.readFile(this.path, "utf8"));
      this.settings = normalizeUXSettings(data);
    } catch (error) {
      if (error && error.code !== "ENOENT") {
        console.warn("[DustSettings] failed to load settings:", error.message);
      }
      this.settings = normalizeUXSettings(this.settings);
      this.save();
    }
    return this.get();
  }

  get() {
    return { ...this.settings };
  }

  update(patch = {}) {
    this.settings = normalizeUXSettings({ ...this.settings, ...(patch || {}) });
    this.save();
    return this.get();
  }

  save() {
    if (!this.path) return;
    this.mkdir(path.dirname(this.path), { recursive: true });
    this.writeFile(this.path, `${JSON.stringify(this.settings, null, 2)}\n`);
  }
}

module.exports = {
  DustSettingsStore,
};
