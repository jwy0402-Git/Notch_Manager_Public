# v0.1.2_B1 착수 전 감사 (2026-11-02)

실제 파일·프로세스·소스를 기준으로 했다. 사용자 실기 결과와 이번 차수 자동 검증은 구분해 적는다.

## 1. 기준선

| 항목 | 확인 결과 |
|---|---|
| 브랜치 · HEAD | `feat/quota-latest-cli-windows` · `e7b7749` (미커밋 작업 위에서 진행, 커밋·푸시·태그 없음) |
| Stash | `stash@{0}` 1개 — 그대로 보존 |
| 작업 전 백업 | `~/Desktop/NotchManager_v012B1_Start_<시각>` (tracked patch + untracked 소스 tar + `transfer-history.json` 사본 + SHA256SUMS) |
| 실행 중인 앱 | `Notch_Management/Notch Manager.app` 0.1.1 / 2 (사용자가 14:22 루트 `make_app.sh`로 재빌드) |
| dist | `NotchManager_v0.1.1_B2.zip` + `NotchBridge_v0.1.1_B1.apk` + release.json/reports, `dist/old/`에 v0.1.0 B1~B4 |
| 서명 | macOS Apple Development, Android release.jks(키체인 암호) — 인증서 `F8DC7C1C…DCCB` 고정값 |
| 버전 | 작업 시작 시 0.1.1 / 2 → 8개 구성 모두 0.1.2 / 1로 변경 |

## 2. 사용자 실기 결과 (회귀 기준)

| 항목 | 출처 |
|---|---|
| Galaxy S25 Ultra → Mac, Mac → Galaxy, LocalSend 전송 | **사용자 실기 PASS** (v0.1.1 B2) |
| 2.1GB 초과 MKV 수신·디스크 저장 | **사용자 실기 PASS** — 실제 파일 `FileTray/2026-11-02/…mkv` 2,634,204,037바이트 확인 |
| MKV가 File Tray 목록에 없음 | 사용자 보고 결함. 사용자는 이번 지시와 함께 "B2에서는 목록에 보인다"고 알림 |
| Proximity Navigation | 사용자 승인 — 이번 차수 변경 없음 |

## 3. 이전 차수 잔여 사항 처리

| 잔여 | 처리 |
|---|---|
| 게시 후 검증 수리가 B2 소스 스냅샷에 미반영 | 이번 빌드의 소스 스냅샷·manifest에 포함됨 |
| `JAVA_HOME` 없으면 APK 검증 실패 | 원인: 이 Mac에는 시스템 기본 Java가 없음(`/usr/libexec/java_home` 실패). `verify_release.py`·`build-android.sh` 모두 유효한 JAVA_HOME → `java_home -v 21` → Homebrew openjdk@21 순으로 탐색, 테스트 추가 |
| 키보드 Focus · VoiceOver 음성 | 시스템 설정을 바꾸지 않음 — 전체 키보드 접근 꺼짐이라 NOT TESTED 유지 |
| Proximity CPU | 동작 변경 없음. 배포본 기준 측정은 GUI 세션에서만 가능(QA 보고서 참조) |

## 4. File Tray 감사 — MKV 결함 근본 원인

- 저장 폴더 스캔(`FileTrayStore.scan`)은 확장자·UTType 필터가 없다. MKV도 목록 대상이다.
- 수신 완료 → 다시 스캔하는 구독(`.onChange(of: bridge.receivedFileCounter)`)이 **`FileTrayView` 안에만** 있었다. 이 뷰는 파일 탭이 화면에 있을 때만 존재하고, 다시 나타날 때도 스캔하지 않았다.
- 2.6GB MKV처럼 수 분 걸리는 수신이 다른 탭·접힌 노치 상태에서 끝나면 목록은 앱 재시작 때까지 갱신되지 않는다. 사용자의 14:22 재빌드(재시작)가 다시 스캔해 "B2에서는 보인다"와 일치.
- 재현 테스트: `SmartTrayRegistrationTests.receivedFileAppearsWithoutView` — 화면 없이 수신 완료 이벤트만 오면 목록이 그대로임을 확인한 뒤, 수리(저장소가 직접 구독)로 갱신됨을 확인.
- 수리: `FileTrayStore.follow(bridge)` — 항상 살아 있는 저장소가 구독한다. 화면이 열릴 때도 한 번 스캔한다. 별도의 등록 파이프라인을 새로 만들지 않았다.

기존 기능 중 재사용: 날짜 폴더 저장, 경로 기반 행 ID, 드래그 인/아웃, `BridgeStaging`(SHA-256 검증 후 확정), `BridgeTransferHistory`(최근 200건 — 진행·재시도 화면으로 유지).

## 5. Travel Atlas 재사용 감사 (읽기 전용)

위치: `~/Desktop/Travel Atlas` (git `526b317`, TypeScript·Electron·node:sqlite, Swift 프로브 헬퍼). DB·사진·앱 데이터는 열지 않았고 테스트도 실행하지 않았다(빌드 단계가 파일을 쓰기 때문).

| 모듈 | 상태 | 이번 차수 |
|---|---|---|
| 파일명 패턴(`filename-patterns.ts`) | 구현·단위 테스트 | **Swift로 이식** — `ArchiveFilenameHint` + 테스트 벡터 |
| 촬영 시각 신뢰도 순서(`reliability.ts`) | 구현 | **순서 이식** — EXIF+Offset > EXIF > QuickTime > 파일명 > 알 수 없음, 수정일로 대신하지 않음 |
| Moment 묶음(`clusterMedia`) | 구현·테스트 | **알고리즘 이식** — 날짜 변경·40분 초과·마지막 GPS에서 400m 초과 |
| GPS 유효성·median·haversine(`geo.ts`) | 구현 | **이식** — null island 제외 |
| 샘플 해시(`hash.ts`) | 구현 | **이식** — 크기 + 앞·중간·끝 1MiB(빠른 식별용, 완전 중복 판정은 전체 SHA-256만) |
| ImageIO 프로브(`main.swift probeImage`) | 구현 | **구조 재사용** — 헤더만 읽는 EXIF·GPS·크기 추출 |
| 영상 프로브(`probeVideo`) | 세마포어로 async를 막음 | 재사용하지 않고 async로 다시 작성 |
| 검색 | FTS 없음(필터만) | 벤치마크만 — NotchManager는 FTS5 trigram |
| 근접 중복(dHash) | 계산만, 판정 없음 | 미사용 |
| 얼굴·인물 | 없음 | 해당 없음 |
| 아카이브 폴더 라우팅 | 없음(원본 읽기 전용 설계) | 새로 구현 |
| DB 마이그레이션·JobRunner·선택 모델 | 구현 | 구조 벤치마크만(직접 결합 없음) |

## 6. 감사 결과 분류

- **Already Implemented**: 형식 무관 스캔, SHA-256 검증 수신, 최근 전송 목록, 드래그 인/아웃, 저장 폴더 Bookmark
- **Needs Repair**: 수신 완료 재스캔 위치(MKV), `JAVA_HOME` 탐색
- **Reusable**: Travel Atlas 파일명·묶음·GPS·샘플 해시·ImageIO 프로브
- **New Implementation**: 영구 이력(SQLite+FTS5), 파일 레코드, 메타데이터 분석, 분류·규칙, 저널 기반 이동·Undo, 위치 추적, 이력 삭제·초기화, 보관 기간 알림, Galaxy 보내기 주 버튼
- **Not Tested(실기)**: 3,000장 실제 Galaxy 전송, 키보드 Focus, VoiceOver 음성

---

# v0.1.2_B2 착수 전 감사 (2026-11-02 16:10)

| 항목 | 확인 결과 |
|---|---|
| 브랜치 · HEAD · Stash | `feat/quota-latest-cli-windows` · `e7b7749` · `stash@{0}` 그대로 |
| 작업 트리 | 미커밋 45항목(B1 결과물 포함) — 백업 `~/Desktop/NotchManager_v012B2_Start_20261102_161352`(tracked patch · untracked tar · 실사용 `archive.sqlite`(SQLite `.backup`) · `transfer-history.json` · `trusted-devices.json` · `dist/release.json` · SHA256SUMS · Gate A 기준값) |
| 실행 중인 앱 | `Notch_Management/Notch Manager.app` **0.1.2 / 1**(사용자가 B1 게시 뒤 16:05 루트 `make_app.sh`로 설치) — NotchBridge 53317 TCP·UDP 대기 |
| 실사용 DB | 이미 생성(v1): 레거시 기록 마커, 파일 레코드 8 · 세션 3 · 항목 7(B1 사전 점검과 일치) |
| dist | `NotchManager_v0.1.2_B1.zip`(`a2ec049d…`) · `NotchBridge_v0.1.2_B2.apk`(versionCode 2, 인증서 `F8DC7C1C…`) |
| Galaxy 접근 | ADB 없음 → 자동화 불가, 실기는 사용자 조작 · 신뢰 기기 1대 "Solid Pineapple"(모델 Samsung) |
| 외장 디스크 | 없음(/Volumes = Macintosh HD) → 디스크 이미지로 대체(사용자 결정) |
| 키체인 | 실제 앱 항목 `NTS.Notch-Management.notchbridge`(10-31 생성, Apple Development 서명 신뢰) · QA 항목(10-31, 다른 QA 번들 신뢰) · 접근 그룹·엔타이틀먼트 없음 |
| 실제 앱 지문 | `B097C5DF…DF13`(2026-10-30 생성) |
| `make_app.sh` 옵션 | `--mac-only` · `--android-only` · `--verify` · `--stage-only` · `--adhoc` (루트 `make_app.sh`는 개발 설치용) |

## B1 결함 매트릭스 → 처리

| 결함 | 우선 | 처리 · 근거 문서 |
|---|---|---|
| QA 번들 NotchBridge 시작 실패 | P0 | 원인 확정(삭제 -25244 무시 → 추가 -25299) · 수리 — KEYCHAIN_REPAIR_REPORT |
| 키체인 삭제 후 재생성 | P0 | 삭제 제거, 읽은 항목만 갱신 — KEYCHAIN_REPAIR_REPORT |
| 보관 기간 계산(생성일) | P0 | 유입 시각 v2 — INBOX_AGING_REPAIR |
| 보내기 버튼 기기 이름 | P0 | 사용자 별칭 — DEVICE_ALIAS_IMPLEMENTATION |
| 보내기 버튼 실전송 GUI | P1 | QA PASS · 실기 PASS — GUI_REGRESSION / REAL_DEVICE |
| Galaxy E2E | P1 | 실기 PASS(양방향) · 일부 PARTIAL — REAL_DEVICE |
| 대량 사진 | P1 | 생성 JPEG 3,000장 실측(사용자 결정) — BULK_ARCHIVE |
| Finder · 기록 초기화 GUI | P1 | QA PASS — GUI_REGRESSION |
| 실물 외장 디스크 | P1 | NOT TESTED(디스크 이미지 PASS) |
