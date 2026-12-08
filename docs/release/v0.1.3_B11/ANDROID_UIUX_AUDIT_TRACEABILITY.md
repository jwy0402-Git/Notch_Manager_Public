# Android UI/UX 감사 — 항목별 추적 (v0.1.3 B11)

근거 화면: Galaxy S25 Ultra `Screenshot_20261123_040504.png`, 표시 버전 **v0.1.3 (Build 6)**(저장소에 넣지 않았다 — 기기 이름·주소가 보인다).
대조한 코드: Build 6 = `1f02138^`(그 사이 Android 변경 없음), Build 8~10 = `1f02138`(B9·B10은 Android를 바꾸지 않음), Build 11 = 작업 트리.
분류: ALREADY FIXED(B8에서 고쳐짐) · STILL DEFECTIVE · PARTIALLY FIXED · NEW REQUIREMENT · NOT VERIFIED.

**중요**: 이 Galaxy에는 B8 APK가 설치되지 않았다(B8·B10 보고에서 "Galaxy 설치 대기"). 그래서 화면이 Build 6이다. B11 화면은 **Galaxy에서 아직 보지 못했다**.

| ID | Build 6 화면 | B10(=B8) 코드 | B11 | 시험 | 판정 |
|---|---|---|---|---|---|
| A-01 세리프 글꼴 | 관찰됨 | 앱은 글꼴을 지정하지 않음 — Material 3 기본(`FontFamily.Default` = 시스템 글꼴). `res/font` 없음 | `FontFamily.SansSerif`를 명시(`NbTheme.kt`) — 앱이 세리프를 고르지 않는다는 뜻을 코드에 남김 | 코드 확인 | **NOT VERIFIED** — 원인은 휴대폰의 "글꼴 스타일" 설정일 가능성이 높다(추정). 그 설정이 시스템 글꼴 자체를 바꾸면 앱에서도 그 글꼴로 보인다 |
| A-02 `신뢰함` 세로 분리 | 관찰됨 | ALREADY FIXED — B6은 이름과 배지를 가중치 없이 한 줄에 두었다(`Components.kt:108-114`). B8 `DeviceCard`는 이름 한 줄 말줄임, 상태는 `StatusPill`(`maxLines=1, softWrap=false`)을 다음 줄 `FlowRow`에 | 그대로 | `B8ShareAndDisplayTest` | ALREADY FIXED · Galaxy 미확인 |
| A-03 기기명·버튼 충돌 | 관찰됨 | ALREADY FIXED — 동작을 카드의 메뉴(⋮)로 옮김 | 홈의 받는 기기 선택도 `FlowRow`(다음 줄로 넘김) | 같음 | ALREADY FIXED · Galaxy 미확인 |
| A-04 동작 위계 불분명 | 관찰됨 | PARTIALLY FIXED — 보내기는 패널, 신뢰 해제는 메뉴의 위험 항목 | 홈 보내기 패널: 파일(채운 버튼)·폴더·텍스트. 신뢰 해제는 기기 탭 카드 메뉴 안 | 컴파일·단위 | PARTIALLY → 수리 · Galaxy 미확인 |
| A-05 신뢰와 연결 혼동 | 관찰됨 | ALREADY FIXED — `DevicePresenter`가 신뢰 상태와 연결 상태를 따로 내고 카드가 따로 그림 | 그대로 | `B8ShareAndDisplayTest` | ALREADY FIXED · Galaxy 미확인 |
| A-06 IP·포트·코드 노출 | 관찰됨 | ALREADY FIXED — "기기 정보" 창으로 옮김 | 그대로(홈에는 주소가 없다) | 같음 | ALREADY FIXED · Galaxy 미확인 |
| A-07 수신 스위치·안내가 큼 | 관찰됨 | PARTIALLY FIXED — 상태 pill + 스위치 + 안내 한 줄 | 안내 문구를 한 줄로 유지하고 내용 정리(꺼져 있어도 보내기는 됨), 설정 창에 받기 설명 | 컴파일 | 수리 · Galaxy 미확인 |
| A-08 통합 활동 구조 부족 | 관찰됨 | PARTIALLY FIXED — 전송 탭·기록 탭이 따로 | "활동" 탭 하나에 전송 · 기록 · 텍스트 세 구역(한 목록으로 합치지는 않음) | 컴파일 | **PARTIAL** |
| A-09 버전이 너무 강조 | 관찰됨 | STILL DEFECTIVE — 상단 바의 굵은 칩 | 보조색 작은 글자 버튼으로 낮춤 | 컴파일 | 수리 · Galaxy 미확인 |
| A-10 빠른 보내기 진입점 | 관찰됨 | PARTIALLY FIXED — 파일·폴더 보내기 | 홈에 파일·폴더·텍스트, 기기 메뉴에 "텍스트 보내기", 공유 시트에서 글 공유 | `MessageAppRulesTest` | 수리 · Galaxy 미확인 |

## 미검증 영역(지시서 §1.2)

| 영역 | 상태 |
|---|---|
| 수신 스위치와 실제 서비스 상태 | 코드 확인: 스위치 → `ReceiveService`(포그라운드 서비스) → 서버. 꺼져 있어도 보내기는 된다(가져가기는 서버를 잠깐 켠다). 실기 NOT TESTED |
| 백그라운드 수신 | 코드 확인: dataSync 포그라운드 서비스(Android 15의 6시간 제한 — 그 뒤에는 다시 켜야 한다). 텍스트도 같은 서버가 받는다. 실기 NOT TESTED |
| Android Text Share Intent | 구현(B11): `ACTION_SEND` + `EXTRA_TEXT` → 텍스트 보내기 창. 규칙 시험 통과, 실기 NOT TESTED |
| USB 연결 상태 | 설정 창이 USB 테더링 인터페이스 주소를 보인다. 실기 NOT TESTED |
| 수신 승인 알림 | 기존(B8) 그대로. 텍스트 도착 알림 추가(내용 없음). 실기 NOT TESTED |
| Light/Dark · 글자 크기 · TalkBack · 가로 화면 | B8 에뮬레이터 QA 이후 다시 보지 않았다 — B11 화면은 NOT TESTED |
