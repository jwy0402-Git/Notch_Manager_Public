# v0.1.2_B1 구현 보고서 — Smart Transfer Shelf & Intelligent File Archive

## 1. 변경 파일

**Core (Notch_ManagementCore/SmartArchive/, 신규)** — `ArchiveDatabase`(SQLite3·WAL·직렬 큐) · `ArchiveSchema`(v1) · `ArchiveModels` ·
`ArchiveStore`(파일 레코드·수신함 동기화·분석 저장·설정) · `ArchiveStore+History`(이력 upsert·레거시 이전·FTS 검색·삭제) ·
`ArchiveFileSystem`(해시·quick hash·볼륨·정규 경로·위치 확인) · `ArchiveMover`(저널·복구·Undo) · `ArchiveMetadataExtractor` ·
`ArchiveFilenameHint`(Travel Atlas 이식) · `ArchiveClassifier` · `ArchiveRules`(규칙·템플릿) · `ArchiveRetention`(알림·Mode B) · `ArchiveHistoryPeriods`

**App** — 신규 `Managers/SmartArchive/SmartArchiveController(+Actions)`, `Views/SmartTray/`(머리 줄·보내기 버튼·썸네일·안내 줄·기록·상세·검토·규칙·관리)
수정 `FileTrayStore`(follow(bridge)·onScanned·onRemoved·주입), `FileTrayView`(모드·머리 줄·시트 라우팅·행 썸네일·우클릭), `NotchRootView`(attach),
`NotchWindowController`(smartArchive 소유), `NotchBridgeController`(fileReceived 접근), `project.pbxproj`(0.1.2 / 1)

**테스트** — Core `SmartArchive{Store,Mover,Classifier,Performance}Tests`, 앱 `SmartArchiveAppTests`

**릴리스·Android** — `verify_release.py`·`build-android.sh`(JDK 탐색), `test_android_release.py`, `NotchBridge_Android/app/build.gradle.kts`(0.1.2 / 2), `RELEASES.md`

**문서·QA** — `docs/smart-transfer/` 4종, `qa/v0.1.2_B1/`

Proximity Navigation·Glass·NotchBridge 엔진(`Notch_ManagementCore/NotchBridge/`)은 바꾸지 않았다.

## 2. 설계 결정

1. **영구 이력은 엔진 밖에서** — `NotchBridgeController.snapshot`의 끝난 전송을 ID로 upsert. 재시도는 같은 ID라 행이 늘지 않고, 지운 항목은 tombstone으로 재생성을 막는다.
2. **SQLite + FTS5 trigram** — 10만 건 검색과 한국어 부분 문자열("린이집")을 위해. 외부 패키지 없이 시스템 SQLite3(배포 타깃 macOS 12의 SQLite도 trigram 지원 버전 이상).
3. **등록과 분석 분리** — 스캔 즉시 등록, 분석은 백그라운드(동시 2). 256MB 초과 파일은 quick hash만(전체 해시는 다른 볼륨 이동 때).
4. **승인형 이동 + 저널** — DB와 파일 시스템을 한 트랜잭션으로 가정하지 않는다. 목적지 검증 전 원본 삭제 금지, 덮어쓰기 금지.
5. **보내기 주 버튼** — 선택 바(선택 후에만 나타남)에서 머리 줄 고정 위치로. 판단 로직은 `BridgeSendState`(테스트).
6. **DB 위치 격리** — 일반 앱만 파일 DB, 테스트·UI 테스트는 메모리 DB.

## 3. 구현 중 발견·수리한 결함 (테스트로 재현)

| 결함 | 원인 | 수리 |
|---|---|---|
| ✕로 지운 파일이 "트레이 밖"으로 기록됨 | 분석이 레코드 전체를 다시 써서 그 사이의 REMOVED를 덮어씀(이동 상태도 같은 위험) | 분석 열만 고치는 한 문장 UPDATE |
| 한글 검색이 0건 | 파일 URL은 한글을 NFD로, 검색어는 NFC — SQLite 바이트 비교 | 색인 본문·검색어 NFC, 경로 조회는 NFC·NFD 모두 |
| 지운 직후 같은 파일이 다른 경로 키 | `standardizedFileURL`이 파일이 있을 때만 /private를 뗌 | `ArchivePaths.canonical`(부모 폴더 실제 경로 + 이름) |
| 레거시 기록이 링크 폴더에서 트레이와 안 이어짐 | 이전 단계에서 경로 미정규화 | 실시간 공급과 같은 `canonicalized` |
| 경고 게이트 신규 11건 | 다른 파일의 확장이 앱 기본 격리(MainActor)로 추론 | `nonisolated extension ArchiveStore` |

## 4. 알려진 한계

- Quick Look 패널 미리보기는 넣지 않았다(비활성 패널에서 응답 체인 문제) — Quick Look 썸네일 + "열기"로 대신. MKV는 Finder 아이콘.
- macOS 알림 센터는 쓰지 않았다(새 권한 요청). 수신함 위 한 줄 알림만.
- Travel Atlas의 dHash 근접 중복은 쓰지 않았다(판정 기준이 없음). 완전 중복은 SHA-256만.
- exFAT 등 정규화에 민감한 외장 볼륨에서 NFD/NFC 이름이 섞이면 경로 조회는 두 형식을 보지만 파일 작업은 저장된 원문을 쓴다.
- 이력 10만 건 적재+색인 12초(색인을 Swift에서 NFC로 만들기 때문). 검색은 ms 단위.
- QA 번들의 NotchBridge가 키체인 쓰기 실패로 시작하지 않는 문제 — `BridgeKeychainSecretStore.setSecret`이 삭제 결과를 보지 않고 추가만 한다(잠재 결함, 다음 빌드 P0).
- 보관 기간·상세의 "수신일"이 파일 생성일이다(이동·복사로 넣은 오래된 파일이 바로 장기 미정리) — 다음 빌드 P0.
- 보내기 버튼 문구는 신뢰 기기 별칭이다 — 실제 기기 별칭이 LocalSend 무작위 이름("Solid Pineapple")이라 "S25 Ultra"로 보이지 않는다. 문구 정책(모델명·별명 지정)은 사용자 결정이 필요.
- 수신함 위의 전송 진행 줄(BridgeTransferStrip)이 여러 줄일 때의 실제 세로 배치는 GUI로 보지 못했다(QA Bridge 미시작).

## 5. 빌드 안내

```
cd Notch_Management && ./make_app.sh          # macOS + Android 빌드·서명·검증, 통과 시에만 dist/ 게시(이전 산출물은 dist/old/)
./make_app.sh --mac-only | --android-only | --stage-only | --verify
```
- JDK 21은 자동 탐색(JAVA_HOME → `/usr/libexec/java_home -v 21` → Homebrew openjdk@21). Android 서명키는 `~/Library/Application Support/NotchBridge/signing/release.jks`
  (암호는 키체인) — 자동 생성·교체하지 않는다. 인증서 SHA-256은 `scripts/notchbridge-android-cert.sha256`와 대조한다.
- APK 이름 `NotchBridge_v<versionName>_B<versionCode>.apk`, versionCode는 이전 게시보다 커야 한다.

## 6. 빌드 · 배포 결과 (2026-11-02, `env -u JAVA_HOME zsh make_app.sh`)

| 항목 | 값 |
|---|---|
| macOS | `dist/NotchManager_v0.1.2_B1.zip` · SHA-256 `a2ec049d60b2639f4953edc25da40d5ad682b16a0af2e0ee567f9c2763e418be` · 0.1.2 / 1 · Apple Development 서명 · codesign --deep --strict OK · CDHash `eb8859f8…` · 번들 안 키·DB 파일 0 |
| Android | `dist/NotchBridge_v0.1.2_B2.apk` · SHA-256 `e0a59b9dab6141becc883e6a22b418e2a95b1fe8cf6be5da8cd1f22479ae7765` · 0.1.2 / versionCode 2 · 서명 인증서 `F8DC7C1C…DCCB` 고정값 일치(v2) · clean build(testDebugUnitTest + assembleRelease) |
| Manifest | `built_at` 2026-11-02T06:51:16Z · git `e7b7749` + 미커밋 작업 · `source_snapshot_sha256` `444d466f…` = 게시 직후 작업 트리 스냅샷과 일치(B2 검증 스크립트 수정·JDK 탐색·RELEASES 포함) |
| 게시 후 검증 | `[verify] PASS` ZIP·APK — `JAVA_HOME` 없는 셸에서 실행(JDK 자동 탐색 확인) |
| 아카이브 | `dist/old/NotchManager_v0.1.1_B2.zip`(SHA-256 `9f8273e1…` 기록과 일치)·`NotchBridge_v0.1.1_B1.apk`(`e1682b1d…` 일치)·v0.1.0 B1~B4 그대로 |
| 설치 | 하지 않음 — 사용자 설치본은 루트 `make_app.sh` 개발 빌드(0.1.1 / 2) |
| Git | 커밋·푸시·태그 없음. stash 그대로. 작업 전 백업 `~/Desktop/NotchManager_v012B1_Start_*` |

---

# v0.1.2_B2 구현 보고서 — Stability Repair & Real-Device Verification

## 1. 변경 파일

- Core: `NotchBridge/BridgeIdentity.swift`(비밀 읽기 3상태·`BridgeIdentityError`·삭제 없는 저장·열 수 없는 신원 보존) ·
  `SmartArchive/ArchiveModels.swift`(유입 시각·근거, `ArchiveInboxEntry`, 기록 지문) · `ArchiveSchema.swift`(v2 + 이전 백업) ·
  `ArchiveStore.swift`(등록 시 유입 시각, `backfillInboxEntries`) · `ArchiveStore+History.swift`(전송 수신 시각, 기록 지문) · `ArchiveRetention.swift`(기준 변경)
- App: `NotchBridgeController.swift`(별칭·시작 실패 상태·QA 키체인 분리·QA 보호) · `FileTrayBridgeViews.swift`(칩 오류·기기 행·별칭 편집·전송 줄 2줄 제한·파일명/대상 분리) ·
  `TrayHeaderViews.swift`(별칭 이름·줄임·도움말) · `TransferHistoryPanel.swift`·`ArchiveFileDetailSheet.swift`(별칭·유입 시각 표시) · `FileTrayView.swift`(보낸 기기 별칭) ·
  `FileTrayStore.swift`(addedToDirectoryDate) · `SmartArchiveController.swift`(유입 시각 전달·채우기·기록 이름)
- 테스트: Core `NotchBridgeKeychainRepairTests`(10) · `SmartArchiveInboxAgingTests`(11) · B1 보관 기간 테스트 기준 갱신 · 측정 도우미 단조 시계 /
  앱 `SmartTransferB2AppTests`(별칭·시작 안전·전송 줄·유입 시각)
- 버전: `project.pbxproj` 8개 구성 0.1.2 / 2 · Android versionCode 3 · `RELEASES.md`
- QA 도구(`qa/v0.1.2_B2/tools/`): `qaseed`(B1 확장 — 피어 이름·지문 유지·피어 → Mac 보내기) · `qabulk`(3,000장) · `migration-check` · `kcprobe`·`kcreplay` · `qatool`(AX 입력·가상 키·⌘클릭·AX 응답)

Proximity Navigation·Glass·NotchBridge 전송 엔진(`BridgeService`·`BridgeClient`·`BridgeServer`)은 바꾸지 않았다.

## 2. 설계 결정

1. 키체인: 읽을 수 없음 ≠ 없음. 갱신은 같은 호출에서 읽은 항목에만(다른 서명의 갱신은 원래 앱의 암호를 깨뜨린다 — 실측). 삭제하지 않는다.
2. 유입 시각은 등록 때 한 번 — 근거를 함께 저장하고 확인 안 된 시각은 화면에 그렇게 표시.
3. 별칭은 엔진 밖(앱 설정)에 지문 키로 — 엔진·LocalSend 호환 무변경, 전송 대상은 여전히 TLS 지문 고정.

## 3. 알려진 한계

- 실기: Galaxy → Mac 2 GB 이상, 오프라인·다시 시도·취소, Mac 별칭은 실기 미시험(QA PASS). 실물 외장 디스크·작은 패널·키보드 Focus·VoiceOver NOT TESTED.
- 팝오버 폭 384pt 변경은 화면 재확인 전(코드·빌드·게시에는 포함).
- 기록 검색은 별칭으로 찾지 못한다. 트레이 목록 정렬은 생성일 기준 그대로.
- QA 캡처(세션 임시 폴더)는 재부팅으로 사라졌다 — 결과는 AX 기록으로 문서화.
- 사용자 키체인에 QA 항목 2개(10-31, 11-02 `…qa.notchbridge.ab569a49`)가 남아 있다 — 지울지는 사용자 판단.
