"use strict";

const { IdeaProjectDetector } = require("./IdeaProjectDetector");

class RuleBasedIdeaClassifier {
  constructor(options = {}) {
    this.projectDetector = options.projectDetector || new IdeaProjectDetector(options);
    this.correctionMemory = options.correctionMemory || null;
  }

  classify(input = {}) {
    const rawText = clean(input.rawText || input.text, 1800);
    const project = this.projectDetector.detect(rawText, this.correctionMemory);
    const category = detectCategory(rawText);
    const tags = detectTags(rawText, project.project, category);
    return {
      project: project.project,
      category,
      summary: summarize(rawText, project.project, category),
      priority: detectPriority(rawText),
      tags,
      suggestedNextStep: nextStep(rawText, category),
      reason: project.reason || "rule-based keyword classification",
      confidence: clamp(project.confidence + categoryConfidence(category), 0.18, 0.94),
      projectConfidence: project.confidence,
    };
  }
}

function detectCategory(text) {
  const lower = text.toLowerCase();
  if (/bug|fix|error|failed|failure|crash|regression/.test(lower)) return "Bug Fix";
  if (/ui|ux|badge|button|card|screen|visual|layout|distance|spacing/.test(lower)) return "UI/UX";
  if (/automation|upload|metadata|pipeline|workflow|script/.test(lower)) return "Automation";
  if (/approval|permission|hook|observer|visibility|codex|claude/.test(lower)) return "AI Workflow";
  if (/invest|market|sentiment|portfolio/.test(lower)) return "Analysis";
  return "Idea";
}

function detectPriority(text) {
  const lower = text.toLowerCase();
  if (/urgent|critical|broken|block|crash/.test(lower)) return "Critical";
  if (/need|should|approval|failed|fix/.test(lower)) return "Attention Needed";
  if (/improve|bigger|automation|add|create/.test(lower)) return "Action Recommended";
  return "Informational";
}

function detectTags(text, project, category) {
  const lower = text.toLowerCase();
  const tags = [slug(project), slug(category)];
  const keywords = ["approval", "badge", "youtube", "upload", "metadata", "automation", "node", "distance", "dust", "codex", "claude"];
  for (const keyword of keywords) if (lower.includes(keyword)) tags.push(keyword);
  return Array.from(new Set(tags.filter(Boolean))).slice(0, 8);
}

function summarize(text, project, category) {
  const trimmed = clean(text, 180);
  if (!trimmed) return "Untitled idea";
  if (trimmed.length <= 42) return `${project}: ${expandShortNote(trimmed, category)}`;
  return compactSummary(text, category);
}

function expandShortNote(text, category) {
  if (/node distance/i.test(text)) return "Increase node spacing";
  if (/approval badge/i.test(text)) return "Add approval status badge";
  if (/youtube upload/i.test(text)) return "Automate YouTube upload flow";
  return `${category} - ${text}`;
}

function nextStep(text, category) {
  if (category === "UI/UX") return "Define the target screen and expected visual state, then create a small UI task.";
  if (category === "Automation") return "Write the desired input, output, and trigger conditions before implementation.";
  if (category === "AI Workflow") return "Identify the source event and the action Dust should recommend.";
  if (category === "Bug Fix") return "Reproduce the issue and capture the failing state before changing code.";
  return "Clarify the desired outcome and move it to the handoff queue when ready.";
}

function categoryConfidence(category) {
  return category === "Idea" ? 0 : 0.08;
}

function compactSummary(text, category) {
  const lines = String(text || "")
    .replace(/\r\n/g, "\n")
    .replace(/\r/g, "\n")
    .split("\n")
    .map((line) => line.replace(/^\s*[-*•]\s*/g, "").trim())
    .filter(Boolean);
  const base = lines.length > 1 ? lines.join(" · ") : clean(text, 100);
  const compacted = base
    .replace(/\b(please|need to|should|해야\s*함|필요\s*함)\b/gi, "")
    .replace(/\s+/g, " ")
    .trim();
  const summary = compacted || `${category} idea`;
  return summary.length <= 86 ? summary : `${summary.slice(0, 85).trim()}…`;
}

function slug(value) {
  return String(value || "").toLowerCase().replace(/[^a-z0-9가-힣]+/g, "-").replace(/^-|-$/g, "");
}

function clean(value, maxLength) {
  if (typeof value !== "string") return "";
  const text = value.replace(/\s+/g, " ").trim();
  return text.length > maxLength ? text.slice(0, maxLength) : text;
}

function clamp(value, min, max) {
  return Math.min(max, Math.max(min, value));
}

module.exports = {
  RuleBasedIdeaClassifier,
  detectCategory,
  detectPriority,
};
