#!/bin/zsh
# Core NotchBridge Swift 소스로 상호운용 하네스를 만든다(앱 빌드·서명과 무관한 시험 도구).
#   ./build.sh [출력 경로]   기본: <저장소>/target/interop/bridge-interop
set -euo pipefail
HERE="${0:A:h}"
REPO="${HERE:h:h}"
OUT="${1:-$REPO/target/interop/bridge-interop}"
mkdir -p "${OUT:h}"
swiftc -O -swift-version 5 -default-isolation MainActor -module-name BridgeInterop \
  "$REPO"/Notch_Management/Notch_ManagementCore/NotchBridge/*.swift "$HERE/main.swift" -o "$OUT" 2>&1 | grep -v '^$' || true
[[ -x "$OUT" ]] && print "$OUT"
