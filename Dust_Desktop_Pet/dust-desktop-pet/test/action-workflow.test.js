"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { DustActionInbox } = require("../src/core/DustActionInbox");
const { DustHandoffQueue } = require("../src/core/DustHandoffQueue");
const { DustIdeaCapture } = require("../src/core/DustIdeaCapture");
const { DustAttentionEngine } = require("../src/core/DustAttentionEngine");

test("Action Inbox persists actionable items and status changes", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "dust-inbox-"));
  const file = path.join(dir, "inbox.json");
  const inbox = new DustActionInbox({ path: file, now: () => 1000 }).load();
  const item = inbox.add({
    source: "codex",
    title: "Codex approval required",
    description: "Approval is waiting",
    priority: "Attention Needed",
    actionTarget: { type: "focusWindow", target: "codex" },
  });
  inbox.archive(item.id);

  const restored = new DustActionInbox({ path: file }).load();
  assert.equal(restored.summary().items[0].title, "Codex approval required");
  assert.equal(restored.summary().items[0].status, "archived");
  fs.rmSync(dir, { recursive: true, force: true });
});

test("Attention Engine returns one highest-priority recommendation", () => {
  const engine = new DustAttentionEngine();
  const attention = engine.evaluate({
    snapshot: {
      events: [
        { source: "codex", state: "Warning", severity: "warning", message: "Approval required", timestamp: 2000, blocking: true },
        { source: "workspace", state: "Error", severity: "error", message: "Restore failed", timestamp: 1000 },
      ],
    },
    inboxItems: [],
    queueItems: [],
  });
  assert.equal(attention.recommendation.priority, "Critical");
  assert.equal(attention.recommendation.title, "Workspace restore failed");
  assert.deepEqual(attention.recommendation.actionTarget, { type: "view", view: "inbox" });
});

test("Attention Engine does not route terminal events through external windows", () => {
  const engine = new DustAttentionEngine();
  const attention = engine.evaluate({
    snapshot: {
      events: [
        { source: "codex", state: "Warning", severity: "warning", message: "Approval required", timestamp: 2000, blocking: true },
      ],
    },
    inboxItems: [],
    queueItems: [],
  });

  assert.equal(attention.recommendation.title, "Codex approval required");
  assert.deepEqual(attention.recommendation.actionTarget, { type: "view", view: "home" });
});

test("Attention Engine filters explicit external open actions", () => {
  const engine = new DustAttentionEngine();
  const attention = engine.evaluate({
    snapshot: {
      events: [
        {
          source: "workspace",
          state: "Error",
          severity: "error",
          message: "Restore failed",
          timestamp: 3000,
          actions: [{ type: "openPanel", panel: "workspaceRestore", label: "Open Restore Panel" }],
        },
      ],
    },
    inboxItems: [],
    queueItems: [],
  });

  assert.equal(attention.recommendation.title, "Workspace restore failed");
  assert.deepEqual(attention.recommendation.actionTarget, { type: "view", view: "inbox" });
});

test("Idea Capture can save, queue, and restore handoff items", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "dust-idea-"));
  const ideaFile = path.join(dir, "ideas.json");
  const queueFile = path.join(dir, "queue.json");
  const ideas = new DustIdeaCapture({ path: ideaFile, now: () => 2000 }).load();
  const queue = new DustHandoffQueue({ path: queueFile, now: () => 3000 }).load();
  const idea = ideas.capture({ text: "Improve Dust approval workflow" });
  const item = queue.add({ title: idea.title, description: idea.text, source: "idea_capture" }, "queued");
  queue.sendTo(item.id, "codex");

  const restoredIdeas = new DustIdeaCapture({ path: ideaFile }).load();
  const restoredQueue = new DustHandoffQueue({ path: queueFile }).load();
  assert.equal(restoredIdeas.summary().totalCount, 1);
  assert.equal(restoredQueue.summary().items[0].status, "sent_to_codex");
  fs.rmSync(dir, { recursive: true, force: true });
});

test("Queue title uses only the first line; the rest becomes detail", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "dust-queue-title-"));
  const queue = new DustHandoffQueue({ path: path.join(dir, "queue.json"), now: () => 7000 }).load();

  // Multi-line title with no separate description: first line is the title,
  // everything after the first newline is the detail (line breaks preserved).
  const a = queue.add({ title: "Refactor module\n- split files\n- add tests" }, "queued");
  assert.equal(a.title, "Refactor module");
  assert.equal(a.description, "- split files\n- add tests");

  // Single-line title is unchanged and keeps its own description.
  const b = queue.add({ title: "Fix login bug", description: "edge case on retry" }, "queued");
  assert.equal(b.title, "Fix login bug");
  assert.equal(b.description, "edge case on retry");

  // Overflow already contained in the description is not duplicated.
  const c = queue.add({ title: "Title line\nbody text", description: "Raw: Title line\nbody text" }, "queued");
  assert.equal(c.title, "Title line");
  assert.equal(c.description, "Raw: Title line\nbody text");

  fs.rmSync(dir, { recursive: true, force: true });
});

test("Idea Capture title uses only the first line and preserves detail lines", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "dust-idea-title-"));
  const store = new DustIdeaCapture({ path: path.join(dir, "ideas.json"), now: () => 8000 }).load();

  const idea = store.capture({ text: "Draft release note\n- summarize fixes\n- mention tests" });

  assert.equal(idea.title, "Draft release note");
  assert.equal(idea.rawText, "Draft release note\n- summarize fixes\n- mention tests");
  assert.equal(idea.text, idea.rawText);

  const restored = new DustIdeaCapture({ path: path.join(dir, "ideas.json") }).load().summary().ideas[0];
  assert.equal(restored.title, "Draft release note");
  assert.equal(restored.rawText, "Draft release note\n- summarize fixes\n- mention tests");

  fs.rmSync(dir, { recursive: true, force: true });
});

test("Handoff Queue supports edit, back-to-inbox, and hard delete", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "dust-queue-edit-"));
  const queueFile = path.join(dir, "queue.json");
  const queue = new DustHandoffQueue({ path: queueFile, now: () => 4000 }).load();
  const item = queue.add({ title: "Original", description: "Draft", project: "Dust_Desktop_Pet" }, "queued");

  queue.update(item.id, { title: "Updated", description: "Edited", project: "Notch_Manager" });
  queue.moveToInbox(item.id);

  const restored = new DustHandoffQueue({ path: queueFile }).load();
  assert.equal(restored.summary().items[0].title, "Updated");
  assert.equal(restored.summary().items[0].project, "Notch_Manager");
  assert.equal(restored.summary().items[0].status, "inbox");
  assert.equal(restored.delete(item.id), true);
  assert.equal(restored.summary().totalCount, 0);
  fs.rmSync(dir, { recursive: true, force: true });
});

test("Queue hard delete does not delete the source captured idea", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "dust-queue-source-"));
  const ideas = new DustIdeaCapture({ path: path.join(dir, "ideas.json"), now: () => 5000 }).load();
  const queue = new DustHandoffQueue({ path: path.join(dir, "queue.json"), now: () => 6000 }).load();
  const idea = ideas.capture({ text: "approval badge" });
  const item = queue.add({ title: idea.title, description: idea.rawText, source: "idea_capture" }, "queued");

  queue.delete(item.id);
  const restoredIdeas = new DustIdeaCapture({ path: path.join(dir, "ideas.json") }).load();
  assert.equal(restoredIdeas.summary().totalCount, 1);
  assert.equal(restoredIdeas.summary().ideas[0].rawText, "approval badge");
  fs.rmSync(dir, { recursive: true, force: true });
});
