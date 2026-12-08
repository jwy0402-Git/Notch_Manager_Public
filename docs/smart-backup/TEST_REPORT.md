# v0.1.3 Build 7 Smart Backup — 시험 보고 (2026-11-18)

판정: PASS · PARTIAL · FAIL · BLOCKED · NOT TESTED. 실제로 하지 않은 시험은 PASS로 적지 않는다.
"자동"은 임시 폴더 시험, "이미지"는 `hdiutil` 디스크 이미지(APFS·exFAT·FAT32, 이 Mac) 위 시험이다. **실제 USB 매체 시험은 하지 않았다.**

## 자동 시험 결과

| 묶음 | 결과 |
|---|---|
| Swift Core(`Notch_ManagementCoreTests`) | 811개 / 128 묶음 통과(이미지 시험 포함, 65s) |
| Swift App(`Notch_ManagementTests`) | 641개 / 89 묶음 통과 |
| Smart Backup 전용 | 엔진·resolver·일부 세대·밀어낸 뒤 실패·긴 이름 13, 중복 23, 검사·정리 13, 복원 12, 볼륨 16, 파일시스템(이미지) 7(12 사례), 앱 14 |
| Rust workspace | 109개 중 108 통과 + 1 간헐 실패(아래) · clippy `-D warnings` 통과 |
| Android 단위(JDK 21, Rust interop peer) | 94개, 실패 0, 건너뜀 2 |
| Python(릴리스 도구) | 99개 통과 |

간헐 실패: `NotchBridge_Windows/tests/full_stack.rs` `remote_direct_both_directions_then_revoke`(:239). 단독 실행에서도 약 절반이 실패한다. 진단 결과 `via_remote=false, trusted=true`: 원격 터널로 온 수신이 "원격"으로 표시되지 않는다(`receive.rs` `peer.via_loopback()`). B7은 Rust 코드를 바꾸지 않았다(작업 트리 변경 없음) → **B7 회귀 아님, 기존 결함, 후속 조사**. 영향은 수신 기록의 "(원격)" 표기로 보인다(신뢰 판정은 정상) — 추정.

## Gate 판정

| Gate | 판정 | 근거 |
|---|---|---|
| A Backup Sources | PASS(자동·이미지) | 단일·여러 파일, 실제 폴더(중첩·빈 폴더·숨김 파일), 여러 모음·중첩 모음(깊이 제한 없음), 혼합 선택. 한 파일이 상위·하위 모음에 함께 속하면 하위 한 곳에 두고 소속은 모두 기록 |
| B Duplicate Analysis | PASS(자동) | TYPE 1–7, 매니페스트 없음(관리 안 됨), 원본 변경(TYPE 7), 캐시 무효, 읽을 수 없는 파일 |
| C Existing Storage Audit | PARTIAL | 관리형·관리 안 됨, 1,000개 0.047s · 10,000개 0.47s · 메타데이터 100,100건 0.29s(내장 SSD, 캐시 warm), 그룹 보고, 읽기 전용(목록·크기·시각·xattr 전후 동일) PASS. **대용량 영상 파일 NOT TESTED**, HDD·USB 속도 미측정 |
| D Cleanup Safety | PASS(자동·이미지) | 안전 후보, 모음·세대 보호, 승인 필수, 휴지통 성공(이미지 exFAT·FAT32 `.Trashes/501`), 휴지통 미지원(원본 유지), 매체 분리, 파일 변경, 해시 변경, 중단 복구, 매니페스트 정리 기록. 여유 공간 변화 −36,864 / −28,160 bytes(휴지통 비우기 전 — 늘지 않음을 보고) |
| E Backup | PARTIAL | 첫 백업·증분·변경 없는 파일 건너뜀·이전 버전 보존·FAT32 4GiB 초과 건너뜀·exFAT·APFS·재시작(분리 3시점 → 복구 → 재실행) PASS(이미지). 대상 사본 없음 복구 PASS(자동). **실제 디스크 가득 참 NOT TESTED**(계획 단계 공간 검사만) |
| F Integrity | PASS(자동·이미지) | SHA-256 일치·불일치, 손상 사본, 부분 복사, 매니페스트 손상(.bak 복구), 외부 수정, 강제 중단 복구 |
| G Restore | PASS(자동) | 파일·폴더·모음·세대, 새 Mac·빈 DB(매체만으로 모음 트리·소속 재구성), 이름 충돌 정책, 복원 검증(복사 해시 + 다시 읽기), 모음 구조 보존, 복원 중 매체 불변 |
| H GUI | NOT TESTED | 화면을 실행하지 않았다. 컨트롤러 흐름(대상 생성·미리보기·실행·취소·분리·복구·분석·정리·복원)은 앱 시험으로 확인 |
| I Regression | PARTIAL | 자동 시험 전체 통과(위 Rust 간헐 1건 제외 — B7 무관). 실제 DB 사본 v6→v7 마이그레이션: 파일 2,490 · 모음 60 · 소속 3,867 그대로. Android·Windows·Mac 기기 간 실기 재시험 NOT TESTED(해당 코드 미변경) |
| J Release | 게시 후 기록 | — |

## 시험 중 발견해 고친 결함

- 외장 볼륨의 여유 공간이 0으로 읽혀 모든 백업이 "공간 부족"으로 막힘(`volumeAvailableCapacityForImportantUsage` = 0) · 같은 URL의 자원 값 캐시로 여유 공간이 옛 값.
- 파일 사이에 매체가 분리되면 부트 디스크의 빈 마운트 폴더에 백업 경로·임시 파일을 만듦.
- 취소·중단으로 생긴 일부 세대 뒤 다음 백업이 검증된 파일을 이전 버전으로 밀어내고 다시 복사 · 빈 세대가 복원 목록에 남음 → 모든 세대를 겹친 최근 항목으로 계획, 빈 세대 미생성(객체 색인이 바뀌었으면 매니페스트는 저장).
- 복원 때 상위 모음 소속 손실 → 스냅샷에 배치 모음 + 조상 모음 기록. TYPE 3은 배치 모음만으로 판정(같은 하위 모음의 사본을 "다른 모음"으로 보지 않음).
- 겹치는 긴 이름에 " (n)"을 붙이면 이름 길이 한도 초과.
- 복원 기본 세대가 일부 세대일 수 있음 → 가장 최근의 완전한 세대.
- exFAT 이미지 UUID 충돌로 시험 간헐 실패 → 시험 경로 분리 + 이미지 시험 직렬화, `resolveRoot`는 같은 UUID 볼륨을 모두 확인.

## 확인하지 못한 것

- 실제 USB 매체(F_FULLFSYNC 지원, 실제 분리, 실제 속도), 실제 디스크 가득 참, 수 GB 영상.
- GUI 전체(노치 머리 줄 4칸 폭, Quick Look, 창 배치).
- exFAT의 배타 이름 바꾸기 미지원(ENOTSUP) → 확인 뒤 이름 바꾸기(비원자). 같은 매체에 다른 프로그램이 동시에 쓰는 경우는 막지 못한다.
