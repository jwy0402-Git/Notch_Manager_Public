"use strict";

(function quotaViewModelModule(root, factory) {
  const api = factory();
  if (typeof module === "object" && module.exports) module.exports = api;
  if (root) root.DustQuotaViewModel = api;
})(typeof window !== "undefined" ? window : globalThis, () => {
  function validWindow(windowQuota) {
    return windowQuota && Number.isFinite(windowQuota.remainingPercent);
  }

  function weeklyQuotaWindows(quota) {
    if (!quota || typeof quota !== "object") return [];
    const windows = [];
    if (validWindow(quota.sevenDay)) {
      windows.push({ id: "all-models", label: "All models", window: quota.sevenDay });
    }
    for (const item of Array.isArray(quota.additionalWindows) ? quota.additionalWindows : []) {
      if (!item || !validWindow(item.window)) continue;
      windows.push({
        id: String(item.id || item.label || `model-${windows.length}`),
        label: String(item.label || "Model"),
        window: item.window,
      });
    }
    return windows;
  }

  function representativeWeeklyQuota(windows) {
    const valid = Array.isArray(windows) ? windows.filter((item) => validWindow(item?.window)) : [];
    if (valid.length === 0) return null;
    const fresh = valid.filter((item) => item.window.stale !== true);
    const candidates = fresh.length > 0 ? fresh : valid;
    return candidates.reduce((lowest, item) => (
      item.window.remainingPercent < lowest.window.remainingPercent ? item : lowest
    ));
  }

  return { weeklyQuotaWindows, representativeWeeklyQuota };
});
