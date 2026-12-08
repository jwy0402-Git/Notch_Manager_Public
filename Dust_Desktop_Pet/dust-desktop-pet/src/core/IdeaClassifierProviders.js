"use strict";

const DEFAULT_TIMEOUT_MS = 2500;

class IdeaClassifierProvider {
  constructor(options = {}) {
    this.endpoint = trimSlash(options.endpoint || "");
    this.fetchImpl = options.fetchImpl || globalThis.fetch;
    this.timeoutMs = options.timeoutMs || DEFAULT_TIMEOUT_MS;
  }

  async classify() {
    throw new Error("provider must implement classify()");
  }
}

class OllamaProvider extends IdeaClassifierProvider {
  constructor(options = {}) {
    super({ endpoint: options.endpoint || "http://127.0.0.1:11434", ...options });
    this.provider = "ollama";
  }

  async classify({ model, rawText, ruleResult }) {
    const body = {
      model,
      stream: false,
      format: "json",
      messages: classificationMessages(rawText, ruleResult),
    };
    const json = await postJson(`${this.endpoint}/api/chat`, body, this.fetchImpl, this.timeoutMs);
    return parseClassification(json.message && json.message.content);
  }
}

class OpenAICompatibleProvider extends IdeaClassifierProvider {
  constructor(options = {}) {
    super(options);
    this.provider = options.provider || "openai-compatible";
  }

  async classify({ model, rawText, ruleResult }) {
    const body = {
      model,
      temperature: 0.1,
      messages: classificationMessages(rawText, ruleResult),
      response_format: { type: "json_object" },
    };
    const json = await postJson(`${this.endpoint}/chat/completions`, body, this.fetchImpl, this.timeoutMs);
    return parseClassification(json.choices && json.choices[0] && json.choices[0].message && json.choices[0].message.content);
  }
}

class LMStudioProvider extends OpenAICompatibleProvider {
  constructor(options = {}) {
    super({ endpoint: options.endpoint || "http://127.0.0.1:1234/v1", provider: "lmstudio", ...options });
  }
}

async function discoverLocalModels(options = {}) {
  const fetchImpl = options.fetchImpl || globalThis.fetch;
  const timeoutMs = options.timeoutMs || DEFAULT_TIMEOUT_MS;
  const endpoints = [
    { provider: "ollama", endpoint: "http://127.0.0.1:11434", url: "http://127.0.0.1:11434/api/tags" },
    { provider: "lmstudio", endpoint: "http://127.0.0.1:1234/v1", url: "http://127.0.0.1:1234/v1/models" },
  ];
  if (options.customEndpoint) {
    const endpoint = normalizeOpenAIEndpoint(options.customEndpoint);
    endpoints.push({ provider: "openai-compatible", endpoint, url: `${endpoint}/models` });
  }
  const results = await Promise.all(endpoints.map((endpoint) => discoverEndpoint(endpoint, fetchImpl, timeoutMs)));
  const models = results.flatMap((result) => result.models);
  return {
    providers: results,
    models,
    status: models.length > 0 ? "available" : "unavailable",
    discoveredAt: Date.now(),
  };
}

async function discoverEndpoint(endpoint, fetchImpl, timeoutMs) {
  try {
    const json = await getJson(endpoint.url, fetchImpl, timeoutMs);
    return {
      provider: endpoint.provider,
      endpoint: endpoint.endpoint,
      status: "online",
      models: normalizeModels(endpoint.provider, endpoint.endpoint, json),
    };
  } catch (error) {
    return {
      provider: endpoint.provider,
      endpoint: endpoint.endpoint,
      status: "offline",
      error: error && error.message ? error.message : String(error),
      models: [],
    };
  }
}

function createProvider(settings = {}, options = {}) {
  const provider = settings.ideaProvider || "auto";
  const endpoint = provider === "openai-compatible"
    ? normalizeOpenAIEndpoint(settings.ideaCustomEndpoint || "")
    : "";
  const common = { fetchImpl: options.fetchImpl, timeoutMs: options.timeoutMs };
  if (provider === "ollama") return new OllamaProvider(common);
  if (provider === "lmstudio") return new LMStudioProvider(common);
  if (provider === "openai-compatible" && endpoint) return new OpenAICompatibleProvider({ endpoint, ...common });
  return null;
}

function normalizeModels(provider, endpoint, json) {
  if (provider === "ollama") {
    return (Array.isArray(json.models) ? json.models : []).map((model) => ({
      provider,
      endpoint,
      id: model.name,
      name: model.name,
      contextSize: model.details && model.details.context_length ? model.details.context_length : null,
      status: "available",
    })).filter((model) => model.id);
  }
  return (Array.isArray(json.data) ? json.data : []).map((model) => ({
    provider,
    endpoint,
    id: model.id,
    name: model.id,
    contextSize: model.context_length || model.contextSize || null,
    status: "available",
  })).filter((model) => model.id);
}

function classificationMessages(rawText, ruleResult) {
  return [
    {
      role: "system",
      content: [
        "Classify a short captured idea and compress it for a dashboard card.",
        "Return strict JSON with project, category, summary, priority, tags, suggestedNextStep, reason, confidence, projectConfidence.",
        "summary rules: one sentence, one line, no bullets, no newline, do not copy the raw note, max 80 visible characters, preserve the user's core intent.",
      ].join(" "),
    },
    {
      role: "user",
      content: JSON.stringify({
        rawIdea: rawText,
        ruleBasedDraft: ruleResult,
        summaryContract: "If the raw idea has multiple lines, compress it into one short line for quick scanning.",
      }),
    },
  ];
}

function parseClassification(content) {
  if (!content || typeof content !== "string") throw new Error("empty classification response");
  const match = content.match(/\{[\s\S]*\}/);
  const json = JSON.parse(match ? match[0] : content);
  return {
    project: clean(json.project, 80),
    category: clean(json.category, 80),
    summary: cleanSummary(json.summary, 100),
    priority: clean(json.priority, 40),
    tags: Array.isArray(json.tags) ? json.tags.map((tag) => clean(String(tag), 32)).filter(Boolean).slice(0, 8) : [],
    suggestedNextStep: clean(json.suggestedNextStep, 220),
    reason: clean(json.reason, 320),
    confidence: clamp(Number(json.confidence), 0, 1, 0),
    projectConfidence: clamp(Number(json.projectConfidence), 0, 1, 0),
  };
}

async function getJson(url, fetchImpl, timeoutMs) {
  const response = await fetchWithTimeout(url, { method: "GET" }, fetchImpl, timeoutMs);
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  return response.json();
}

async function postJson(url, body, fetchImpl, timeoutMs) {
  const response = await fetchWithTimeout(url, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(body),
  }, fetchImpl, timeoutMs);
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  return response.json();
}

async function fetchWithTimeout(url, options, fetchImpl, timeoutMs) {
  if (typeof fetchImpl !== "function") throw new Error("fetch unavailable");
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    return await fetchImpl(url, { ...options, signal: controller.signal });
  } finally {
    clearTimeout(timer);
  }
}

function normalizeOpenAIEndpoint(endpoint) {
  const base = trimSlash(endpoint);
  if (!base) return "";
  return base.endsWith("/v1") ? base : `${base}/v1`;
}

function trimSlash(value) {
  return String(value || "").trim().replace(/\/+$/g, "");
}

function clean(value, maxLength) {
  if (typeof value !== "string") return "";
  const text = value.replace(/\s+/g, " ").trim();
  return text.length > maxLength ? text.slice(0, maxLength) : text;
}

function cleanSummary(value, maxLength) {
  if (typeof value !== "string") return "";
  const text = value
    .replace(/\r\n/g, "\n")
    .replace(/\r/g, "\n")
    .split("\n")
    .map((line) => line.replace(/^\s*[-*•]\s*/g, "").trim())
    .filter(Boolean)
    .join(" - ")
    .replace(/\s+/g, " ")
    .trim();
  return text.length > maxLength ? text.slice(0, maxLength).trim() : text;
}

function clamp(value, min, max, fallback) {
  if (!Number.isFinite(value)) return fallback;
  return Math.min(max, Math.max(min, value));
}

module.exports = {
  IdeaClassifierProvider,
  OllamaProvider,
  LMStudioProvider,
  OpenAICompatibleProvider,
  discoverLocalModels,
  createProvider,
  parseClassification,
  normalizeOpenAIEndpoint,
};
