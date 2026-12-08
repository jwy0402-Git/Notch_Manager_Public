"use strict";

const fs = require("fs");
const path = require("path");

const PRIORITIES = Object.freeze([
  "Informational",
  "Action Recommended",
  "Attention Needed",
  "Critical",
]);
const STATUSES = new Set(["open", "dismissed", "snoozed", "archived"]);

class DustActionInbox {
  constructor(options = {}) {
    this.path = options.path || null;
    this.now = typeof options.now === "function" ? options.now : Date.now;
    this.maxItems = options.maxItems || 500;
    this.items = [];
    this.loaded = false;
  }

  load() {
    if (this.loaded) return this;
    this.loaded = true;
    if (!this.path || !fs.existsSync(this.path)) return this;
    try {
      const parsed = JSON.parse(fs.readFileSync(this.path, "utf8"));
      this.items = Array.isArray(parsed.items) ? parsed.items.map((item) => normalizeItem(item, this.now)).filter(Boolean) : [];
      this.prune();
    } catch (_error) {
      this.items = [];
    }
    return this;
  }

  add(input) {
    this.load();
    const item = normalizeItem(input, this.now);
    if (!item) throw new Error("invalid inbox item");
    this.items.unshift(item);
    this.prune();
    this.save();
    return item;
  }

  upsert(dedupeKey, input) {
    this.load();
    const key = String(dedupeKey || input.dedupeKey || "").trim();
    const existing = key ? this.items.find((item) => item.dedupeKey === key && item.status !== "archived") : null;
    if (!existing) return this.add({ ...input, dedupeKey: key || null });
    const updatedAt = this.now();
    Object.assign(existing, normalizeItem({ ...existing, ...input, id: existing.id, createdAt: existing.createdAt }, this.now), {
      updatedAt,
      timestamp: existing.timestamp || existing.createdAt,
      status: existing.status === "dismissed" ? "open" : existing.status,
    });
    this.save();
    return existing;
  }

  updateStatus(id, status, patch = {}) {
    this.load();
    const item = this.find(id);
    if (!item) return null;
    item.status = STATUSES.has(status) ? status : item.status;
    item.updatedAt = this.now();
    if (patch.snoozeUntil) item.snoozeUntil = patch.snoozeUntil;
    this.save();
    return item;
  }

  open(id) {
    const item = this.find(id);
    if (!item) return null;
    item.updatedAt = this.now();
    this.save();
    return item;
  }

  snooze(id, durationMs = 60 * 60 * 1000) {
    return this.updateStatus(id, "snoozed", { snoozeUntil: this.now() + durationMs });
  }

  dismiss(id) {
    return this.updateStatus(id, "dismissed");
  }

  archive(id) {
    return this.updateStatus(id, "archived");
  }

  find(id) {
    this.load();
    return this.items.find((item) => item.id === id) || null;
  }

  activeItems() {
    this.load();
    const now = this.now();
    return this.items
      .filter((item) => item.status === "open" || (item.status === "snoozed" && (item.snoozeUntil || 0) <= now))
      .sort(compareItems);
  }

  summary() {
    this.load();
    const active = this.activeItems();
    return {
      items: this.items.slice().sort(compareItems),
      activeItems: active,
      activeCount: active.length,
      totalCount: this.items.length,
    };
  }

  prune() {
    this.items = this.items
      .filter(Boolean)
      .sort(compareItems)
      .slice(0, this.maxItems);
  }

  save() {
    if (!this.path) return;
    fs.mkdirSync(path.dirname(this.path), { recursive: true });
    fs.writeFileSync(this.path, JSON.stringify({ items: this.items }, null, 2));
  }
}

function normalizeItem(input, nowFn) {
  if (!input || typeof input !== "object") return null;
  const now = nowFn();
  const title = clean(input.title, 120);
  if (!title) return null;
  const createdAt = positiveNumber(input.createdAt) || positiveNumber(input.timestamp) || now;
  return {
    id: clean(input.id, 120) || `inbox-${createdAt}-${Math.random().toString(36).slice(2, 8)}`,
    source: clean(input.source, 80) || "dust",
    title,
    description: clean(input.description, 500),
    priority: PRIORITIES.includes(input.priority) ? input.priority : "Informational",
    createdAt,
    updatedAt: positiveNumber(input.updatedAt) || createdAt,
    timestamp: positiveNumber(input.timestamp) || createdAt,
    actionTarget: normalizeActionTarget(input.actionTarget),
    status: STATUSES.has(input.status) ? input.status : "open",
    dedupeKey: clean(input.dedupeKey, 180) || null,
    snoozeUntil: positiveNumber(input.snoozeUntil) || null,
  };
}

function compareItems(left, right) {
  const byPriority = priorityScore(right.priority) - priorityScore(left.priority);
  if (byPriority !== 0) return byPriority;
  return (right.updatedAt || right.createdAt || 0) - (left.updatedAt || left.createdAt || 0);
}

function priorityScore(priority) {
  return {
    Informational: 1,
    "Action Recommended": 2,
    "Attention Needed": 3,
    Critical: 4,
  }[priority] || 0;
}

function normalizeActionTarget(value) {
  if (!value || typeof value !== "object") return null;
  return { ...value };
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
  DustActionInbox,
  PRIORITIES,
  priorityScore,
};
