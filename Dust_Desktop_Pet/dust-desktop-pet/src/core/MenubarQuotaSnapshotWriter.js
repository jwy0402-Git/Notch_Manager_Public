"use strict";

const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

class MenubarQuotaSnapshotWriter {
  constructor(options = {}) {
    this.now = options.now || Date.now;
    this.filePath = options.filePath
      || path.join(os.homedir(), ".dust", "usage", "menubar-quota.json");
  }

  write(aiUsage = {}) {
    const previous = this.readPrevious();
    const payload = {
      updatedAt: this.now(),
      claude: quotaOf(aiUsage.claude, previous?.claude, this.now()),
      codex: quotaOf(aiUsage.codex),
    };
    fs.mkdirSync(path.dirname(this.filePath), { recursive: true, mode: 0o700 });
    const temporary = `${this.filePath}.${process.pid}.tmp`;
    fs.writeFileSync(temporary, `${JSON.stringify(payload)}\n`, { mode: 0o600 });
    fs.renameSync(temporary, this.filePath);
  }

  readPrevious() {
    try { return JSON.parse(fs.readFileSync(this.filePath, "utf8")); }
    catch (_error) { return null; }
  }
}

function quotaOf(usage, previous, now) {
  const result = {
    fiveHour: usage?.quota?.fiveHour || continuityWindow(previous?.fiveHour, now),
    sevenDay: usage?.quota?.sevenDay || continuityWindow(previous?.sevenDay, now),
  };
  if (now === undefined) return result;
  result.additionalWindows = mergeAdditionalWindows(
    usage?.quota?.additionalWindows,
    previous?.additionalWindows,
    now,
  );
  return result;
}

function continuityWindow(window, now) {
  if (!window || now === undefined) return null;
  if (window.source === "claude-statusline-reset-inferred") return window;
  if (Number.isFinite(window.resetsAt) && window.resetsAt <= now) {
    return {
      ...window, usedPercent: 0, remainingPercent: 100, resetsAt: null,
      stale: true, source: "claude-statusline-reset-inferred",
    };
  }
  return { ...window, stale: true, source: "claude-statusline-last-known" };
}

function mergeAdditionalWindows(current = [], previous = [], now) {
  const currentByID = new Map(current.map((item) => [item.id, item]));
  const previousByID = new Map(previous.map((item) => [item.id, item]));
  const ids = new Set([...currentByID.keys(), ...previousByID.keys()]);
  return [...ids].flatMap((id) => {
    if (currentByID.has(id)) return [currentByID.get(id)];
    const item = previousByID.get(id);
    const window = continuityWindow(item?.window, now);
    return window ? [{ ...item, window }] : [];
  });
}

module.exports = { MenubarQuotaSnapshotWriter };
