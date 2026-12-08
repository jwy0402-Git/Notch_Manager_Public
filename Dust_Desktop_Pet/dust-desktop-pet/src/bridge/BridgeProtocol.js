"use strict";

const { normalizeDustEvent } = require("../core/DustRuntimeEvent");

function parseBridgeLine(line, options = {}) {
  const raw = String(line || "").trim();
  if (!raw) return null;
  let payload;
  try {
    payload = JSON.parse(raw);
  } catch (error) {
    throw new Error(`invalid bridge JSON: ${error.message}`);
  }

  if (payload.type === "dust.control") {
    return {
      type: "dust.control",
      command: String(payload.command || "").trim(),
      mode: String(payload.mode || "").trim(),
    };
  }
  if (payload.type && payload.type !== "dust.event") {
    throw new Error(`unsupported bridge message type: ${payload.type}`);
  }
  return normalizeDustEvent(payload, options);
}

function stringifyBridgeEvent(event) {
  return `${JSON.stringify(normalizeDustEvent(event))}\n`;
}

module.exports = {
  parseBridgeLine,
  stringifyBridgeEvent,
};
