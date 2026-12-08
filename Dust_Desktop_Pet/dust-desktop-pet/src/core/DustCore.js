"use strict";

const EventEmitter = require("events");
const { DustStateMachine } = require("./DustStateMachine");
const { DustAnimationResolver } = require("./DustAnimationResolver");

class DustCore extends EventEmitter {
  constructor(options = {}) {
    super();
    this.stateMachine = options.stateMachine || new DustStateMachine(options);
    this.animationResolver = options.animationResolver || new DustAnimationResolver(options);
    this.observers = [];
    this.started = false;
    this.stateMachine.on("snapshot", (snapshot) => this.emitSnapshot(snapshot));
  }

  registerObserver(observer) {
    if (!observer || typeof observer.start !== "function") {
      throw new Error("observer must expose start(emit)");
    }
    this.observers.push(observer);
    return observer;
  }

  start() {
    if (this.started) return;
    this.started = true;
    for (const observer of this.observers) {
      observer.start((event) => this.apply(event));
    }
    this.emitSnapshot(this.stateMachine.getSnapshot());
  }

  pauseObservers() {
    if (!this.started) return;
    this.started = false;
    for (const observer of this.observers) {
      if (typeof observer.stop === "function") observer.stop();
    }
  }

  stop() {
    this.started = false;
    for (const observer of this.observers) {
      if (typeof observer.stop === "function") observer.stop();
    }
    this.stateMachine.dispose();
    this.removeAllListeners();
  }

  apply(event) {
    return this.stateMachine.apply(event);
  }

  getSnapshot() {
    return this.decorate(this.stateMachine.getSnapshot());
  }

  emitSnapshot(snapshot) {
    this.emit("snapshot", this.decorate(snapshot));
  }

  decorate(snapshot) {
    return {
      ...snapshot,
      runtime: {
        ...(snapshot.runtime || {}),
        observerCount: this.getObserverCount(),
      },
      observerDiagnostics: this.getObserverDiagnostics(),
      visual: this.animationResolver.resolve(snapshot),
    };
  }

  getObserverCount() {
    return this.observers.length;
  }

  getObserverDiagnostics() {
    return this.observers.reduce((diagnostics, observer) => {
      if (typeof observer.getDiagnostics !== "function") return diagnostics;
      const item = observer.getDiagnostics();
      if (item && item.source) diagnostics[item.source] = item;
      return diagnostics;
    }, {});
  }
}

module.exports = {
  DustCore,
};
