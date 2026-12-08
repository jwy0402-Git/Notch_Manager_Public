"use strict";

// Manual Electron smoke for Idea Distillation UI.
// Run: ./node_modules/.bin/electron test/idea-distillation-smoke.js

const fs = require("fs");
const os = require("os");
const path = require("path");
const { app, ipcMain } = require("electron");
const { DustIdeaCapture } = require("../src/core/DustIdeaCapture");
const { IdeaCorrectionMemory } = require("../src/core/IdeaCorrectionMemory");
const { IdeaDistillationEngine } = require("../src/core/IdeaDistillationEngine");
const { IdeaProjectDetector } = require("../src/core/IdeaProjectDetector");
const { DustAvatarWindow } = require("../src/window/DustAvatarWindow");
const { DEFAULT_UX_SETTINGS } = require("../src/ui/DustUXPolicy");

const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "dust-distill-smoke-"));
const screenshots = {
  capture: "/private/tmp/dust-idea-distillation-capture.png",
  settings: "/private/tmp/dust-idea-distillation-settings.png",
};
const ideas = new DustIdeaCapture({ path: path.join(tmpDir, "ideas.json") }).load();
const corrections = new IdeaCorrectionMemory({ path: path.join(tmpDir, "corrections.json") }).load();
const projectDetector = new IdeaProjectDetector({ desktopDir: "/missing", seededProjects: ["Notch_Manager", "Dust_Desktop_Pet", "Cortex_AI"] });
const avatarWindow = new DustAvatarWindow();
let failures = 0;
let settings = { ...DEFAULT_UX_SETTINGS };
let models = { status: "unknown", models: [], providers: [], discoveredAt: 0 };
let engine = null;

function log(message) {
  console.log(`DISTILL_SMOKE ${message}`);
}

function expect(name, actual, expected) {
  const ok = JSON.stringify(actual) === JSON.stringify(expected);
  if (!ok) failures += 1;
  log(`${ok ? "PASS" : "FAIL"} ${name}: got=${JSON.stringify(actual)} expected=${JSON.stringify(expected)}`);
}

function snapshot() {
  return {
    state: "Idle",
    source: "system",
    message: "Dust is ready",
    activeTaskCount: 0,
    events: [],
    tasks: [],
    observerDiagnostics: {},
    hud: { visible: [], taskTimeline: [] },
    bubbles: [],
    actionInbox: { activeCount: 0, activeItems: [], items: [] },
    handoffQueue: { activeCount: 0, activeItems: [], items: [] },
    ideaCapture: ideas.summary(),
    ideaDistillation: {
      settings,
      worker: engine ? engine.stats() : { status: "idle" },
      models,
      projects: projectDetector.listProjects(),
      learning: corrections.summary(),
    },
    attention: {
      recommendation: {
        priority: "Informational",
        title: "Nothing urgent.",
        description: "No approvals, failures, or queued work need attention right now.",
        actionTarget: { type: "view", view: "capture" },
      },
    },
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
  ipcMain.handle("dust:settings:get", () => settings);
  ipcMain.handle("dust:settings:update", (_event, patch) => {
    settings = { ...settings, ...(patch || {}) };
    publish();
    return settings;
  });
  ipcMain.handle("dust:hooks", () => ({ required: true, installed: false, active: false }));
  ipcMain.handle("dust:clipboard", () => "");
  ipcMain.handle("dust:inbox", () => ({ activeItems: [], items: [] }));
  ipcMain.handle("dust:queue", () => ({ activeItems: [], items: [] }));
  ipcMain.handle("dust:idea", (_event, action, payload = {}) => {
    if (action === "save") {
      const idea = ideas.capture({ text: payload.text, input: "text" });
      publish();
      setImmediate(() => engine.enqueue(idea.id));
      return { idea };
    }
    if (action === "manual_classify") engine.enqueue(payload.id);
    if (action === "archive") ideas.archive(payload.id);
    if (action === "update") corrections.record({ rawText: ideas.find(payload.id).rawText, correctedProject: payload.structured.project });
    publish();
    return ideas.summary();
  });
  ipcMain.handle("dust:classification", (_event, action) => {
    if (action === "models") {
      models = {
        status: "available",
        providers: [{ provider: "ollama", status: "online", endpoint: "http://127.0.0.1:11434" }],
        models: [{ provider: "ollama", endpoint: "http://127.0.0.1:11434", id: "llama3.2:latest", name: "llama3.2:latest", contextSize: 8192, status: "available" }],
        discoveredAt: Date.now(),
      };
    }
    if (action === "reprocess") engine.reprocessAll();
    publish();
    return models;
  });
}

app.whenReady().then(() => {
  if (process.platform === "darwin") app.dock.hide();
  engine = new IdeaDistillationEngine({
    ideaStore: ideas,
    correctionMemory: corrections,
    projectDetector,
    settingsProvider: () => settings,
    onUpdate: publish,
  });
  wireIpc();
  const win = avatarWindow.create();
  const wc = win.webContents;
  const js = (code) => wc.executeJavaScript(code, true);
  wc.once("did-finish-load", async () => {
    try {
      publish();
      await js("document.getElementById('avatar').click()");
      await js("document.querySelector('[data-view=capture]').click()");
      await js("document.getElementById('idea-text').value = 'approval badge'");
      await js("document.querySelector('[data-idea=save]').click()");
      await wait(150);
      expect("idea card appears immediately", await js("document.getElementById('idea-list').children.length > 0"), true);
      await waitFor(() => js("document.querySelector('.idea-state').textContent").then((text) => text === "Classified"));
      expect("idea classified in background", await js("document.querySelector('.idea-state').textContent"), "Classified");
      expect("structured summary visible", /approval/i.test(await js("document.querySelector('.idea-summary').textContent")), true);
      fs.writeFileSync(screenshots.capture, (await wc.capturePage()).toPNG());

      wc.send("dust:ui", { command: "openSettings" });
      await wait(150);
      await js("document.getElementById('models-refresh').click()");
      await wait(150);
      expect("model discovery shows one model", await js("document.getElementById('model-count').textContent"), "1");
      expect("model status available", /available/.test(await js("document.getElementById('model-status').textContent")), true);
      fs.writeFileSync(screenshots.settings, (await wc.capturePage()).toPNG());
      log(`SCREENSHOT_CAPTURE ${screenshots.capture}`);
      log(`SCREENSHOT_SETTINGS ${screenshots.settings}`);
    } catch (error) {
      failures += 1;
      console.error("DISTILL_SMOKE_ERROR", error && error.stack ? error.stack : error);
    } finally {
      try { fs.rmSync(tmpDir, { recursive: true, force: true }); } catch (_error) { /* ignore */ }
      setTimeout(() => app.exit(failures === 0 ? 0 : 1), 250);
    }
  });
});

function wait(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

async function waitFor(predicate, timeoutMs = 2500) {
  const started = Date.now();
  while (Date.now() - started < timeoutMs) {
    if (await predicate()) return;
    await wait(50);
  }
  throw new Error("condition timed out");
}

app.on("window-all-closed", () => app.exit(failures === 0 ? 0 : 1));
