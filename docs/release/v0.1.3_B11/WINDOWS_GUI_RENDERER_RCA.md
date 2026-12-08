# Windows 창 렌더러 종료 — 원인 (감사 5.1)

## 현상

감사 중 창 높이가 32,711px(물리)로 지정되자 창 프로세스가 종료 코드 101로 끝났다. Agent는 살아 있었고 로그에 "window process ended abnormally"가 남았지만 창은 다시 열리지 않았다.

## 원인

| 층 | 내용 | 근거 |
|---|---|---|
| 직접 원인 | 화면 표면(스왑체인)의 한 변이 그래픽 장치의 최대 텍스처 크기(흔히 8192px)를 넘으면 wgpu가 표면을 만들지 못하고 Rust 패닉 → 종료 코드 101 | 감사 원본 5.1(관찰), 종료 코드 101 = Rust 패닉(릴리스 프로필에 `panic=abort` 없음) |
| 막지 못한 이유 | `ViewportBuilder`에 최소 크기만 있고 최대 크기가 없었다. 다른 프로그램이 창 크기를 직접 바꾸면 그대로 적용됐다 | B10 `window.rs`(`with_min_inner_size([440,460])`만) |
| 복구하지 못한 이유 | `window_guard::decide`는 시작 20초 안의 종료만 OpenGL로 재시도하고, 그 뒤의 비정상 종료는 안내 창만 띄웠다 | B10 `window_guard.rs`, `launcher.rs` |

B8의 Intel Vulkan 드라이버 종료(0xC0000005)는 다른 원인이다(B9에서 DX12 고정으로 수리 — `docs/release/v0.1.3_B9/WINDOWS_WINDOW_RCA.md`).

## 수리(B11)

1. `with_max_inner_size(3840 논리)` — 200% 배율에서도 7680px.
2. 매 프레임 `clamped_size(inner, pixels_per_point)`: 한 변이 `8000px / 배율`을 넘으면 그 크기로 줄이라고 창에 명령한다(운영체제가 최대 크기를 무시한 경우).
3. 복구는 `WINDOWS_GUI_RECOVERY.md`.

## 검증

- `window_size_is_clamped_below_the_surface_limit`: 배율 1.0~3.0에서 `한 변 × 배율 ≤ 8000`, 감사의 크기(700 × 32,711 물리, 150%)가 한계 안으로 줄어든다.
- 실제 Iris Xe PC에서 큰 창을 만들어 보는 시험: **NOT TESTED**.
- `WGPU_BACKEND` 환경 변수 없이 B11 창이 뜨는지: **NOT TESTED**(그 PC에는 아직 변수가 있다).
