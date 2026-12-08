"use strict";

const fs = require("fs");
const path = require("path");

class DustIdeaCapture {
  constructor(options = {}) {
    this.path = options.path || null;
    this.now = typeof options.now === "function" ? options.now : Date.now;
    this.maxIdeas = options.maxIdeas || 200;
    this.ideas = [];
    this.loaded = false;
  }

  load() {
    if (this.loaded) return this;
    this.loaded = true;
    if (!this.path || !fs.existsSync(this.path)) return this;
    try {
      const parsed = JSON.parse(fs.readFileSync(this.path, "utf8"));
      this.ideas = Array.isArray(parsed.ideas) ? parsed.ideas.map((idea) => normalizeIdea(idea, this.now)).filter(Boolean) : [];
      this.prune();
    } catch (_error) {
      this.ideas = [];
    }
    return this;
  }

  capture(input) {
    this.load();
    const idea = normalizeIdea(input, this.now);
    if (!idea) throw new Error("idea text is required");
    this.ideas.unshift(idea);
    this.prune();
    this.save();
    return idea;
  }

  find(id) {
    this.load();
    return this.ideas.find((idea) => idea.id === id) || null;
  }

  update(id, patch = {}) {
    this.load();
    const idea = this.find(id);
    if (!idea) return null;
    const next = normalizeIdea({
      ...idea,
      ...patch,
      id: idea.id,
      rawText: idea.rawText,
      text: idea.rawText,
      createdAt: idea.createdAt,
      structured: {
        ...(idea.structured || {}),
        ...(patch.structured || {}),
      },
      classification: {
        ...(idea.classification || {}),
        ...(patch.classification || {}),
      },
    }, this.now);
    Object.assign(idea, next, { updatedAt: this.now() });
    this.save();
    return idea;
  }

  updateClassification(id, result = {}) {
    return this.update(id, {
      state: result.state || "classified",
      structured: result.structured || result,
      classification: {
        status: result.status || "complete",
        provider: result.provider || "rules",
        model: result.model || "",
        error: result.error || "",
        durationMs: result.durationMs || 0,
        completedAt: this.now(),
      },
    });
  }

  markClassificationFailed(id, error, fallback = null) {
    return this.update(id, {
      state: fallback ? "needs_review" : "classification_failed",
      structured: fallback || undefined,
      classification: {
        status: "failed",
        provider: fallback ? "rules" : "",
        error: error && error.message ? error.message : String(error || "classification failed"),
        completedAt: this.now(),
      },
    });
  }

  archive(id) {
    return this.update(id, { state: "archived" });
  }

  delete(id) {
    this.load();
    const before = this.ideas.length;
    this.ideas = this.ideas.filter((idea) => idea.id !== id);
    if (before !== this.ideas.length) this.save();
    return before !== this.ideas.length;
  }

  summary() {
    this.load();
    return {
      ideas: this.ideas.slice(),
      totalCount: this.ideas.length,
      latestIdea: this.ideas[0] || null,
    };
  }

  promptFor(idea) {
    if (!idea) return "";
    return `Please help execute this idea:\n\n${idea.text}`;
  }

  prune() {
    this.ideas = this.ideas
      .filter(Boolean)
      .sort((left, right) => right.createdAt - left.createdAt)
      .slice(0, this.maxIdeas);
  }

  save() {
    if (!this.path) return;
    fs.mkdirSync(path.dirname(this.path), { recursive: true });
    fs.writeFileSync(this.path, JSON.stringify({ ideas: this.ideas }, null, 2));
  }
}

function normalizeIdea(input, nowFn) {
  if (!input || typeof input !== "object") return null;
  const rawText = cleanMultiline(input.rawText || input.text, 1800);
  if (!rawText) return null;
  const createdAt = positiveNumber(input.createdAt) || nowFn();
  const state = clean(input.state, 40) || "pending_classification";
  return {
    id: clean(input.id, 120) || `idea-${createdAt}-${Math.random().toString(36).slice(2, 8)}`,
    rawText,
    text: rawText,
    title: clean(input.title, 120) || titleFromText(rawText),
    input: clean(input.input, 40) || "text",
    createdAt,
    updatedAt: positiveNumber(input.updatedAt) || createdAt,
    source: "idea_capture",
    state,
    structured: normalizeStructuredIdea(input.structured),
    classification: normalizeClassification(input.classification),
  };
}

function normalizeStructuredIdea(input = {}) {
  const tags = Array.isArray(input.tags) ? input.tags.map((tag) => clean(String(tag), 32)).filter(Boolean).slice(0, 8) : [];
  return {
    project: clean(input.project, 80),
    category: clean(input.category, 80),
    summary: clean(input.summary, 160),
    priority: clean(input.priority, 40) || "Informational",
    tags,
    suggestedNextStep: clean(input.suggestedNextStep, 220),
    reason: clean(input.reason, 320),
    confidence: clampNumber(input.confidence, 0, 1, 0),
    projectConfidence: clampNumber(input.projectConfidence, 0, 1, 0),
  };
}

function normalizeClassification(input = {}) {
  return {
    status: clean(input.status, 40) || "pending",
    provider: clean(input.provider, 80),
    model: clean(input.model, 160),
    error: clean(input.error, 320),
    queuedAt: positiveNumber(input.queuedAt) || null,
    startedAt: positiveNumber(input.startedAt) || null,
    completedAt: positiveNumber(input.completedAt) || null,
    durationMs: positiveNumber(input.durationMs) || 0,
  };
}

function titleFromText(text) {
  const firstLine = String(text || "").replace(/\r\n/g, "\n").split("\n")[0] || "";
  const title = clean(firstLine, 120);
  return title.length > 64 ? `${title.slice(0, 61)}...` : title;
}

function clean(value, maxLength) {
  if (typeof value !== "string") return "";
  const text = value.replace(/\s+/g, " ").trim();
  return text.length > maxLength ? text.slice(0, maxLength) : text;
}

function cleanMultiline(value, maxLength) {
  if (typeof value !== "string") return "";
  const text = value
    .replace(/\r\n/g, "\n")
    .replace(/\r/g, "\n")
    .split("\n")
    .map((line) => line.replace(/[ \t\f\v]+/g, " ").trim())
    .join("\n")
    .trim();
  return text.length > maxLength ? text.slice(0, maxLength) : text;
}

function positiveNumber(value) {
  const number = Number(value);
  return Number.isFinite(number) && number > 0 ? number : 0;
}

function clampNumber(value, min, max, fallback) {
  const number = Number(value);
  if (!Number.isFinite(number)) return fallback;
  return Math.min(max, Math.max(min, number));
}

module.exports = {
  DustIdeaCapture,
  normalizeStructuredIdea,
};
