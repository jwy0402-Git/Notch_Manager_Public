# Windows 창 복구 (v0.1.3 B11)

창(화면)과 Agent(받기·보내기·기록)는 다른 프로세스다. 창이 죽어도 Agent는 계속 받는다 — 이 구조는 B8부터 그대로다.

## 규칙(`window_guard::decide`)

| 종료 | 띄운 뒤 | 조치 |
|---|---|---|
| 코드 0, 3(이미 안내함) | — | 아무것도 하지 않음 |
| 비정상 | 20초 안, 기본 렌더러 | OpenGL로 한 번 다시(B9) |
| 비정상 | 20초 안, OpenGL | 안내 창(종료 코드·로그 위치) |
| 비정상(패닉 101·접근 위반 등) | 20초 뒤 | **다시 연다**(같은 렌더러, 활동 화면) — 최근 5분에 2번까지 |
| 비정상 | 20초 뒤, 한도 초과 | 안내 창 "여러 번 종료되어 다시 열지 않았습니다" — 반복하지 않는다 |

- 다시 열 때 보낼 목록은 다시 넣지 않는다(같은 파일을 두 번 보내지 않게).
- 로그: `agent.log`에 "window process ended abnormally while in use (…) — reopening (n/2)".

## 검증

- `a_crash_while_in_use_is_reopened_up_to_a_limit`, `startup_crash_falls_back_once`(기존) — PASS.
- Windows 러너의 창 결함 주입(시작 중 종료)은 B9 단계 그대로다. 쓰던 중 종료의 러너 시험은 넣지 않았다(20초 대기 뒤 종료가 필요) — **NOT TESTED(실기·러너)**.
