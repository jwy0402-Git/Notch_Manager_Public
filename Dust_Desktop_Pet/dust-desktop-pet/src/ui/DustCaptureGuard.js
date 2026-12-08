"use strict";

const { createSafeLogger } = require("../runtime/SafeLogger");

const DEFAULT_BLUR_GRACE_MS = 120;

class DustCaptureGuard {
  constructor(options = {}) {
    this.graceMs = Number(options.graceMs) || DEFAULT_BLUR_GRACE_MS;
    this.onClose = typeof options.onClose === "function" ? options.onClose : () => {};
    this.logger = createSafeLogger(options.logger || console);
    this.includeDustCaptureActive = false;
    this.pendingBlurCloseTimer = null;
  }

  begin(mode) {
    this.includeDustCaptureActive = mode === "includeDust";
    if (this.includeDustCaptureActive) {
      this.clearPendingBlurClose();
      this.logger.log("[DustCapture] includeDust active");
    } else {
      this.flushPendingBlurClose("cleanCapture");
    }
    return this.includeDustCaptureActive;
  }

  end() {
    this.includeDustCaptureActive = false;
    this.clearPendingBlurClose();
  }

  handleBlur(options = {}) {
    this.logger.log("[DustCapture] blur received");
    if (options.contextMenuOpen) return "contextMenu";
    if (this.includeDustCaptureActive) {
      this.logger.log("[DustCapture] closeDashboard suppressed");
      return "suppressed";
    }
    this.scheduleBlurClose();
    return "deferred";
  }

  scheduleBlurClose() {
    this.clearPendingBlurClose();
    this.pendingBlurCloseTimer = setTimeout(() => {
      this.pendingBlurCloseTimer = null;
      if (this.includeDustCaptureActive) {
        this.logger.log("[DustCapture] closeDashboard suppressed");
        return;
      }
      this.logger.log("[DustCapture] dashboard closed reason=blur");
      this.onClose("blur");
    }, this.graceMs);
  }

  clearPendingBlurClose() {
    if (!this.pendingBlurCloseTimer) return;
    clearTimeout(this.pendingBlurCloseTimer);
    this.pendingBlurCloseTimer = null;
  }

  flushPendingBlurClose(reason) {
    if (!this.pendingBlurCloseTimer) return;
    this.clearPendingBlurClose();
    this.logger.log(`[DustCapture] dashboard closed reason=${reason}`);
    this.onClose(reason);
  }
}

module.exports = { DEFAULT_BLUR_GRACE_MS, DustCaptureGuard };
