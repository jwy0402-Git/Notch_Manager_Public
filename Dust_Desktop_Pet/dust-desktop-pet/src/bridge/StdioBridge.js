"use strict";

const readline = require("readline");
const EventEmitter = require("events");
const { parseBridgeLine } = require("./BridgeProtocol");
const { isBrokenPipeError } = require("../runtime/SafeLogger");

class StdioBridge extends EventEmitter {
  constructor(options = {}) {
    super();
    this.input = options.input || process.stdin;
    this.output = options.output || process.stdout;
    this.now = options.now || Date.now;
    this.reader = null;
  }

  start() {
    if (this.reader) return;
    this.reader = readline.createInterface({
      input: this.input,
      crlfDelay: Infinity,
      terminal: false,
    });
    this.reader.on("line", (line) => this.handleLine(line));
  }

  stop() {
    if (!this.reader) return;
    this.reader.close();
    this.reader = null;
  }

  send(message) {
    try {
      this.output.write(`${JSON.stringify(message)}\n`);
      return true;
    } catch (error) {
      if (isBrokenPipeError(error)) return false;
      throw error;
    }
  }

  handleLine(line) {
    try {
      const message = parseBridgeLine(line, { now: this.now });
      if (!message) return;
      if (message.type === "dust.control") this.emit("control", message);
      else this.emit("event", message);
    } catch (error) {
      this.emit("error", error);
      this.send({ type: "dust.error", message: error.message });
    }
  }
}

module.exports = {
  StdioBridge,
};
