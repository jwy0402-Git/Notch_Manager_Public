"use strict";

const fs = require("fs");
const path = require("path");

const QUEUE_STATUSES = new Set(["inbox", "queued", "sent_to_claude", "sent_to_codex", "completed", "archived"]);

class DustHandoffQueue {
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
      this.items = Array.isArray(parsed.items) ? parsed.items.map((item) => normalizeQueueItem(item, this.now)).filter(Boolean) : [];
      this.prune();
    } catch (_error) {
      this.items = [];
    }
    return this;
  }

  add(input, status = "queued") {
    this.load();
    const item = normalizeQueueItem({ ...input, status }, this.now);
    if (!item) throw new Error("invalid queue item");
    this.items.unshift(item);
    this.prune();
    this.save();
    return item;
  }

  sendTo(id, target) {
    const status = target === "codex" ? "sent_to_codex" : "sent_to_claude";
    return this.updateStatus(id, status);
  }

  archive(id) {
    return this.updateStatus(id, "archived");
  }

  moveToInbox(id) {
    return this.updateStatus(id, "inbox");
  }

  complete(id) {
    return this.updateStatus(id, "completed");
  }

  update(id, patch = {}) {
    this.load();
    const item = this.find(id);
    if (!item) return null;
    const next = normalizeQueueItem({ ...item, ...patch, id: item.id, createdAt: item.createdAt }, this.now);
    if (!next) return null;
    Object.assign(item, next, {
      id: item.id,
      createdAt: item.createdAt,
      updatedAt: this.now(),
      status: QUEUE_STATUSES.has(patch.status) ? patch.status : item.status,
    });
    this.save();
    return item;
  }

  delete(id) {
    this.load();
    const before = this.items.length;
    this.items = this.items.filter((item) => item.id !== id);
    if (before !== this.items.length) this.save();
    return before !== this.items.length;
  }

  updateStatus(id, status) {
    this.load();
    const item = this.find(id);
    if (!item) return null;
    item.status = QUEUE_STATUSES.has(status) ? status : item.status;
    item.updatedAt = this.now();
    this.save();
    return item;
  }

  find(id) {
    this.load();
    return this.items.find((item) => item.id === id) || null;
  }

  activeItems() {
    this.load();
    return this.items
      .filter((item) => !["completed", "archived"].includes(item.status))
      .sort(compareQueueItems);
  }

  promptFor(item) {
    if (!item) return "";
    return [item.title, item.description].filter(Boolean).join("\n\n");
  }

  summary() {
    this.load();
    const active = this.activeItems();
    return {
      items: this.items.slice().sort(compareQueueItems),
      activeItems: active,
      activeCount: active.length,
      queuedCount: active.filter((item) => item.status === "queued").length,
      totalCount: this.items.length,
    };
  }

  prune() {
    this.items = this.items
      .filter(Boolean)
      .sort(compareQueueItems)
      .slice(0, this.maxItems);
  }

  save() {
    if (!this.path) return;
    fs.mkdirSync(path.dirname(this.path), { recursive: true });
    fs.writeFileSync(this.path, JSON.stringify({ items: this.items }, null, 2));
  }
}

function normalizeQueueItem(input, nowFn) {
  if (!input || typeof input !== "object") return null;
  const now = nowFn();
  const { title, overflow } = splitTitle(input.title);
  if (!title) return null;
  const createdAt = positiveNumber(input.createdAt) || now;
  return {
    id: clean(input.id, 120) || `queue-${createdAt}-${Math.random().toString(36).slice(2, 8)}`,
    title,
    description: cleanMultiline(mergeDetail(overflow, input.description), 1200),
    project: clean(input.project, 120),
    source: clean(input.source, 80) || "idea_capture",
    createdAt,
    updatedAt: positiveNumber(input.updatedAt) || createdAt,
    status: QUEUE_STATUSES.has(input.status) ? input.status : "queued",
  };
}

// The title shows only the first line; everything after the first newline
// becomes detail. (A single-line title yields no overflow.)
function splitTitle(rawTitle) {
  if (typeof rawTitle !== "string") return { title: "", overflow: "" };
  const normalized = rawTitle.replace(/\r\n/g, "\n");
  const nl = normalized.indexOf("\n");
  if (nl < 0) return { title: clean(normalized, 140), overflow: "" };
  return { title: clean(normalized.slice(0, nl), 140), overflow: normalized.slice(nl + 1) };
}

// Detail = the title overflow plus any existing description, de-duplicated when
// the description already contains the overflow text (e.g. an idea's Raw block).
function mergeDetail(overflow, description) {
  const extra = typeof overflow === "string" ? overflow.trim() : "";
  const base = typeof description === "string" ? description.trim() : "";
  if (extra && base) return base.includes(extra) ? base : `${extra}\n${base}`;
  return extra || base;
}

function compareQueueItems(left, right) {
  return (right.updatedAt || right.createdAt || 0) - (left.updatedAt || left.createdAt || 0);
}

function clean(value, maxLength) {
  if (typeof value !== "string") return "";
  const text = value.replace(/\s+/g, " ").trim();
  return text.length > maxLength ? text.slice(0, maxLength) : text;
}

// Like clean() but preserves line breaks so multi-line detail keeps its
// structure (collapses runs of spaces/tabs per line, caps blank-line runs).
function cleanMultiline(value, maxLength) {
  if (typeof value !== "string") return "";
  const text = value
    .replace(/\r\n/g, "\n")
    .split("\n")
    .map((line) => line.replace(/[ \t]+/g, " ").trim())
    .join("\n")
    .replace(/\n{3,}/g, "\n\n")
    .replace(/^\n+|\n+$/g, "");
  return text.length > maxLength ? text.slice(0, maxLength) : text;
}

function positiveNumber(value) {
  const number = Number(value);
  return Number.isFinite(number) && number > 0 ? number : 0;
}

module.exports = {
  DustHandoffQueue,
  QUEUE_STATUSES,
};
