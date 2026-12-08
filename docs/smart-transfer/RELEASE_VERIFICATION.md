# v0.1.2_B2 릴리스 검증

## 1. 산출물

| 항목 | 값 |
|---|---|
| 명령 | `env -u JAVA_HOME zsh Notch_Management/make_app.sh` (통합: Android 빌드·서명 → macOS Clean Build·서명 → 검증 → 통과 시에만 게시) |
| 빌드 시각 | 2026-11-03T00:15:56Z (09:15 KST) |
| Git | `feat/quota-latest-cli-windows` `e7b7749` + 미커밋 작업 · `source_snapshot_sha256` **`c5d872ac4ebb9544004c412ffad145a9025dd75bfe0c92b7556680d7524738f2`** = 게시 뒤 작업 트리 다시 계산값과 일치 |
| macOS | `dist/NotchManager_v0.1.2_B2.zip` · SHA-256 **`8fb029b483828442f4a9555cc91795e50e728f610ad466998b6e8b48de1df45c`** · 206,129,684 B · 0.1.2 / 2 · `NTS.Notch-Management` · Apple Development 서명(지정 요구사항 = identifier + 인증서) · `codesign --deep --strict` OK · CDHash `a5c7855775a914510e2618b0d6bad43658478927` · 번들 안 키·DB 파일 0 |
| Android | `dist/NotchBridge_v0.1.2_B3.apk` · SHA-256 **`d364d106a9392fd2d3ee3fb27ccc4279e4bd03f0230b7213e10b72515bc67a81`** · `com.nixuslab.notchbridge` 0.1.2 / versionCode 3(이전 게시 2보다 큼) · v2 서명 · 인증서 `F8DC7C1C…DCCB` = 고정값(`scripts/notchbridge-android-cert.sha256`) · 기존 Release 키(키체인 암호) 그대로 |
| 보고서 | `dist/release.json` · `dist/reports/{build_manifest.json, build_verification.md, checksums.sha256}`(파이프라인 출력) · `test_results.md`는 게시 뒤 손으로 쓴 요약(파이프라인 출력 아님, checksums에 없음 — 추가 뒤 `--verify` PASS) |
| 이전 산출물 | `dist/old/NotchManager_v0.1.2_B1.zip`(`a2ec049d…` 기록과 일치) · `dist/old/NotchBridge_v0.1.2_B2.apk`(`e0a59b9d…` 일치) · `NotchManager_v0.1.2_B1.release.json` · 그 밖의 이전 산출물 그대로 |

## 2. 게시 후 검증

| 검증 | 결과 |
|---|---|
| `make_app.sh --verify` — `JAVA_HOME` 없음 | `[verify] PASS` ZIP · APK(JDK 자동 탐색) |
| `make_app.sh --verify` — `JAVA_HOME=/opt/homebrew/opt/openjdk@21/…` | `[verify] PASS` ZIP · APK |
| ZIP 풀어 확인 | 0.1.2 / 2, 서명 strict OK, 키·DB 파일 0, 별칭 코드 포함 |
| 소스 스냅샷 | 게시 후 다시 계산 = 매니페스트 값 |

## 3. 빌드 전 CI (`env -u JAVA_HOME npm run ci`)

Core 592 · 앱 579 · 릴리스 스크립트 49 · Android 단위 테스트 통과 · 커버리지 TOTAL 31.17%(하한 22.8, 위반 0) · 경고 기준선 23 = 현재 23(신규 0).
중간 실패 2건과 처리: ① 경고 1건(`nonisolated` 함수가 MainActor 상수 참조) — 상수를 `nonisolated`로(기준선을 올리지 않음)
② 규모 테스트 1건 — 측정 중 Mac 잠자기로 `Date` 기준 976초가 잡힘(테스트 실제 소요 1.1초, `pmset` 로그로 확인) → 측정 도우미를 단조 시계(`systemUptime`)로 바꿈.

## 4. 실제 앱 업데이트(B1 → B2) — Gate A

| 항목 | B1 기준값 | B2(사용자 설치 11-02 17:49 · 재부팅 11-03 09:09 · 재설치 09:2x · 실기 뒤) |
|---|---|---|
| TLS 지문(53317) | `B097C5DF…DF13` | 같음 |
| `identity.p12` SHA-256 | `26d7e32d…` | 같음(수정일 11-01) |
| 키체인 항목 mdat | `20261031215943Z` | 같음 — 키체인 쓰기 0회 |
| 신뢰 기기 | `cc6471a2…`(1대) | 업데이트·재설치 뒤 같음 → 실기 중 사용자가 Companion을 신뢰해 2대(기존 기기 유지) |
| 기록 DB | v1 | v2 + `archive.sqlite.v1-backup`(17:49), 유입 근거 transfer 6 · directoryAdded 2(사전 점검과 일치) |

## 5. 설치

- 게시 ZIP은 설치하지 않았다. 사용자 설치본은 같은 소스 스냅샷의 루트 `make_app.sh` 빌드(CDHash `02b5ce59…` — 11-02 17:49 빌드와 같은 값).
- Android: 사용자가 Mac → Galaxy로 B3 APK를 보냈다(설치 여부·업데이트 호환은 사용자 확인 필요).
