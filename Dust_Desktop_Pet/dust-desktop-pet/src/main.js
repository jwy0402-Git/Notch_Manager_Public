"use strict";

const {
  createSafeLogger,
  installBrokenPipeGuards,
  installUncaughtExceptionGuard,
} = require("./runtime/SafeLogger");

const logger = createSafeLogger({
  log: (...args) => console.error(...args),
  warn: (...args) => console.warn(...args),
  error: (...args) => console.error(...args),
});

installUncaughtExceptionGuard();
installBrokenPipeGuards();

const path = require("path");
const { pathToFileURL } = require("url");
const { app, clipboard, ipcMain, Menu } = require("electron");
const { DustCore } = require("./core/DustCore");
const { DustThemeRegistry } = require("./core/DustThemeRegistry");
const { DustRuntimeStats } = require("./core/DustRuntimeStats");
const { DustActionRouter } = require("./core/DustActionRouter");
const { DustContextRouter } = require("./core/DustContextRouter");
const { DustActionInbox } = require("./core/DustActionInbox");
const { DustAttentionEngine } = require("./core/DustAttentionEngine");
const { AIUsageProvider } = require("./core/AIUsageProvider");
const { AIQuotaAlertEngine, AIQuotaAlertStore } = require("./core/AIQuotaAlerts");
const { MenubarQuotaSnapshotWriter } = require("./core/MenubarQuotaSnapshotWriter");
const { DustHandoffQueue } = require("./core/DustHandoffQueue");
const { DustIdeaCapture } = require("./core/DustIdeaCapture");
const { IdeaCorrectionMemory } = require("./core/IdeaCorrectionMemory");
const { IdeaDistillationEngine } = require("./core/IdeaDistillationEngine");
const { IdeaProjectDetector } = require("./core/IdeaProjectDetector");
const { discoverLocalModels } = require("./core/IdeaClassifierProviders");
const { DustAvatarWindow } = require("./window/DustAvatarWindow");
const { DustAvatarPresence, avatarEnabledFromEnv } = require("./runtime/DustAvatarPresence");
const { StdioBridge } = require("./bridge/StdioBridge");
const { DustHUD } = require("./ui/DustHUD");
const { DustBubbleSystem } = require("./ui/DustBubbleSystem");
const { DustCaptureGuard } = require("./ui/DustCaptureGuard");
const { DustSettingsStore } = require("./ui/DustSettingsStore");
const { ClaudeObserver } = require("./observers/ClaudeObserver");
const { CodexObserver } = require("./observers/CodexObserver");
const { ClaudeUsageFileSource } = require("./observers/ClaudeUsageFileSource");
const { ClaudeRateLimitClient } = require("./observers/ClaudeRateLimitClient");
const { CodexUsageScanner } = require("./observers/CodexUsageScanner");
const { CodexRateLimitClient } = require("./observers/CodexRateLimitClient");
const { WorkspaceObserver } = require("./observers/WorkspaceObserver");
const { DisplayObserver } = require("./observers/DisplayObserver");
const hookInstaller = require("./setup/HookInstaller");

let runtime = null;
const hasSingleInstanceLock = app.requestSingleInstanceLock();

function createRuntime() {
  try { hookInstaller.refreshInstalledCollector(); }
  catch (error) { logger.warn("[ClaudeUsageCollector]", error.message); }
  const core = new DustCore();
  const avatarWindow = new DustAvatarWindow();
  const bridge = new StdioBridge();
  const contextRouter = new DustContextRouter({ getSnapshot: () => core.getSnapshot() });
  const actionRouter = new DustActionRouter({ bridge, contextRouter });
  const hud = new DustHUD();
  const bubbles = new DustBubbleSystem({ maxItems: 4 });
  const runtimeStats = new DustRuntimeStats({
    memoryWarningMB: Number(process.env.DUST_MEMORY_WARNING_MB) || 512,
  });
  const userDataPath = app.getPath("userData");
  const settingsStore = new DustSettingsStore({
    path: path.join(userDataPath, "dust-ux-settings.json"),
  });
  const actionInbox = new DustActionInbox({
    path: path.join(userDataPath, "dust-action-inbox.json"),
  }).load();
  const handoffQueue = new DustHandoffQueue({
    path: path.join(userDataPath, "dust-handoff-queue.json"),
  }).load();
  const ideaCapture = new DustIdeaCapture({
    path: path.join(userDataPath, "dust-ideas.json"),
  }).load();
  const ideaCorrections = new IdeaCorrectionMemory({
    path: path.join(userDataPath, "dust-idea-corrections.json"),
  }).load();
  const projectDetector = new IdeaProjectDetector();
  const attentionEngine = new DustAttentionEngine();
  const quotaAlertEngine = new AIQuotaAlertEngine({
    store: new AIQuotaAlertStore(path.join(userDataPath, "dust-quota-alerts.json")),
  });
  const codexRateLimitClient = new CodexRateLimitClient({
    onDiagnostic: (message) => logger.warn("[CodexRateLimits]", message),
  });
  const claudeRateLimitClient = new ClaudeRateLimitClient({
    onDiagnostic: (message) => logger.warn("[ClaudeRateLimits]", message),
  });
  const aiUsageProvider = new AIUsageProvider({
    sources: [
      new ClaudeUsageFileSource(), claudeRateLimitClient,
      codexRateLimitClient, new CodexUsageScanner(),
    ],
  });
  const menubarQuotaSnapshotWriter = new MenubarQuotaSnapshotWriter();
  const settings = settingsStore.load();
  let classificationModels = { providers: [], models: [], status: "unknown", discoveredAt: 0 };
  const distillation = new IdeaDistillationEngine({
    ideaStore: ideaCapture,
    correctionMemory: ideaCorrections,
    projectDetector,
    settingsProvider: () => settingsStore.get(),
    onUpdate: () => publish(core.getSnapshot()),
  });
  avatarWindow.setSettings(settings);

  core.registerObserver(new ClaudeObserver());
  core.registerObserver(new CodexObserver());
  core.registerObserver(new WorkspaceObserver());
  core.registerObserver(new DisplayObserver());

  // 렌더러로 마지막에 보낸 스냅샷(hud/bubbles 포함) — Restart 시 리로드 후 복구에 사용.
  let lastSnapshot = null;
  let bubbleExpiryTimer = null;
  let lastMemoryWarningAt = 0;
  let contextMenuOpen = false;
  let usageRefreshTimer = null;
  const captureGuard = new DustCaptureGuard({
    onClose: () => avatarWindow.window?.webContents.send("dust:ui", { command: "closeDashboard" }),
    logger,
  });
  const avatarPresence = new DustAvatarPresence({
    avatarWindow, core, enabled: avatarEnabledFromEnv(),
    onShown: (window) => window?.webContents.once("did-finish-load", () => publish(core.getSnapshot())),
    onHidden: () => {
      if (bubbleExpiryTimer) clearTimeout(bubbleExpiryTimer);
      bubbleExpiryTimer = null;
      contextMenuOpen = false;
      captureGuard.end();
    },
  });

  avatarWindow.onWindowBlur = () => {
    captureGuard.handleBlur({ contextMenuOpen });
  };

  bridge.on("event", (event) => core.apply(event));
  bridge.on("control", (message) => routeControl(message));
  bridge.on("error", (error) => logger.warn("[DustBridge]", error.message));
  codexRateLimitClient.on("update", () => setImmediate(() => publish(core.getSnapshot())));
  claudeRateLimitClient.on("update", () => setImmediate(() => publish(core.getSnapshot())));

  function publish(snapshot) {
    const aiUsage = aiUsageProvider.summary(snapshot, settingsStore.get());
    try { menubarQuotaSnapshotWriter.write(aiUsage); }
    catch (error) { logger.warn("[MenubarQuota]", error.message); }
    if (!avatarPresence.enabled) return;
    for (const alert of quotaAlertEngine.evaluate(aiUsage)) bubbles.update(alert);
    const bubbleItems = bubbles.update(snapshot);
    const stats = runtimeStats.sample(snapshot, core, bubbles);
    syncRuntimeActionItems(snapshot, stats);
    const attention = attentionEngine.evaluate({
      snapshot,
      runtimeStats: stats,
      inboxItems: actionInbox.activeItems(),
      queueItems: handoffQueue.activeItems(),
    });
    const observerDiagnostics = buildObserverDiagnostics(snapshot.observerDiagnostics || {});
    lastSnapshot = {
      ...snapshot,
      observerDiagnostics,
      hud: hud.build(snapshot),
      bubbles: bubbleItems,
      runtimeStats: stats,
      attention,
      actionInbox: actionInbox.summary(),
      handoffQueue: handoffQueue.summary(),
      ideaCapture: ideaCapture.summary(),
      aiUsage,
      ideaDistillation: {
        settings: settingsStore.get(),
        worker: distillation.stats(),
        models: classificationModels,
        projects: projectDetector.listProjects(),
        learning: ideaCorrections.summary(),
      },
    };
    avatarWindow.sendSnapshot(lastSnapshot);
    scheduleBubbleExpiry();
    emitMemoryWarningIfNeeded(stats);
  }

  core.on("snapshot", (snapshot) => publish(snapshot));

  ipcMain.handle("dust:action", (_event, action, context) => actionRouter.route(action, context));
  ipcMain.handle("dust:expand", (_event, expanded) => avatarWindow.setExpanded(expanded === true));
  ipcMain.handle("dust:summary-size", (_event, height) => avatarWindow.setSummaryHeight(height));
  ipcMain.on("dust:avatar-drag", (_event, payload) => {
    const phase = payload && payload.phase;
    if (phase === "begin") avatarWindow.beginDrag(payload.point);
    if (phase === "move") avatarWindow.moveDrag(payload.point, payload.startPoint);
    if (phase === "end" || phase === "cancel") avatarWindow.endDrag();
  });
  ipcMain.on("dust:mouse-ignore", (_event, ignore) => avatarWindow.setMouseIgnore(ignore === true));
  ipcMain.handle("dust:bubble:dismiss", (_event, id) => {
    bubbles.dismiss(String(id || ""));
    publish(core.getSnapshot());
    return bubbles.getStats();
  });
  ipcMain.handle("dust:inbox", (_event, action, payload = {}) => {
    const result = handleInboxAction(action, payload);
    publish(core.getSnapshot());
    return result;
  });
  ipcMain.handle("dust:idea", (_event, action, payload = {}) => {
    const result = handleIdeaAction(action, payload);
    publish(core.getSnapshot());
    return result;
  });
  ipcMain.handle("dust:queue", (_event, action, payload = {}) => {
    const result = handleQueueAction(action, payload);
    publish(core.getSnapshot());
    return result;
  });
  ipcMain.handle("dust:classification", async (_event, action, payload = {}) => {
    const result = await handleClassificationAction(action, payload);
    publish(core.getSnapshot());
    return result;
  });
  // 개발자/디버그 컨트롤은 DEBUG_MODE 환경변수 또는 Developer 설정에서만 노출.
  const debugModeEnv = process.env.DEBUG_MODE === "true" || process.env.DUST_ANIM_DEBUG === "1";
  // 아바타 애니메이션 매니페스트 + 프레임 로드용 file:// 베이스 URL.
  ipcMain.handle("dust:animation:manifest", () => ({
    manifest: core.animationResolver.getManifest(),
    baseUrl: pathToFileURL(`${core.animationResolver.assetsDir}/`).href,
    debug: debugModeEnv,
  }));
  // 선택 가능한 아바타 테마 목록 + 활성 테마(설정값). 픽셀 테마 매니페스트 포함.
  const themeRegistry = new DustThemeRegistry();
  ipcMain.handle("dust:themes", () => ({
    activeTheme: settingsStore.get().avatarTheme,
    themes: themeRegistry.list({ includeV3: true }),
    debug: debugModeEnv,
  }));
  ipcMain.handle("dust:clipboard", () => clipboard.readText() || "");
  ipcMain.handle("dust:settings:get", () => withRendererEnvOverrides(settingsStore.get()));
  ipcMain.handle("dust:settings:update", (_event, patch) => {
    const next = settingsStore.update(patch);
    avatarWindow.setSettings(next);
    avatarWindow.sendSettings(next);
    publish(core.getSnapshot());
    return next;
  });
  // 사용자 트리거 훅 관리 — Claude Code full visibility 설치/제거/상태.
  ipcMain.handle("dust:hooks", (_event, action) => {
    if (action === "install") return hookInstaller.install();
    if (action === "uninstall") return hookInstaller.uninstall();
    return hookInstaller.status();
  });
  ipcMain.handle("dust:menu", (event) => {
    const template = [
      { label: "Restart Dust", click: () => avatarWindow.reload(lastSnapshot) },
      { label: "Quit Dust", click: () => app.quit() },
    ];
    contextMenuOpen = true;
    Menu.buildFromTemplate(template).popup({
      window: avatarWindow.window,
      callback: () => { contextMenuOpen = false; },
    });
  });

  function scheduleBubbleExpiry() {
    if (bubbleExpiryTimer) clearTimeout(bubbleExpiryTimer);
    bubbleExpiryTimer = null;
    const delay = bubbles.nextExpiryDelay();
    if (!delay) return;
    bubbleExpiryTimer = setTimeout(() => publish(core.getSnapshot()), delay);
    if (typeof bubbleExpiryTimer.unref === "function") bubbleExpiryTimer.unref();
  }

  function emitMemoryWarningIfNeeded(stats) {
    if (!stats.memoryThresholdExceeded) return;
    if (Date.now() - lastMemoryWarningAt < 60000) return;
    lastMemoryWarningAt = Date.now();
    setImmediate(() => core.apply({
      type: "dust.event",
      source: "system",
      state: "Warning",
      taskId: "dust:memory",
      message: `Dust memory high: ${stats.dustMemoryMB} MB · ${stats.suspectedMemoryComponent}`,
      severity: "warning",
      ttlMs: 10000,
      timestamp: Date.now(),
    }));
  }

  function syncRuntimeActionItems(snapshot, stats) {
    for (const item of attentionEngine.runtimeActionItems(snapshot, stats)) {
      if (item.source === "action_inbox" || item.source === "handoff_queue") continue;
      actionInbox.upsert(item.dedupeKey, {
        source: item.source,
        title: item.title,
        description: item.description,
        priority: item.priority,
        timestamp: item.timestamp,
        actionTarget: item.actionTarget,
      });
    }
  }

  function handleInboxAction(action, payload) {
    const id = payload && payload.id;
    if (action === "open") {
      const item = actionInbox.open(id);
      if (item && item.actionTarget) routeActionTarget(item.actionTarget, item);
      return actionInbox.summary();
    }
    if (action === "dismiss") actionInbox.dismiss(id);
    if (action === "snooze") actionInbox.snooze(id, Number(payload.durationMs) || undefined);
    if (action === "archive") actionInbox.archive(id);
    return actionInbox.summary();
  }

  function handleIdeaAction(action, payload) {
    if (action === "clipboard") return { text: clipboard.readText() || "" };
    if (action === "archive") {
      ideaCapture.archive(payload.id);
      return ideaCapture.summary();
    }
    if (action === "delete") {
      ideaCapture.delete(payload.id);
      return ideaCapture.summary();
    }
    if (action === "manual_classify") {
      distillation.enqueue(payload.id);
      return ideaCapture.summary();
    }
    if (action === "queue_existing") {
      const existing = ideaCapture.find(payload.id);
      if (existing) return queueIdea(existing, "queued");
      return { ideaCapture: ideaCapture.summary() };
    }
    if (action === "copy_raw") {
      const idea = ideaCapture.find(payload.id);
      if (!idea) return { copied: false, ideaCapture: ideaCapture.summary() };
      clipboard.writeText(idea.rawText || idea.text || "");
      return { idea, copied: true };
    }
    if (action === "update") {
      const idea = ideaCapture.find(payload.id);
      const suggestedProject = idea && idea.structured ? idea.structured.project : "";
      const next = ideaCapture.update(payload.id, {
        structured: payload.structured || {},
        state: payload.state || undefined,
      });
      if (settingsStore.get().ideaLearningMode && payload.structured && payload.structured.project && idea) {
        ideaCorrections.record({
          rawText: idea.rawText,
          suggestedProject,
          correctedProject: payload.structured.project,
          field: "project",
        });
      }
      return { idea: next, ideaCapture: ideaCapture.summary(), learning: ideaCorrections.summary() };
    }
    const idea = ideaCapture.capture({
      text: payload.text,
      input: payload.input || "text",
      title: payload.title,
    });
    if (settingsStore.get().ideaAutoClassification) {
      setImmediate(() => distillation.enqueue(idea.id));
    }
    if (action === "save") return { idea, ideaCapture: ideaCapture.summary() };
    if (action === "queue") return queueIdea(idea, "queued");
    if (action === "send_to_claude") return sendIdeaToTarget(idea, "claude");
    if (action === "send_to_codex") return sendIdeaToTarget(idea, "codex");
    if (action === "copy_prompt") {
      clipboard.writeText(ideaCapture.promptFor(idea));
      return { idea, copied: true };
    }
    return { idea };
  }

  function handleQueueAction(action, payload) {
    const id = payload && payload.id;
    const item = handoffQueue.find(id);
    if (!item) return handoffQueue.summary();
    if (action === "send_to_claude") sendQueueItemToTarget(item, "claude");
    if (action === "send_to_codex") sendQueueItemToTarget(item, "codex");
    if (action === "copy_prompt") clipboard.writeText(handoffQueue.promptFor(item));
    if (action === "archive") handoffQueue.archive(id);
    if (action === "complete") handoffQueue.complete(id);
    if (action === "delete") handoffQueue.delete(id);
    if (action === "move_to_inbox") handoffQueue.moveToInbox(id);
    if (action === "update") handoffQueue.update(id, {
      title: payload.title,
      description: payload.description,
      project: payload.project,
      status: payload.status,
    });
    return handoffQueue.summary();
  }

  function queueIdea(idea, status) {
    const structured = idea.structured || {};
    const item = handoffQueue.add({
      title: idea.title,
      description: queueDescriptionForIdea(idea),
      project: structured.project || "",
      source: "idea_capture",
    }, status);
    actionInbox.upsert(`idea:${item.id}`, {
      source: "idea_capture",
      title: "Idea waiting for execution",
      description: item.title,
      priority: "Action Recommended",
      actionTarget: { type: "view", view: "queue" },
    });
    return { idea, queueItem: item, handoffQueue: handoffQueue.summary() };
  }

  function sendIdeaToTarget(idea, target) {
    const { queueItem } = queueIdea(idea, "queued");
    return { idea, queueItem: sendQueueItemToTarget(queueItem, target), handoffQueue: handoffQueue.summary() };
  }

  function sendQueueItemToTarget(item, target) {
    const next = handoffQueue.sendTo(item.id, target);
    clipboard.writeText(handoffQueue.promptFor(next));
    return next;
  }

  function queueDescriptionForIdea(idea) {
    const detail = detailFromIdeaText(idea.rawText || idea.text);
    return detail;
  }

  function detailFromIdeaText(text) {
    const normalized = String(text || "").replace(/\r\n/g, "\n").replace(/\r/g, "\n").trim();
    const index = normalized.indexOf("\n");
    return index < 0 ? "" : normalized.slice(index + 1).trim();
  }

  async function handleClassificationAction(action, payload) {
    if (action === "models") {
      classificationModels = await discoverLocalModels({
        customEndpoint: settingsStore.get().ideaCustomEndpoint,
      });
      return classificationModels;
    }
    if (action === "switch_model") {
      const patch = {
        ideaProvider: payload.provider || "auto",
        ideaModel: payload.model || "",
      };
      if (payload.endpoint && payload.provider === "openai-compatible") patch.ideaCustomEndpoint = payload.endpoint;
      return settingsStore.update(patch);
    }
    if (action === "settings") return settingsStore.get();
    if (action === "reprocess") return distillation.reprocessAll();
    return { status: "unknown-action" };
  }

  function routeActionTarget(actionTarget, context = {}) {
    if (!actionTarget || actionTarget.type === "view") return null;
    if (["focusWindow", "openPanel", "openApp"].includes(actionTarget.type)) return null;
    return actionRouter.route(actionTarget, {
      source: context.source || actionTarget.target || "dust",
      state: context.state || "",
      taskId: context.taskId || actionTarget.taskId || context.id,
      sessionId: context.sessionId || actionTarget.sessionId,
      workspaceId: context.workspaceId || actionTarget.workspaceId,
    });
  }

  function routeControl(message) {
    const command = message && message.command;
    if (command === "beginScreenshotCapture") {
      logger.log("[DustCapture] begin received", message.mode || "clean");
      const includeDustCaptureActive = captureGuard.begin(message.mode);
      avatarWindow.window?.webContents.send("dust:ui", {
        command: "screenshotCapture",
        active: includeDustCaptureActive,
        mode: message.mode || "clean",
      });
      return;
    }
    if (command === "endScreenshotCapture") {
      logger.log("[DustCapture] end received", message.mode || "clean");
      captureGuard.end();
      avatarWindow.window?.webContents.send("dust:ui", {
        command: "screenshotCapture",
        active: false,
        mode: message.mode || "clean",
      });
      return;
    }
    if (command === "openDashboard") {
      avatarWindow.setExpanded(true);
      avatarWindow.window?.webContents.send("dust:ui", { command: "openDashboard" });
    }
    if (command === "openSettings") {
      avatarWindow.setExpanded(true);
      avatarWindow.window?.webContents.send("dust:ui", { command: "openSettings" });
    }
    if (command === "hide") avatarWindow.hide();
    if (command === "avatarOn" || command === "avatarOff") {
      avatarPresence.setEnabled(command === "avatarOn");
    }
  }

  function isDustV3Enabled(settings) {
    return settings.dustV3Enabled !== false || process.env.DUST_V3_ENABLED === "1";
  }

  // Lets tests/dev force the Dust v3 particle renderer (canvas|css) without changing
  // saved settings, mirroring the DUST_V3_ENABLED env gate above.
  function withRendererEnvOverrides(settings) {
    const renderer = process.env.DUST_V3_RENDERER;
    if (renderer === "canvas" || renderer === "css") return { ...settings, dustV3Renderer: renderer };
    return settings;
  }

  function buildObserverDiagnostics(diagnostics) {
    const next = { ...diagnostics };
    try {
      next.claude = {
        ...(next.claude || {}),
        hookStatus: hookInstaller.status(),
      };
    } catch (error) {
      next.claude = {
        ...(next.claude || {}),
        hookStatus: { required: true, installed: false, active: false, error: error.message },
      };
    }
    return next;
  }

  function startUsageRefresh() {
    if (usageRefreshTimer) return;
    claudeRateLimitClient.start();
    codexRateLimitClient.start();
    usageRefreshTimer = setInterval(() => publish(core.getSnapshot()), 5000);
  }

  function stopUsageRefresh() {
    claudeRateLimitClient.stop();
    codexRateLimitClient.stop();
    if (usageRefreshTimer) clearInterval(usageRefreshTimer);
    usageRefreshTimer = null;
  }

  return {
    core, avatarWindow, avatarPresence, bridge, actionRouter, bubbles, runtimeStats, actionInbox,
    handoffQueue, ideaCapture, attentionEngine, startUsageRefresh, stopUsageRefresh,
  };
}

if (!hasSingleInstanceLock) {
  app.quit();
} else {
  app.on("second-instance", () => {
    runtime?.avatarWindow.bringToFront();
  });

  app.whenReady().then(() => {
    if (process.platform === "darwin") app.dock.hide();
    runtime = createRuntime();
    runtime.avatarPresence.start();
    runtime.bridge.start();
    runtime.startUsageRefresh();

    app.on("before-quit", () => {
      runtime.stopUsageRefresh();
      runtime.bridge.stop();
      runtime.core.stop();
    });
  });
}

app.on("window-all-closed", () => {
  if (process.platform !== "darwin") app.quit();
});

module.exports = {
  createRuntime,
};
