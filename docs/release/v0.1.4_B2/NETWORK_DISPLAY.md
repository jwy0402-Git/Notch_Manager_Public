# v0.1.4_B2 — 같은 네트워크의 화면 확장·복제

사용자 지시(2026-12-08): USB 화면 확장은 그대로 두고, 같은 무선 네트워크(Wi-Fi·핫스팟)에서도 Mac ↔ Galaxy Tab, Windows PC ↔ Galaxy Tab 모두 화면을 복제하거나 확장할 수 있게 한다.

## 길(전송)

| 호스트 | 케이블 | 같은 네트워크 |
|---|---|---|
| Mac | USB 서비스 흐름 `display`(B1) | 태블릿이 Mac 서버에 `POST /api/notchbridge/v1/workspace/display/stream?token=…`, `Upgrade: nb-display`(B2) |
| Windows | USB 직접 연결의 문(B1, 장치 제어 정책이 없는 PC) | PC가 태블릿 서버에 `POST …/workspace/host/display?token=…`, `Upgrade: nb-display`(B1) |

메시지(`display_stream.json`)는 어느 길이든 같다. Mac의 네트워크 길은 2초마다 PING을 보낸다(태블릿은 8초 무응답이면 끊긴 것으로 본다).

## Mac: 네트워크 길

- `BridgeWorkspaceCenter`: 화면 시작은 케이블 **또는** 사설 LAN 주소에서 온 요청(`BridgeAddress.isPrivateLAN`)만. 원격 터널(루프백)·공인 주소는 409.
- 흐름 열기: 토큰을 받은 **그 지문**이, 사설 주소에서, `Upgrade: nb-display`로, 허용이 살아 있을 때만. 토큰은 한 번 보이면 버린다.
- `BridgeServerConnection`: 응답에 `upgrade`가 있으면 101을 보내고 연결을 `BridgeSocketDisplayStream`으로 넘긴다(읽기는 서버 연결이 계속하고 바이트만 넘긴다 — 이미 걸린 receive와 겹치지 않게).
- `WorkspaceDisplayHost`: `BridgeDisplayStream`(USB·소켓 공통)으로 받는다. 네트워크면 비트레이트 절반(4~16Mbit). 프레임 버리기 한도도 그 값에 맞춘다.
- 상태(`GET …/workspace`): `displayNetwork`(이 길로 열 수 있다), `displayMirror`.

## 방식: 확장 · 복제

- 요청의 `mode`: `extend` | `mirror`. 없으면 호스트 기본(Mac 확장, PC는 가상 모니터가 있으면 확장) — B1 태블릿과 호환.
- Mac 복제: 가상 디스플레이 없이 `CGMainDisplayID()`를 태블릿에 들어가는 크기(비율 유지·짝수·키우지 않음)로 캡처. 입력은 주 화면에 넣는다.
- Windows: `choose_for` — 복제는 가상 모니터가 아닌 주 모니터, 확장은 가상 모니터만(없으면 503과 기록).

## 자동 시험

- Mac Core 888건 PASS: 문지기(사설 주소·토큰·지문·Upgrade·허용), 실제 소켓으로 101 넘김·양방향 바이트·PING·끊김, 비추기 크기, 네트워크 비트레이트.
- Rust 229건 PASS: 모니터 고르기(복제·확장·기본).
- Android 141건 PASS(건너뜀 2 — 대용량·에뮬레이터 전용): Upgrade 클라이언트, 요청 JSON(`mode`는 고를 때만), 카드의 호스트 목록.

## 실기 NOT TESTED

같은 네트워크의 Mac 확장·복제, Mac 케이블 복제, Windows 확장/복제 고르기, Wi-Fi 지연·끊김. Windows 가상 모니터 화면이 태블릿에 나오는지(B1 미확인).
