#!/bin/zsh
# NotchBridge Rust 작업 공간의 호스트 시험 전체(권위 명령).
# 1) Core NotchBridge Swift 소스로 상호운용 하네스를 만들고 2) Mac helper 바이너리를 만든 뒤 3) 모든 crate 시험을 돈다.
# 하네스·helper가 없으면 상호운용·전체 경로 시험이 실패한다(조용히 건너뛰지 않음).
set -euo pipefail
HERE="${0:A:h}"
REPO="${HERE:h:h}"
cd "$REPO"
"$HERE/build.sh" >/dev/null
cargo build -q -p notchbridge-remote
NB_REQUIRE_HARNESS=1 cargo test --workspace "$@"
