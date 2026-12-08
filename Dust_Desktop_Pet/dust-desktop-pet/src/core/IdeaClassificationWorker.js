"use strict";

const { parentPort } = require("worker_threads");
const { RuleBasedIdeaClassifier } = require("./RuleBasedIdeaClassifier");
const { IdeaProjectDetector } = require("./IdeaProjectDetector");
const { createProvider } = require("./IdeaClassifierProviders");

parentPort.on("message", async (message) => {
  const startedAt = Date.now();
  try {
    const result = await classify(message || {});
    parentPort.postMessage({
      ok: true,
      id: message.id,
      result: {
        ...result,
        durationMs: Date.now() - startedAt,
      },
    });
  } catch (error) {
    parentPort.postMessage({
      ok: false,
      id: message && message.id,
      error: error && error.message ? error.message : String(error),
      durationMs: Date.now() - startedAt,
    });
  }
});

async function classify(message) {
  const settings = message.settings || {};
  const ruleClassifier = new RuleBasedIdeaClassifier({
    projectDetector: new IdeaProjectDetector({ desktopDir: message.desktopDir, seededProjects: message.projects }),
    correctionMemory: correctionMemoryAdapter(message.corrections || []),
  });
  const ruleResult = ruleClassifier.classify({ rawText: message.rawText });
  if (!settings.ideaClassificationEnabled) {
    return { structured: ruleResult, provider: "rules", model: "", status: "complete", state: "classified" };
  }
  const provider = createProvider(settings);
  const model = settings.ideaModel || "";
  if (!provider || !model) {
    return { structured: ruleResult, provider: "rules", model: "", status: "complete", state: "classified" };
  }
  try {
    const llmResult = await provider.classify({ model, rawText: message.rawText, ruleResult });
    return {
      structured: mergeClassification(ruleResult, llmResult),
      provider: provider.provider,
      model,
      status: "complete",
      state: "classified",
    };
  } catch (error) {
    return {
      structured: ruleResult,
      provider: "rules",
      model: "",
      status: "fallback",
      state: "needs_review",
      error: error && error.message ? error.message : String(error),
    };
  }
}

function correctionMemoryAdapter(corrections) {
  return {
    projectBoosts(rawText) {
      const tokens = tokenize(rawText);
      const boosts = new Map();
      for (const correction of corrections) {
        const overlap = tokenOverlap(tokens, tokenize(correction.rawText));
        if (overlap > 0) boosts.set(correction.correctedProject, (boosts.get(correction.correctedProject) || 0) + overlap);
      }
      return boosts;
    },
  };
}

function mergeClassification(ruleResult, llmResult) {
  return {
    ...ruleResult,
    ...Object.fromEntries(Object.entries(llmResult || {}).filter(([, value]) => {
      if (Array.isArray(value)) return value.length > 0;
      return value !== "" && value !== null && value !== undefined;
    })),
    tags: Array.from(new Set([...(ruleResult.tags || []), ...((llmResult && llmResult.tags) || [])])).slice(0, 8),
    confidence: Math.max(Number(ruleResult.confidence) || 0, Number(llmResult && llmResult.confidence) || 0),
    projectConfidence: Math.max(Number(ruleResult.projectConfidence) || 0, Number(llmResult && llmResult.projectConfidence) || 0),
  };
}

function tokenize(text) {
  return new Set(String(text || "").toLowerCase().split(/[^a-z0-9가-힣_]+/).filter((token) => token.length >= 2));
}

function tokenOverlap(left, right) {
  let count = 0;
  for (const token of left) if (right.has(token)) count += 1;
  return count;
}
