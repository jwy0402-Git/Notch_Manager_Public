# 폴더 전송(구조 유지) — 다음 빌드 계획 (사용자 결정 2026-11-16)

> v0.1.3 Build 4에서 구현했다 — 확정 계약은 `FOLDER_TRANSFER_CONTRACT.md`. 아래 §3의 "`fileName`에 상대 경로" 초안은 쓰지 않았다(LocalSend 계약을 바꾸지 않도록 확장 키 `nbFolder` + 기능 협상으로 바꿈).

v0.1.3_B3 확인 중 발견: NotchManager(Mac) → NotchBridge로 폴더를 보낼 수 없다. B3 회귀가 아니라 v0.1.1~v0.1.2(`9a4393b`)부터의 설계 제한이다.
사용자 결정: **폴더 구조까지 유지하는 전송을 다음 빌드에서** 한다. B3는 그대로 둔다(알려진 제한).

## 1. 현재 상태(B3)

| 위치 | 동작 | 코드 |
|---|---|---|
| Mac 파일 트레이 보내기 버튼 | 선택에서 폴더를 조용히 뺌 → 폴더만 고르면 아무 일 없음(트레이는 폴더 끌어놓기를 받음) | `Notch_Management/Views/FileTrayView.swift:101` |
| Mac NotchBridge 컨트롤러 | 폴더만이면 "폴더는 보낼 수 없습니다 — 파일만 선택하세요." | `Managers/NotchBridge/NotchBridgeController.swift:186` |
| Mac 엔진 | 폴더 펼치기 없음 | `Notch_ManagementCore/NotchBridge/BridgeService.swift` `send(files:to:)` |
| Windows 엔진 | 폴더를 펼쳐 보냄(링크·Junction 건너뜀, 최대 10,000개), 구조는 평탄화 | `nb-localsend/src/send.rs` `expand` |
| Android | 공유 메뉴가 폴더를 넘기지 않음(파일 단위) | — |
| 받는 쪽(Mac·Windows·Android) | 파일 이름의 경로를 지우고 한 폴더에 저장, 이름이 겹치면 "(n)" | Swift `BridgeFileName`, Rust `filename.rs`, Kotlin `FileNameSanitizer` |

## 2. 목표

- 어느 방향이든 폴더를 고르면 안의 파일 전부가 같은 하위 구조로 받는 폴더 아래 `<폴더 이름>/…`에 생긴다(덮어쓰지 않음 — 최상위 폴더 이름이 겹치면 `<폴더 이름> (1)`).
- 무결성·승인·기록 규칙은 그대로(파일마다 크기·SHA-256, 한 번의 승인 창에 "폴더 1개 · 파일 N개 · 크기").

## 3. 설계 초안(구현 전 확인할 것 포함)

1. **계약**: `FileDto.fileName`에 상대 경로(`폴더/하위/파일.txt`, `/` 구분)를 담는다. LocalSend 공식 앱이 폴더를 이렇게 보내는 것으로 알고 있으나 **확인 필요**(공식 프로토콜 문서·앱 동작으로 확인 후 확정). 이전 버전 수신기는 경로를 지우고 평탄하게 저장하므로 호환된다.
2. **보내는 쪽**: Mac — 트레이·컨트롤러의 폴더 거부를 없애고 엔진에서 펼치기(링크 건너뜀·숨김 파일 정책·개수 상한, Windows와 같은 규칙), 상대 경로 기록. Windows — `expand`가 상대 경로를 남기게. Android — 공유 메뉴로는 폴더가 오지 않으므로 범위 밖(필요하면 `ACTION_OPEN_DOCUMENT_TREE` 별도 검토). 가져가기(`/inbox`) DTO의 `fileName`도 같은 규칙.
3. **받는 쪽(보안이 핵심)**: 경로를 구성 요소별로 정리 — 빈 요소·`.`·`..`·절대 경로·드라이브 문자·예약 이름(Windows `CON` 등)·제어 문자 거부, 깊이·길이 상한, 정리 후에도 받는 폴더 밖이면 거부. staging은 파일 단위 그대로, 확정 때 하위 폴더를 만든다. Android는 MediaStore `RELATIVE_PATH`(`Download/NotchBridge/<폴더>/…`).
4. **Mac 파일 트레이·Smart Archive**: 받은 폴더를 한 묶음으로 보여 줄지, 기존 날짜 폴더 규칙과 어떻게 맞출지 결정 필요(기존 데이터 모델 영향 검토).
5. **원본 정리(B3 기능)**: 폴더로 보낸 파일도 파일 단위 기록·정리 규칙 그대로.
6. **시험**: 경로 정리 단위 시험(공격 경로 포함), Rust↔Swift·Rust↔Kotlin 상호운용(중첩 폴더·한글·겹치는 이름), 이전 버전 수신기와의 호환(평탄 저장).
