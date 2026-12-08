"use strict";

// Dust 옵저버 훅 관리 CLI.
//   node src/setup/hooks-cli.js status      # 현재 설치/가시성 상태
//   node src/setup/hooks-cli.js install     # ~/.claude/settings.json 에 Dust 훅 병합(백업 생성)
//   node src/setup/hooks-cli.js uninstall   # Dust 훅만 제거

const installer = require("./HookInstaller");

const cmd = (process.argv[2] || "status").toLowerCase();

function show(result) {
  console.log(JSON.stringify(result, null, 2));
}

switch (cmd) {
case "install":
  show(installer.install());
  console.log("\n[Dust] Claude Code 훅을 설치했습니다. Claude Code를 재시작하면 full visibility로 전환됩니다.");
  break;
case "uninstall":
  show(installer.uninstall());
  console.log("\n[Dust] Dust 훅을 제거했습니다.");
  break;
case "status":
default:
  show(installer.status());
  break;
}
