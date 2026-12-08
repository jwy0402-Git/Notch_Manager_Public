"use strict";

// 아바타 On/Off의 단일 소유자.
//
// Off는 아바타 전용 소비만 멈춘다: 아바타 창(렌더러·애니메이션 루프·hitbox·마우스 추적)과
// Claude/Codex 관측(tail·process probe 폴링). 메뉴바 Coding Quota가 공유하는 사용량 수집
// (usage refresh → menubar-quota.json)은 이 클래스가 건드리지 않는다.
//
// 초기 상태는 Notch_Manager가 spawn 시 넘기는 환경 변수로, 이후 전환은 브리지 control
// 명령(avatarOn / avatarOff)으로 받는다.

const AVATAR_ENABLED_ENV_KEY = "DUST_AVATAR_ENABLED";

function avatarEnabledFromEnv(env = process.env) {
  return env[AVATAR_ENABLED_ENV_KEY] !== "0";
}

class DustAvatarPresence {
  constructor({ avatarWindow, core, enabled = true, onShown = () => {}, onHidden = () => {} }) {
    this.avatarWindow = avatarWindow;
    this.core = core;
    this.isEnabled = enabled === true;
    this.onShown = onShown;
    this.onHidden = onHidden;
  }

  get enabled() {
    return this.isEnabled;
  }

  // 앱 기동 시 1회. Off로 시작하면 창을 만들지 않고 관측도 시작하지 않는다.
  start() {
    if (this.isEnabled) this.show();
  }

  // 상태가 실제로 바뀌었을 때만 true.
  setEnabled(enabled) {
    const next = enabled === true;
    if (next === this.isEnabled) return false;
    this.isEnabled = next;
    if (next) this.show();
    else this.hide();
    return true;
  }

  show() {
    const window = this.avatarWindow.create();
    this.core.start();
    this.onShown(window);
  }

  hide() {
    this.avatarWindow.destroy();
    this.core.pauseObservers();
    this.onHidden();
  }
}

module.exports = {
  AVATAR_ENABLED_ENV_KEY,
  DustAvatarPresence,
  avatarEnabledFromEnv,
};
