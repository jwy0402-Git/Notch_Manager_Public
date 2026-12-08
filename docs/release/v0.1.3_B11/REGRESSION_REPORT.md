# 회귀 보고 (v0.1.3 B11)

| 영역 | 바꾼 것 | 확인 |
|---|---|---|
| 파일·폴더 전송(세 엔진) | 엔진 코드는 경로 이름 계산만 더함(주소 후보의 "local" → "local"/"usb"). 요청·응답·검증은 그대로 | 기존 전송·폴더·가져가기·상호운용 시험 전부 통과 |
| 능력 광고 | 키 3개 추가 | 이전 구현 흉내(키 없음) 시험 통과 — 모르는 키는 무시된다. 계약 시험의 기대 JSON을 새 키에 맞게 고침(Swift 1, Kotlin 1) |
| Mac 파일 트레이·Smart File Shelf·분류·보관·백업·근접 탐색 | 손대지 않음(파일 트레이 아래 줄에 칩 하나 추가) | Core 847 · App 649 통과 |
| Mac DB | 스키마 변경 없음(v8 그대로) | — |
| Windows 기록·원본 휴지통·여러 건 선택 | 화면을 활동으로 옮김. 명령·엔진은 그대로 | 화면 시험(선택·확인 창·정리 결과) 통과 |
| Windows 탐색기 "보내기"·트레이 | 화면 이름 매핑 유지, 트레이 항목 2개 이름 변경 + 1개 추가 | `page_names_from_the_agent_keep_working_…` |
| Windows 설정 파일 | `notifications` 필드 추가(없으면 켜짐) | serde 기본값 |
| Android 받기 서비스·공유·폴더·정리 | 손대지 않음(공유 시트는 글일 때만 새 창) | 기존 시험 통과 |
| Android 버전 | versionCode 8 → 11(같은 서명·같은 applicationId로 올려 설치) | 빌드·서명·올려 설치 **NOT TESTED**(게시 전) |
| 설치·서명 | 바꾸지 않음. Windows 알림용 레지스트리 키(HKCU)를 Agent가 만들고, 제거 프로그램이 지운다 | 제거 동작 NOT TESTED |

기존 문제(고치지 않음): `DeviceAliasTests.aliasRequiresTrust`가 실제 키체인을 쓴다(건너뜀), `full_stack.rs:239` 간헐 실패.
