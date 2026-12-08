"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { EventEmitter } = require("node:events");
const {
  DustAvatarPresence,
  avatarEnabledFromEnv,
  AVATAR_ENABLED_ENV_KEY,
} = require("../src/runtime/DustAvatarPresence");
const { DustCore } = require("../src/core/DustCore");
const { DustAvatarWindow } = require("../src/window/DustAvatarWindow");
const { CodexObserver } = require("../src/observers/CodexObserver");

function fakeRuntime() {
  const calls = [];
  const window = { id: "win" };
  return {
    calls,
    window,
    avatarWindow: {
      create: () => { calls.push("create"); return window; },
      destroy: () => calls.push("destroy"),
    },
    core: {
      start: () => calls.push("core.start"),
      pauseObservers: () => calls.push("core.pause"),
    },
  };
}

test("avatarEnabledFromEnv treats only an explicit '0' as Off", () => {
  assert.equal(AVATAR_ENABLED_ENV_KEY, "DUST_AVATAR_ENABLED");
  assert.equal(avatarEnabledFromEnv({}), true);
  assert.equal(avatarEnabledFromEnv({ DUST_AVATAR_ENABLED: "1" }), true);
  assert.equal(avatarEnabledFromEnv({ DUST_AVATAR_ENABLED: "0" }), false);
});

test("starting Off creates no window and starts no observers", () => {
  const rt = fakeRuntime();
  const presence = new DustAvatarPresence({ ...rt, enabled: false });
  presence.start();
  assert.deepEqual(rt.calls, []);
  assert.equal(presence.enabled, false);
});

test("starting On creates the window, starts observers and reports the window", () => {
  const rt = fakeRuntime();
  const shown = [];
  const presence = new DustAvatarPresence({ ...rt, enabled: true, onShown: (w) => shown.push(w) });
  presence.start();
  assert.deepEqual(rt.calls, ["create", "core.start"]);
  assert.deepEqual(shown, [rt.window]);
});

test("setEnabled toggles avatar-only work and ignores repeats", () => {
  const rt = fakeRuntime();
  let hidden = 0;
  const presence = new DustAvatarPresence({ ...rt, enabled: true, onHidden: () => { hidden += 1; } });

  assert.equal(presence.setEnabled(false), true);
  assert.equal(presence.setEnabled(false), false);
  assert.deepEqual(rt.calls, ["destroy", "core.pause"]);
  assert.equal(hidden, 1);

  assert.equal(presence.setEnabled(true), true);
  assert.equal(presence.setEnabled(true), false);
  assert.deepEqual(rt.calls, ["destroy", "core.pause", "create", "core.start"]);
  assert.equal(presence.enabled, true);
});

test("DustCore.pauseObservers stops polling but can resume, unlike stop()", () => {
  const core = new DustCore();
  const log = [];
  core.registerObserver({ start: () => log.push("start"), stop: () => log.push("stop") });

  core.pauseObservers(); // not started yet → no-op
  core.start();
  core.pauseObservers();
  core.pauseObservers(); // already paused → no-op
  core.start();
  assert.deepEqual(log, ["start", "stop", "start"]);

  // 상태 머신이 살아 있어야 재개 후에도 이벤트를 처리한다.
  let snapshots = 0;
  core.on("snapshot", () => { snapshots += 1; });
  core.apply({ type: "dust.event", source: "notch", state: "Idle", message: "ok", timestamp: Date.now() });
  assert.ok(snapshots >= 1);
  core.stop();
});

function stubBrowserWindow(bounds) {
  const win = { destroyed: false };
  win.isDestroyed = () => win.destroyed;
  win.getBounds = () => bounds;
  win.destroy = () => { win.destroyed = true; };
  return win;
}

test("DustAvatarWindow keeps a single screen listener set and removes it on destroy", () => {
  const screen = new EventEmitter();
  const dw = new DustAvatarWindow({ screen });

  dw.attachScreenListeners();
  dw.attachScreenListeners(); // create()가 반복돼도 누적되지 않는다
  assert.equal(screen.listenerCount("display-metrics-changed"), 1);
  assert.equal(screen.listenerCount("display-added"), 1);
  assert.equal(screen.listenerCount("display-removed"), 1);

  dw.window = stubBrowserWindow({ x: 10, y: 20, width: 96, height: 96 });
  dw.destroy();
  assert.equal(screen.listenerCount("display-metrics-changed"), 0);
  assert.equal(screen.listenerCount("display-added"), 0);
  assert.equal(screen.listenerCount("display-removed"), 0);
  assert.equal(dw.window, null);
});

test("DustAvatarWindow.destroy remembers the collapsed position for the next create", () => {
  const dw = new DustAvatarWindow({ screen: new EventEmitter() });
  const win = stubBrowserWindow({ x: 500, y: 300, width: 320, height: 460 });
  dw.window = win;
  dw.expanded = true;
  dw.collapsedBounds = { x: 700, y: 600, width: 96, height: 96 };
  dw.mouseIgnore = true;

  dw.destroy();

  assert.equal(win.destroyed, true);
  assert.deepEqual(dw.bounds, { x: 700, y: 600, width: 96, height: 96 });
  assert.equal(dw.expanded, false);
  assert.equal(dw.collapsedBounds, null);
  assert.equal(dw.mouseIgnore, false);
  assert.doesNotThrow(() => dw.destroy()); // 두 번째 호출은 no-op
});

test("CodexObserver resumes session tail and rotation rescans after a pause", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "codex-resume-"));
  const sub = path.join(dir, "2026", "09");
  fs.mkdirSync(sub, { recursive: true });
  fs.writeFileSync(path.join(sub, "rollout-a.jsonl"), "{}\n");
  const obs = new CodexObserver({ enableProbe: false, useSessions: true, sessionsDir: dir });
  try {
    obs.start(() => {});
    assert.ok(obs.rescanTimer, "rescan timer runs after first start");
    assert.ok(obs.tail.timer, "tail runs after first start");

    obs.stop();
    assert.equal(obs.rescanTimer, null);
    assert.equal(obs.tail.timer, null);

    obs.start(() => {});
    assert.ok(obs.rescanTimer, "rescan timer restored after resume");
    assert.ok(obs.tail.timer, "tail restored after resume");
  } finally {
    obs.stop();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
