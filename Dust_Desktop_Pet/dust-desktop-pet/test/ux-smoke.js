"use strict";

// Dust UX 런타임 스모크 하니스 (수동 실행용, 단위 테스트 아님).
// executeJavaScript로 렌더러를 구동해 클릭→대시보드/이벤트 패널/설정을 검증한다.
// 실행: node_modules/electron/.../Electron test/ux-smoke.js

const { app, clipboard, ipcMain } = require("electron");
const fs = require("fs");
const os = require("os");
const path = require("path");
const { pathToFileURL } = require("url");
const hookInstaller = require("../src/setup/HookInstaller");
const { DustCore } = require("../src/core/DustCore");
const { DustActionRouter } = require("../src/core/DustActionRouter");
const { DustContextRouter } = require("../src/core/DustContextRouter");
const { DustAvatarWindow } = require("../src/window/DustAvatarWindow");
const { DustHUD } = require("../src/ui/DustHUD");
const { DustBubbleSystem } = require("../src/ui/DustBubbleSystem");
const { DEFAULT_UX_SETTINGS } = require("../src/ui/DustUXPolicy");

const sent = [];
const bridge = { send: (m) => { sent.push(m); } };
const log = (...a) => console.log("SMOKE", ...a);
let failures = 0;
function expect(name, actual, expected) {
  const ok = JSON.stringify(actual) === JSON.stringify(expected);
  if (!ok) failures += 1;
  log(`${ok ? "PASS" : "FAIL"} ${name}: got=${JSON.stringify(actual)} expected=${JSON.stringify(expected)}`);
}

app.whenReady().then(() => {
  if (process.platform === "darwin") app.dock.hide();
  const core = new DustCore();
  const avatarWindow = new DustAvatarWindow();
  const contextRouter = new DustContextRouter({ getSnapshot: () => core.getSnapshot() });
  const actionRouter = new DustActionRouter({ bridge, contextRouter });
  const hud = new DustHUD();
  const bubbles = new DustBubbleSystem();
  let menuInvocations = 0;
  const rawIdeas = new Map();

  core.on("snapshot", (s) => {
    avatarWindow.sendSnapshot({ ...s, hud: hud.build(s), bubbles: bubbles.update(s) });
  });
  ipcMain.handle("dust:action", (_e, a, c) => actionRouter.route(a, c));
  ipcMain.handle("dust:expand", () => {});
  ipcMain.handle("dust:summary-size", (_event, height) => avatarWindow.setSummaryHeight(height));
  ipcMain.handle("dust:menu", () => {
    menuInvocations += 1;
    log("PASS dust:menu IPC invoked");
  });
  ipcMain.handle("dust:animation:manifest", () => null);
  ipcMain.handle("dust:themes", () => ({
    activeTheme: uxSettings.avatarTheme,
    themes: [{
      id: "dust-v3",
      label: "Dust v3",
      engine: "cognition-v3",
      masterUrl: pathToFileURL(path.join(__dirname, "..", "assets", "Cosmic-dust", "master.png")).href,
      sheet: { columns: 3, rows: 2, cell: 4 },
    }],
  }));
  let uxSettings = { ...DEFAULT_UX_SETTINGS };
  if (process.env.DUST_V3_RENDERER === "css" || process.env.DUST_V3_RENDERER === "canvas") {
    uxSettings.dustV3Renderer = process.env.DUST_V3_RENDERER;
  }
  ipcMain.handle("dust:settings:get", () => uxSettings);
  ipcMain.handle("dust:settings:update", (_e, patch) => {
    uxSettings = { ...uxSettings, ...(patch || {}) };
    wc.send("dust:settings", uxSettings);
    return uxSettings;
  });
  ipcMain.handle("dust:idea", (_event, action, payload = {}) => {
    if (action !== "copy_raw") return { copied: false };
    const text = rawIdeas.get(payload.id) || "";
    clipboard.writeText(text);
    return { copied: !!text };
  });

  // 실제 ~/.claude는 절대 건드리지 않고 임시 경로로 훅 설치/상태를 검증한다.
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "dust-uxhooks-"));
  const settingsPath = path.join(tmpDir, "settings.json");
  const eventsPath = path.join(tmpDir, "claude-events.jsonl");
  fs.writeFileSync(settingsPath, JSON.stringify({ model: "x" }, null, 2));
  ipcMain.handle("dust:hooks", (_e, action) => {
    if (action === "install") return hookInstaller.install({ settingsPath, eventsPath });
    if (action === "uninstall") return hookInstaller.uninstall({ settingsPath });
    return hookInstaller.status({ settingsPath, eventsPath });
  });

  const win = avatarWindow.create();
  const wc = win.webContents;
  const run = (js) => wc.executeJavaScript(js, true);

  wc.once("did-finish-load", async () => {
    try {
      const rowState = (i) => run(`document.getElementById('observers').children[${i}].querySelector('.observer-state').textContent`);

      // 초기 주입: Claude 프로브만(프로세스 감지, 훅 없음) + Workspace 복원. Codex/Display는 신호 없음.
      core.apply({ type: "dust.event", source: "claude", state: "Monitoring", phase: "Running", taskId: "claude:probe", message: "Claude Code 실행 중 · limited visibility", ttlMs: 8000, timestamp: Date.now() });
      core.apply({ type: "dust.event", source: "workspace", state: "Restoring", message: "Restoring workspace", taskId: "workspace:restore", ttlMs: null, timestamp: Date.now() });
      await run("new Promise(r=>setTimeout(r,250))");

      expect("floating animation debug panel removed", await run("document.getElementById('anim-debug') === null"), true);
      expect("dashboard hidden initially", await run("document.getElementById('dashboard').hidden"), true);
      expect("panel side defaults to left", await run("document.getElementById('stage').dataset.panelSide"), "left");
      expect("popup vertical defaults to top", await run("document.getElementById('stage').dataset.popupY"), "top");
      wc.send("dust:layout", { popupX: "right", popupY: "bottom", expanded: false });
      await run("new Promise(r=>setTimeout(r,40))");
      expect("panel side follows layout IPC", await run("document.getElementById('stage').dataset.panelSide"), "right");
      expect("popup vertical follows layout IPC", await run("document.getElementById('stage').dataset.popupY"), "bottom");
      await run("new Promise(r=>setTimeout(r,120))");
      expect("dust v3 visual plugin active by default", await run("document.getElementById('avatar').dataset.visualPlugin"), "dust-v3");
      expect("dust v3 core host mounted", await run("document.querySelectorAll('.dust-v3-core').length"), 1);
      expect("dust v3 particle field mounted", await run("document.querySelectorAll('.dust-v3-particle').length"), 44);
      const rendererMode = process.env.DUST_V3_RENDERER === "css" ? "css" : "canvas";
      expect("dust v3 field engine matches renderer mode", await run("(document.querySelector('.dust-v3-field')||{}).dataset.engine"), rendererMode);
      if (rendererMode === "canvas") {
        expect("dust v3 canvas overlay mounted", await run("document.querySelectorAll('.dust-v3-canvas').length"), 1);
        expect("dust v3 canvas has non-zero size", await run("((document.querySelector('.dust-v3-canvas')||{}).width || 0) > 0"), true);
        expect("dust v3 core still visible alongside canvas", await run("document.querySelectorAll('.dust-v3-core').length"), 1);
      } else {
        expect("dust v3 canvas absent in css fallback", await run("document.querySelectorAll('.dust-v3-canvas').length"), 0);
      }
      wc.send("dust:snapshot", { state: "Idle", source: "system", severity: "info", activeTaskCount: 0, hud: { visible: [] }, bubbles: [] });
      await run("new Promise(r=>setTimeout(r,80))");
      expect("idle particle density is low", await run("document.querySelectorAll('.dust-v3-particle:not([hidden])').length"), 31);
      expect("idle particle pulse is slow", await run("getComputedStyle(document.querySelector('.dust-v3-particles')).getPropertyValue('--dust-p-duration').trim()"), "5.5s");
      expect("idle brightness is subdued", await run("getComputedStyle(document.querySelector('.dust-v3-particles')).getPropertyValue('--dust-p-brightness').trim()"), "0.78");
      wc.send("dust:snapshot", { state: "Planning", source: "system", severity: "info", activeTaskCount: 1, hud: { visible: [] }, bubbles: [] });
      await run("new Promise(r=>setTimeout(r,80))");
      expect("thinking particle density increases", await run("document.querySelectorAll('.dust-v3-particle:not([hidden])').length"), 37);
      expect("thinking brightness increases", await run("getComputedStyle(document.querySelector('.dust-v3-particles')).getPropertyValue('--dust-p-brightness').trim()"), "0.95");
      wc.send("dust:snapshot", { state: "Executing", source: "system", severity: "info", activeTaskCount: 1, hud: { visible: [] }, bubbles: [] });
      await run("new Promise(r=>setTimeout(r,80))");
      expect("executing particle density is highest", await run("document.querySelectorAll('.dust-v3-particle:not([hidden])').length"), 44);
      expect("executing particle pulse is fastest", await run("getComputedStyle(document.querySelector('.dust-v3-particles')).getPropertyValue('--dust-p-duration').trim()"), "2.9s");
      expect("executing brightness is highest", await run("getComputedStyle(document.querySelector('.dust-v3-particles')).getPropertyValue('--dust-p-brightness').trim()"), "1.18");
      {
        const snapshot = core.getSnapshot();
        wc.send("dust:snapshot", {
          ...snapshot,
          hud: hud.build(snapshot),
          bubbles: bubbles.update(snapshot),
          aiUsage: {
            claude: { quota: {
              fiveHour: { remainingPercent: 58, resetsAt: Date.now() + 3600000 },
              sevenDay: { usedPercent: 20, remainingPercent: 80, resetsAt: Date.now() + 2 * 86400000 },
              additionalWindows: [{
                id: "weekly-model:fable", label: "Fable",
                window: { usedPercent: 47, remainingPercent: 53, resetsAt: Date.now() + 3 * 86400000 },
              }],
            } },
            codex: { quota: { fiveHour: { remainingPercent: 27, resetsAt: Date.now() + 3600000 } } },
          },
        });
        await run("new Promise(r=>setTimeout(r,80))");
      }
      expect("hover summary shows Claude 5h remaining quota", await run("document.getElementById('summary-claude-quota').textContent"), "58%");
      expect("hover summary shows Fable weekly quota", await run("document.querySelector('#summary-claude-weekly-windows [data-quota-id=\"weekly-model:fable\"]').textContent"), "53%Fable");
      expect("hover summary identifies Fable as lowest weekly quota", await run("document.querySelector('#summary-claude-weekly-windows [data-quota-id=\"weekly-model:fable\"]').classList.contains('quota-representative')"), true);
      expect("hover summary shows Codex 5h remaining quota", await run("document.getElementById('summary-codex-quota').textContent"), "27%");
      expect("hover summary applies quota warning tone", await run("document.getElementById('summary-codex-quota').classList.contains('quota-tone-warning')"), true);
      const summaryHeightBefore = win.getBounds().height;
      wc.send("dust:snapshot", {
        state: "Executing",
        source: "codex",
        message: "Long summary content ".repeat(24),
        activeTaskCount: 1,
        hud: {
          visible: [
            { source: "codex", state: "Executing" },
            { source: "claude", state: "Planning" },
            { source: "workspace", state: "Restoring" },
          ],
          taskTimeline: [],
        },
        bubbles: [],
        aiUsage: {
          claude: { quota: { fiveHour: { remainingPercent: 58, resetsAt: Date.now() + 3600000 } } },
          codex: { quota: { fiveHour: { remainingPercent: 27, resetsAt: Date.now() + 3600000 } } },
        },
      });
      await run("new Promise(r=>setTimeout(r,180))");
      expect("summary window grows for long content", win.getBounds().height > summaryHeightBefore, true);
      expect("expanded summary stays inside renderer bounds", await run("(() => { const r=document.getElementById('hud').getBoundingClientRect(); return r.top >= 0 && r.bottom <= innerHeight; })()"), true);
      expect("hover summary removes absent Fable quota", await run("document.querySelector('#summary-claude-weekly-windows [data-quota-id=\"weekly-model:fable\"]') === null"), true);
      wc.send("dust:snapshot", {
        state: "Idle", source: "system", hud: { visible: [] }, bubbles: [],
        aiUsage: {
          claude: { quota: { fiveHour: { remainingPercent: 58 } } },
          codex: { quota: { fiveHour: { remainingPercent: 27, stale: true, observedAt: Date.now() - 40000 } } },
        },
      });
      await run("new Promise(r=>setTimeout(r,80))");
      expect("hover summary marks stale Codex quota", await run("document.getElementById('summary-codex-quota').textContent"), "~27%");
      expect("hover summary exposes stale styling", await run("document.getElementById('summary-codex-quota').classList.contains('quota-stale')"), true);
      wc.send("dust:snapshot", {
        state: "Idle", source: "system", hud: { visible: [] }, bubbles: [],
        aiUsage: { claude: {}, codex: { quota: { fiveHour: null } } },
      });
      await run("new Promise(r=>setTimeout(r,80))");
      expect("hover summary hides expired Codex quota", await run("document.getElementById('summary-codex-quota').textContent"), "—");
      await run("document.getElementById('avatar').click()");
      expect("dashboard opens on avatar click", await run("document.getElementById('dashboard').hidden"), false);
      await run("new Promise(r=>setTimeout(r,220))");
      expect("home tab is active by default", await run("document.querySelector('.dust-tab.active').dataset.view"), "home");
      expect("ops view is separated from home", await run("document.getElementById('view-diagnostics').hidden"), true);
      expect("settings view is separated from home", await run("document.getElementById('view-settings').hidden"), true);
      expect("avatar hides while dashboard is open", await run("Number(getComputedStyle(document.querySelector('.avatar-wrap')).opacity)"), 0);
      expect("avatar stops hit testing while dashboard is open", await run("getComputedStyle(document.querySelector('.avatar-wrap')).pointerEvents"), "none");
      wc.send("dust:presence", { focused: false });
      await run("new Promise(r=>setTimeout(r,100))");
      expect("inactive presence keeps dashboard avatar hidden", await run("Number(getComputedStyle(document.querySelector('.avatar-wrap')).opacity)"), 0);
      wc.send("dust:presence", { focused: true });
      expect("observer rows count", await run("document.getElementById('observers').children.length"), 4);
      {
        const snapshot = core.getSnapshot();
        wc.send("dust:snapshot", {
          ...snapshot,
          hud: hud.build(snapshot),
          bubbles: bubbles.update(snapshot),
          aiUsage: {
            claude: {
              activityState: "Executing",
              usagePercent: 36,
              remainingPercent: 64,
              remainingEstimate: "64% remaining",
              resetCountdown: "1h 30m",
              quota: {
                fiveHour: { usedPercent: 36, remainingPercent: 64, resetsAt: Date.now() + 90 * 60000 },
                sevenDay: { usedPercent: 20, remainingPercent: 80, resetsAt: Date.now() + 2 * 86400000 },
                additionalWindows: [{
                  id: "weekly-model:fable", label: "Fable",
                  window: { usedPercent: 47, remainingPercent: 53, resetsAt: Date.now() + 3 * 86400000 },
                }],
              },
              sessions: [{
                sessionId: "claude-1", workspace: "/repo/alpha", model: "Sonnet", ageMs: 1000,
                context: { remainingTokens: 150000, remainingPercent: 75, approximate: false },
              }],
            },
            codex: {
              activityState: "Thinking",
              usagePercent: 75,
              remainingPercent: 25,
              remainingEstimate: "25% remaining",
              resetCountdown: "2h 0m",
              quota: {
                fiveHour: { usedPercent: 75, remainingPercent: 25, resetsAt: Date.now() + 2 * 3600000 },
                sevenDay: { usedPercent: 57, remainingPercent: 43, resetsAt: Date.now() + 3 * 86400000 },
              },
              sessions: [{
                sessionId: "codex-1", workspace: "/repo/beta", model: "GPT", ageMs: 1000,
                context: { remainingTokens: 100000, remainingPercent: 50, approximate: true },
              }],
            },
          },
        });
        await run("new Promise(r=>setTimeout(r,100))");
      }
      expect("Claude usage state visible", await run("document.getElementById('usage-claude-state').textContent"), "Executing");
      expect("Claude usage percent visible", await run("document.getElementById('usage-claude-used').textContent"), "36%");
      expect("Claude remaining quota visible", await run("document.getElementById('usage-claude-remaining').textContent"), "64%");
      expect("Claude reset countdown visible", await run("document.getElementById('usage-claude-reset').textContent"), "1h 30m");
      expect("Codex usage state visible", await run("document.getElementById('usage-codex-state').textContent"), "Thinking");
      expect("Codex remaining quota visible", await run("document.getElementById('usage-codex-remaining').textContent"), "25%");
      expect("Claude weekly quota visible", await run("document.getElementById('usage-claude-weekly').textContent.startsWith('80%')"), true);
      expect("Claude Fable quota visible", await run("document.querySelector('#usage-claude-weekly-windows [data-quota-id=\"weekly-model:fable\"]').textContent.includes('Fable53%')"), true);
      expect("Claude Fable used quota visible", await run("document.querySelector('#usage-claude-weekly-windows [data-quota-id=\"weekly-model:fable\"]').textContent.includes('Used 47%')"), true);
      expect("Claude Fable reset visible", await run("document.querySelector('#usage-claude-weekly-windows [data-quota-id=\"weekly-model:fable\"]').textContent.includes('Reset 3d')"), true);
      expect("dynamic weekly quotas do not overflow the dashboard horizontally", await run("document.getElementById('dashboard').scrollWidth <= document.getElementById('dashboard').clientWidth"), true);
      expect("Claude session context visible", await run("document.getElementById('usage-claude-sessions').textContent.includes('150K tokens')"), true);
      expect("Codex approximate context visible", await run("document.getElementById('usage-codex-sessions').textContent.includes('≈100K tokens')"), true);
      expect("Codex low quota uses warning text color", await run("document.getElementById('usage-codex-remaining').classList.contains('quota-tone-warning')"), true);
      expect("Claude healthy quota keeps normal text color", await run("!document.getElementById('usage-claude-remaining').className.includes('quota-tone-')"), true);

      wc.send("dust:ui", { command: "closeDashboard" });
      await run("new Promise(r=>setTimeout(r,100))");
      wc.send("dust:snapshot", {
        ...core.getSnapshot(),
        hud: { visible: [] },
        bubbles: [{
          id: "quota-alert", source: "claude", severity: "error", quotaLevel: "critical",
          message: "Claude 5시간 quota가 15% 이하입니다.", actions: [],
        }],
      });
      wc.send("dust:presence", { focused: false });
      await run("new Promise(r=>setTimeout(r,100))");
      expect("quota bubble remains visible while inactive", await run("document.getElementById('bubbles').hidden"), false);
      expect("quota bubble keeps critical emphasis", await run("document.querySelector('.bubble').classList.contains('quota-critical')"), true);
      wc.send("dust:presence", { focused: true });
      await run("document.getElementById('avatar').click()");
      await run("new Promise(r=>setTimeout(r,100))");
      expect("dashboard reopens after inactive quota alert", await run("document.getElementById('dashboard').hidden"), false);

      wc.send("dust:ui", { command: "screenshotCapture", active: true, mode: "includeDust" });
      wc.send("dust:presence", { focused: false });
      await run("new Promise(r=>setTimeout(r,100))");
      expect("include Dust capture suppresses inactive class", await run("!document.getElementById('stage').classList.contains('presence-inactive')"), true);
      expect("include Dust capture keeps scale at 1", await run("getComputedStyle(document.getElementById('stage')).getPropertyValue('--presence-scale').trim()"), "1");
      wc.send("dust:ui", { command: "closeDashboard" });
      await run("new Promise(r=>setTimeout(r,100))");
      expect("include Dust capture suppresses bridge close", await run("document.getElementById('dashboard').hidden"), false);
      await run("document.body.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, button: 0 }))");
      await run("new Promise(r=>setTimeout(r,100))");
      expect("include Dust capture suppresses outside click close", await run("document.getElementById('dashboard').hidden"), false);
      wc.send("dust:ui", { command: "screenshotCapture", active: false, mode: "includeDust" });
      await run("new Promise(r=>setTimeout(r,100))");
      expect("dashboard keeps avatar hidden after capture", await run("Number(getComputedStyle(document.querySelector('.avatar-wrap')).opacity)"), 0);
      wc.send("dust:presence", { focused: true });

      // 2/3) 명확한 가시성
      expect("Claude status = Not Installed before hook setup", await rowState(0), "Not Installed");
      expect("Codex status = Waiting for Event (no fake idle)", await rowState(1), "Waiting for Event");
      expect("Workspace status = Restoring (Connected)", await rowState(2), "Restoring");
      expect("Display status = Waiting for Event", await rowState(3), "Waiting for Event");

      // Hook 설치 전에는 실제 이벤트가 있어도 설치 안내 상태를 유지한다.
      core.apply({ type: "dust.event", source: "claude", state: "Executing", phase: "Edit", message: "Claude is editing", sessionId: "sess-1", taskId: "task-1", ttlMs: null, timestamp: Date.now() + 10 });
      await run("new Promise(r=>setTimeout(r,250))");
      expect("Claude remains Not Installed before hook setup", await rowState(0), "Not Installed");

      // 3) Latest Event 상시 표시
      log("latest event:", await run("document.getElementById('ev-source').textContent"), "/", await run("document.getElementById('ev-message').textContent"));
      expect("latest event source populated", (await run("document.getElementById('ev-source').textContent")).length > 0, true);

      // 5) Avatar는 더 이상 Notch/터미널 창을 여는 quick action을 제공하지 않는다.
      expect("external quick action buttons removed", await run("document.querySelectorAll('[data-qa]').length"), 0);
      core.apply({
        type: "dust.event",
        source: "workspace",
        state: "Error",
        message: "Restore failed",
        ttlMs: 6000,
        actions: [{ type: "openPanel", label: "Open Restore Panel", panel: "workspaceRestore" }],
        timestamp: Date.now() + 20,
      });
      await run("new Promise(r=>setTimeout(r,250))");
      expect("external bubble actions hidden", await run("document.querySelectorAll('.bubble-actions button').length"), 0);
      expect("no external action routed from avatar", sent.length, 0);

      const rawIdea = "Build release checklist\n- add tests\n- update docs";
      rawIdeas.set("idea-display", rawIdea);
      const displaySnapshot = {
        ...core.getSnapshot(),
        ideaCapture: {
          ideas: [{
            id: "idea-display",
            rawText: rawIdea,
            text: rawIdea,
            title: "Build release checklist",
            source: "idea_capture",
            state: "classified",
            createdAt: Date.now(),
            updatedAt: Date.now(),
            structured: {
              project: "Dust",
              category: "Task",
              summary: "AI summary is not the title",
              priority: "Informational",
              suggestedNextStep: "Clarify the desired outcome and move it to the handoff queue when ready.",
              tags: ["cortex-ai", "idea"],
            },
          }],
          totalCount: 1,
        },
        ideaDistillation: { projects: ["Dust"], models: { models: [], status: "unknown" }, settings: uxSettings, worker: { status: "idle" } },
        handoffQueue: {
          activeCount: 1,
          activeItems: [{
            id: "queue-display",
            title: "Build release checklist",
            description: "- add tests\n- update docs",
            source: "idea_capture",
            status: "queued",
            createdAt: Date.now(),
            updatedAt: Date.now(),
          }],
          items: [],
        },
      };
      wc.send("dust:snapshot", displaySnapshot);
      await run("new Promise(r=>setTimeout(r,100))");
      await run("document.querySelector('[data-view=capture]').click()");
      expect("idea card summary uses structured distillation", await run("document.querySelector('.idea-summary').textContent"), "AI summary is not the title");
      expect("idea card hides raw detail when summary exists", await run("document.querySelector('.idea-detail').hidden"), true);
      expect("idea raw note is collapsed by default", await run("document.querySelector('.idea-raw').open"), false);
      expect("idea raw note keeps original text", await run("document.querySelector('.idea-raw div').textContent"), rawIdea);
      expect("idea card hides auto next step", await run("document.querySelectorAll('.idea-next').length"), 0);
      expect("idea card hides auto tags", await run("document.querySelectorAll('.idea-tags').length"), 0);
      expect("idea raw copy button exists", await run("document.querySelectorAll('.idea-copy-raw').length"), 1);
      expect("idea raw copy button text is English", await run("document.querySelector('.idea-copy-raw').textContent"), "Copy");
      await run("document.querySelector('.idea-copy-raw').click()");
      await run("new Promise(r=>setTimeout(r,80))");
      expect("idea raw copy writes original text", clipboard.readText(), rawIdea);
      await run("document.querySelector('[data-view=queue]').click()");
      expect("queue title uses first line", await run("document.querySelector('#queue-list .workflow-title').textContent"), "Build release checklist");
      expect("queue detail uses remaining lines", await run("document.querySelector('#queue-list .workflow-desc').textContent"), "- add tests\n- update docs");
      expect("queue detail omits auto next/tags", await run("!/Next:|Tags:/.test(document.querySelector('#queue-list .workflow-desc').textContent)"), true);

      // 1/4) Settings hook 패널: Required/Installed/Active/Last Event + 설치 + Active 전환
      wc.send("dust:ui", { command: "openSettings" });
      await run("new Promise(r=>setTimeout(r,200))");
      expect("settings tab active", await run("document.querySelector('.dust-tab.active').dataset.view"), "settings");
      expect("settings panel visible", await run("document.getElementById('dash-settings').hidden"), false);
      expect("avatar theme setting remains in dashboard settings", await run("document.getElementById('setting-avatar-theme') !== null"), true);
      expect("developer debug setting removed from dashboard settings", await run("document.getElementById('setting-developer-mode') === null"), true);
      expect("Claude manual quota input exists", await run("document.getElementById('setting-claude-remaining') !== null"), true);
      expect("Codex manual reset input exists", await run("document.getElementById('setting-codex-reset-hours') !== null"), true);
      expect("Hook Required = Yes", await run("document.getElementById('hook-required').textContent"), "Yes");
      expect("Hook Installed = No before install", await run("document.getElementById('hook-installed').textContent"), "No");

      await run("document.getElementById('hook-install').click()");
      await run("new Promise(r=>setTimeout(r,250))");
      expect("Hook Installed = Yes after install", await run("document.getElementById('hook-installed').textContent"), "Yes");
      expect("Hook Active = No before any event", await run("document.getElementById('hook-active').textContent"), "No");
      expect("temp settings file got Dust hooks", hookInstaller.isInstalled(JSON.parse(fs.readFileSync(settingsPath, "utf8"))), true);

      // 훅이 한 번 발화(이벤트 기록)하면 Hook Active = Yes
      fs.writeFileSync(eventsPath, '{"event":"PreToolUse"}\n');
      wc.send("dust:ui", { command: "openSettings" });
      await run("new Promise(r=>setTimeout(r,200))");
      expect("Hook Active = Yes after event written", await run("document.getElementById('hook-active').textContent"), "Yes");
      log("Last Event:", await run("document.getElementById('hook-last').textContent"));

      // dashboard 호출은 좌클릭 전용이고, 우클릭은 작은 action menu를 호출합니다.
      await run("document.getElementById('dash-close').click()");
      expect("dashboard closes before right-click", await run("document.getElementById('dashboard').hidden"), true);
      await run("document.getElementById('avatar').dispatchEvent(new MouseEvent('contextmenu',{bubbles:true}))");
      await run("new Promise(r=>setTimeout(r,100))");
      expect("right-click does not open dashboard", await run("document.getElementById('dashboard').hidden"), true);
      expect("right-click invokes avatar menu", menuInvocations, 1);
      await run("document.getElementById('avatar').click()");
      expect("left-click still opens dashboard", await run("document.getElementById('dashboard').hidden"), false);
      expect("left-click does not force settings", await run("document.getElementById('dash-settings').hidden"), true);

      // 대시보드 닫기
      await run("document.getElementById('dash-close').click()");
      expect("dashboard closes", await run("document.getElementById('dashboard').hidden"), true);

      log(`RESULT failures=${failures}`);
    } catch (e) {
      failures += 1;
      console.error("SMOKE_ERROR", e && e.message);
    } finally {
      try { fs.rmSync(tmpDir, { recursive: true, force: true }); } catch (_e) { /* ignore */ }
      setTimeout(() => app.exit(failures === 0 ? 0 : 1), 300);
    }
  });
});

app.on("window-all-closed", () => app.exit(failures === 0 ? 0 : 1));
