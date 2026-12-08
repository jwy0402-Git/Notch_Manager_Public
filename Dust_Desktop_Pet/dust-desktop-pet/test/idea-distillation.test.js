"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { DustIdeaCapture } = require("../src/core/DustIdeaCapture");
const { IdeaCorrectionMemory } = require("../src/core/IdeaCorrectionMemory");
const { IdeaDistillationEngine } = require("../src/core/IdeaDistillationEngine");
const { IdeaProjectDetector } = require("../src/core/IdeaProjectDetector");
const { RuleBasedIdeaClassifier } = require("../src/core/RuleBasedIdeaClassifier");
const { discoverLocalModels, parseClassification } = require("../src/core/IdeaClassifierProviders");

test("DustIdeaCapture stores raw idea and structured classification separately", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "dust-distill-store-"));
  const file = path.join(dir, "ideas.json");
  const store = new DustIdeaCapture({ path: file, now: () => 1000 }).load();
  const idea = store.capture({ text: "approval badge" });
  store.updateClassification(idea.id, {
    structured: { project: "Dust_Desktop_Pet", summary: "Add approval status badge", confidence: 0.8 },
    provider: "rules",
  });
  const restoredIdea = new DustIdeaCapture({ path: file }).load().summary().ideas[0];
  assert.equal(restoredIdea.rawText, "approval badge");
  assert.equal(restoredIdea.text, "approval badge");
  assert.equal(restoredIdea.structured.summary, "Add approval status badge");
  fs.rmSync(dir, { recursive: true, force: true });
});

test("DustIdeaCapture can hard delete a captured idea", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "dust-idea-delete-"));
  const file = path.join(dir, "ideas.json");
  const store = new DustIdeaCapture({ path: file, now: () => 1200 }).load();
  const idea = store.capture({ text: "mistyped note" });
  assert.equal(store.delete(idea.id), true);
  assert.equal(new DustIdeaCapture({ path: file }).load().summary().totalCount, 0);
  fs.rmSync(dir, { recursive: true, force: true });
});

test("RuleBasedIdeaClassifier distills short notes without an LLM", () => {
  const classifier = new RuleBasedIdeaClassifier({
    projectDetector: new IdeaProjectDetector({ desktopDir: "/missing", seededProjects: ["Notch_Manager", "Dust_Desktop_Pet"] }),
  });
  const result = classifier.classify({ rawText: "node distance bigger" });
  assert.equal(result.category, "UI/UX");
  assert.match(result.summary, /Increase node spacing/);
  assert.equal(result.priority, "Action Recommended");
});

test("RuleBasedIdeaClassifier compresses multiline notes into one summary line", () => {
  const classifier = new RuleBasedIdeaClassifier({
    projectDetector: new IdeaProjectDetector({ desktopDir: "/missing", seededProjects: ["Dust_Desktop_Pet"] }),
  });
  const result = classifier.classify({
    rawText: "Capture cards repeat raw note\n- summarize saved ideas in one line\n- keep raw note collapsed",
  });
  assert.equal(result.summary.includes("\n"), false);
  assert.ok(result.summary.length <= 100);
  assert.notEqual(result.summary, "Capture cards repeat raw note - summarize saved ideas in one line - keep raw note collapsed");
});

test("correction memory boosts future project ranking", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "dust-corrections-"));
  const memory = new IdeaCorrectionMemory({ path: path.join(dir, "corrections.json") }).load();
  memory.record({ rawText: "youtube upload automation", suggestedProject: "Music Tool", correctedProject: "Dust_Desktop_Pet" });
  const classifier = new RuleBasedIdeaClassifier({
    projectDetector: new IdeaProjectDetector({ desktopDir: "/missing", seededProjects: ["Music Tool", "Dust_Desktop_Pet"] }),
    correctionMemory: memory,
  });
  assert.equal(classifier.classify({ rawText: "youtube upload automation metadata" }).project, "Dust_Desktop_Pet");
  fs.rmSync(dir, { recursive: true, force: true });
});

test("discoverLocalModels normalizes Ollama and OpenAI-compatible endpoints", async () => {
  const fetchImpl = async (url) => ({
    ok: true,
    status: 200,
    json: async () => (String(url).includes("/api/tags")
      ? { models: [{ name: "llama3.2:latest", details: { context_length: 8192 } }] }
      : { data: [{ id: "local-model" }] }),
  });
  const result = await discoverLocalModels({ fetchImpl, customEndpoint: "http://127.0.0.1:4321", timeoutMs: 50 });
  assert.equal(result.status, "available");
  assert.equal(result.models.length, 3);
  assert.equal(result.models[0].provider, "ollama");
});

test("parseClassification accepts strict JSON model output", () => {
  const parsed = parseClassification(JSON.stringify({
    project: "Dust_Desktop_Pet",
    category: "AI Workflow",
    summary: "Improve approval workflow",
    priority: "Attention Needed",
    tags: ["approval"],
    suggestedNextStep: "Define approval states",
    reason: "explicit approval keyword",
    confidence: 0.91,
    projectConfidence: 0.84,
  }));
  assert.equal(parsed.project, "Dust_Desktop_Pet");
  assert.equal(parsed.tags[0], "approval");
});

test("parseClassification normalizes model summaries to one compact line", () => {
  const parsed = parseClassification(JSON.stringify({
    project: "Dust_Desktop_Pet",
    category: "UI/UX",
    summary: "Improve capture cards\n- show one line\n- keep raw note folded",
    priority: "Action Recommended",
    tags: ["capture"],
    suggestedNextStep: "Patch renderer",
    reason: "summary includes bullets",
    confidence: 0.82,
    projectConfidence: 0.71,
  }));
  assert.equal(parsed.summary.includes("\n"), false);
  assert.ok(parsed.summary.length <= 100);
  assert.equal(parsed.summary, "Improve capture cards - show one line - keep raw note folded");
});

test("IdeaDistillationEngine classifies asynchronously and preserves capture responsiveness", async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "dust-engine-"));
  const store = new DustIdeaCapture({ path: path.join(dir, "ideas.json") }).load();
  const memory = new IdeaCorrectionMemory({ path: path.join(dir, "corrections.json") }).load();
  let updates = 0;
  const engine = new IdeaDistillationEngine({
    ideaStore: store,
    correctionMemory: memory,
    projectDetector: new IdeaProjectDetector({ desktopDir: "/missing", seededProjects: ["Dust_Desktop_Pet"] }),
    settingsProvider: () => ({ ideaClassificationEnabled: true, ideaAutoClassification: true, ideaProvider: "auto", ideaModel: "" }),
    onUpdate: () => { updates += 1; },
    timeoutMs: 3000,
  });
  const started = Date.now();
  const idea = store.capture({ text: "dust approval badge" });
  engine.enqueue(idea.id);
  assert.ok(Date.now() - started < 100);
  await waitFor(() => store.find(idea.id).state === "classified");
  assert.equal(store.find(idea.id).rawText, "dust approval badge");
  assert.equal(store.find(idea.id).structured.project, "Dust_Desktop_Pet");
  assert.ok(updates > 0);
  fs.rmSync(dir, { recursive: true, force: true });
});

async function waitFor(predicate, timeoutMs = 2500) {
  const started = Date.now();
  while (Date.now() - started < timeoutMs) {
    if (predicate()) return;
    await new Promise((resolve) => setTimeout(resolve, 25));
  }
  throw new Error("condition timed out");
}
