"use strict";

const fs = require("fs");

// 추가되는 JSONL 라인을 감시해 파싱된 객체를 onObject로 전달하는 경량 tail 소스.
// Claude Code 훅 / Codex 세션 로그가 이 파일에 한 줄씩 append하면 실시간으로 수신한다.
class JsonlTailSource {
  constructor(filePath, options = {}) {
    this.filePath = filePath || null;
    this.onObject = options.onObject || (() => {});
    this.intervalMs = options.intervalMs || 800;
    this.offset = 0;
    this.buffer = "";
    this.timer = null;
  }

  start() {
    if (!this.filePath) return;
    if (this.timer) return;
    // 기존 내용은 건너뛰고 새로 append되는 라인만 추적한다.
    try {
      this.offset = fs.statSync(this.filePath).size;
    } catch (_e) {
      this.offset = 0;
    }
    this.timer = setInterval(() => this.readNew(), this.intervalMs);
    if (typeof this.timer.unref === "function") this.timer.unref();
  }

  readNew() {
    let stat;
    try {
      stat = fs.statSync(this.filePath);
    } catch (_e) {
      return; // 아직 파일이 없을 수 있음
    }
    if (stat.size < this.offset) this.offset = 0; // 로테이션/트렁케이트 대응
    if (stat.size === this.offset) return;
    let chunk = "";
    try {
      const fd = fs.openSync(this.filePath, "r");
      const length = stat.size - this.offset;
      const buf = Buffer.alloc(length);
      fs.readSync(fd, buf, 0, length, this.offset);
      fs.closeSync(fd);
      chunk = buf.toString("utf8");
    } catch (_e) {
      return;
    }
    this.offset = stat.size;
    this.buffer += chunk;
    let idx;
    while ((idx = this.buffer.indexOf("\n")) >= 0) {
      const line = this.buffer.slice(0, idx);
      this.buffer = this.buffer.slice(idx + 1);
      this.emitLine(line);
    }
  }

  // 한 줄(JSON)을 파싱해 onObject로 전달. 테스트에서 직접 호출 가능.
  emitLine(line) {
    const text = String(line || "").trim();
    if (!text) return null;
    let obj;
    try {
      obj = JSON.parse(text);
    } catch (_e) {
      return null; // JSON이 아닌 라인은 조용히 무시
    }
    if (obj && typeof obj === "object") this.onObject(obj);
    return obj;
  }

  stop() {
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
    this.buffer = "";
  }
}

module.exports = {
  JsonlTailSource,
};
