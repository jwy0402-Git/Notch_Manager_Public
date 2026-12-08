"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");

const SEEDED_PROJECTS = Object.freeze(["Notch_Manager", "Dust_Desktop_Pet", "Investment_AI", "Music Tool", "Cortex_AI"]);

class IdeaProjectDetector {
  constructor(options = {}) {
    this.desktopDir = options.desktopDir || path.join(os.homedir(), "Desktop");
    this.seededProjects = options.seededProjects || SEEDED_PROJECTS;
  }

  listProjects() {
    const discovered = discoverDesktopProjects(this.desktopDir);
    return unique([...discovered, ...this.seededProjects]);
  }

  detect(rawText, correctionMemory = null) {
    const text = String(rawText || "").toLowerCase();
    const projects = this.listProjects();
    const boosts = correctionMemory && typeof correctionMemory.projectBoosts === "function"
      ? correctionMemory.projectBoosts(rawText)
      : new Map();
    let best = { project: projects[0] || "General", confidence: 0.18, reason: "default project candidate" };
    for (const project of projects) {
      const score = scoreProject(project, text) + ((boosts.get(project) || 0) * 0.35);
      if (score > best.confidence) best = { project, confidence: Math.min(0.96, score), reason: "keyword and correction memory match" };
    }
    return best;
  }
}

function discoverDesktopProjects(desktopDir) {
  let entries = [];
  try {
    entries = fs.readdirSync(desktopDir, { withFileTypes: true });
  } catch (_error) {
    return [];
  }
  return entries
    .filter((entry) => entry.isDirectory() && !entry.name.startsWith("."))
    .map((entry) => entry.name)
    .filter((name) => /(_AI|Manager|Tool|Pet|Dust|Cortex|Investment|Music)/i.test(name))
    .slice(0, 24);
}

function scoreProject(project, text) {
  const normalized = project.toLowerCase();
  const compact = normalized.replace(/[_\s-]+/g, "");
  if (text.includes(normalized) || text.includes(compact)) return 0.92;
  if (/dust|avatar|approval|badge|bubble|observer|codex|claude/.test(text) && /dust|notch/i.test(project)) return project.includes("Dust") ? 0.82 : 0.65;
  if (/notch|screenshot|workspace|display|camera|timer/.test(text) && /notch/i.test(project)) return 0.78;
  if (/invest|market|sentiment|trading|stock|portfolio/.test(text) && /investment/i.test(project)) return 0.82;
  if (/music|youtube music|audio|song|playlist/.test(text) && /music/i.test(project)) return 0.78;
  if (/cortex|agent|memory|orchestr/.test(text) && /cortex/i.test(project)) return 0.8;
  if (/youtube|upload|metadata|automation/.test(text) && /notch|music/i.test(project)) return 0.54;
  return 0;
}

function unique(values) {
  return Array.from(new Set(values.filter(Boolean)));
}

module.exports = {
  IdeaProjectDetector,
  SEEDED_PROJECTS,
};
