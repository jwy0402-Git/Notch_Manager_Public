"use strict";

const fs = require("fs");
const path = require("path");

class IdeaCorrectionMemory {
  constructor(options = {}) {
    this.path = options.path || null;
    this.now = typeof options.now === "function" ? options.now : Date.now;
    this.maxCorrections = options.maxCorrections || 300;
    this.corrections = [];
    this.loaded = false;
  }

  load() {
    if (this.loaded) return this;
    this.loaded = true;
    if (!this.path || !fs.existsSync(this.path)) return this;
    try {
      const parsed = JSON.parse(fs.readFileSync(this.path, "utf8"));
      this.corrections = Array.isArray(parsed.corrections) ? parsed.corrections.map(normalizeCorrection).filter(Boolean) : [];
    } catch (_error) {
      this.corrections = [];
    }
    return this;
  }

  record(input = {}) {
    this.load();
    const item = normalizeCorrection({ ...input, createdAt: this.now() });
    if (!item) return null;
    this.corrections.unshift(item);
    this.corrections = this.corrections.slice(0, this.maxCorrections);
    this.save();
    return item;
  }

  summary() {
    this.load();
    return { corrections: this.corrections.slice(), totalCount: this.corrections.length };
  }

  projectBoosts(rawText) {
    this.load();
    const tokens = tokenize(rawText);
    const boosts = new Map();
    for (const correction of this.corrections) {
      const overlap = tokenOverlap(tokens, tokenize(correction.rawText));
      if (overlap <= 0) continue;
      boosts.set(correction.correctedProject, (boosts.get(correction.correctedProject) || 0) + overlap);
    }
    return boosts;
  }

  save() {
    if (!this.path) return;
    fs.mkdirSync(path.dirname(this.path), { recursive: true });
    fs.writeFileSync(this.path, JSON.stringify({ corrections: this.corrections }, null, 2));
  }
}

function normalizeCorrection(input) {
  if (!input || typeof input !== "object") return null;
  const correctedProject = clean(input.correctedProject, 80);
  if (!correctedProject) return null;
  return {
    rawText: clean(input.rawText, 500),
    suggestedProject: clean(input.suggestedProject, 80),
    correctedProject,
    field: clean(input.field, 40) || "project",
    createdAt: positiveNumber(input.createdAt) || Date.now(),
  };
}

function tokenize(text) {
  return new Set(String(text || "").toLowerCase().split(/[^a-z0-9가-힣_]+/).filter((token) => token.length >= 2));
}

function tokenOverlap(left, right) {
  let count = 0;
  for (const token of left) if (right.has(token)) count += 1;
  return count;
}

function clean(value, maxLength) {
  if (typeof value !== "string") return "";
  const text = value.replace(/\s+/g, " ").trim();
  return text.length > maxLength ? text.slice(0, maxLength) : text;
}

function positiveNumber(value) {
  const number = Number(value);
  return Number.isFinite(number) && number > 0 ? number : 0;
}

module.exports = {
  IdeaCorrectionMemory,
};
