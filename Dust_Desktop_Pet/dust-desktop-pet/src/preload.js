"use strict";

const { contextBridge, ipcRenderer } = require("electron");

contextBridge.exposeInMainWorld("dustAPI", {
  onSnapshot(callback) {
    ipcRenderer.on("dust:snapshot", (_event, snapshot) => callback(snapshot));
  },
  dispatchAction(action, context) {
    return ipcRenderer.invoke("dust:action", action, context || {});
  },
  // 아바타 우클릭 시 네이티브 컨텍스트 메뉴를 띄운다.
  showMenu() {
    return ipcRenderer.invoke("dust:menu");
  },
  // 대시보드 열림/닫힘에 맞춰 윈도우 크기를 조절한다.
  setExpanded(expanded) {
    return ipcRenderer.invoke("dust:expand", expanded === true);
  },
  setSummaryHeight(height) {
    return ipcRenderer.invoke("dust:summary-size", Number(height) || 0);
  },
  dragAvatar(phase, point, startPoint) {
    ipcRenderer.send("dust:avatar-drag", { phase, point, startPoint });
  },
  // 투명 영역은 클릭을 뒤 앱으로 통과시키고, 아바타/대시보드 위에서만 클릭을 받는다.
  setMouseIgnore(ignore) {
    ipcRenderer.send("dust:mouse-ignore", ignore === true);
  },
  dismissBubble(id) {
    return ipcRenderer.invoke("dust:bubble:dismiss", id);
  },
  inbox(action, payload) {
    return ipcRenderer.invoke("dust:inbox", action, payload || {});
  },
  idea(action, payload) {
    return ipcRenderer.invoke("dust:idea", action, payload || {});
  },
  queue(action, payload) {
    return ipcRenderer.invoke("dust:queue", action, payload || {});
  },
  classification(action, payload) {
    return ipcRenderer.invoke("dust:classification", action, payload || {});
  },
  clipboard() {
    return ipcRenderer.invoke("dust:clipboard");
  },
  getAnimationManifest() {
    return ipcRenderer.invoke("dust:animation:manifest");
  },
  getThemes() {
    return ipcRenderer.invoke("dust:themes");
  },
  getSettings() {
    return ipcRenderer.invoke("dust:settings:get");
  },
  updateSettings(patch) {
    return ipcRenderer.invoke("dust:settings:update", patch || {});
  },
  onSettings(callback) {
    ipcRenderer.on("dust:settings", (_event, settings) => callback(settings));
  },
  onPresence(callback) {
    ipcRenderer.on("dust:presence", (_event, payload) => callback(payload));
  },
  onLayout(callback) {
    ipcRenderer.on("dust:layout", (_event, payload) => callback(payload));
  },
  // 메인 → 렌더러 UI 명령(openDashboard/openSettings 등).
  onUI(callback) {
    ipcRenderer.on("dust:ui", (_event, payload) => callback(payload));
  },
  // Claude Code 훅 관리 (status/install/uninstall) — 사용자 트리거.
  hooks(action) {
    return ipcRenderer.invoke("dust:hooks", action || "status");
  },
});
