"use strict";

const { exec } = require("child_process");

// 터미널 CLI(claude / codex) 실행 여부를 주기적으로 확인하는 경량 프로브.
// 데스크톱 앱(Claude Desktop, ChatGPT Desktop 등 ".app/" 경로)은 범위에서 제외한다.
class ProcessProbe {
  constructor(options = {}) {
    this.pattern = options.pattern || "";
    this.onResult = options.onResult || (() => {});
    this.intervalMs = options.intervalMs || 5000;
    this.runner = options.runner || defaultRunner;
    this.timer = null;
  }

  start() {
    if (this.timer) return;
    this.check();
    this.timer = setInterval(() => this.check(), this.intervalMs);
    if (typeof this.timer.unref === "function") this.timer.unref();
  }

  check() {
    this.runner(this.pattern, (running, count) => {
      this.onResult(running === true, count || 0);
    });
  }

  stop() {
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
  }
}

// pgrep -fl 결과에서 데스크톱 앱(.app/)과 프로브 자신을 제외하고 CLI만 카운트한다.
function defaultRunner(pattern, cb) {
  if (!pattern) {
    cb(false, 0);
    return;
  }
  exec(`pgrep -fl ${shellQuote(pattern)}`, { timeout: 4000 }, (_err, stdout) => {
    const lines = filterCliLines(stdout);
    cb(lines.length > 0, lines.length);
  });
}

// pgrep -fl 출력에서 데스크톱 앱(".app/")과 pgrep 자신을 제거한 CLI 라인만 반환.
function filterCliLines(stdout) {
  return String(stdout || "")
    .split("\n")
    .map((l) => l.trim())
    .filter(Boolean)
    .filter((l) => !/\.app\//.test(l)) // Claude Desktop / ChatGPT Desktop 등 제외 (범위 외)
    .filter((l) => !/pgrep/.test(l));
}

function shellQuote(value) {
  return `'${String(value).replace(/'/g, "'\\''")}'`;
}

module.exports = {
  ProcessProbe,
  defaultRunner,
  filterCliLines,
};
