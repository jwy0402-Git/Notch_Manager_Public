#!/usr/bin/env bash
# 서버에 올릴 소스 묶음(relay-source.tar.gz)을 만든다 — 이 Mac에서 실행. 커밋된 HEAD 기준(작업 중 변경은 들어가지 않음).
# Rust 작업 공간 전체 매니페스트가 있어야 --locked 빌드가 되므로 Rust crate 폴더를 모두 넣는다. 앱(Swift)·비밀·dist는 넣지 않는다.
set -euo pipefail
ROOT="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
OUT="${1:-$PWD/relay-source.tar.gz}"
git -C "$ROOT" archive --format=tar.gz -o "$OUT" HEAD \
  Cargo.toml Cargo.lock NotchBridge_Shared/nb-signal-proto NotchBridge_Shared/nb-localsend NotchBridge_Shared/nb-remote \
  NotchBridge_Relay NotchBridge_Windows NotchBridge_MacHelper
echo "$OUT ($(git -C "$ROOT" rev-parse --short HEAD), $(wc -c < "$OUT" | tr -d ' ') bytes)"
echo "업로드 예: scp -r \"$OUT\" \"$ROOT/NotchBridge_Relay/deploy\" ubuntu@<공인 IP>:~/"
