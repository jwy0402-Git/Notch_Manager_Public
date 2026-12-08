# NotchManager v0.1.2 Build 3 — 동일 빌드 수리 2차 보고서

Smart File Tray Workflow Consolidation · Ghost Reference Repair · Collection Auto-Review · Duplicate Cleanup · NotchBridge Audit

작성: 2026-11-04 · Version 0.1.2 / Build 3 (변경 없음) · 내부 수리 후보 3·4·5(미게시, 권장 5)

---

## A. 판정 (Executive Verdict)

- 판정: **CONDITIONAL** — 지시서의 구현·데이터 안전·자동 회귀·GUI(1~18, 16.2) 기준은 수리 후보 4에서 모두 통과했고, 후보 5는 최종 검토에서 나온 Core 동작 2건(대표본 동점 처리, 보관 직후 자동 격리 범위)만 고친 빌드다(Core·앱 테스트·대량 시험 통과, GUI는 후보 4 결과를 승계 — 화면 변경 없음). 조건으로 남은 것은 외부 결정과 검증 불가 항목이다:
  ① 같은 Release Identity로는 게시할 수 없음(새 Build 필요 — 이번 지시서가 금지) ② 설치 앱은 아직 2026-11-03 17:14 세션 밖 빌드(후보 5 설치는 승인 대기, 설치하면 실사용 DB v4→v5 — 사본 dry-run 통과)
  ③ Galaxy 실기·핫스팟 모바일 데이터 실측 UNVERIFIED ④ 유사 사진 판정 기준은 합성 이미지로만 보정.
- Version 0.1.2 / Build 3 — `MARKETING_VERSION`·`CURRENT_PROJECT_VERSION` 변경 없음.
- 후보 식별(권장 = 5): 수리 후보 5 — `~/Desktop/NotchManager_v012B3_RepairCandidate_5/` zip SHA-256 `552e9004028143f2baa43745117548274a19f8a4ab97215072efccffa885feb3`, CDHash `1b305ac92e1c8f1139f0c5ed4720e3340b8b891f`, 소스 스냅샷 `a8305d26…`.
  후보 4(`9fb3026d…`, CDHash `ccdd846b…`)는 GUI 2차 통과 빌드, 후보 3(`af2337e2…`, `52c911a8…`)은 GUI 1차에서 결함 5건이 나온 빌드 — 둘 다 증거용으로 보존.
  후보 4 → 5 차이: 대표본 ⑤ 먼저 받은 원본 ⑥ 충돌 접미사 없는 이름(전에는 동점이면 ID 순 — GUI 1차에서 재전송본이 남음), 보관 직후 자동 격리를 이번 보관 파일이 든 그룹으로 한정·재개는 격리 없음, 분석 중 추가 보관은 합쳐 재실행, RELEASES 문구. 화면 코드 변경 없음.
- 게시 자격: 같은 Release Identity(v0.1.2_B3)로는 공식 게시본을 대체할 수 없다(`publish_release.py`가 같은 식별자·다른 내용 게시를 거부). 게시하려면 새 Build가 필요하며 이번 지시서는 버전 변경을 금지하므로 게시하지 않았다.

## B. 빌드 · 설치 안전

| 항목 | 값 |
|---|---|
| 설치된 앱 | `Notch_Management/Notch Manager.app` — CDHash `6b106f8a…`(2026-11-03 17:14 세션 밖 루트 `make_app.sh` 빌드, 후보 1과 같은 소스). 이번 작업 중 바뀌지 않음 |
| 실행 중 바이너리 | pid 12173(2026-11-03 18:28 시작), 실행 파일 서명 CDHash `6b106f8a…` — 설치 번들과 같음 |
| 게시 B3 앱 | `_backups/Notch Manager.20261103-171449.app` CDHash `3ff05a5c…` 보존 |
| 수리 후보 1·2 | `~/Desktop/NotchManager_v012B3_RepairCandidate_1|2/` 보존(CDHash `4095667c…` · `0d0b31c6…`) |
| 수리 후보 3·4·5(이번) | `…_RepairCandidate_3/`(`52c911a8…`) · `…_4/`(`ccdd846b…`) · `…_5/`(`1b305ac9…`, 권장) — 설치하지 않음 |
| 시작 백업 | `~/Desktop/NotchManager_v012B3R2_Start_20261103_190350/`(DB `.backup` 2회, tracked.patch, untracked.tar.gz, dist 해시, 보관 트리) |

설치 충돌 방지(구현):
- `scripts/install-guard.zsh` — 같은 설치 대상에 대한 단일 작성자 잠금(원자적 `mkdir`, 소유 pid·시각·실행 주체 기록, 끝난 작업의 잠금은 원자적 이름 바꾸기로 정리, 막 만든 잠금은 보호, 부모 작업의 잠금은 부모 pid일 때만 이어받음).
- `scripts/build-standalone.sh` — xcodebuild 전에 잠금, 교체 전후 CDHash·실행 중 프로세스 확인, 설치 기록 `_backups/install-log.tsv`(시각·이전/새 CDHash·백업·HEAD·실행 주체).
- 루트 `make_app.sh` — 기본은 **빌드만**(임시 폴더). 설치는 `--install`, 실행은 `--launch`(또는 `--run`). 사용자가 직접 이 스크립트를 쓰던 방식이 바뀐다: 이전처럼 설치·실행까지 하려면 `./make_app.sh --run`.
- (2026-11-04 11시 추가 수리) 루트 `make_app.sh` 기본 빌드 결과를 임의의 `/tmp/notch-stage.*` 대신 고정 위치 `Notch_Management/build/staged/Notch Manager.app`(git 무시)에 두고, 끝에 결과·설치(`--run`)·`dist/` 게시 명령을 안내한다(사용자가 10:55·11:08에 실행한 빌드는 성공했지만 결과가 `/tmp`에만 남아 "dist까지 안 간다"로 보였다). 게시 파이프라인(`Notch_Management/make_app.sh`)은 같은 Version·Build가 이미 `dist/`·`dist/old/`에 있으면 **빌드 전에** `PUBLISH_BLOCKED`(종료 73)로 멈추고 해결 방법을 안내한다(전에는 Android·macOS 빌드를 다 마친 뒤 게시 단계에서 Python traceback으로 실패). 게시 실패 시 `PUBLISH_FAILED` 안내, 설치 기록 HEAD를 저장소에서 읽음(임시 대상이면 "?"), staging 기록은 event `stage`, 시험 실행은 임시 폴더를 만들지 않음. 테스트 4건 추가(Python 65/65).
- `qa/v0.1.2_B3R2/tools/qa-identity.sh` — QA 시작 때 설치 앱·QA 번들·실행 프로세스 CDHash를 기록하고 끝에 다시 비교(바뀌면 `QA_INVALIDATED`).
- 한계: 잠금은 이 스크립트들을 거치는 작업에만 적용된다. Finder나 다른 도구가 앱을 직접 바꾸는 것은 막지 못하고, 설치 기록·CDHash 비교로 탐지한다.
- 검증: `scripts/tests/test_install_guard.py` 11건(동시 작성자 거부, 끝난 잠금 정리·기록, 막 만든 잠금 보호, 남의 잠금 해제 안 함, 상속 조건, 기록 형식, 루트 스크립트 기본=빌드만·플래그·사용법, 빌드 스크립트의 잠금 위치, 실제 앱 미사용) PASS.

## C. Smart File Tray UX 감사

현재(게시 B3·후보 1) 여정 — 코드와 실사용 DB 기록으로 추적(실제 앱은 사용자가 쓰는 중이라 GUI로 이전 흐름을 따라가지 않았다: GUI 기준 UNVERIFIED):

| 단계 | 화면·동작 | 문제 |
|---|---|---|
| 수신 | File Tray 수신함(트레이 폴더 스캔) | — |
| 지정 | 선택 → "모음에 추가" → 모음 피커(가상 소속만) | 지정 직후 수신함에 그대로 남아 "옮겼는데 안 빠짐"처럼 보임(실제로는 보관 전) |
| 보관 | 모음 탭 → 모음 상세 → 아래 "보관하기 — N개 이동" | 다른 화면에 있어 다음 동작이 불분명. "0개 이동"·"확인 필요 N개"의 뜻이 지정 화면에서 안 보임 |
| 제거 | 행의 ✕ · 선택 "삭제" · 아래 휴지통 "전체 비우기" | **확인 없이 `FileManager.removeItem`(영구 삭제, 휴지통 아님)**. 레코드만 REMOVED, 모음 소속은 남아 Ghost |
| 재분류 | 모음 상세 → 다른 모음으로 이동(검토 시트) | 정상(후보 1·2에서 구현) |

변경(After):
- 수신함: 보기(미정리 기본 · 숨긴 항목 · 전체 · 보관 완료는 기록으로), 선택 막대의 주 동작 **"선택한 파일 분류하기"**, 숨기기, 보조 메뉴(모두 선택·복사·규칙 기반 정리 제안·**실제 파일 삭제…**), 아래 휴지통 → "모두 숨기기".
- 행: ✕ → 숨기기(👁), 배지 "보관 대기 · 모음" / "보관 중" / "보관 실패" / "이미 보관됨", 우클릭 "분류하기·숨기기·실제 파일 삭제…".
- 3단계 시트 ①받기 → ②분류 → ③보관(Dry Run) → 결과(완료·실패, Finder·모음 열기, Auto-Review 상태, 되돌리기). 보관 대기 파일은 수신함 위 CTA로 바로 ③.
- 재분류는 모음 상세 → 분류(검토 시트) → 물리 재배치(기존 경로 유지).

## D. Ghost 참조 조사

- 경위(한 파일 예): 18:27:52 수신 → 모음 지정 → 수신함 ✕(파일 영구 삭제, 레코드 REMOVED, 소속 유지) → 18:29:42 같은 경로로 재수신 → `current_path`로 찾지 못해 새 레코드 → 모음 지정 → 18:32:29 보관.
- 원인 분류: **실제 파일 삭제**(✕가 영구 삭제) + **Inbox 항목 삭제와 소속의 결합 부재**(소속이 파일 없는 레코드를 가리킴) + 재수신 시 새 레코드. Thumbnail Cache 누락·권한 문제 아님(캐시 키는 경로·수정 시각이라 이동하면 다시 만든다).
- 실제 파일 존재: Ghost 14의 원본은 없음(휴지통도 아님), 같은 내용의 보관본 14개는 모두 존재.
- REMOVED 41 중 보관본이 없는 16건(대부분 이전 날짜의 테스트 파일·빌드 산출물)은 이전 빌드의 ✕로 영구 삭제된 것으로 보인다 — 사용자가 의도했는지는 단정하지 않는다. 목록은 E절 부록.
- 수리: ✕=숨기기(파일 그대로), 실제 삭제=확인 후 휴지통(경로·모음 소속 표시), 모음의 파일 없는 소속은 "파일 없음"(같은 내용 남음 여부) + 확인 후 정리(저널 reassign, 되돌리기 가능), 썸네일은 파일이 없으면 경고 아이콘(빈 아이콘 아님), 같은 내용이 보관된 수신함 파일은 "이미 보관됨".
- 실데이터 Ghost 14건은 자동으로 지우지 않았다(사용자가 모음 화면에서 "정리…"로 승인해야 함).
- 회귀 테스트: Core `InboxVisibilityTests`(숨김 비파괴·동기화·보관/되돌리기 후 재평가, Ghost 재현·twin 판정·정리·Undo, 이미 보관됨), 앱 `B3R2ControllerTests`(숨김·정리), 기존 앱 테스트 휴지통 동작으로 갱신.

## E. 수신함 수명주기

- 상태 분리: 전송(이력) · 보관(lifecycle) · 수신함 표시(`inbox_hidden_at`, v5) · 모음 소속 · 실제 파일.
- 기본 표시: 미정리·보관 대기·보관 중·실패·확인 필요 = 표시 / 보관 완료 = 자동 제외(파일이 보관 위치로 옮겨짐) / 사용자 숨김 = 숨김.
- 숨김은 DB만, 보관·되돌리기가 확정되면 숨김을 풀어 실제 위치로 재평가(되돌려 수신함에 오면 보임). 재실행 후 유지(DB).
- 보관 완료 파일은 모음·기록(정리됨 배지)에서 계속 조회.
- 부록 — 보관본 없는 REMOVED 16건(수신 시각): 2026-10-14 1건, 2026-11-02 8건(사진 5·영상 1·이미지 1·기타), 2026-11-03 7건(APK 1·이미지 2·텍스트 4).

## F. 모음 Auto-Review

- 파이프라인: 보관 완료 → 파일 존재 확인 → 완전 동일 계획·격리(이동 큐와 직렬화) → 사진 특징(캐시) → 유사 사진 그룹 → 세부 분류안 → `SUGGESTIONS_READY`. 실패해도 보관은 되돌리지 않음(`FAILED` + 오류).
- 상태: NOT_ANALYZED · QUEUED · ANALYZING · SUGGESTIONS_READY · REVIEWED · APPLIED · FAILED(`collection_reviews`). 분석 중 종료 → 다음 실행 때 대기열로 재개.
- 자동 실행 범위: 이 빌드에서 완료된 보관·재분류가 끝날 때 그 모음에 대해 실행되며, **완전 동일 자동 격리는 이번에 보관된 파일이 든 그룹만**(그 파일이 기존 파일과 같으면 먼저 받은 쪽을 남기고 이번 파일을 격리). 기존 파일끼리의 중복은 옮기지 않고 요약에 "다시 분석으로 정리"라고 남긴다.
  앱 시작 때 기존 모음을 분석하지 않는다. 모음 화면 "중복 검사·세부 분류 시작/다시 분석"(확인 대화상자)이 모음 전체를 정리한다. 재시작 재개는 대상 파일을 알 수 없어 격리 없이 분석만 한다.
  보관 후 자동 검사를 끄는 설정 화면은 이번 후보에 없다(코드 경로만 있음 — 남은 문제 참고).
- 증분: 파일별 특징을 내용 해시·알고리즘 버전으로 캐시 — 같은 내용이면 다시 계산하지 않음(3,000장 재실행 시 새 계산 0).

## G. 중복 탐지

- 완전 동일: 디스크 크기로 후보 → 결정 시점 SHA-256 재계산(저장 해시와 다르면 "변경 감지"로 보류). 이름·촬영일은 쓰지 않음.
- 대표본: ① 보존 고정 ② 보관 완료·위치 검증 ③ 이 모음 폴더 ④ 소속·태그 수 ⑤ 먼저 수신함에 들어온 파일(재전송본보다 원본) ⑥ 충돌 접미사(" (1)", " 2") 없는 이름 ⑦ ID 순. 중복본의 다른 모음 소속은 대표본으로(가상), 같은 묶음이라 함께 복원. 앱 내부 태그(`tags`)는 대표본으로 옮기지 않는다(남은 문제).
  - 후보 4까지는 ⑤⑥이 없어 동점이면 ID 순 — GUI 1차에서 재전송본(`IMG_3001 (1).jpg`)이 남고 원본이 격리됐다. 후보 5에서 수정(Core 테스트 `representativePrefersOriginal`).
- 자동 격리 보류: 보존 고정 · 진행 중 작업 · Finder 태그가 대표본과 다름 · 해시 계산 실패 · 심볼릭 링크 · 파일 없음(REMOVED는 후보·대표본 모두 아님).
- 유사 사진: dHash ≤ 8(+비율 2%) = 같은 사진의 다른 버전, Vision feature print ≤ 0.25 + 촬영 10분 이내 = 연속 촬영·유사 장면. **합성 이미지로만 보정**(실제 사진 분포 미검증). 추천 보존본: 같은 사진은 해상도 > 편집 흔적 없음 > 메타데이터 > 압축 손실 > 선명도, 유사 장면은 선명도 > 해상도 > 메타데이터. 근거 문구, "원본 여부는 단정할 수 없음". 자동 격리 없음 — 보존본 변경·모두 유지·건너뛰기·고른 후보 격리. 결정한 그룹은 다시 묻지 않음.

## H. 중복 정리 보관함

- 위치: 보관 위치의 `_중복 정리 보관함/<원래 상대 경로>/`. 모음 폴더 이름으로 쓸 수 없고(자동으로 " (모음)" 붙임), 이전 보관 연결에서 제외.
- 저널: quarantine(보관→보관함)·quarantineRestore(Undo 경로)·purge(최종 삭제) — 상태는 이동 확정과 같은 트랜잭션. 단계별 중단 복구 테스트(계획 직후·이름 바꾼 직후·위치 기록 직후, 최종 삭제 계획 직후·삭제 직후, 복원 중) PASS.
- 화면: 격리 파일·그룹·격리 중 용량·최종 삭제 시 예상 확보·실제 확보·복원/삭제 수, 선택/전체 복원, 선택/전체 최종 삭제(한 번 승인 → 파일마다 대표본 존재·해시·격리본 불변·진행 중 작업 재확인 → 통과한 것만 삭제, 남긴 파일과 이유 보고).
- 용량: 예상(논리 크기 합) · 격리 중 · 실제 확보(삭제 전후 볼륨 여유 공간 차이) — APFS 복제·압축으로 다를 수 있다고 표시.

## I. 세부 분류 추천

- 차원: 활동(3시간 간격) · 촬영일 · 장소(GPS 1km, 이름 추측·역지오코딩 없음) · 시간+장소 · 전송 묶음 · 파일 이름 유형 · 유사 장면 · 월(여러 달) · 기존 세부 모음에 추가(증분).
- 평가: 적용 수/전체 · 메타데이터 비율 · 그룹 수·크기 분포 · 미분류 · 이미 분류됨 · 근거 신뢰도. 점수 = 0.45·적용률 + 0.25·균형 + 0.15·(1−1장 그룹 비율) + 0.15·신뢰도(높음 1·보통 0.6·낮음 0.3). 그룹 2개 미만·30개 초과·적용률 30% 미만은 제외, 같은 분할은 하나만(연/월 반복 제안 방지). 가중치는 휴리스틱(실데이터 검증 없음).
- 편집: 이름 · 파일 다른 그룹으로/새 그룹으로 · 합치기 · 반으로 나누기 · 제외 · 그룹 삭제 · 기존 세부 모음에 추가.
- 물리 적용: 세부 모음 = 상위 모음 폴더 안 하위 폴더(`collections.parent_id`, v5). 물리 위치는 하나(세부 모음), 상위 모음 소속 유지, 다른 세부 모음은 가상. 적용 계획(Dry Run, 같은 이름은 새 이름·덮어쓰기 없음) → 승인 → relocate 저널 → 되돌리기. 중첩 폴더 금지 규칙은 상위·세부 관계만 예외. 세부 모음이 있는 상위 모음은 삭제·합치기 불가, 이름은 폴더를 유지한 채 이름만 변경, 세부 모음 이름 변경은 상위 폴더 안에서만.

## J. NotchBridge 네트워크 감사

상세: `docs/smart-transfer/NOTCHBRIDGE_NETWORK_AUDIT_B3R2.md`(코드·설정·네트워크 변경 없음, IP·지문 마스킹 — 본문에는 프로토콜 상수인 multicast 주소만).

- 실제 구조(코드 확인): LocalSend v2.2 호환 — 탐색 UDP multicast `224.0.0.167:53317`, 전송 HTTPS(mTLS) TCP 53317, 상대 기기 IP로 직접(relay·cloud·analytics·외부 DNS 경로 없음 — Mac·Android NotchBridge 소스에 외부 URL 없음을 직접 재확인). 인증 = 인증서 지문 고정 + 매번 수신 승인, 무결성 = SHA-256 확인 후 확정. 이어받기(resume)·서브넷 스캔 자동 대체 없음, Android 소켓은 Wi-Fi Network에 bind하지 않음.
- 로컬 경로(live, 2026-11-04 09:25 순간 관측): Mac이 Galaxy 핫스팟에 연결, 기본 경로·DNS가 휴대폰, DHCP에 `ANDROID_METERED`. 앱 소켓은 UDP/TCP 53317 대기뿐, 외부 연결 없음. 잠자기 사이(23:14·03:29)에는 다른 Wi-Fi였다.
- 모바일 데이터: 핫스팟에서 NotchBridge 전송 바이트는 휴대폰에서 끝나 셀룰러로 나가지 않는다고 판단(INFERRED). 그러나 Mac의 다른 인터넷 트래픽(iCloud·업데이트 등)은 휴대폰 uplink로 나가므로 휴대폰 모바일 데이터 사용량이 0이라고 보증할 수 없다. 실제 데이터 카운터 측정 없음(UNVERIFIED).
- 오프라인: 코드상 외부 의존이 없어 인터넷 없는 LAN에서 동작할 구조이나, 데이터 끈 핫스팟·WAN 없는 공유기 실측은 하지 않았다(UNVERIFIED).
- 대안 비교(요지): 기존 LAN이 성능·호환성·유지비 모두 가장 유리. Bluetooth 단독은 처리량이 낮고 macOS 지원이 제한적, Wi-Fi Direct/Aware는 macOS 공개 API로 Android와 연동 불가, USB는 별도 드라이버·권한 부담.
- 판단: 현재 구현으로 충분. 제안(구현 안 함): Mac 화면에 자기 IP 표시, 실패한 파일만 재전송, 핫스팟 게이트웨이를 연결 후보로 시도 등 12건.
- 이번 차수에서 하지 않은 것: 프로토콜 변경·엔진 교체·Bluetooth·Wi-Fi Direct·네트워크 설정 UI·자동 연결 변경·핫스팟 관리.

## K. 데이터 무결성 · 마이그레이션

- 스키마 v5(추가만, 다시 실행 안전, 올리기 전 `archive.sqlite.v4-backup`): `file_records.inbox_hidden_at`·`keep_pinned`, `collections.parent_id`, `quarantine_entries`, `collection_reviews`, `file_features`, `review_decisions`. 새 열은 전체 행 쓰기에 넣지 않음(전용 UPDATE).
- 실사용 DB·파일: 이번 작업에서 쓰지 않았다(읽기와 `.backup` 사본만).

## L. GUI · 회귀

| 항목 | 결과 |
|---|---|
| Core | 661/661 PASS(신규 AutoReview 13 · Subgroup 8 포함) → 후보 5에서 663/663(대표본 동점·자동 격리 범위 2건 추가) |
| 앱 | 593/593 PASS(신규 B3R2 5, 휴지통 동작 갱신 1) |
| 릴리스·설치 잠금(Python) | 61/61 PASS(신규 11) |
| Dust | 218/218 PASS |
| 커버리지 게이트 | 위반 0 |
| 경고 게이트 | 23 = 23(신규 4건은 원인 수정) |
| 대량(합성) | 100/1,000/3,000 PASS — 3,000: 보관 2.96s, Auto-Review 20.6s, 증분 재실행 10.0s(`qa/v0.1.2_B3R2/scale-results.txt`) |
| GUI 1차(후보 3) | 1~17 PASS, 결함 5건 발견(3단계 결과 화면의 전역 상태 의존·닫기 없음, 빈 보관함 하위 폴더, 세부 모음 되돌리기 뒤 빈 세부 모음, 썸네일 "파일 없음" 고정, "적용함" 유지) — `qa/v0.1.2_B3R2/gui-results.txt` |
| GUI 2차(후보 4) | 결함 5건 수정 확인 PASS, 16.2 후보 2 수리 5건 PASS(시트 상태 재사용 시 파일은 고른 대상으로만 이동 확인), 18 재시작 후 유지 PASS |
| 결함 수정 회귀 | Core·앱 테스트 추가(세부 모음 정리·빈 보관함 폴더) PASS, 수정 후 최종 Core 661 · 앱 593 · 커버리지 위반 0 · 경고 23=23 |
| Galaxy 실기 | UNVERIFIED(NotchBridge 코드 변경 없음) |

## M. 빌드 · 산출물

| 항목 | 수리 후보 5(권장) | 수리 후보 4 | 수리 후보 3 |
|---|---|---|---|
| 빌드 | `Notch_Management/make_app.sh --mac-only --stage-only`(xcodebuild clean build, Release) — 게시 안 함 | 같음 | 같음 |
| 위치 | `~/Desktop/NotchManager_v012B3_RepairCandidate_5/`(앱·zip·release.json·SHA256SUMS) | `…_4/` | `…_3/` |
| zip SHA-256 | `552e9004028143f2baa43745117548274a19f8a4ab97215072efccffa885feb3` (208,904,802 B) | `9fb3026ddc226630b10812f7ecfc5e7b9a068cb6d96b6dfcb5f1ebc292f5e398` | `af2337e206b93ee03e97ed4b721f20b9db407176a8e941a4e04e8c7a06d2aa62` |
| CDHash | `1b305ac92e1c8f1139f0c5ed4720e3340b8b891f` | `ccdd846b7cbc1be1f7bc6d997ccf63b5ade3cf62` | `52c911a828cb491f96bbae95dbc43e61acf8ea96` |
| 소스 스냅샷 | `a8305d26a0fc6203…`(git `e7b7749` + 미커밋) | `8e00debe2bc5cd79…` | `6c8248dd83ce7883…` |
| 서명 | Apple Development(Team <TEAM_ID>), `codesign --verify --deep --strict` 통과, zip 안 실행 파일 = 앱 실행 파일 | 같음 | 같음 |
| 검증 | Core 663 · 앱 593 · 커버리지 0 · 경고 23=23 · 대량 3규모 PASS | + GUI 2차 PASS | GUI 1차(결함 5) |
| Release identity | v0.1.2_B3(Info.plist 0.1.2 / 3) | 같음 | 같음 |

- 기존 보존: `dist/`(게시 B3 zip `67acb177…`, APK, old/, reports, release.json) 해시 시작 백업과 동일, 공식 B3 앱 `_backups/…171449.app`(`3ff05a5c…`), 수리 후보 1·2, `_backups/` 모두 그대로.
- 게시: 하지 않음.

## N. Git · 보존

- 브랜치 `feat/quota-latest-cli-windows`, HEAD `e7b7749`(변경 없음), stash@{0} 그대로. 커밋·푸시·태그 없음.
- `dist/` 해시 변경 없음(시작 백업 `dist-SHA256SUMS`와 비교, 마지막 확인 10:27).
- 시작 백업: `~/Desktop/NotchManager_v012B3R2_Start_20261103_190350/`.
- 이번 차수 주요 변경(미커밋 작업 트리):
  - Core 신규 `SmartArchive/ArchiveQuarantine.swift`·`ArchiveInboxVisibility.swift`·`ArchiveAutoReview.swift`·`ArchiveAutoReviewRunner.swift`·`ArchiveVisualAnalysis.swift`·`ArchiveSubgroups.swift`, 수정 `ArchiveSchema`(v5)·`ArchiveModels`(QUARANTINED/DELETED)·`ArchiveMover`(quarantine·restore·purge, 선택 Undo)·`ArchiveCollections`(parent_id, 보호, 보관함 이름 회피)·`ArchiveAssignments`(conflictMap)·`ArchiveReclassification`(세부 모음 이름 변경).
  - 앱 신규 `SmartArchiveController+AutoReview.swift`, 화면 `TrayWorkflowSheet`·`QuarantineSheet`·`SimilarReviewSheet`·`SubgroupSuggestionSheet`·`CollectionReviewPanel`, 수정 `FileTrayStore`(휴지통)·`FileTrayView`·`CollectionDetailSheet`·`CollectionViews`·`TrayHeaderViews`·`TransferHistoryPanel`·컨트롤러.
  - 스크립트 `install-guard.zsh`(신규)·`build-standalone.sh`·루트 `make_app.sh`, 테스트 `test_install_guard.py`, Core 테스트 2개·앱 테스트 1개 신규, 기존 테스트 2곳 기대값 갱신(스키마 버전·휴지통 동작).
  - 문서·QA: `RELEASES.md`(B3 수리 후보 2차 항목), 이 보고서, `NOTCHBRIDGE_NETWORK_AUDIT_B3R2.md`, `qa/v0.1.2_B3R2/`(LEDGER, dry-run, scale, gui-results, screens, tools).

## O. 남은 문제

| 우선 | 내용 | 원인·영향 | 다음 행동 |
|---|---|---|---|
| 높음(결정) | 설치 앱이 세션 밖 17:14 빌드(후보 1 소스) — 이번 수리(✕=숨김 등)가 실제 앱에 없다 | 사용자 실사용 중 ✕를 누르면 여전히 영구 삭제 | 후보 5 설치 승인 여부 결정(정상 종료 → `_backups` 보존 → 교체, 첫 실행 때 v5 마이그레이션·v4-backup) |
| 높음(결정) | 게시 불가(같은 식별자) | 지시서가 버전 변경 금지 | 게시하려면 새 Build(예: 0.1.2_B4)를 명시적으로 요청 |
| 중간 | 유사 사진·유사 장면 기준(dHash ≤ 8, Vision ≤ 0.25 + 10분) | 합성 이미지로만 보정 | 실사용 후 오탐·누락 보고로 조정(자동 격리는 하지 않으므로 오탐 피해는 검토 화면 표시뿐) |
| 중간 | Galaxy 실기·핫스팟 데이터 실측·오프라인 실측 | 실기 세션 없음 | 사용자와 실기 점검(감사 보고서 8절의 UNVERIFIED 항목) |
| 낮음 | 최종 삭제의 "실제 확보"가 0이나 논리 크기보다 작게 보일 수 있다 | 볼륨 여유 공간 차이(APFS 할당·다른 앱 쓰기) | 화면에 구분 표시 중 — 필요하면 파일별 할당 크기 표시 추가 검토 |
| 낮음 | 일회성 이전 보관 연결 표식이 없는 DB에서 사용자 모음 폴더도 "이전 보관"으로 연결(기존 v3 동작) | 실사용 DB는 표식이 있어 해당 없음(GUI 시드에서만 재현) | 연결 시 물리 모음이 있는 파일 제외를 후속 검토 |
| 낮음 | Auto-Review 진행률·취소 없음, 3,000장 첫 분석 약 21초(백그라운드) | — | 필요 시 진행 표시 |
| 낮음 | 보관 후 자동 검사 끄기 설정 화면 없음(코드 경로·테스트만) | 이번 후보 범위 | 원하면 토글 추가(GUI 확인 필요) |
| 낮음 | 숨긴 수신함 파일도 "정리 제안" 띠·보관 기간 알림 수에 포함(GUI에서 수신함 13 / 제안 14 관찰) | 분류기·보관 기간 계산이 숨김을 모름 | 숨김 제외 여부 결정 후 반영 |
| 낮음 | 중복본의 앱 내부 태그(`tags`)는 대표본으로 옮기지 않음(모음 소속만) | §8.2 일부 | 태그 병합을 저널 변경에 포함하는 후속 작업 |
| 참고 | "실제 파일 삭제…"(확인 → 휴지통)는 앱 테스트로만 확인, GUI에서 누르지 않음(사용자 휴지통을 쓰지 않기 위해) | — | 설치 후 사용자 확인 |
| 참고 | 수신함 기존 UX를 GUI로 따라가는 감사(Stage 1)는 실제 앱 사용 중이라 코드·DB 기록으로 대신했다 | — | — |
| 참고 | Tools 위젯(§15.3)은 사용자 결정으로 삭제된 기능이라 해당 없음(재생성하지 않음) | — | — |
