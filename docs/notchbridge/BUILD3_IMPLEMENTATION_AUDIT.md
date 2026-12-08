# v0.1.3 Build 3 — Phase 0 기준 감사·구현 계획 (2026-11-15)

원문: `qa/v0.1.3_B3/DIRECTIVE.md`. 이 문서는 감사 시점의 사실과 계획이다. 구현·검증 결과는 `BUILD3_TEST_REPORT.md`·`BUILD3_RELEASE_REPORT.md`에 적는다.

## 1. 기준선

| 항목 | 값 |
|---|---|
| 저장소 | `feat/quota-latest-cli-windows` @ `e2ad825`, 작업 트리 깨끗함, 기존 stash 1개(보존) |
| 설치된 macOS 앱 | 0.1.3 (Build 2), CDHash `9748ea6a` (2026-11-13 설치) |
| 게시본 | `dist/v0.1.3_B2/` — macOS zip · Windows exe(자체 서명, 일반 + 개인용) · Android `NotchBridge_v0.1.2_B3.apk`(B3 APK 그대로) |
| Android | `NotchBridge_Android` 단일 모듈, compileSdk 36 · **minSdk 29** · targetSdk 36 · versionCode 3 · versionName 0.1.2 |
| Android 서명 | `~/Library/Application Support/NotchBridge/signing/release.jks` + 키체인, 고정 인증서 `F8DC7C1C…DCCB`(`scripts/notchbridge-android-cert.sha256`, 수정 금지) |
| Windows | Rust(`NotchBridge_Windows`, eframe·트레이), 엔진 `nb-localsend`, 자체 서명 키 보존 |
| 실행 환경 | 이 Mac: Android SDK·에뮬레이터 AVD `NixusPoC_API36` 있음, adb 연결 기기 없음. Windows 실행: GitHub Actions `notchbridge-windows.yml`(수동 실행, windows-latest에서 `cargo test --workspace`) |

## 2. 기능별 판정 (REUSE · EXTEND · REPAIR · NEW)

### Feature A — 송신 원본 정리

| 항목 | Windows(Rust) | Android(Kotlin) |
|---|---|---|
| 송신 기록 영속 | REUSE — `history.json`, 레코드 1건 = 전송 1건(파일 여러 개), 최근 200건 | REUSE — `history.json`, 레코드 1건 = 파일 1개, 최근 300건 |
| 원본 참조 | EXTEND — 경로·크기·SHA-256 있음 / **수정 시각·파일 식별자 없음** | EXTEND — URI 문자열·크기 있음 / **SHA-256·수정 시각·원본 종류 없음**(SHA는 계산 후 버림) |
| 수신 확인 | **REPAIR** — 수신기가 일부 파일을 고르면 나머지를 건너뛰고도 `COMPLETED`, 204(받을 파일 없음)도 `COMPLETED` → 파일별 200 응답 기록 필요 | EXTEND — 200 뒤에 `COMPLETED`(파일 단위 레코드라 파일별 확인과 같음), 확인 표시 필드 추가 |
| 원본 권한 | 해당 없음(경로) | **제약** — 공유 시트의 일시 읽기 권한뿐, `takePersistableUriPermission` 없음 |
| 휴지통 API | NEW — `IFileOperation` + `FOFX_RECYCLEONDELETE`, 진행 sink에서 휴지통 불가 항목 중단·`psiNewlyCreated` 확인, 드라이브 종류·`SHQueryRecycleBin` 사전 확인 | NEW — `MediaStore.createTrashRequest`(**API 30+**, Android 10은 숨김), SAF는 `MediaStore.getMediaUri`로 MediaStore 항목일 때만, 그 밖은 미지원 |
| 이력만 삭제 | NEW — 개별 삭제 없음 | EXTEND — 전체 "지우기"만 있음 → 개별 삭제 |
| UI | NEW — 기록 다중 선택·확인 창·결과 | NEW — 기록 다중 선택·확인 창·시스템 승인 연결 |

### Feature B — Android ↔ Windows 같은 LAN

| 항목 | Windows | Android |
|---|---|---|
| 수신 서버 | REUSE — HTTPS mTLS 53317, LocalSend v2.2 | REUSE — raw SSLServerSocket mTLS 53317~53327, 5개 엔드포인트 |
| 송신 | REUSE — 신뢰 기기에만 | REUSE — 신뢰 기기에만, 64KB 스트리밍, Long 크기 |
| 탐색 | REUSE — 멀티캐스트 announce·응답, 1분 재알림 | REUSE — 멀티캐스트, MulticastLock, 시작 시 2회·수동 새로고침 |
| 수동 연결 | REUSE — `add_device`(고정 지문 확인), **개인용 설치 UI에는 없음** | REUSE — "IP로 추가"(응답 지문 = 실제 TLS 인증서 지문 확인) |
| 개인용 설치 단일 대상 | **REPAIR** — `only_peer`가 지정 Mac 외 모든 기기를 403(Android는 "상대가 거절"로 보임) → 지정 Mac은 기본 대상으로 두고 사용자가 신뢰한 기기는 허용 | 해당 없음 |
| 신뢰 UI | EXTEND — 일반 설치에는 "같은 네트워크 기기 → 신뢰…"가 있고 개인용 설치 화면에는 없음 | REUSE — 첫 신뢰 확인 창에 지문 앞 8자, 해제·다시 신뢰·삭제 |
| 대상 선택 | EXTEND — 보내기 화면이 "받는 Mac" 고정 | EXTEND — 문구만 Mac 전제, 로직은 기기 종류 무관 |
| 들어오는 연결이 막힌 PC | 가져가기는 Mac만(B2) | inbox 없음 → **회사 PC로 Android → Windows 불가**(결정 필요) |
| 대용량(2GB+) | REUSE — u64·스트리밍 | REUSE — Long·스트리밍 |
| 상호운용 시험 | Swift 하네스만 있음 | JVM 루프백 시험 있음, Rust ↔ Kotlin 시험 없음 → NEW |

## 3. 정책 결정(지시서에서 하나로 해석되는 것)

- 원본 정리는 **사용자가 조작하는 송신 기기의 로컬 파일**에만 한다. 상대에게 삭제·수정 요청을 보내지 않는다.
- 자격: `COMPLETED` + **그 파일의 200 수신 확인** + 전송 당시 SHA-256 기록 + 원본 존재·접근 가능 + 크기·수정 시각(·파일 식별자) 동일 + 실행 직전 SHA-256 재확인 + 같은 원본의 대기·진행 중 송신 없음 + 사용자 확인. 증거가 없는 이전 기록은 `전송 완료 확인 불가`로 두고 보완하지 않는다.
- 휴지통을 쓸 수 없으면 원본을 그대로 둔다(영구 삭제로 바꾸지 않음). Windows는 고정 디스크만, 네트워크·이동식 USB·UNC는 미지원으로 분류한다.
- Android에서 원본을 다시 읽을 권한이 없으면(앱 재시작 후 공유 권한 만료) 동일성을 자동 확인할 수 없으므로 `확인 필요`로 두고 시스템 휴지통 확인 창(항목 미리보기 포함)에서 사용자가 직접 확인하게 한다.
- 처음 보는 기기에서 온 전송은 **신뢰(페어링)해야 받는다**: 승인 창에 지문 앞 8자를 보이고 "신뢰하고 받기 / 거절"만 둔다. 신뢰한 기기는 지금처럼 매번 승인(자동 받기 기본 꺼짐).
- Android APK 이름은 지시서대로 `NotchBridge_Android_v0.1.3_B3.apk`, 내부 versionCode는 4(기존 3보다 크게), versionName 0.1.3.

## 4. 사용자 결정 (2026-11-15~16)

1. **회사 PC와 Galaxy**: 회사 PC는 Symantec 설정으로 통제되지만 B2 가져가기로 Mac과 모든 방향이 된다(사용자 확인). 같은 방식을 Android에 쓴다 —
   Windows가 모든 연결을 먼저 연다. Windows → Galaxy는 Windows가 보내고, Galaxy → Windows는 Galaxy가 "보낼 목록"에 올리면 Windows가 가져간다
   (Windows가 최근에 확인해 간 경우. 들어오는 연결이 되는 망에서는 지금처럼 밀어 넣기도 가능). Windows는 Galaxy 발견 신호를 못 받을 수 있으므로
   개인용 설치에도 "IP로 추가"·마지막 주소 기억을 두고, Galaxy 핫스팟에 붙은 경우 기본 게이트웨이를 후보로 확인한다(망 스캔 없음).
2. **dist**: 11/13 구조 유지(`dist/v0.1.3_B3/{NotchManager_macOS, Android_NotchBridge, Windows_NotchBridge}`), APK 이름 `NotchBridge_Android_v0.1.3_B3.apk`(versionCode 4). 이전 이름 APK도 계속 인식.
3. **Windows 러너**: 승인 — 작업 브랜치 push + `notchbridge-windows.yml` 수동 실행(main·PR·태그 없음).
4. **Galaxy 실기**: USB 디버깅 연결 가능 — 실기 확인 단계에서 요청한다(시험 파일만 사용).

## 5. 단계 계획

1. **Phase 1 데이터 모델** — Rust `TransferFile`에 수정 시각·파일 식별자·수신 확인·정리 상태/감사 기록(기본값으로 이전 기록 호환), Kotlin `TransferRecord`에 SHA-256·수정 시각·원본 종류·MediaStore URI·정리 상태/감사 기록.
2. **Phase 2 Windows 휴지통** — `nb-localsend` 정리 엔진(자격 판정·실행·이력만 삭제, 휴지통 백엔드는 주입), `NotchBridge_Windows` `IFileOperation` 백엔드, IPC·기록 화면.
3. **Phase 3 Android 휴지통** — 송신 시 메타데이터 저장, 판정, `createTrashRequest`, 기록 화면.
4. **Phase 4~7 LAN 피어** — Windows 단일 대상 완화·신뢰 화면·IP로 추가·대상 선택, Android 문구·대상, (결정 1에 따라) Android 가져가기, Rust ↔ Kotlin 상호운용 시험, 2GB+ 시험.
5. **Phase 8~9** — UI·기록 정리, 전체 회귀(Rust·Swift Core/App·Android JVM·Python).
6. **Phase 10** — 실기: 사용자 PC·Galaxy(가능 범위), 에뮬레이터는 실기와 구분해 기록.
7. **Phase 11~12** — 버전 0.1.3 B3, `make_app.sh --android-build` 통합 클린 빌드, 서명·해시·manifest 검증, 보고서.
