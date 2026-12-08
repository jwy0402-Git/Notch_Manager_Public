"use strict";

const path = require("path");
const os = require("os");
const { Worker } = require("worker_threads");
const { RuleBasedIdeaClassifier } = require("./RuleBasedIdeaClassifier");
const { IdeaProjectDetector } = require("./IdeaProjectDetector");

class IdeaDistillationEngine {
  constructor(options = {}) {
    this.ideaStore = options.ideaStore;
    this.correctionMemory = options.correctionMemory;
    this.settingsProvider = options.settingsProvider || (() => ({}));
    this.projectDetector = options.projectDetector || new IdeaProjectDetector();
    this.workerPath = options.workerPath || path.join(__dirname, "IdeaClassificationWorker.js");
    this.onUpdate = options.onUpdate || (() => {});
    this.timeoutMs = options.timeoutMs || 15000;
    this.queue = [];
    this.active = null;
  }

  enqueue(id) {
    if (!id || this.queue.includes(id) || (this.active && this.active.id === id)) return;
    const idea = this.ideaStore.find(id);
    if (!idea || idea.state === "archived") return;
    this.ideaStore.update(id, {
      state: "pending_classification",
      classification: { status: "queued", queuedAt: Date.now() },
    });
    this.queue.push(id);
    setImmediate(() => this.pump());
  }

  reprocessAll() {
    const ideas = this.ideaStore.summary().ideas.filter((idea) => idea.state !== "archived");
    for (const idea of ideas) this.enqueue(idea.id);
    return this.stats();
  }

  stats() {
    return {
      pendingCount: this.queue.length,
      activeIdeaId: this.active ? this.active.id : null,
      status: this.active ? "classifying" : (this.queue.length > 0 ? "queued" : "idle"),
    };
  }

  pump() {
    if (this.active || this.queue.length === 0) return;
    const id = this.queue.shift();
    const idea = this.ideaStore.find(id);
    if (!idea || idea.state === "archived") return this.pump();
    const settings = this.settingsProvider();
    if (settings.ideaAutoClassification === false) {
      this.applyRuleOnly(idea);
      return this.pump();
    }
    this.runWorker(idea, settings);
  }

  applyRuleOnly(idea) {
    const classifier = new RuleBasedIdeaClassifier({
      projectDetector: this.projectDetector,
      correctionMemory: this.correctionMemory,
    });
    const structured = classifier.classify({ rawText: idea.rawText });
    this.ideaStore.updateClassification(idea.id, {
      structured,
      provider: "rules",
      status: "complete",
      state: "classified",
    });
    this.onUpdate();
  }

  runWorker(idea, settings) {
    const worker = new Worker(this.workerPath);
    const timer = setTimeout(() => {
      worker.terminate();
      this.active = null;
      this.applyRuleOnly(idea);
      this.pump();
    }, this.timeoutMs);
    this.active = { id: idea.id, worker, startedAt: Date.now() };
    this.ideaStore.update(idea.id, {
      classification: { status: "running", startedAt: Date.now() },
    });
    worker.once("message", (message) => {
      clearTimeout(timer);
      worker.terminate();
      this.active = null;
      if (message.ok) {
        this.ideaStore.updateClassification(idea.id, message.result);
      } else {
        this.ideaStore.markClassificationFailed(idea.id, message.error);
      }
      this.onUpdate();
      this.pump();
    });
    worker.once("error", (error) => {
      clearTimeout(timer);
      worker.terminate();
      this.active = null;
      this.ideaStore.markClassificationFailed(idea.id, error);
      this.onUpdate();
      this.pump();
    });
    worker.postMessage({
      id: idea.id,
      rawText: idea.rawText,
      settings,
      desktopDir: path.join(os.homedir(), "Desktop"),
      projects: this.projectDetector.listProjects(),
      corrections: this.correctionMemory.summary().corrections,
    });
  }
}

module.exports = {
  IdeaDistillationEngine,
};
