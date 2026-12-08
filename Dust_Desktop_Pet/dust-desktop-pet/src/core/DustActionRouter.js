"use strict";

const EventEmitter = require("events");
const { normalizeActions } = require("./DustRuntimeEvent");

class DustActionRouter extends EventEmitter {
  constructor(options = {}) {
    super();
    this.bridge = options.bridge || null;
    this.contextRouter = options.contextRouter || null;
    this.now = options.now || Date.now;
  }

  route(action, context = {}) {
    const normalized = normalizeActions([action])[0];
    if (!normalized) {
      throw new Error("invalid Dust action");
    }
    const resolved = this.contextRouter && typeof this.contextRouter.resolve === "function"
      ? this.contextRouter.resolve(normalized, context)
      : { action: normalized, context };
    const command = {
      type: "dust.action",
      action: resolved.action,
      context: {
        state: resolved.context.state || "",
        source: resolved.context.source || "",
        taskId: resolved.context.taskId || null,
        sessionId: resolved.context.sessionId || null,
        workspaceId: resolved.context.workspaceId || null,
        phase: resolved.context.phase || null,
        failurePoint: resolved.context.failurePoint || null,
        workspaceContext: resolved.context.workspaceContext || null,
      },
      timestamp: this.now(),
    };
    if (this.bridge && typeof this.bridge.send === "function") {
      this.bridge.send(command);
    }
    this.emit("action", command);
    return command;
  }
}

module.exports = {
  DustActionRouter,
};
