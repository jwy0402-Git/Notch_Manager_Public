"use strict";

const stage = document.getElementById("stage");
const hud = document.getElementById("hud");
const avatar = document.getElementById("avatar");
const sourceEl = document.getElementById("source");
const stateEl = document.getElementById("state");
const countEl = document.getElementById("count");
const messageEl = document.getElementById("message");
const summaryClaudeQuota = document.getElementById("summary-claude-quota");
const summaryCodexQuota = document.getElementById("summary-codex-quota");
const summaryClaudeWeeklyWindows = document.getElementById("summary-claude-weekly-windows");
const summaryCodexWeeklyWindows = document.getElementById("summary-codex-weekly-windows");
const eventsEl = document.getElementById("events");
const timelineEl = document.getElementById("timeline");
const bubblesEl = document.getElementById("bubbles");

// Dashboard refs
const dashboard = document.getElementById("dashboard");
const dashState = document.getElementById("dash-state");
const dashCount = document.getElementById("dash-count");
const dashClose = document.getElementById("dash-close");
const dashSettings = document.getElementById("dash-settings");
const evSource = document.getElementById("ev-source");
const evTime = document.getElementById("ev-time");
const evMessage = document.getElementById("ev-message");
const observersEl = document.getElementById("observers");
const statMemory = document.getElementById("stat-memory");
const statCpu = document.getElementById("stat-cpu");
const statObservers = document.getElementById("stat-observers");
const statActiveTasks = document.getElementById("stat-active-tasks");
const statBubbles = document.getElementById("stat-bubbles");
const statTimeline = document.getElementById("stat-timeline");
const statEventCache = document.getElementById("stat-event-cache");
const statThreshold = document.getElementById("stat-threshold");
const statMemorySource = document.getElementById("stat-memory-source");
const qaNote = document.getElementById("qa-note");
let qaNoteTimer = null;
const hookRequiredEl = document.getElementById("hook-required");
const hookInstalledEl = document.getElementById("hook-installed");
const hookActiveEl = document.getElementById("hook-active");
const hookLastEl = document.getElementById("hook-last");
const hookInstallBtn = document.getElementById("hook-install");
const hookUninstallBtn = document.getElementById("hook-uninstall");
const attentionCard = document.getElementById("attention-card");
const attentionPriority = document.getElementById("attention-priority");
const attentionTitle = document.getElementById("attention-title");
const attentionDesc = document.getElementById("attention-desc");
const metricInbox = document.getElementById("metric-inbox");
const metricQueue = document.getElementById("metric-queue");
const metricInboxCount = document.getElementById("metric-inbox-count");
const metricQueueCount = document.getElementById("metric-queue-count");
const usageClaudeState = document.getElementById("usage-claude-state");
const usageClaudeUsed = document.getElementById("usage-claude-used");
const usageClaudeRemaining = document.getElementById("usage-claude-remaining");
const usageClaudeReset = document.getElementById("usage-claude-reset");
const usageClaudeWeeklyWindows = document.getElementById("usage-claude-weekly-windows");
const usageClaudeSessions = document.getElementById("usage-claude-sessions");
const usageCodexState = document.getElementById("usage-codex-state");
const usageCodexUsed = document.getElementById("usage-codex-used");
const usageCodexRemaining = document.getElementById("usage-codex-remaining");
const usageCodexReset = document.getElementById("usage-codex-reset");
const usageCodexWeeklyWindows = document.getElementById("usage-codex-weekly-windows");
const usageCodexSessions = document.getElementById("usage-codex-sessions");
const actionGoThere = document.getElementById("action-go-there");
const actionCapture = document.getElementById("action-capture");
const ideaText = document.getElementById("idea-text");
const ideaClipboard = document.getElementById("idea-clipboard");
const ideaList = document.getElementById("idea-list");
const inboxList = document.getElementById("inbox-list");
const queueList = document.getElementById("queue-list");
const settingInactiveBehavior = document.getElementById("setting-inactive-behavior");
const settingActiveOpacity      = document.getElementById("setting-active-opacity");
const settingActiveOpacityValue = document.getElementById("setting-active-opacity-value");
const settingInactiveOpacity = document.getElementById("setting-inactive-opacity");
const settingInactiveOpacityValue = document.getElementById("setting-inactive-opacity-value");
const settingCompactScale = document.getElementById("setting-compact-scale");
const settingCompactScaleValue = document.getElementById("setting-compact-scale-value");
const settingDashboardMode = document.getElementById("setting-dashboard-mode");
const settingCollapseTimeout = document.getElementById("setting-collapse-timeout");
const settingEventThreshold = document.getElementById("setting-event-threshold");
const settingClaudeRemaining = document.getElementById("setting-claude-remaining");
const settingClaudeResetHours = document.getElementById("setting-claude-reset-hours");
const settingCodexRemaining = document.getElementById("setting-codex-remaining");
const settingCodexResetHours = document.getElementById("setting-codex-reset-hours");
const settingClassificationEnabled = document.getElementById("setting-classification-enabled");
const settingAutoClassification = document.getElementById("setting-auto-classification");
const settingLearningMode = document.getElementById("setting-learning-mode");
const settingIdeaProvider = document.getElementById("setting-idea-provider");
const settingIdeaModel = document.getElementById("setting-idea-model");
const settingIdeaEndpoint = document.getElementById("setting-idea-endpoint");
const modelProvider = document.getElementById("model-provider");
const modelCurrent = document.getElementById("model-current");
const modelCount = document.getElementById("model-count");
const modelStatus = document.getElementById("model-status");
const modelsRefresh = document.getElementById("models-refresh");
const ideasReprocess = document.getElementById("ideas-reprocess");
const settingAvatarTheme = document.getElementById("setting-avatar-theme");
const settingAvatarPreset = document.getElementById("setting-avatar-preset");
const settingAvatarSpeed = document.getElementById("setting-avatar-speed");
const settingAvatarScale = document.getElementById("setting-avatar-scale");
const settingDustV3Renderer = document.getElementById("setting-dust-v3-renderer");
const avatarResetBtn = document.getElementById("avatar-reset");
const dustMenuOpenBtn = document.getElementById("dust-menu-open");
// Dust v3 cognition controls
const settingV3Particles = document.getElementById("setting-v3-particles");
const settingV3Wave      = document.getElementById("setting-v3-wave");
const settingV3Haze      = document.getElementById("setting-v3-haze");
const v3ParticleVal      = document.getElementById("v3-particle-val");
const v3WaveVal          = document.getElementById("v3-wave-val");
const v3HazeVal          = document.getElementById("v3-haze-val");
const v3ModeButtons      = document.querySelectorAll(".v3-mode-btn");

const ACTIVE_STATES = new Set(["Listening", "Planning", "Executing", "Restoring", "Monitoring", "Warning", "Error"]);
const DEFAULT_UX_SETTINGS = {
  inactiveWindowBehavior: "compact-translucent",
  activeOpacity: 1,
  inactiveOpacity: 0.62,
  compactScale: 0.78,
  dashboardMode: "manual",
  autoCollapseTimeoutMs: 6000,
  eventThreshold: "warning",
  ideaClassificationEnabled: true,
  ideaAutoClassification: true,
  ideaLearningMode: true,
  ideaProvider: "auto",
  ideaModel: "",
  ideaCustomEndpoint: "",
  avatarTheme: "dust-v3",
  avatarAnimationPreset: "default",
  avatarAnimationSpeed: "normal",
  avatarScale: "medium",
  dustV3Enabled: true,
  dustV3Renderer: "canvas",
  dustV3Mode: "idle",
  dustV3ParticleScale: 100,
  dustV3WaveScale: 50,
  dustV3HazeScale: 50,
  aiUsageManual: {
    claude: { remainingPercent: null, resetAt: null },
    codex: { remainingPercent: null, resetAt: null },
  },
  developerMode: false,
};

applyLayout({ panelSide: "left", expanded: false });

function applyLayout(layout) {
  const popupX = layout && (layout.popupX === "right" || layout.panelSide === "right") ? "right" : "left";
  const popupY = layout && layout.popupY === "bottom" ? "bottom" : "top";
  stage.dataset.panelSide = popupX;
  stage.dataset.dashboardSide = popupX;
  stage.dataset.popupX = popupX;
  stage.dataset.popupY = popupY;
  stage.dataset.windowExpanded = layout && layout.expanded === true ? "true" : "false";
}

// [source, 표시명, Signal Source 라벨]
const OBSERVERS = [
  ["claude", "Claude Code (Terminal)", "Hook Events"],
  ["codex", "Codex (Terminal)", "Session Logs"],
  ["workspace", "Workspace Restore", "Notch Events"],
  ["display", "Display Preparation", "Notch Events"],
];

function isProbeEvent(ev) {
  return !!ev && typeof ev.taskId === "string" && ev.taskId.endsWith(":probe");
}

// 소스별 운영 상태 계산. Claude는 hook install/stream/parse diagnostics를 우선한다.
function observerStatus(snapshot, src) {
  const events = (Array.isArray(snapshot.events) ? snapshot.events : []).filter((e) => e.source === src);
  const tasks = (Array.isArray(snapshot.tasks) ? snapshot.tasks : []).filter((t) => t.source === src);
  const diagnostics = (snapshot.observerDiagnostics && snapshot.observerDiagnostics[src]) || null;
  if (src === "claude") return claudeObserverStatus(events, tasks, diagnostics);
  if (src === "codex") return codexObserverStatus(events, tasks, diagnostics);

  const latest = events.reduce((a, b) => (!a || (b.timestamp || 0) > (a.timestamp || 0) ? b : a), null);
  const probeOnly = !!latest && isProbeEvent(latest);
  const hasReal = !!latest && !probeOnly;
  const activeTasks = tasks.filter((t) => !t.completed && !isProbeEvent(t)).length;

  let level; // connected | limited | waiting
  if (hasReal) level = "connected";
  else if (probeOnly) level = "limited";
  else level = "waiting";

  let levelLabel;
  if (level === "connected") levelLabel = "Connected";
  else if (level === "limited") levelLabel = "Limited Visibility";
  else levelLabel = "Waiting for Event";

  // Status: 연결 시 실제 동작 상태, 아니면 가시성 레이블
  const status = hasReal ? latest.state : levelLabel;

  let tasksText;
  if (level === "limited") tasksText = "running";
  else if (!latest) tasksText = "—";
  else tasksText = `${activeTasks} active`;

  const active = hasReal || level === "limited" || activeTasks > 0;
  return {
    level,
    levelLabel,
    status,
    tasksText,
    active,
    source: sourceLabelFor(src),
    visibilityReason: level === "limited" ? "process probe only; waiting for source event" : levelLabel,
    message: latest ? (latest.message || "") : "",
    time: latest && latest.timestamp ? formatTime(latest.timestamp) : "—",
    latestEvent: latest ? latest.state : "—",
  };
}

function codexObserverStatus(events, tasks, diagnostics) {
  const latestReal = events
    .filter((event) => !isProbeEvent(event))
    .reduce((a, b) => (!a || (b.timestamp || 0) > (a.timestamp || 0) ? b : a), null);
  const latestAny = events.reduce((a, b) => (!a || (b.timestamp || 0) > (a.timestamp || 0) ? b : a), null);
  const parsedCount = Number(diagnostics && diagnostics.parsedEventCount) || 0;
  const sessionCount = Number(diagnostics && diagnostics.sessionCount) || 0;
  const activeTasks = tasks.filter((t) => !t.completed && !isProbeEvent(t)).length;
  let level = "waiting";
  let status = "Waiting for Event";
  let reason = (diagnostics && diagnostics.visibilityReason) || "Waiting for Codex session event";

  if (parsedCount > 0) {
    level = "connected";
    status = (diagnostics && diagnostics.lastState) || (latestReal && latestReal.state) || "Connected";
  } else if (diagnostics && diagnostics.eventStreamActive) {
    level = "active";
    status = "Active";
  } else if (sessionCount > 0) {
    level = "installed";
    status = "Session Logs Found";
  } else if (latestAny && isProbeEvent(latestAny)) {
    level = "limited";
    status = "Process Only";
    reason = "Codex process detected, but no session event has been parsed";
  }

  const lastTime = diagnostics && diagnostics.lastParsedAt
    ? diagnostics.lastParsedAt
    : (latestReal && latestReal.timestamp);
  const lastEvent = diagnostics && diagnostics.lastEventName
    ? `${diagnostics.lastEventName}${diagnostics.lastState ? ` → ${diagnostics.lastState}` : ""}`
    : (latestReal ? latestReal.state : "—");

  return {
    level,
    levelLabel: visibilityLabel(level),
    status,
    tasksText: parsedCount > 0 ? `${activeTasks} active` : "—",
    active: ["connected", "active", "installed", "limited"].includes(level),
    source: "Session Logs",
    visibilityReason: reason,
    message: (diagnostics && diagnostics.lastMessage) || (latestReal && latestReal.message) || "",
    time: lastTime ? formatTime(lastTime) : "—",
    latestEvent: lastEvent,
    diagnostics,
  };
}

function claudeObserverStatus(events, tasks, diagnostics) {
  const hook = diagnostics && diagnostics.hookStatus ? diagnostics.hookStatus : {};
  const latestReal = events
    .filter((event) => !isProbeEvent(event))
    .reduce((a, b) => (!a || (b.timestamp || 0) > (a.timestamp || 0) ? b : a), null);
  const latestAny = events.reduce((a, b) => (!a || (b.timestamp || 0) > (a.timestamp || 0) ? b : a), null);
  const parsedCount = Number(diagnostics && diagnostics.parsedEventCount) || 0;
  const activeTasks = tasks.filter((t) => !t.completed && !isProbeEvent(t)).length;
  let level = "waiting";
  let status = "Waiting for Event";
  let reason = "Waiting for Claude hook event";

  if (parsedCount > 0) {
    level = "connected";
    status = diagnostics.lastState || (latestReal && latestReal.state) || "Connected";
    reason = diagnostics.visibilityReason || "parsed hook events are available";
  } else if (!hook.installed) {
    level = "not-installed";
    status = "Not Installed";
    reason = "Claude hook is not installed";
  } else if (hook.active || diagnostics.eventStreamActive) {
    level = "active";
    status = "Active";
    reason = "Hook file exists; waiting for a new parseable Claude hook event";
  } else if (hook.installed) {
    level = "installed";
    status = "Installed";
    reason = "Restart Claude Code or submit a prompt so the installed hook can emit";
  } else if (latestAny && isProbeEvent(latestAny)) {
    level = "limited";
    status = "Limited Visibility";
    reason = "Claude process detected, but no hook event has been parsed";
  }

  const lastTime = diagnostics && diagnostics.lastParsedAt
    ? diagnostics.lastParsedAt
    : (hook.lastActivityMs || (latestReal && latestReal.timestamp));
  const lastEvent = diagnostics && diagnostics.lastEventName
    ? `${diagnostics.lastEventName}${diagnostics.lastState ? ` → ${diagnostics.lastState}` : ""}`
    : (latestReal ? latestReal.state : "—");

  return {
    level,
    levelLabel: visibilityLabel(level),
    status,
    tasksText: parsedCount > 0 ? `${activeTasks} active` : "—",
    active: ["connected", "active", "installed", "limited"].includes(level),
    source: "Hook Events",
    visibilityReason: reason,
    message: (diagnostics && diagnostics.lastMessage) || (latestReal && latestReal.message) || "",
    time: lastTime ? formatTime(lastTime) : "—",
    latestEvent: lastEvent,
    diagnostics,
  };
}

function visibilityLabel(level) {
  return {
    "not-installed": "Not Installed",
    installed: "Installed",
    active: "Active",
    connected: "Connected",
    limited: "Limited Visibility",
    waiting: "Waiting for Event",
  }[level] || "Waiting for Event";
}

function sourceLabelFor(src) {
  return {
    claude: "Hook Events",
    codex: "Session Logs",
    workspace: "Notch Events",
    display: "Notch Events",
  }[src] || "Events";
}

let latestSnapshot = { state: "Idle", source: "system", message: "Dust is ready" };
let uxSettings = { ...DEFAULT_UX_SETTINGS };
let dustFocused = true;
let autoCollapseTimer = null;
let autoOpenedDashboard = false;
let lastAutoEventId = "";
let avatarDrag = null;
let suppressAvatarClick = false;
let activeDustView = "home";
let editingQueueId = null;
let screenshotCaptureActive = false;
let summaryResizeFrame = null;
let lastSummaryHeight = 0;
const AVATAR_DRAG_THRESHOLD_PX = 5;

function render(snapshot) {
  latestSnapshot = snapshot || latestSnapshot;
  const state = snapshot && snapshot.state ? snapshot.state : "Idle";
  stage.className = `state-${state}`;
  avatar.setAttribute("aria-label", `Dust ${state} — 클릭하면 대시보드`);
  applyAvatarVisual(snapshot);
  sourceEl.textContent = snapshot.source || "system";
  stateEl.textContent = state;
  countEl.textContent = `${snapshot.activeTaskCount || 0} active tasks`;
  messageEl.textContent = snapshot.message || labelForState(state);
  renderHoverQuotaSummary(snapshot.aiUsage || {});
  renderEvents(snapshot.hud && snapshot.hud.visible ? snapshot.hud.visible : []);
  renderTimeline(snapshot.hud && snapshot.hud.taskTimeline ? snapshot.hud.taskTimeline : []);
  renderBubbles(snapshot.bubbles || []);
  if (!dashboard.hidden) renderDashboard(snapshot);
  collapseBubblesForDashboard();
  applyDashboardPolicy(snapshot);
  scheduleSummaryResize();
}

function scheduleSummaryResize() {
  if (!dashboard.hidden || !hud || !window.dustAPI.setSummaryHeight) return;
  if (summaryResizeFrame) cancelAnimationFrame(summaryResizeFrame);
  summaryResizeFrame = requestAnimationFrame(() => {
    summaryResizeFrame = null;
    const desired = Math.ceil(hud.scrollHeight + 24);
    if (Math.abs(desired - lastSummaryHeight) < 2) return;
    lastSummaryHeight = desired;
    window.dustAPI.setSummaryHeight(desired).catch(() => {});
  });
}

function renderHoverQuotaSummary(aiUsage) {
  renderHoverQuotaTool("claude", aiUsage.claude, summaryClaudeQuota, summaryClaudeWeeklyWindows);
  renderHoverQuotaTool("codex", aiUsage.codex, summaryCodexQuota, summaryCodexWeeklyWindows);
}

function renderHoverQuotaTool(tool, usage = {}, element, weeklyContainer) {
  if (!element) return;
  const quota = usage.quota?.fiveHour;
  const remaining = Number.isFinite(quota?.remainingPercent)
    ? quota.remainingPercent
    : usage.remainingPercent;
  element.textContent = quotaPercent(remaining, quota?.stale);
  element.title = quotaTitle(quota);
  setQuotaTone([element], remaining);
  setQuotaStale([element], quota?.stale === true);
  renderHoverWeeklyWindows(tool, usage.quota, weeklyContainer);
}

function renderHoverWeeklyWindows(tool, quota, container) {
  if (!container) return;
  const windows = quotaWeeklyWindows(quota);
  const visible = windows.length > 0 ? windows : [{ id: "all-models", label: "All models", window: null }];
  const representative = window.DustQuotaViewModel.representativeWeeklyQuota(windows);
  container.replaceChildren(...visible.map((item) => hoverQuotaChip(tool, item, representative)));
  container.setAttribute("aria-label", weeklyQuotaAriaLabel(representative));
}

function hoverQuotaChip(tool, item, representative) {
  const chip = textElement("span", "", "hud-quota-chip");
  chip.dataset.quotaId = item.id;
  const value = textElement("b", quotaPercent(item.window?.remainingPercent, item.window?.stale));
  const shortLabel = item.id === "all-models" ? "All" : item.label;
  value.id = item.id === "all-models" ? `summary-${tool}-quota-weekly` : "";
  value.title = quotaTitle(item.window);
  setQuotaTone([value], item.window?.remainingPercent);
  setQuotaStale([value], item.window?.stale === true);
  chip.classList.toggle("quota-representative", representative?.id === item.id);
  chip.append(value, textElement("i", shortLabel));
  return chip;
}

function weeklyQuotaAriaLabel(representative) {
  if (!representative) return "Weekly quota unavailable";
  return `Lowest weekly quota: ${representative.label} ${Math.round(representative.window.remainingPercent)}% remaining`;
}

function renderEvents(events) {
  eventsEl.replaceChildren();
  for (const event of events) {
    const row = document.createElement("div");
    row.className = `event event-${event.severity || "info"}`;
    const left = document.createElement("span");
    left.textContent = event.source;
    const right = document.createElement("span");
    right.textContent = event.state;
    row.append(left, right);
    const eventActions = actionableAvatarActions(event.actions);
    if (eventActions.length > 0) {
      row.classList.add("event-actionable");
      row.addEventListener("click", () => dispatchAction(eventActions[0], event));
    }
    eventsEl.appendChild(row);
  }
}

function renderTimeline(tasks) {
  timelineEl.replaceChildren();
  for (const task of tasks.slice(0, 3)) {
    const row = document.createElement("div");
    row.className = "timeline-row";
    const source = document.createElement("span");
    source.className = "timeline-source";
    source.textContent = task.source;
    const phases = document.createElement("span");
    phases.className = "timeline-phases";
    phases.textContent = task.transitions
      .map((transition) => transition.phase || transition.state)
      .filter(Boolean)
      .slice(-4)
      .join(" · ");
    row.append(source, phases);
    timelineEl.appendChild(row);
  }
}

function renderBubbles(items) {
  bubblesEl.replaceChildren();
  bubblesEl.hidden = !dashboard.hidden;
  for (const item of items) {
    const bubble = document.createElement("div");
    const quotaClass = item.quotaLevel ? ` quota-${item.quotaLevel}` : "";
    bubble.className = `bubble bubble-${item.severity || "info"}${quotaClass}`;
    bubble.title = "Click to dismiss";
    const text = document.createElement("div");
    text.textContent = item.message;
    bubble.appendChild(text);
    bubble.addEventListener("click", () => dismissBubble(item.id));
    const itemActions = actionableAvatarActions(item.actions);
    if (itemActions.length > 0) {
      const actions = document.createElement("div");
      actions.className = "bubble-actions";
      for (const action of itemActions) {
        const button = document.createElement("button");
        button.type = "button";
        button.textContent = action.label;
        button.addEventListener("click", (event) => {
          event.stopPropagation();
          dispatchAction(action, item);
        });
        actions.appendChild(button);
      }
      bubble.appendChild(actions);
    }
    bubblesEl.appendChild(bubble);
  }
}

// ---- Dashboard ----

function renderDashboard(snapshot) {
  const state = snapshot.state || "Idle";
  dashState.textContent = state;
  dashboard.dataset.state = state;
  dashCount.textContent = `${snapshot.activeTaskCount || 0} active tasks`;
  renderDustHome(snapshot);
  renderAIUsage(snapshot.aiUsage || {});
  renderIdeas(snapshot.ideaCapture || {}, snapshot.ideaDistillation || {});
  renderInbox(snapshot.actionInbox || {});
  renderQueue(snapshot.handoffQueue || {});
  renderDistillationStatus(snapshot.ideaDistillation || {});
  showDustView(activeDustView);

  const last = snapshot.lastEvent || null;
  evSource.textContent = last ? (last.source || "—") : "—";
  evTime.textContent = last && last.timestamp ? formatTime(last.timestamp) : "—";
  evMessage.textContent = last ? (last.message || "—") : (snapshot.message || "—");

  renderObservers(snapshot);
  renderRuntimeStats(snapshot.runtimeStats || {});
}

function renderIdeas(ideaCapture = {}, distillation = {}) {
  if (!ideaList) return;
  ideaList.replaceChildren();
  const ideas = Array.isArray(ideaCapture.ideas) ? ideaCapture.ideas.filter((idea) => idea.state !== "archived") : [];
  if (ideas.length === 0) {
    ideaList.append(emptyWorkflowRow("No captured ideas yet."));
    return;
  }
  const projects = Array.isArray(distillation.projects) ? distillation.projects : [];
  for (const idea of ideas.slice(0, 20)) {
    ideaList.append(ideaCard(idea, projects));
  }
}

function ideaCard(idea, projects) {
  const structured = idea.structured || {};
  const card = document.createElement("article");
  card.className = `idea-card state-${cssToken(idea.state || "pending")}`;
  const head = document.createElement("div");
  head.className = "idea-card-head";
  const project = document.createElement("select");
  project.className = "idea-project-select";
  project.append(optionEl(structured.project || "Unsorted", structured.project || "Unsorted"));
  for (const item of projects) project.append(optionEl(item, item));
  project.value = structured.project || "Unsorted";
  project.addEventListener("change", () => updateIdeaProject(idea.id, project.value));
  const state = document.createElement("span");
  state.className = "idea-state";
  state.textContent = labelForIdeaState(idea.state);
  head.append(project, state);

  const summary = document.createElement("div");
  summary.className = "idea-summary";
  summary.textContent = ideaDisplaySummary(idea);
  const detail = document.createElement("div");
  detail.className = "idea-detail";
  detail.textContent = ideaDisplayDetail(idea);
  detail.hidden = !detail.textContent;
  const meta = document.createElement("div");
  meta.className = "idea-meta";
  meta.textContent = [
    structured.category || "Idea",
    structured.priority || "Informational",
    `Confidence ${Math.round((structured.confidence || 0) * 100)}%`,
  ].join(" · ");
  const raw = document.createElement("details");
  raw.className = "idea-raw";
  const rawSummary = document.createElement("summary");
  rawSummary.textContent = "Raw Note";
  const rawText = document.createElement("div");
  rawText.textContent = idea.rawText || idea.text;
  raw.append(rawSummary, rawText);
  const actions = document.createElement("div");
  actions.className = "workflow-actions";
  actions.append(
    buttonEl("Classify", () => runIdeaItemAction("manual_classify", idea.id)),
    buttonEl("Add To Queue", () => queueExistingIdea(idea)),
    buttonEl("Copy", () => runIdeaItemAction("copy_raw", idea.id), "idea-copy-raw"),
    buttonEl("Archive", () => runIdeaItemAction("archive", idea.id)),
    buttonEl("Delete", () => deleteIdea(idea.id)),
  );
  card.append(head, summary, detail, meta, raw, actions);
  return card;
}

function ideaDisplaySummary(idea) {
  const structured = idea && idea.structured ? idea.structured : {};
  return structured.summary || compactIdeaSummary(idea.rawText || idea.text) || idea.title || "Untitled idea";
}

function ideaDisplayDetail(idea) {
  return "";
}

function compactIdeaSummary(text) {
  const lines = String(text || "")
    .replace(/\r\n/g, "\n")
    .replace(/\r/g, "\n")
    .split("\n")
    .map((line) => line.replace(/^\s*[-*•]\s*/g, "").trim())
    .filter(Boolean);
  const summary = lines.join(" · ").replace(/\s+/g, " ").trim();
  return summary.length <= 86 ? summary : `${summary.slice(0, 85).trim()}…`;
}

function renderDistillationStatus(distillation = {}) {
  const settings = distillation.settings || uxSettings;
  const models = distillation.models || {};
  if (modelProvider) modelProvider.textContent = settings.ideaProvider || "auto";
  if (modelCurrent) modelCurrent.textContent = settings.ideaModel || "Rules fallback";
  if (modelCount) modelCount.textContent = String((models.models || []).length);
  if (modelStatus) modelStatus.textContent = `${models.status || "unknown"} · ${(distillation.worker && distillation.worker.status) || "idle"}`;
  if (settingIdeaModel && Array.isArray(models.models)) {
    const current = settingIdeaModel.value || settings.ideaModel || "";
    settingIdeaModel.replaceChildren(optionEl("", "Rules fallback"));
    for (const model of models.models) {
      settingIdeaModel.append(optionEl(model.id, `${model.provider}: ${model.name}`));
    }
    settingIdeaModel.value = current;
  }
}

function renderDustHome(snapshot) {
  const attention = snapshot.attention || {};
  const recommendation = attention.recommendation || {
    priority: "Informational",
    title: "Nothing urgent.",
    description: "No approvals, failures, or queued work need attention right now.",
  };
  const compact = compactRecommendation(recommendation);
  attentionPriority.textContent = compact.priority;
  attentionTitle.textContent = compact.title;
  attentionDesc.textContent = compact.hint;
  attentionCard.className = `attention-card priority-${cssToken(recommendation.priority || "Informational")}`;
  metricInboxCount.textContent = String(snapshot.actionInbox?.activeCount ?? 0);
  metricQueueCount.textContent = String(snapshot.handoffQueue?.activeCount ?? 0);
}

function renderAIUsage(aiUsage = {}) {
  renderUsageTool("claude", aiUsage.claude || {}, {
    state: usageClaudeState,
    used: usageClaudeUsed,
    remaining: usageClaudeRemaining,
    reset: usageClaudeReset,
    weekly: usageClaudeWeeklyWindows,
    sessions: usageClaudeSessions,
  });
  renderUsageTool("codex", aiUsage.codex || {}, {
    state: usageCodexState,
    used: usageCodexUsed,
    remaining: usageCodexRemaining,
    reset: usageCodexReset,
    weekly: usageCodexWeeklyWindows,
    sessions: usageCodexSessions,
  });
}

function renderUsageTool(_tool, usage, els) {
  if (!els.state) return;
  els.state.textContent = usage.activityState || "Waiting";
  const primary = usage.quota?.fiveHour || legacyQuota(usage);
  renderQuotaWindow(primary, els.used, els.remaining, els.reset);
  renderWeeklyQuotas(_tool, usage.quota, els.weekly);
  renderUsageSessions(usage.sessions, els.sessions);
}

function legacyQuota(usage) {
  if (!Number.isFinite(usage.usagePercent) && !Number.isFinite(usage.remainingPercent)) return null;
  return {
    usedPercent: usage.usagePercent,
    remainingPercent: usage.remainingPercent,
    countdown: usage.resetCountdown,
  };
}

function renderQuotaWindow(quota, usedEl, remainingEl, resetEl) {
  usedEl.textContent = quotaPercent(quota?.usedPercent, quota?.stale);
  remainingEl.textContent = Number.isFinite(quota?.remainingPercent)
    ? quotaPercent(quota.remainingPercent, quota.stale)
    : "Unavailable";
  resetEl.textContent = quota?.countdown || countdownUntil(quota?.resetsAt) || "Unavailable";
  setQuotaTone([usedEl, remainingEl, resetEl], quota?.remainingPercent);
  setQuotaStale([usedEl, remainingEl, resetEl], quota?.stale === true);
}

function renderWeeklyQuotas(tool, quota, container) {
  if (!container) return;
  const windows = quotaWeeklyWindows(quota);
  const visible = windows.length > 0 ? windows : [{ id: "all-models", label: "All models", window: null }];
  container.replaceChildren(...visible.map((item) => usageWeeklyWindow(tool, item)));
}

function usageWeeklyWindow(tool, item) {
  const row = textElement("div", "", "usage-weekly-window");
  row.dataset.quotaId = item.id;
  const head = textElement("div", "", "usage-row usage-weekly-head");
  const value = textElement("b", quotaPercent(item.window?.remainingPercent, item.window?.stale));
  if (item.id === "all-models") value.id = `usage-${tool}-weekly`;
  value.title = quotaTitle(item.window);
  setQuotaTone([value], item.window?.remainingPercent);
  setQuotaStale([value], item.window?.stale === true);
  head.append(textElement("span", item.label), value);
  row.append(head, usageWeeklyMeta(item.window));
  return row;
}

function usageWeeklyMeta(quota) {
  const meta = textElement("div", "", "usage-weekly-meta");
  const used = quotaPercent(quota?.usedPercent, quota?.stale);
  const reset = quota?.countdown || countdownUntil(quota?.resetsAt) || "Unavailable";
  meta.append(textElement("span", `Used ${used}`), textElement("span", `Reset ${reset}`));
  setQuotaStale([meta], quota?.stale === true);
  return meta;
}

function quotaWeeklyWindows(quota) {
  return window.DustQuotaViewModel?.weeklyQuotaWindows(quota) || [];
}

function quotaPercent(value, stale = false) {
  if (!Number.isFinite(value)) return "—";
  return `${stale ? "~" : ""}${Math.round(value)}%`;
}

function quotaTitle(quota) {
  if (!quota) return "";
  const reset = Number.isFinite(quota.resetsAt) ? `Reset in ${countdownUntil(quota.resetsAt)}` : "";
  const updated = Number.isFinite(quota.observedAt) ? `last updated ${formatTime(quota.observedAt)}` : "";
  return [quota.stale ? "Stale" : "", updated, reset].filter(Boolean).join(" · ");
}

function setQuotaStale(elements, stale) {
  for (const element of elements) element.classList.toggle("quota-stale", stale);
}

function setQuotaTone(elements, remainingPercent) {
  const tones = ["caution", "warning", "critical", "exhausting"];
  const tone = quotaTone(remainingPercent);
  for (const element of elements) {
    element.classList.remove(...tones.map((value) => `quota-tone-${value}`));
    if (tone) element.classList.add(`quota-tone-${tone}`);
  }
}

function quotaTone(remainingPercent) {
  if (!Number.isFinite(remainingPercent) || remainingPercent > 50) return null;
  if (remainingPercent <= 5) return "exhausting";
  if (remainingPercent <= 15) return "critical";
  if (remainingPercent <= 30) return "warning";
  return "caution";
}

function renderUsageSessions(sessions, container) {
  if (!container) return;
  container.replaceChildren();
  const items = Array.isArray(sessions) ? sessions : [];
  if (items.length === 0) {
    container.append(textElement("div", "No recent sessions", "usage-empty"));
    return;
  }
  for (const session of items) container.append(usageSessionElement(session));
}

function usageSessionElement(session) {
  const item = document.createElement("div");
  item.className = `usage-session${session.stale ? " stale" : ""}`;
  const workspace = session.workspace ? session.workspace.split("/").filter(Boolean).pop() : "Unknown workspace";
  const context = session.context || {};
  item.append(usageSessionRow(workspace, session.model || "", "usage-session-head"));
  const marker = context.approximate ? "≈" : "";
  const remaining = Number.isFinite(context.remainingTokens) ? `${marker}${formatTokens(context.remainingTokens)}` : "—";
  const percent = Number.isFinite(context.remainingPercent) ? `${Math.round(context.remainingPercent)}% left` : formatAge(session.ageMs);
  item.append(usageSessionRow(remaining, percent, "usage-session-context"));
  return item;
}

function usageSessionRow(left, right, className) {
  const row = document.createElement("div");
  row.className = className;
  row.append(textElement("b", left), textElement("span", right));
  return row;
}

function textElement(tag, text, className = "") {
  const element = document.createElement(tag);
  element.className = className;
  element.textContent = text;
  return element;
}

function formatTokens(value) {
  if (value >= 1000000) return `${(value / 1000000).toFixed(1)}M tokens`;
  if (value >= 1000) return `${Math.round(value / 1000)}K tokens`;
  return `${Math.round(value)} tokens`;
}

function formatAge(ms) {
  if (!Number.isFinite(ms)) return "recent";
  if (ms < 60000) return "now";
  if (ms < 3600000) return `${Math.floor(ms / 60000)}m ago`;
  return `${Math.floor(ms / 3600000)}h ago`;
}

function countdownUntil(timestamp) {
  if (!Number.isFinite(timestamp)) return "";
  const minutes = Math.max(0, Math.ceil((timestamp - Date.now()) / 60000));
  if (minutes === 0) return "Reset due";
  if (minutes < 60) return `${minutes}m`;
  const hours = Math.floor(minutes / 60);
  return hours < 24 ? `${hours}h ${minutes % 60}m` : `${Math.floor(hours / 24)}d ${hours % 24}h`;
}

function renderInbox(inbox = {}) {
  inboxList.replaceChildren();
  const items = Array.isArray(inbox.activeItems) ? inbox.activeItems : [];
  if (items.length === 0) {
    inboxList.append(emptyWorkflowRow("No actionable inbox items."));
    return;
  }
  for (const item of items) {
    inboxList.append(workflowItem(item, [
      ["Open", () => runInboxAction("open", item.id)],
      ["Dismiss", () => runInboxAction("dismiss", item.id)],
      ["Snooze", () => runInboxAction("snooze", item.id)],
      ["Archive", () => runInboxAction("archive", item.id)],
    ]));
  }
}

function renderQueue(queue = {}) {
  queueList.replaceChildren();
  const items = Array.isArray(queue.activeItems) ? queue.activeItems : [];
  if (items.length === 0) {
    queueList.append(emptyWorkflowRow("No queued handoffs."));
    return;
  }
  for (const item of items) {
    queueList.append(queueItemCard(item));
  }
}

function queueItemCard(item) {
  if (editingQueueId === item.id) return queueEditCard(item);
  return workflowItem(item, [
    ["Back", () => runQueueAction("move_to_inbox", item.id)],
    ["Edit", () => { editingQueueId = item.id; renderQueue(latestSnapshot.handoffQueue || {}); }],
    ["Claude", () => runQueueAction("send_to_claude", item.id)],
    ["Codex", () => runQueueAction("send_to_codex", item.id)],
    ["Copy", () => runQueueAction("copy_prompt", item.id)],
    ["Archive", () => runQueueAction("archive", item.id)],
    ["Delete", () => deleteQueueItem(item.id)],
  ]);
}

function queueEditCard(item) {
  const row = document.createElement("article");
  row.className = "workflow-item workflow-edit";
  const title = document.createElement("input");
  title.className = "workflow-input";
  title.value = item.title || "";
  title.placeholder = "Title";
  const project = document.createElement("input");
  project.className = "workflow-input";
  project.value = item.project || "";
  project.placeholder = "Project";
  const description = document.createElement("textarea");
  description.className = "workflow-textarea";
  description.value = item.description || "";
  description.placeholder = "Description";
  const buttons = document.createElement("div");
  buttons.className = "workflow-actions";
  buttons.append(
    buttonEl("Save", () => updateQueueItem(item.id, title.value, description.value, project.value)),
    buttonEl("Cancel", () => { editingQueueId = null; renderQueue(latestSnapshot.handoffQueue || {}); }),
    buttonEl("Delete", () => deleteQueueItem(item.id)),
  );
  row.append(title, project, description, buttons);
  return row;
}

function workflowItem(item, actions) {
  const row = document.createElement("article");
  row.className = `workflow-item priority-${cssToken(item.priority || item.status || "normal")}`;
  const title = document.createElement("div");
  title.className = "workflow-title";
  title.textContent = item.title || "Untitled";
  const desc = document.createElement("div");
  desc.className = "workflow-desc";
  desc.textContent = item.description || item.status || "";
  const meta = document.createElement("div");
  meta.className = "workflow-meta";
  meta.textContent = [item.source, item.priority || item.status, formatTime(item.updatedAt || item.createdAt || item.timestamp)].filter(Boolean).join(" · ");
  const buttons = document.createElement("div");
  buttons.className = "workflow-actions";
  for (const [label, handler] of actions) {
    const button = document.createElement("button");
    button.className = "qa";
    button.type = "button";
    button.textContent = label;
    button.addEventListener("click", handler);
    buttons.appendChild(button);
  }
  row.append(title, desc, meta, buttons);
  return row;
}

function emptyWorkflowRow(text) {
  const row = document.createElement("div");
  row.className = "workflow-empty";
  row.textContent = text;
  return row;
}

function compactRecommendation(recommendation = {}) {
  const rawTitle = String(recommendation.title || "Nothing urgent.");
  const rawDesc = String(recommendation.description || "");
  const text = `${rawTitle} ${rawDesc}`.toLowerCase();
  if (/nothing urgent|no approvals|no .* need attention/.test(text)) {
    return { priority: "Info", title: "Clear", hint: "지금 필요한 조치 없음" };
  }
  if (/approval|permission/.test(text)) {
    return { priority: compactPriority(recommendation.priority), title: "Approval", hint: sourceHint(recommendation.source, "확인 필요") };
  }
  if (/restore failed|workspace/.test(text) && /fail|error|failed/.test(text)) {
    return { priority: compactPriority(recommendation.priority), title: "Restore failed", hint: "워크스페이스 복원 확인" };
  }
  if (/display/.test(text) && /incomplete|fail|error|warning/.test(text)) {
    return { priority: compactPriority(recommendation.priority), title: "Display", hint: "설정 완료 필요" };
  }
  if (/claude/.test(text) && /input|requires|need/.test(text)) {
    return { priority: compactPriority(recommendation.priority), title: "Claude", hint: "입력 대기" };
  }
  if (/queued work|queue|handoff/.test(text)) {
    return { priority: compactPriority(recommendation.priority), title: "Queue", hint: clampText(rawDesc || "다음 작업 준비", 28) };
  }
  if (/memory/.test(text)) {
    return { priority: compactPriority(recommendation.priority), title: "Memory", hint: "Dust 사용량 확인" };
  }
  return {
    priority: compactPriority(recommendation.priority),
    title: clampText(rawTitle, 22),
    hint: clampText(rawDesc, 34),
  };
}

function compactPriority(priority) {
  return {
    Informational: "Info",
    "Action Recommended": "Next",
    "Attention Needed": "Attention",
    Critical: "Critical",
  }[priority] || "Info";
}

function sourceHint(source, fallback) {
  return {
    codex: "Codex 확인 필요",
    claude: "Claude 확인 필요",
    action_inbox: "Inbox 확인 필요",
  }[source] || fallback;
}

function clampText(text, maxLength) {
  const value = String(text || "").replace(/\s+/g, " ").trim();
  if (value.length <= maxLength) return value;
  return `${value.slice(0, Math.max(1, maxLength - 1))}…`;
}

function optionEl(value, label) {
  const option = document.createElement("option");
  option.value = value;
  option.textContent = label;
  return option;
}

function buttonEl(label, handler, extraClass = "") {
  const button = document.createElement("button");
  button.className = `qa ${extraClass}`.trim();
  button.type = "button";
  button.textContent = label;
  button.addEventListener("click", handler);
  return button;
}

function renderObservers(snapshot) {
  observersEl.replaceChildren();
  for (const [src, label, sourceLabel] of OBSERVERS) {
    const info = observerStatus(snapshot, src);
    const row = document.createElement("div");
    row.className = `observer-row level-${info.level}`;

    // Head: dot + 이름 + Status
    const head = document.createElement("div");
    head.className = "observer-head";
    const dot = document.createElement("span");
    dot.className = `observer-dot ${info.active ? "on" : "off"}`;
    const name = document.createElement("span");
    name.className = "observer-name";
    name.textContent = label;
    const st = document.createElement("span");
    st.className = "observer-state";
    st.textContent = info.status;
    head.append(dot, name, st);

    // Low-value diagnostics stay collapsed unless the user needs source details.
    const meta = document.createElement("div");
    meta.className = "observer-meta";
    meta.append(
      metaSpan(`Visibility: ${info.levelLabel}`),
      metaSpan(`Source: ${info.source || sourceLabel}`),
      metaSpan(`Tasks: ${info.tasksText}`),
    );
    const diagnostics = document.createElement("details");
    diagnostics.className = "observer-diagnostics";
    const summary = document.createElement("summary");
    summary.textContent = "Diagnostics";
    diagnostics.append(summary, meta, diagnosticsDetail(info));

    // Latest Event + timestamp
    const evLine = document.createElement("div");
    evLine.className = "observer-msg";
    evLine.textContent = `Latest: ${info.latestEvent || "—"} · ${info.time}`;

    row.append(head, evLine, diagnostics);
    observersEl.appendChild(row);
  }
}

function diagnosticsDetail(info) {
  const wrap = document.createElement("div");
  wrap.className = "observer-meta observer-detail-grid";
  const diag = info.diagnostics || {};
  const hook = diag.hookStatus || {};
  const values = [
    ["Status", info.status],
    ["Reason", info.visibilityReason],
    ["Source Mode", diag.sourceMode || info.source || "—"],
    ["Hook Installed", formatBool(hook.installed)],
    ["Hook Active", formatBool(hook.active)],
    ["Event Stream Active", formatBool(diag.eventStreamActive || hook.eventsExists)],
    ["Parsed Events", diag.parsedEventCount ?? "—"],
    ["Sessions", diag.sessionCount ?? "—"],
    ["Last Event", info.latestEvent || "—"],
    ["Timestamp", info.time],
  ];
  for (const [label, value] of values) wrap.append(metaSpan(`${label}: ${value}`));
  return wrap;
}

function formatBool(value) {
  if (value === true) return "Yes";
  if (value === false) return "No";
  return "—";
}

function metaSpan(text) {
  const s = document.createElement("span");
  s.textContent = text;
  return s;
}

function openDashboard(showSettings) {
  openDashboardWithOptions(showSettings, { auto: false });
}

function openDashboardWithOptions(showSettings, options = {}) {
  if (showSettings) activeDustView = "settings";
  else if (dashboard.hidden && activeDustView === "settings") activeDustView = "home";
  dashboard.hidden = false;
  collapseBubblesForDashboard();
  autoOpenedDashboard = options.auto === true;
  renderDashboard(latestSnapshot);
  window.dustAPI.setExpanded(true);
  setMouseIgnore(false); // dashboard open → whole panel interactive
  if (options.auto) scheduleAutoCollapse();
  else clearAutoCollapse();
}

function refreshHookStatus() {
  if (!window.dustAPI.hooks) return;
  window.dustAPI.hooks("status").then((s) => {
    if (!s) return;
    hookRequiredEl.textContent = s.required ? "Yes" : "No";
    hookInstalledEl.textContent = s.installed ? "Yes" : "No";
    hookActiveEl.textContent = s.active ? "Yes" : "No";
    hookActiveEl.className = `ev-val ${s.active ? "ok" : "off"}`;
    hookLastEl.textContent = s.lastEventTime ? formatTime(Date.parse(s.lastEventTime)) : "—";
  }).catch(() => { hookActiveEl.textContent = "확인 실패"; });
}

function closeDashboard(reason = "unknown") {
  if (screenshotCaptureActive) {
    console.log(`[DustCapture] dashboard close suppressed reason=${reason}`);
    return;
  }
  console.log(`[DustCapture] dashboard closed reason=${reason}`);
  dashboard.hidden = true;
  collapseBubblesForDashboard();
  dashSettings.hidden = true;
  autoOpenedDashboard = false;
  clearAutoCollapse();
  window.dustAPI.setExpanded(false);
  setMouseIgnore(true); // dashboard closed → avatar-only; mousemove re-enables over avatar
  scheduleSummaryResize();
}

function renderRuntimeStats(stats) {
  statMemory.textContent = Number.isFinite(stats.dustMemoryMB)
    ? `${stats.dustMemoryMB} MB RSS · ${stats.dustHeapUsedMB} MB heap`
    : "—";
  statMemory.className = `ev-val ${stats.memoryThresholdExceeded ? "warn" : "ok"}`;
  statCpu.textContent = Number.isFinite(stats.dustCpuPercent) ? `${stats.dustCpuPercent}%` : "—";
  statObservers.textContent = String(stats.observerCount ?? "—");
  statActiveTasks.textContent = String(stats.activeTaskCount ?? "—");
  statBubbles.textContent = `${stats.bubbleCount ?? 0} visible · ${stats.bubbleHistorySize ?? 0} history`;
  statTimeline.textContent = `${stats.timelineSize ?? 0} / 1000`;
  statEventCache.textContent = `${stats.eventCacheSize ?? 0} / 500`;
  statThreshold.textContent = `${stats.memoryWarningMB ?? "—"} MB`;
  statMemorySource.textContent = stats.suspectedMemoryComponent || "—";
}

function dismissBubble(id) {
  if (!id || !window.dustAPI.dismissBubble) return;
  window.dustAPI.dismissBubble(id).catch((error) => {
    console.warn("Dust bubble dismiss failed:", error && error.message ? error.message : String(error));
  });
}

function collapseBubblesForDashboard() {
  bubblesEl.hidden = !dashboard.hidden;
}

function toggleDashboard() {
  setPresenceFocused(true);
  if (dashboard.hidden) openDashboard(false);
  else closeDashboard("avatarToggle");
}

function screenPoint(event) {
  return {
    x: Math.round(event.screenX),
    y: Math.round(event.screenY),
  };
}

function dragDistance(event, start) {
  const dx = event.clientX - start.clientX;
  const dy = event.clientY - start.clientY;
  return Math.sqrt((dx * dx) + (dy * dy));
}

function endAvatarDrag(phase = "end") {
  if (!avatarDrag) return;
  window.dustAPI.dragAvatar?.(phase, screenPoint(avatarDrag.lastEvent || avatarDrag.startEvent));
  avatarDrag = null;
}

function isDashboardProtectedTarget(target) {
  if (!target) return false;
  return dashboard.contains(target)
    || avatar.contains(target)
    || !!target.closest(".avatar-wrap")
    || !!target.closest(".bubbles")
    || !!target.closest(".bubble");
}

function applyDashboardPolicy(snapshot) {
  if (!snapshot) return;
  if (uxSettings.dashboardMode === "always") {
    if (dashboard.hidden) openDashboardWithOptions(false, { auto: false });
    return;
  }
  if (shouldAutoOpenDashboard(snapshot)) {
    lastAutoEventId = dashboardEventId(snapshot.lastEvent);
    openDashboardWithOptions(false, { auto: true });
  } else if (autoOpenedDashboard && !dashboard.hidden) {
    scheduleAutoCollapse();
  }
}

function shouldAutoOpenDashboard(snapshot) {
  if (uxSettings.dashboardMode === "manual" || uxSettings.dashboardMode === "always") return false;
  const event = snapshot && snapshot.lastEvent;
  if (!event) return false;
  const id = dashboardEventId(event);
  if (id && id === lastAutoEventId) return false;
  const level = eventLevel(event);
  if (uxSettings.dashboardMode === "warning-error") return level >= 3;
  return level >= thresholdLevel(uxSettings.eventThreshold);
}

function scheduleAutoCollapse() {
  clearAutoCollapse();
  if (!autoOpenedDashboard || uxSettings.dashboardMode === "always") return;
  autoCollapseTimer = setTimeout(() => {
    if (autoOpenedDashboard) closeDashboard("autoCollapse");
  }, uxSettings.autoCollapseTimeoutMs);
}

function clearAutoCollapse() {
  if (autoCollapseTimer) clearTimeout(autoCollapseTimer);
  autoCollapseTimer = null;
}

function dashboardEventId(event) {
  if (!event) return "";
  return [
    event.source || "system",
    event.taskId || event.sessionId || event.workspaceId || event.displayId || "global",
    event.state || "Idle",
    event.timestamp || 0,
  ].join(":");
}

function eventLevel(event) {
  if (!event) return 1;
  if (event.severity === "error" || event.state === "Error") return 4;
  if (event.severity === "warning" || event.state === "Warning") return 3;
  if (["Restoring", "Executing", "Success"].includes(event.state)) return 2;
  return 1;
}

function thresholdLevel(threshold) {
  return { important: 2, warning: 3, error: 4 }[threshold] || 3;
}

function showQaNote(text, tone) {
  qaNote.textContent = text;
  qaNote.className = `qa-note ${tone === "ok" ? "ok" : "warn"}`;
  qaNote.hidden = false;
  if (qaNoteTimer) clearTimeout(qaNoteTimer);
  qaNoteTimer = setTimeout(() => { qaNote.hidden = true; }, 4000);
}

function showDustView(view) {
  activeDustView = ["home", "capture", "inbox", "queue", "diagnostics", "settings"].includes(view) ? view : "home";
  for (const section of document.querySelectorAll(".dust-view")) {
    section.hidden = section.id !== `view-${activeDustView}`;
  }
  if (dashSettings) dashSettings.hidden = activeDustView !== "settings";
  for (const tab of document.querySelectorAll(".dust-tab")) {
    tab.classList.toggle("active", tab.dataset.view === activeDustView);
  }
  if (activeDustView === "settings") refreshHookStatus();
}

function goToRecommendation() {
  const target = latestSnapshot?.attention?.recommendation?.actionTarget;
  if (!target) return showDustView("capture");
  if (target.type === "view") {
    showDustView(target.view || "home");
    return;
  }
  dispatchAction(target, latestSnapshot.attention.recommendation);
}

function runInboxAction(action, id) {
  window.dustAPI.inbox(action, { id })
    .then(() => showQaNote(`Inbox ${action} 완료`, "ok"))
    .catch((error) => showQaNote(errorMessage(error), "warn"));
}

function runQueueAction(action, id) {
  window.dustAPI.queue(action, { id })
    .then(() => {
      if (action === "move_to_inbox") showDustView("queue");
      showQaNote(`Queue ${action} 완료`, "ok");
    })
    .catch((error) => showQaNote(errorMessage(error), "warn"));
}

function updateQueueItem(id, title, description, project) {
  if (!title.trim()) {
    showQaNote("Queue title is required", "warn");
    return;
  }
  window.dustAPI.queue("update", { id, title, description, project })
    .then(() => {
      editingQueueId = null;
      renderQueue(latestSnapshot.handoffQueue || {});
      showQaNote("Queue item updated", "ok");
    })
    .catch((error) => showQaNote(errorMessage(error), "warn"));
}

function deleteQueueItem(id) {
  if (!window.confirm("Queue item을 완전히 삭제할까요? 원본 captured idea는 유지됩니다.")) return;
  window.dustAPI.queue("delete", { id })
    .then(() => {
      if (editingQueueId === id) editingQueueId = null;
      renderQueue(latestSnapshot.handoffQueue || {});
      showQaNote("Queue item deleted", "ok");
    })
    .catch((error) => showQaNote(errorMessage(error), "warn"));
}

function runIdeaAction(action) {
  const text = ideaText.value.trim();
  if (!text) {
    showQaNote("아이디어 내용을 먼저 입력해야 합니다", "warn");
    return;
  }
  window.dustAPI.idea(action, { text, input: "text" })
    .then(() => {
      if (["save", "queue", "send_to_claude", "send_to_codex"].includes(action)) ideaText.value = "";
      if (action === "queue") showDustView("queue");
      showQaNote(`Idea ${action} 완료`, "ok");
    })
    .catch((error) => showQaNote(errorMessage(error), "warn"));
}

function runIdeaItemAction(action, id) {
  window.dustAPI.idea(action, { id })
    .then(() => showQaNote(`Idea ${action} 완료`, "ok"))
    .catch((error) => showQaNote(errorMessage(error), "warn"));
}

function deleteIdea(id) {
  if (!window.confirm("Captured idea를 완전히 삭제할까요? Queue item은 별도로 유지됩니다.")) return;
  window.dustAPI.idea("delete", { id })
    .then(() => showQaNote("Idea deleted", "ok"))
    .catch((error) => showQaNote(errorMessage(error), "warn"));
}

function updateIdeaProject(id, project) {
  window.dustAPI.idea("update", { id, structured: { project } })
    .then(() => showQaNote("Project correction saved", "ok"))
    .catch((error) => showQaNote(errorMessage(error), "warn"));
}

function queueExistingIdea(idea) {
  window.dustAPI.idea("queue_existing", { id: idea.id })
    .then(() => {
      showDustView("queue");
      showQaNote("Idea added to queue", "ok");
    })
    .catch((error) => showQaNote(errorMessage(error), "warn"));
}

function refreshModels() {
  if (!window.dustAPI.classification) return;
  window.dustAPI.classification("models")
    .then(() => showQaNote("Model discovery complete", "ok"))
    .catch((error) => showQaNote(errorMessage(error), "warn"));
}

function reprocessIdeas() {
  if (!window.dustAPI.classification) return;
  window.dustAPI.classification("reprocess")
    .then(() => showQaNote("Reprocess queued", "ok"))
    .catch((error) => showQaNote(errorMessage(error), "warn"));
}

function cssToken(value) {
  return String(value || "normal").replace(/[^a-z0-9_-]+/gi, "-");
}

function errorMessage(error) {
  return error && error.message ? error.message : "작업 실패";
}

function labelForIdeaState(state) {
  return {
    pending_classification: "Pending Classification",
    classified: "Classified",
    needs_review: "Needs Review",
    classification_failed: "Needs Review",
    archived: "Archived",
  }[state] || "Pending Classification";
}

function dispatchAction(action, context) {
  if (isExternalOpenAction(action)) {
    showQaNote("Dust에서는 외부 창을 열지 않습니다", "warn");
    return;
  }
  window.dustAPI.dispatchAction(action, {
    source: context.source,
    state: context.state,
    taskId: context.taskId,
    sessionId: context.sessionId,
    workspaceId: context.workspaceId,
  }).catch((error) => {
    console.warn("Dust action failed:", error && error.message ? error.message : String(error));
  });
}

function isExternalOpenAction(action) {
  return !!action && ["focusWindow", "openPanel", "openApp"].includes(action.type);
}

function actionableAvatarActions(actions) {
  return Array.isArray(actions) ? actions.filter((action) => !isExternalOpenAction(action)) : [];
}

function formatTime(ms) {
  try {
    return new Date(ms).toLocaleTimeString();
  } catch (_e) {
    return String(ms);
  }
}

function labelForState(state) {
  return {
    Sleep: "조용히 대기 중",
    Idle: "준비됐습니다",
    Listening: "입력을 듣는 중",
    Planning: "계획을 세우는 중",
    Executing: "작업을 실행 중",
    Restoring: "작업 공간 복원 중",
    Monitoring: "런타임 관찰 중",
    Success: "완료됐습니다",
    Warning: "확인이 필요합니다",
    Error: "오류가 발생했습니다",
  }[state] || state;
}

// ---- Interaction wiring ----

avatar.addEventListener("click", (event) => {
  event.preventDefault();
  if (suppressAvatarClick) {
    suppressAvatarClick = false;
    return;
  }
  toggleDashboard();
});

avatar.addEventListener("pointerdown", (event) => {
  if (event.button !== 0) return;
  avatarDrag = {
    pointerId: event.pointerId,
    clientX: event.clientX,
    clientY: event.clientY,
    startEvent: event,
    lastEvent: event,
    dragging: false,
  };
  try { avatar.setPointerCapture(event.pointerId); } catch (_error) { /* ignore */ }
});

avatar.addEventListener("pointermove", (event) => {
  if (!avatarDrag || avatarDrag.pointerId !== event.pointerId) return;
  avatarDrag.lastEvent = event;
  if (!avatarDrag.dragging) {
    if (dragDistance(event, avatarDrag) < AVATAR_DRAG_THRESHOLD_PX) return;
    avatarDrag.dragging = true;
    suppressAvatarClick = true;
    window.dustAPI.dragAvatar?.("begin", screenPoint(avatarDrag.startEvent));
  }
  event.preventDefault();
  window.dustAPI.dragAvatar?.("move", screenPoint(event), screenPoint(avatarDrag.startEvent));
});

avatar.addEventListener("pointerup", (event) => {
  if (!avatarDrag || avatarDrag.pointerId !== event.pointerId) return;
  if (avatarDrag.dragging) {
    suppressAvatarClick = true;
    event.preventDefault();
  }
  endAvatarDrag("end");
  try { avatar.releasePointerCapture(event.pointerId); } catch (_error) { /* ignore */ }
  if (suppressAvatarClick) setTimeout(() => { suppressAvatarClick = false; }, 0);
});

avatar.addEventListener("pointercancel", (event) => {
  if (!avatarDrag || avatarDrag.pointerId !== event.pointerId) return;
  endAvatarDrag("cancel");
});

avatar.addEventListener("mouseenter", () => setPresenceFocused(true));
avatar.addEventListener("mouseleave", () => setPresenceFocused(dustFocused));

// 좌클릭은 dashboard toggle, 우클릭은 작은 action menu입니다. 드래그는 위치 이동입니다.
avatar.addEventListener("contextmenu", (event) => {
  event.preventDefault();
  window.dustAPI.showMenu?.().catch((error) => {
    console.warn("Dust menu failed:", error && error.message ? error.message : String(error));
  });
});

dashClose.addEventListener("click", () => closeDashboard("button"));

document.addEventListener("pointerdown", (event) => {
  if (event.button !== 0 || dashboard.hidden) return;
  if (isDashboardProtectedTarget(event.target)) return;
  closeDashboard("outsideClick");
}, true);

// ---- Click-through: only the avatar (and open dashboard / bubbles) capture
// clicks; the transparent rest of the window passes clicks to the apps behind.
// The main window starts interactive; we enable click-through here so the avatar
// stays clickable even if this script never runs.
const INTERACTIVE_SELECTOR = ".avatar, .bubble, .anim-debug:not([hidden])";
let mouseIgnoring = false;

// Pixel-level alpha hit-test for the dust-v3 canvas.
// elementFromPoint() always returns the rectangular canvas element even over
// visually transparent areas (the canvas has pointer-events:none but .avatar
// wrapping it is a solid rectangle).  Instead we read the actual canvas alpha
// at the cursor position — only non-transparent pixels block clicks.
function isOverDustV3Pixels(x, y) {
  const canvas = document.querySelector(".dust-v3-canvas");
  if (!(canvas instanceof HTMLCanvasElement)) return false;
  const rect   = canvas.getBoundingClientRect();
  const scaleX = canvas.width  / (rect.width  || 1);
  const scaleY = canvas.height / (rect.height || 1);
  const cx     = Math.round((x - rect.left) * scaleX);
  const cy     = Math.round((y - rect.top)  * scaleY);
  if (cx < 0 || cy < 0 || cx >= canvas.width || cy >= canvas.height) return false;
  try {
    return canvas.getContext("2d").getImageData(cx, cy, 1, 1).data[3] > 20;
  } catch { return false; }
}

function pointerOverInteractive(x, y) {
  if (!dashboard.hidden) return true; // dashboard open → whole panel is interactive
  // Bubbles and debug panels always intercept regardless of theme
  const el = document.elementFromPoint(x, y);
  if (el && el.closest(".bubble, .anim-debug:not([hidden])")) return true;
  // dust-v3 canvas: only intercept over visually opaque pixels (avoids rectangular hit box)
  if (activeTheme === "dust-v3") return isOverDustV3Pixels(x, y);
  // Other themes: selector-based rectangular hit
  return !!(el && el.closest(INTERACTIVE_SELECTOR));
}

function setMouseIgnore(ignore) {
  if (ignore === mouseIgnoring) return;
  mouseIgnoring = ignore;
  window.dustAPI.setMouseIgnore?.(ignore);
}

function refreshMouseIgnore(x, y) {
  setMouseIgnore(!pointerOverInteractive(x, y));
}

window.addEventListener("mousemove", (event) => refreshMouseIgnore(event.clientX, event.clientY));
document.addEventListener("mouseleave", () => { if (dashboard.hidden) setMouseIgnore(true); });
// Enable avatar-only click-through once the renderer is alive.
setMouseIgnore(true);

for (const tab of document.querySelectorAll(".dust-tab")) {
  tab.addEventListener("click", () => showDustView(tab.dataset.view));
}

for (const button of document.querySelectorAll(".qa[data-idea]")) {
  button.addEventListener("click", () => runIdeaAction(button.dataset.idea));
}

if (ideaClipboard) {
  ideaClipboard.addEventListener("click", () => {
    window.dustAPI.clipboard()
      .then((text) => {
        ideaText.value = text || "";
        ideaText.focus();
      })
      .catch((error) => showQaNote(errorMessage(error), "warn"));
  });
}

if (metricInbox) metricInbox.addEventListener("click", () => showDustView("inbox"));
if (metricQueue) metricQueue.addEventListener("click", () => showDustView("queue"));
if (actionGoThere) actionGoThere.addEventListener("click", goToRecommendation);
if (actionCapture) actionCapture.addEventListener("click", () => showDustView("capture"));
if (modelsRefresh) modelsRefresh.addEventListener("click", refreshModels);
if (ideasReprocess) ideasReprocess.addEventListener("click", reprocessIdeas);

if (hookInstallBtn) {
  hookInstallBtn.addEventListener("click", () => {
    window.dustAPI.hooks("install")
      .then(() => { showQaNote("Claude hook 설치됨 — Claude Code 재시작 후 Hook Active", "ok"); refreshHookStatus(); })
      .catch(() => { showQaNote("Claude hook 설치 실패", "warn"); });
  });
}
if (hookUninstallBtn) {
  hookUninstallBtn.addEventListener("click", () => {
    window.dustAPI.hooks("uninstall")
      .then(() => { showQaNote("Claude hook 제거됨", "ok"); refreshHookStatus(); })
      .catch(() => { showQaNote("Claude hook 제거 실패", "warn"); });
  });
}

window.dustAPI.onUI((payload) => {
  if (!payload) return;
  if (payload.command === "openDashboard") openDashboard(false);
  if (payload.command === "openSettings") openDashboard(true);
  if (payload.command === "closeDashboard") closeDashboard("bridge");
  if (payload.command === "screenshotCapture") {
    screenshotCaptureActive = payload.active === true && payload.mode === "includeDust";
    if (screenshotCaptureActive) console.log("[DustCapture] includeDust active");
    else console.log("[DustCapture] end received");
    setPresenceFocused(dustFocused);
  }
});

window.dustAPI.onPresence((payload) => {
  dustFocused = !!(payload && payload.focused);
  setPresenceFocused(dustFocused);
});

if (typeof window.dustAPI.onLayout === "function") {
  window.dustAPI.onLayout((payload) => applyLayout(payload));
}

window.dustAPI.onSettings((settings) => applySettings(settings));

function setPresenceFocused(focused) {
  if (screenshotCaptureActive) focused = true;
  const inactive = focused !== true;
  const style = inactivePresenceStyle(uxSettings, !inactive);
  stage.classList.toggle("presence-inactive", inactive);
  stage.style.setProperty("--presence-scale", String(style.scale));
  stage.style.setProperty("--presence-opacity", String(style.opacity));
}

function inactivePresenceStyle(settings, focused) {
  if (focused) return { scale: 1, opacity: settings.activeOpacity ?? 1 };
  const mode = settings.inactiveWindowBehavior || DEFAULT_UX_SETTINGS.inactiveWindowBehavior;
  return {
    scale: mode.includes("compact") ? settings.compactScale : 1,
    opacity: mode.includes("translucent") ? settings.inactiveOpacity : (settings.activeOpacity ?? 1),
  };
}

function applySettings(settings) {
  uxSettings = normalizeSettings(settings);
  stage.style.setProperty("--inactive-opacity", String(uxSettings.inactiveOpacity));
  stage.style.setProperty("--compact-scale", String(uxSettings.compactScale));
  setPresenceFocused(dustFocused);
  syncSettingsControls();
  applyAvatarSettings(uxSettings);
  applyDashboardPolicy(latestSnapshot);
}

function normalizeSettings(settings = {}) {
  const dustV3Enabled = settings.dustV3Enabled !== false;
  const allowedThemes = dustV3Enabled ? ["dust-v3", "dust-3d", "dust-pixel"] : ["dust-3d", "dust-pixel"];
  const avatarTheme = allowedThemes.includes(settings.avatarTheme) ? settings.avatarTheme : (dustV3Enabled ? "dust-v3" : "dust-3d");
  return {
    ...DEFAULT_UX_SETTINGS,
    ...settings,
    avatarTheme,
    activeOpacity:   clamp(Number(settings.activeOpacity   ?? DEFAULT_UX_SETTINGS.activeOpacity),   0.25, 1),
    inactiveOpacity: clamp(Number(settings.inactiveOpacity ?? DEFAULT_UX_SETTINGS.inactiveOpacity), 0.25,
      clamp(Number(settings.activeOpacity ?? DEFAULT_UX_SETTINGS.activeOpacity), 0.25, 1)),
    compactScale: clamp(Number(settings.compactScale ?? DEFAULT_UX_SETTINGS.compactScale), 0.55, 1),
    autoCollapseTimeoutMs: Math.trunc(clamp(Number(settings.autoCollapseTimeoutMs ?? DEFAULT_UX_SETTINGS.autoCollapseTimeoutMs), 1500, 30000)),
    ideaClassificationEnabled: settings.ideaClassificationEnabled !== false,
    ideaAutoClassification: settings.ideaAutoClassification !== false,
    ideaLearningMode: settings.ideaLearningMode !== false,
    ideaProvider: settings.ideaProvider || DEFAULT_UX_SETTINGS.ideaProvider,
    ideaModel: settings.ideaModel || "",
    ideaCustomEndpoint: settings.ideaCustomEndpoint || "",
    dustV3Enabled,
    dustV3Renderer: settings.dustV3Renderer === "css" ? "css" : "canvas",
    dustV3Mode: ["idle", "thinking", "executing"].includes(settings.dustV3Mode)
      ? settings.dustV3Mode : DEFAULT_UX_SETTINGS.dustV3Mode,
    dustV3ParticleScale: Math.trunc(clamp(Number(settings.dustV3ParticleScale ?? DEFAULT_UX_SETTINGS.dustV3ParticleScale), 0, 200)),
    dustV3WaveScale:     Math.trunc(clamp(Number(settings.dustV3WaveScale     ?? DEFAULT_UX_SETTINGS.dustV3WaveScale),     0, 100)),
    dustV3HazeScale:     Math.trunc(clamp(Number(settings.dustV3HazeScale     ?? DEFAULT_UX_SETTINGS.dustV3HazeScale),     0, 100)),
    aiUsageManual: normalizeManualUsageSettings(settings.aiUsageManual),
  };
}

function normalizeManualUsageSettings(input = {}) {
  return {
    claude: normalizeManualToolUsage(input.claude),
    codex: normalizeManualToolUsage(input.codex),
  };
}

function normalizeManualToolUsage(input = {}) {
  const remaining = input.remainingPercent === null || input.remainingPercent === undefined || input.remainingPercent === ""
    ? NaN
    : Number(input.remainingPercent);
  const resetAt = Number(input.resetAt);
  return {
    remainingPercent: Number.isFinite(remaining) ? clamp(remaining, 0, 100) : null,
    resetAt: Number.isFinite(resetAt) && resetAt > 0 ? Math.trunc(resetAt) : null,
  };
}

function clamp(value, min, max) {
  if (!Number.isFinite(value)) return min;
  return Math.min(max, Math.max(min, value));
}

function syncSettingsControls() {
  if (!settingInactiveBehavior) return;
  settingInactiveBehavior.value = uxSettings.inactiveWindowBehavior;
  if (settingActiveOpacity) {
    settingActiveOpacity.value = String(uxSettings.activeOpacity);
    settingActiveOpacityValue.textContent = `${Math.round(uxSettings.activeOpacity * 100)}%`;
    settingInactiveOpacity.max = String(uxSettings.activeOpacity);
  }
  settingInactiveOpacity.value = String(uxSettings.inactiveOpacity);
  settingInactiveOpacityValue.textContent = `${Math.round(uxSettings.inactiveOpacity * 100)}%`;
  settingCompactScale.value = String(uxSettings.compactScale);
  settingCompactScaleValue.textContent = `${Math.round(uxSettings.compactScale * 100)}%`;
  settingDashboardMode.value = uxSettings.dashboardMode;
  settingCollapseTimeout.value = String(Math.round(uxSettings.autoCollapseTimeoutMs / 1000));
  settingEventThreshold.value = uxSettings.eventThreshold;
  syncUsageControls();
  if (settingClassificationEnabled) settingClassificationEnabled.checked = uxSettings.ideaClassificationEnabled;
  if (settingAutoClassification) settingAutoClassification.checked = uxSettings.ideaAutoClassification;
  if (settingLearningMode) settingLearningMode.checked = uxSettings.ideaLearningMode;
  if (settingIdeaProvider) settingIdeaProvider.value = uxSettings.ideaProvider;
  if (settingIdeaModel) settingIdeaModel.value = uxSettings.ideaModel;
  if (settingIdeaEndpoint) settingIdeaEndpoint.value = uxSettings.ideaCustomEndpoint;
  if (settingDustV3Renderer) settingDustV3Renderer.value = uxSettings.dustV3Renderer;
  // Dust v3 cognition controls
  if (settingV3Particles && v3ParticleVal) {
    settingV3Particles.value = String(uxSettings.dustV3ParticleScale);
    v3ParticleVal.textContent = String(uxSettings.dustV3ParticleScale);
  }
  if (settingV3Wave && v3WaveVal) {
    settingV3Wave.value = String(uxSettings.dustV3WaveScale);
    v3WaveVal.textContent = String(uxSettings.dustV3WaveScale);
  }
  if (settingV3Haze && v3HazeVal) {
    settingV3Haze.value = String(uxSettings.dustV3HazeScale);
    v3HazeVal.textContent = String(uxSettings.dustV3HazeScale);
  }
  v3ModeButtons.forEach((btn) => btn.classList.toggle("active", btn.dataset.mode === uxSettings.dustV3Mode));
}

function updateSettingPatch(patch) {
  window.dustAPI.updateSettings(patch)
    .then((settings) => applySettings(settings))
    .catch((error) => console.warn("Dust settings update failed:", error && error.message ? error.message : String(error)));
}

function wireSettingsControls() {
  if (!settingInactiveBehavior) return;
  settingInactiveBehavior.addEventListener("change", () => updateSettingPatch({ inactiveWindowBehavior: settingInactiveBehavior.value }));
  if (settingActiveOpacity) {
    settingActiveOpacity.addEventListener("input", () => {
      const v = Number(settingActiveOpacity.value);
      settingActiveOpacityValue.textContent = `${Math.round(v * 100)}%`;
      // Live preview — apply to stage immediately without waiting for settings round-trip
      stage.style.setProperty("--presence-opacity", String(v));
      // Keep inactive opacity ≤ active opacity
      settingInactiveOpacity.max = String(v);
      if (Number(settingInactiveOpacity.value) > v) {
        settingInactiveOpacity.value = String(v);
        settingInactiveOpacityValue.textContent = `${Math.round(v * 100)}%`;
      }
    });
    settingActiveOpacity.addEventListener("change", () => updateSettingPatch({ activeOpacity: Number(settingActiveOpacity.value) }));
  }
  settingInactiveOpacity.addEventListener("input", () => {
    settingInactiveOpacityValue.textContent = `${Math.round(Number(settingInactiveOpacity.value) * 100)}%`;
  });
  settingInactiveOpacity.addEventListener("change", () => updateSettingPatch({ inactiveOpacity: Number(settingInactiveOpacity.value) }));
  settingCompactScale.addEventListener("input", () => {
    settingCompactScaleValue.textContent = `${Math.round(Number(settingCompactScale.value) * 100)}%`;
  });
  settingCompactScale.addEventListener("change", () => updateSettingPatch({ compactScale: Number(settingCompactScale.value) }));
  settingDashboardMode.addEventListener("change", () => updateSettingPatch({ dashboardMode: settingDashboardMode.value }));
  settingCollapseTimeout.addEventListener("change", () => {
    updateSettingPatch({ autoCollapseTimeoutMs: Number(settingCollapseTimeout.value) * 1000 });
  });
  settingEventThreshold.addEventListener("change", () => updateSettingPatch({ eventThreshold: settingEventThreshold.value }));
  if (settingClassificationEnabled) {
    settingClassificationEnabled.addEventListener("change", () => updateSettingPatch({ ideaClassificationEnabled: settingClassificationEnabled.checked }));
  }
  if (settingAutoClassification) {
    settingAutoClassification.addEventListener("change", () => updateSettingPatch({ ideaAutoClassification: settingAutoClassification.checked }));
  }
  if (settingLearningMode) {
    settingLearningMode.addEventListener("change", () => updateSettingPatch({ ideaLearningMode: settingLearningMode.checked }));
  }
  if (settingIdeaProvider) {
    settingIdeaProvider.addEventListener("change", () => updateSettingPatch({ ideaProvider: settingIdeaProvider.value }));
  }
  if (settingIdeaModel) {
    settingIdeaModel.addEventListener("change", () => {
      const selected = settingIdeaModel.options[settingIdeaModel.selectedIndex];
      const label = selected ? selected.textContent : "";
      const provider = label.includes(":") ? label.split(":")[0] : settingIdeaProvider.value;
      updateSettingPatch({ ideaProvider: provider || "auto", ideaModel: settingIdeaModel.value });
    });
  }
  if (settingIdeaEndpoint) {
    settingIdeaEndpoint.addEventListener("change", () => updateSettingPatch({ ideaCustomEndpoint: settingIdeaEndpoint.value }));
  }
  // Settings · Avatar
  if (settingAvatarTheme) {
    settingAvatarTheme.addEventListener("change", () => {
      const theme = settingAvatarTheme.value;
      // Immediate visual switch — don't wait for the IPC round-trip.
      // This also forces re-activation even when activeTheme already equals theme.
      activeTheme = ""; // clear so switchTheme always runs
      switchTheme(theme);
      // Persist to settings. Always include dustV3Enabled:true so a stale
      // settings file with dustV3Enabled:false can't block the selection.
      updateSettingPatch({ avatarTheme: theme, dustV3Enabled: true });
    });
  }
  if (settingAvatarPreset) {
    settingAvatarPreset.addEventListener("change", () => updateSettingPatch({ avatarAnimationPreset: settingAvatarPreset.value }));
  }
  if (settingAvatarSpeed) {
    settingAvatarSpeed.addEventListener("change", () => updateSettingPatch({ avatarAnimationSpeed: settingAvatarSpeed.value }));
  }
  if (settingAvatarScale) {
    settingAvatarScale.addEventListener("change", () => updateSettingPatch({ avatarScale: settingAvatarScale.value }));
  }
  if (settingDustV3Renderer) {
    settingDustV3Renderer.addEventListener("change", () => updateSettingPatch({ dustV3Renderer: settingDustV3Renderer.value }));
  }
  // Dust v3 cognition mode buttons
  v3ModeButtons.forEach((btn) => {
    btn.addEventListener("click", () => {
      const mode = btn.dataset.mode;
      v3ModeButtons.forEach((b) => b.classList.remove("active"));
      btn.classList.add("active");
      if (v3Plugin && typeof v3Plugin.setUserMode === "function") v3Plugin.setUserMode(mode);
      updateSettingPatch({ dustV3Mode: mode });
    });
  });
  // Dust v3 sliders (live-update while dragging; persist on release)
  if (settingV3Particles) {
    settingV3Particles.addEventListener("input", () => {
      if (v3ParticleVal) v3ParticleVal.textContent = settingV3Particles.value;
      applyV3Params({ particleScale: Number(settingV3Particles.value) / 100 });
    });
    settingV3Particles.addEventListener("change", () =>
      updateSettingPatch({ dustV3ParticleScale: Number(settingV3Particles.value) }));
  }
  if (settingV3Wave) {
    settingV3Wave.addEventListener("input", () => {
      if (v3WaveVal) v3WaveVal.textContent = settingV3Wave.value;
      applyV3Params({ waveScale: Number(settingV3Wave.value) / 100 });
    });
    settingV3Wave.addEventListener("change", () =>
      updateSettingPatch({ dustV3WaveScale: Number(settingV3Wave.value) }));
  }
  if (settingV3Haze) {
    settingV3Haze.addEventListener("input", () => {
      if (v3HazeVal) v3HazeVal.textContent = settingV3Haze.value;
      applyV3Params({ hazeScale: Number(settingV3Haze.value) / 100 });
    });
    settingV3Haze.addEventListener("change", () =>
      updateSettingPatch({ dustV3HazeScale: Number(settingV3Haze.value) }));
  }
  if (avatarResetBtn) {
    avatarResetBtn.addEventListener("click", () => updateSettingPatch({
      avatarTheme: "dust-v3",
      dustV3Enabled: true,
      avatarAnimationPreset: "default",
      avatarAnimationSpeed: "normal",
      avatarScale: "medium",
      dustV3Mode: "idle",
      dustV3ParticleScale: 100,
      dustV3WaveScale: 50,
      dustV3HazeScale: 50,
    }));
  }
  if (dustMenuOpenBtn) {
    dustMenuOpenBtn.addEventListener("click", () => window.dustAPI.showMenu());
  }
  wireUsageControls();
}

function syncUsageControls() {
  syncUsageToolControls("claude", settingClaudeRemaining, settingClaudeResetHours);
  syncUsageToolControls("codex", settingCodexRemaining, settingCodexResetHours);
}

function syncUsageToolControls(tool, remainingEl, resetEl) {
  const usage = uxSettings.aiUsageManual && uxSettings.aiUsageManual[tool] ? uxSettings.aiUsageManual[tool] : {};
  if (remainingEl) remainingEl.value = Number.isFinite(usage.remainingPercent) ? String(Math.round(usage.remainingPercent)) : "";
  if (resetEl) {
    const hours = usage.resetAt ? Math.max(0, (usage.resetAt - Date.now()) / 3600000) : null;
    resetEl.value = hours === null ? "" : String(Math.round(hours * 10) / 10);
  }
}

function wireUsageControls() {
  wireUsageToolControls("claude", settingClaudeRemaining, settingClaudeResetHours);
  wireUsageToolControls("codex", settingCodexRemaining, settingCodexResetHours);
}

function wireUsageToolControls(tool, remainingEl, resetEl) {
  if (remainingEl) {
    remainingEl.addEventListener("change", () => patchUsageManual(tool, {
      remainingPercent: remainingEl.value === "" ? null : Number(remainingEl.value),
    }));
  }
  if (resetEl) {
    resetEl.addEventListener("change", () => {
      const hours = Number(resetEl.value);
      patchUsageManual(tool, {
        resetAt: Number.isFinite(hours) && hours > 0 ? Date.now() + hours * 3600000 : null,
      });
    });
  }
}

function patchUsageManual(tool, patch) {
  const current = normalizeManualUsageSettings(uxSettings.aiUsageManual);
  updateSettingPatch({
    aiUsageManual: {
      ...current,
      [tool]: {
        ...current[tool],
        ...patch,
      },
    },
  });
}

// Helper: apply visual params to the active v3 plugin without a settings round-trip.
function applyV3Params(params) {
  if (v3Plugin && typeof v3Plugin.setParams === "function") v3Plugin.setParams(params);
}

// ---- Avatar visual harness (theme-aware: 3D sprite + pixel adapter) ----
const avatarSpriteImg = document.getElementById("avatar-sprite");
const avatarBadge = document.getElementById("avatar-badge");
const avatarSprite = new window.DustSprite(avatar, avatarSpriteImg);       // 3D theme path
const pixelPlayer = new window.DustAnimationPlayer(avatar, avatarSpriteImg); // pixel theme path
const visualRegistry = new window.DustVisualPluginRegistry();

let activeTheme = "dust-v3";
let v3Plugin = null;         // DustV3ArchitecturePlugin instance (canvas/css particle field)
let pixelTheme = null;       // DustAvatarTheme once the pixel manifest loads
let pixelResolver = null;    // DustVisualStateResolver(pixelTheme)
let avatarPreset = "default";

const ACCENT_COLORS = ["neutral", "blue", "orange", "yellow", "green", "red"];
const ICON_GLYPHS = { thinking: "💭", gear: "⚙", waiting: "⏳", check: "✓", warning: "⚠" };
const SPEED_FACTORS = { slow: 0.6, normal: 1, fast: 1.6 };
const SCALE_FACTORS = { small: 1.05, medium: 1.28, large: 1.56 };

visualRegistry.register({
  id: "dust-3d",
  label: "Dust 3D",
  update(_target, snapshot) {
    updateAvatarSprite(snapshot);
    return true;
  },
  deactivate() {
    avatarSprite.showCssAvatar();
  },
});

v3Plugin = new window.DustV3ArchitecturePlugin({ engine: uxSettings.dustV3Renderer });
visualRegistry.register(v3Plugin);

function registerPixelVisualPlugin() {
  if (!pixelTheme || visualRegistry.has("dust-pixel")) return;
  visualRegistry.register({
    id: "dust-pixel",
    label: "Pixel Dust",
    update(_target, snapshot) {
      updatePixelAvatar(snapshot && snapshot.state ? snapshot.state : "Idle");
      return true;
    },
    deactivate() {
      pixelPlayer.showCssAvatar();
      clearPixelOverlays();
    },
  });
}

// Apply Settings → Avatar (theme / preset / speed / scale).
function applyAvatarSettings(settings) {
  if (settingAvatarTheme) settingAvatarTheme.value = settings.avatarTheme;
  if (settingAvatarPreset) settingAvatarPreset.value = settings.avatarAnimationPreset;
  if (settingAvatarSpeed) settingAvatarSpeed.value = settings.avatarAnimationSpeed;
  if (settingAvatarScale) settingAvatarScale.value = settings.avatarScale;

  avatar.style.setProperty("--avatar-scale", String(SCALE_FACTORS[settings.avatarScale] || 1));
  const speed = SPEED_FACTORS[settings.avatarAnimationSpeed] || 1;
  avatarSprite.setSpeed(speed);
  pixelPlayer.setSpeed(speed);

  const presetChanged = avatarPreset !== settings.avatarAnimationPreset;
  avatarPreset = settings.avatarAnimationPreset;
  // Apply the particle renderer (canvas|css) before any theme switch so activation
  // picks the right engine; if v3 is already active this toggles it live.
  if (v3Plugin && typeof v3Plugin.setEngine === "function") v3Plugin.setEngine(settings.dustV3Renderer);
  // Apply visual params and manual mode override to the canvas field.
  if (v3Plugin) {
    if (typeof v3Plugin.setParams === "function") {
      v3Plugin.setParams({
        particleScale: settings.dustV3ParticleScale / 100,
        waveScale:     settings.dustV3WaveScale     / 100,
        hazeScale:     settings.dustV3HazeScale     / 100,
      });
    }
    if (typeof v3Plugin.setUserMode === "function") v3Plugin.setUserMode(settings.dustV3Mode);
  }
  if (settings.avatarTheme !== activeTheme) switchTheme(settings.avatarTheme);
  else if (presetChanged && activeTheme === "dust-pixel") applyAvatarVisual(latestSnapshot);
}

// Single entry point used by render(): route to the active theme. The pixel path
// plays one state-independent base animation and
// falls back to a static master image (then the CSS avatar) when frames are absent.
function applyAvatarVisual(snapshot) {
  if (!visualRegistry.update(snapshot, visualContext())) updateAvatarSprite(snapshot);
}

function updateAvatarSprite(snapshot) {
  const assetState = snapshot && snapshot.visual ? snapshot.visual.assetState : null;
  avatarSprite.play(assetState);
}

// Base animation is the manifest default and is INDEPENDENT of runtime state.
// State only updates the overlay (accent color + icon badge).
function updatePixelAvatar(stateOrToken) {
  playPixelBaseAnimation();
  applyPixelOverlays(pixelResolver.resolve(stateOrToken));
}

function playPixelBaseAnimation() {
  // Animation Preset (Settings) selects the clip; falls back to manifest default.
  const clip = pixelTheme.getAnimation(avatarPreset || pixelTheme.currentDefaultAnimation);
  pixelPlayer.playAnimation(clip, clip.fallbackToMaster ? pixelTheme.masterUrl : null);
}

function applyPixelOverlays(visual) {
  setAvatarAccent(visual.color);
  setAvatarBadge(visual.icon);
}

function setAvatarAccent(color) {
  for (const c of ACCENT_COLORS) avatar.classList.remove(`avatar-accent-${c}`);
  avatar.classList.add(`avatar-accent-${ACCENT_COLORS.includes(color) ? color : "neutral"}`);
}

function setAvatarBadge(icon) {
  if (!avatarBadge) return;
  if (!icon) { avatarBadge.hidden = true; avatarBadge.textContent = ""; return; }
  avatarBadge.textContent = ICON_GLYPHS[icon] || icon;
  avatarBadge.hidden = false;
}

function clearPixelOverlays() {
  for (const c of ACCENT_COLORS) avatar.classList.remove(`avatar-accent-${c}`);
  if (avatarBadge) { avatarBadge.hidden = true; avatarBadge.textContent = ""; }
}

function switchTheme(themeId) {
  if (!themeId) return;
  if (themeId === "dust-pixel" && !pixelTheme) return;
  if (themeId === "dust-v3" && uxSettings.dustV3Enabled === false) return;
  activeTheme = visualRegistry.has(themeId) ? themeId : "dust-3d";
  avatarSprite.showCssAvatar();
  pixelPlayer.showCssAvatar();
  clearPixelOverlays();
  visualRegistry.activate(activeTheme, visualContext());
  applyAvatarVisual(latestSnapshot);
}

function visualContext() {
  return { avatarEl: avatar, imgEl: avatarSpriteImg, badgeEl: avatarBadge };
}

function populateThemeOptions(themes) {
  if (!settingAvatarTheme || !Array.isArray(themes) || themes.length === 0) return;
  const current = settingAvatarTheme.value || activeTheme;
  settingAvatarTheme.replaceChildren();
  for (const theme of themes) {
    const opt = document.createElement("option");
    opt.value = theme.id;
    opt.textContent = theme.label || theme.id;
    settingAvatarTheme.appendChild(opt);
  }
  settingAvatarTheme.value = Array.from(settingAvatarTheme.options).some((opt) => opt.value === current)
    ? current
    : "dust-3d";
}

function populatePresetOptions(names) {
  if (!settingAvatarPreset || !Array.isArray(names) || names.length === 0) return;
  const current = settingAvatarPreset.value;
  settingAvatarPreset.replaceChildren();
  for (const name of names) {
    const opt = document.createElement("option");
    opt.value = name;
    opt.textContent = name.charAt(0).toUpperCase() + name.slice(1);
    settingAvatarPreset.appendChild(opt);
  }
  if (names.includes(current)) settingAvatarPreset.value = current;
  else if (names.includes(avatarPreset)) settingAvatarPreset.value = avatarPreset;
}

// 3D theme: configure the existing sprite player from dust-assets.json.
if (typeof window.dustAPI.getAnimationManifest === "function") {
  window.dustAPI.getAnimationManifest()
    .then((payload) => {
      if (!payload) return;
      avatarSprite.configure(payload.manifest, payload.baseUrl);
      if (activeTheme === "dust-3d") applyAvatarVisual(latestSnapshot);
    })
    .catch(() => {});
}
// Theme list + active theme (pixel manifest). Async — never blocks the UI.
if (typeof window.dustAPI.getThemes === "function") {
  window.dustAPI.getThemes()
    .then((payload) => {
      if (!payload) return;
      const v3 = (payload.themes || []).find((t) => t.id === "dust-v3");
      if (v3) {
        v3Plugin = new window.DustV3ArchitecturePlugin({ masterUrl: v3.masterUrl, engine: uxSettings.dustV3Renderer });
        visualRegistry.register(v3Plugin);
      }
      const pixel = (payload.themes || []).find((t) => t.id === "dust-pixel" && t.manifest);
      if (pixel) {
        pixelTheme = new window.DustAvatarTheme({ id: pixel.id, label: pixel.label, manifest: pixel.manifest, baseUrl: pixel.baseUrl });
        pixelResolver = new window.DustVisualStateResolver(pixelTheme);
        registerPixelVisualPlugin();
        populatePresetOptions(pixelTheme.getAvailableAnimations());
      }
      populateThemeOptions(payload.themes || []);
      switchTheme(payload.activeTheme || "dust-3d");
    })
    .catch(() => {});
}

window.dustAPI.onSnapshot(render);
wireSettingsControls();
window.dustAPI.getSettings().then(applySettings).catch(() => applySettings(DEFAULT_UX_SETTINGS));
render({ state: "Idle", source: "system", message: "Dust is ready", hud: { visible: [] }, bubbles: [] });
