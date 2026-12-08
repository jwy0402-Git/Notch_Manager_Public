# v0.1.3 Build 9 — 시험 보고 (2026-11-22)

판정: PASS · PARTIAL · FAIL · BLOCKED · NOT TESTED. 하지 않은 시험은 PASS로 적지 않는다.

## 자동 시험

| 묶음 | 결과 |
|---|---|
| Swift Core(`Notch_ManagementCore` 스킴) | 835개 / 131 묶음 통과(B9 신규 13) |
| Swift App(`Notch_Management` 스킴) | 643개 / 91 묶음 통과(B9 신규 2) — **1개 건너뜀**(아래) |
| 컴파일러 경고 기준선(`ci-warning-gate.sh`) | 통과(23건 = 기준선) |
| Rust workspace | 155 통과 + 1 실패(`full_stack.rs:239` — B7부터 있던 간헐 실패) · clippy `-D warnings` 통과 |
| Python(릴리스 도구) | 99개 통과 |
| Android | 다시 돌리지 않음(코드 무변경) |

건너뛴 시험: `DeviceAliasTests.aliasRequiresTrust`. 이 시험은 실제 키체인 저장소를 쓰는 컨트롤러로 `untrust`를 불러 `SecItemUpdate`를 호출한다. 작업 시점에 Mac 화면이 잠겨 있어 키체인 권한 확인에서 멈췄다(시험 프로세스만 종료, 쓰기 미완료). B9 변경과 무관한 기존 시험의 문제다 — 시험이 실제 키체인을 건드리지 않게 고치는 것은 후속 작업.
앱 시험은 화면 잠금으로 개발 인증서를 쓸 수 없어 임시(ad-hoc) 서명으로 돌렸다(`CODE_SIGN_IDENTITY=-`). 프로젝트 설정은 바꾸지 않았다.

## Gate

| Gate | 판정 | 근거 |
|---|---|---|
| A Baseline | PASS | HEAD `1f02138`, 작업 트리 깨끗, B9 전 Core 822 통과, v7 호환 |
| B Folder Traversal | PASS(자동) | 단일·두 폴더·중첩·빈 폴더·한글 NFD·숨김·링크 순환·루트 밖 링크·패키지·없는 폴더·스캔 중 중단. **읽을 수 없는 파일(권한) NOT TESTED** |
| C Classification Scope | PASS(자동) | 낱개·폴더 자식·중첩 자식·고른 폴더·모음 전체·미분류만·증분 |
| D Metadata | PARTIAL | EXIF 촬영일·파일명 날짜·날짜 없음·근거·종류 PASS. **실제 영상 QuickTime 메타데이터 NOT TESTED**(기존 추출기 무변경). 폴더명 날짜·모호한 날짜는 구현하지 않음(계약 충돌 — `METADATA_EVIDENCE.md`) |
| E Classification Engine | PASS(자동) | 기존 세부 모음·새 세부 모음·월·종류·받은 폴더·날짜 없음·이름 겹침. 복합 규칙은 기존 "시간+장소"만 |
| F Logical Apply | PASS(자동) | 계획·선택·적용·중복 방지·3회 재적용·거부 시 무변경·되돌리기. **재시작 뒤 유지는 파일 DB로 따로 시험하지 않음**(메모리 DB — 저장 경로는 같은 SQL) |
| G Physical Apply | PARTIAL | 낱개 파일 이동·저널·되돌리기 PASS. 이름 충돌·중단은 기존 B8 시험. **디스크 가득 참 NOT TESTED. 폴더 안 파일의 물리 이동은 구현하지 않음** |
| H Archive Independence | PASS(자동) | 보관 계획 이동 0 + 분류 적용, 저널·디스크 불변 |
| I Legacy Records | PASS(자동) | 기존 폴더·모음 재분석, 없는 참조, v7→v8, 실제 DB 사본 스키마 적용 |
| J GUI | NOT TESTED | 화면 미실행(`GUI_QA.md`). 컨트롤러 경로만 앱 시험 |
| K Performance | PARTIAL | 합성 3,000·10,000 측정. **실제 미디어·대용량 영상·메모리·화면 반응성 NOT TESTED** |
| L Regression | PARTIAL | `REGRESSION_REPORT.md` |

## 시나리오(지시서 §17)

| | 판정 | 시험 |
|---|---|---|
| A 기존 모음 재분석(P0) | PASS(자동·합성) | `reportedScenario` — 12개 기대 결과 모두 |
| B 이미 보관된 폴더 | PASS(자동) | `archivedFolderStillClassifies` |
| C 폴더 계층 보존 | PASS(자동) | 디스크 상태 전후 비교 |
| D 반복 재분석 | PASS(자동) | 3회 재적용 0건 |
| E 메타데이터 없음 | PASS(자동) | `missingMetadata` |
| F 폴더 없음 | PARTIAL | SOURCE_MISSING·이력 보호·임의 연결 없음 PASS. **다시 연결(위치 지정) 화면은 없음** — 안내 문구만 |
| G 논리 분류 되돌리기 | PASS(자동) | 이번 적용분만 제거, 기존 소속·파일·이력 유지 |

## Windows
`WINDOWS_WINDOW_RCA.md`. 단위 시험·Mac 개발 빌드 확인만. 러너·실기 NOT TESTED.

## 릴리스 — BLOCKED
Clean Build·서명·dist 게시를 하지 않았다. (1) 커밋·푸시·게시·설치는 승인 대상이고 (2) 작업 시점에 화면 잠금으로 서명 키를 쓸 수 없었다.
