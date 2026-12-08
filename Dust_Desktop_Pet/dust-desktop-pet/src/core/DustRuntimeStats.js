"use strict";

class DustRuntimeStats {
  constructor(options = {}) {
    this.now = typeof options.now === "function" ? options.now : Date.now;
    this.memoryWarningMB = options.memoryWarningMB || 512;
    this.lastCpuUsage = process.cpuUsage();
    this.lastCpuSampleAt = process.hrtime.bigint();
    this.sampleCount = 0;
  }

  sample(snapshot, core, bubbles) {
    const memory = process.memoryUsage();
    const cpuPercent = this.sampleCpuPercent();
    const runtime = snapshot.runtime || {};
    const bubbleStats = bubbles && typeof bubbles.getStats === "function"
      ? bubbles.getStats()
      : { visibleCount: 0, historySize: 0 };
    const rssMB = bytesToMB(memory.rss);
    const suspectedComponent = identifyMemoryComponent(snapshot, bubbleStats);
    this.sampleCount += 1;
    return {
      dustMemoryMB: round(rssMB, 1),
      dustHeapUsedMB: round(bytesToMB(memory.heapUsed), 1),
      dustCpuPercent: round(cpuPercent, 1),
      observerCount: core && typeof core.getObserverCount === "function" ? core.getObserverCount() : 0,
      activeTaskCount: snapshot.activeTaskCount || 0,
      bubbleCount: bubbleStats.visibleCount,
      bubbleHistorySize: bubbleStats.historySize,
      timelineSize: runtime.timelineSize || 0,
      eventCacheSize: runtime.activeEventCacheSize || 0,
      sampleCount: this.sampleCount,
      memoryWarningMB: this.memoryWarningMB,
      memoryThresholdExceeded: rssMB >= this.memoryWarningMB,
      suspectedMemoryComponent: rssMB >= this.memoryWarningMB ? suspectedComponent : "within-threshold",
      sampledAt: this.now(),
    };
  }

  sampleCpuPercent() {
    const now = process.hrtime.bigint();
    const usage = process.cpuUsage();
    const elapsedMicros = Number(now - this.lastCpuSampleAt) / 1000;
    const usedMicros = (usage.user + usage.system)
      - (this.lastCpuUsage.user + this.lastCpuUsage.system);
    this.lastCpuUsage = usage;
    this.lastCpuSampleAt = now;
    if (!Number.isFinite(elapsedMicros) || elapsedMicros <= 0) return 0;
    return Math.max(0, (usedMicros / elapsedMicros) * 100);
  }
}

function identifyMemoryComponent(snapshot, bubbleStats) {
  const runtime = snapshot.runtime || {};
  if ((runtime.timelineSize || 0) >= 900) return "task-timeline";
  if ((runtime.activeEventCacheSize || 0) >= 450) return "event-cache";
  if ((bubbleStats.historySize || 0) >= 45) return "bubble-history";
  return "electron-runtime";
}

function bytesToMB(bytes) {
  return Number(bytes || 0) / 1024 / 1024;
}

function round(value, precision) {
  const factor = 10 ** precision;
  return Math.round(value * factor) / factor;
}

module.exports = {
  DustRuntimeStats,
  identifyMemoryComponent,
};
