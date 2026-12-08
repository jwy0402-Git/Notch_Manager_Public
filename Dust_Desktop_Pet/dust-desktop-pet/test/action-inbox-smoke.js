"use strict";

// Manual Electron smoke for Dust Action Inbox + Idea Capture.
// Run: ./node_modules/.bin/electron test/action-inbox-smoke.js

const fs = require("fs");
const os = require("os");
const path = require("path");
const { app, clipboard, ipcMain } = require("electron");
const { DustActionInbox } = require("../src/core/DustActionInbox");
const { DustAttentionEngine } = require("../src/core/DustAttentionEngine");
const { DustHandoffQueue } = require("../src/core/DustHandoffQueue");
const { DustIdeaCapture } = require("../src/core/DustIdeaCapture");
const { DustAvatarWindow } = require("../src/window/DustAvatarWindow");
const { DEFAULT_UX_SETTINGS } = require("../src/ui/DustUXPolicy");

const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "dust-action-smoke-"));
const screenshots = {
  home: "/private/tmp/dust-action-home.png",
  queue: "/private/tmp/dust-action-queue.png",
};
const inbox = new DustActionInbox({ path: path.join(tmpDir, "inbox.json") }).load();
const queue = new DustHandoffQueue({ path: path.join(tmpDir, "queue.json") }).load();
const ideas = new DustIdeaCapture({ path: path.join(tmpDir, "ideas.json") }).load();
const attentionEngine = new DustAttentionEngine();
const avatarWindow = new DustAvatarWindow();
let failures = 0;

function log(message) {
  console.log(`ACTION_SMOKE ${message}`);
}

function expect(name, actual, expected) {
  const ok = JSON.stringify(actual) === JSON.stringify(expected);
  if (!ok) failures += 1;
  log(`${ok ? "PASS" : "FAIL"} ${name}: got=${JSON.stringify(actual)} expected=${JSON.stringify(expected)}`);
}

function snapshot() {
  const base = {
    state: "Idle",
    source: "system",
    message: "Dust is ready",
    activeTaskCount: 0,
    events: [],
    tasks: [],
    observerDiagnostics: {},
    hud: { visible: [], taskTimeline: [] },
    bubbles: [],
    runtimeStats: { dustMemoryMB: 120, dustHeapUsedMB: 42, dustCpuPercent: 0.2 },
  };
  const attention = attentionEngine.evaluate({
    snapshot: base,
    runtimeStats: base.runtimeStats,
    inboxItems: inbox.activeItems(),
    queueItems: queue.activeItems(),
  });
  return {
    ...base,
    attention,
    actionInbox: inbox.summary(),
    handoffQueue: queue.summary(),
    ideaCapture: ideas.summary(),
  };
}

function publish() {
  avatarWindow.sendSnapshot(snapshot());
}

function wireIpc() {
  ipcMain.handle("dust:expand", (_event, expanded) => avatarWindow.setExpanded(expanded === true));
  ipcMain.handle("dust:action", () => ({ ok: true }));
  ipcMain.handle("dust:menu", () => {});
  ipcMain.handle("dust:bubble:dismiss", () => ({ visibleCount: 0 }));
  ipcMain.handle("dust:settings:get", () => DEFAULT_UX_SETTINGS);
  ipcMain.handle("dust:settings:update", (_event, patch) => ({ ...DEFAULT_UX_SETTINGS, ...(patch || {}) }));
  ipcMain.handle("dust:hooks", () => ({ required: true, installed: false, active: false }));
  ipcMain.handle("dust:clipboard", () => clipboard.readText() || "");
  ipcMain.handle("dust:inbox", (_event, action, payload = {}) => {
    if (action === "archive") inbox.archive(payload.id);
    if (action === "dismiss") inbox.dismiss(payload.id);
    if (action === "snooze") inbox.snooze(payload.id);
    publish();
    return inbox.summary();
  });
  ipcMain.handle("dust:idea", (_event, action, payload = {}) => {
    const idea = ideas.capture({ text: payload.text, input: payload.input || "text" });
    if (action === "queue" || action === "send_to_claude" || action === "send_to_codex") {
      const item = queue.add({ title: idea.title, description: idea.text, source: "idea_capture" }, "queued");
      if (action === "send_to_claude") queue.sendTo(item.id, "claude");
      if (action === "send_to_codex") queue.sendTo(item.id, "codex");
    }
    if (action === "copy_prompt") clipboard.writeText(ideas.promptFor(idea));
    publish();
    return { idea };
  });
  ipcMain.handle("dust:queue", (_event, action, payload = {}) => {
    if (action === "archive") queue.archive(payload.id);
    if (action === "delete") queue.delete(payload.id);
    if (action === "move_to_inbox") queue.moveToInbox(payload.id);
    if (action === "update") queue.update(payload.id, {
      title: payload.title,
      description: payload.description,
      project: payload.project,
    });
    if (action === "send_to_claude") queue.sendTo(payload.id, "claude");
    if (action === "send_to_codex") queue.sendTo(payload.id, "codex");
    if (action === "copy_prompt") clipboard.writeText(queue.promptFor(queue.find(payload.id)));
    publish();
    return queue.summary();
  });
}

async function run() {
  if (process.platform === "darwin") app.dock.hide();
  wireIpc();
  const win = avatarWindow.create();
  const wc = win.webContents;
  const js = (code) => wc.executeJavaScript(code, true);

  wc.once("did-finish-load", async () => {
    try {
      publish();
      await js("document.getElementById('avatar').click()");
      await js("new Promise(r=>setTimeout(r,150))");
      expect("home view is default", await js("document.getElementById('view-home').hidden"), false);
      expect("default recommendation is compact", await js("document.getElementById('attention-title').textContent"), "Clear");

      inbox.add({
        source: "codex",
        title: "Codex approval required",
        description: "Approval is waiting",
        priority: "Attention Needed",
        actionTarget: { type: "view", view: "inbox" },
      });
      publish();
      await js("new Promise(r=>setTimeout(r,150))");
      expect("attention updates from inbox compactly", await js("document.getElementById('attention-title').textContent"), "Approval");
      fs.writeFileSync(screenshots.home, (await wc.capturePage()).toPNG());

      await js("document.querySelector('[data-view=capture]').click()");
      await js("document.getElementById('idea-text').value = 'Improve Dust approval workflow'");
      await js("document.querySelector('[data-idea=queue]').click()");
      await js("new Promise(r=>setTimeout(r,200))");
      expect("queue view opens after Add To Queue", await js("document.getElementById('view-queue').hidden"), false);
      expect("queue item exists", await js("document.getElementById('queue-list').children.length > 0"), true);
      await js("const b = Array.from(document.querySelectorAll('#queue-list button')).find(x => x.textContent === 'Edit'); if (!b) throw new Error('Edit button missing'); b.click();");
      await js("document.querySelector('#queue-list .workflow-input').value = 'Updated queue idea'");
      await js("document.querySelector('#queue-list .workflow-textarea').value = 'Edited queue description'");
      await js("Array.from(document.querySelectorAll('#queue-list button')).find(b => b.textContent === 'Save').click()");
      await js("new Promise(r=>setTimeout(r,150))");
      expect("queue edit saves title", await js("document.querySelector('#queue-list .workflow-title').textContent"), "Updated queue idea");
      await js("Array.from(document.querySelectorAll('#queue-list button')).find(b => b.textContent === 'Back').click()");
      await js("new Promise(r=>setTimeout(r,150))");
      expect("queue back-to-inbox updates status", /inbox/.test(await js("document.querySelector('#queue-list .workflow-meta').textContent")), true);
      await js("window.confirm = () => true; undefined");
      await js("Array.from(document.querySelectorAll('#queue-list button')).find(b => b.textContent === 'Delete').click()");
      await js("new Promise(r=>setTimeout(r,150))");
      expect("queue delete removes item", /No queued handoffs/.test(await js("document.getElementById('queue-list').textContent")), true);
      fs.writeFileSync(screenshots.queue, (await wc.capturePage()).toPNG());

      const restoredQueue = new DustHandoffQueue({ path: path.join(tmpDir, "queue.json") }).load();
      expect("queue hard delete persists", restoredQueue.summary().totalCount, 0);
      log(`SCREENSHOT_HOME ${screenshots.home}`);
      log(`SCREENSHOT_QUEUE ${screenshots.queue}`);
    } catch (error) {
      failures += 1;
      console.error("ACTION_SMOKE_ERROR", error && error.stack ? error.stack : error);
    } finally {
      try { fs.rmSync(tmpDir, { recursive: true, force: true }); } catch (_error) { /* ignore */ }
      setTimeout(() => app.exit(failures === 0 ? 0 : 1), 250);
    }
  });
}

app.whenReady().then(run);
app.on("window-all-closed", () => app.exit(failures === 0 ? 0 : 1));
