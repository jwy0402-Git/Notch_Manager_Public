"use strict";

const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

const DAY_MS = 24 * 60 * 60 * 1000;

class ClaudeUsageFileSource {
  constructor(options = {}) {
    this.directory = options.directory || path.join(os.homedir(), ".dust", "usage", "claude");
    this.now = options.now || Date.now;
    this.retentionMs = options.retentionMs || DAY_MS;
  }

  read() {
    let names = [];
    try { names = fs.readdirSync(this.directory); } catch (_error) { return { claude: [] }; }
    const cutoff = this.now() - this.retentionMs;
    const sessions = names.filter((name) => name.endsWith(".json")).map((name) => {
      try {
        const value = JSON.parse(fs.readFileSync(path.join(this.directory, name), "utf8"));
        return value.updatedAt >= cutoff ? value : null;
      } catch (_error) { return null; }
    }).filter(Boolean);
    return { claude: sessions };
  }
}

module.exports = { ClaudeUsageFileSource };
