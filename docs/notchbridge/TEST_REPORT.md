# NotchBridge v0.1.1 Build 1 — Test Report

작성: 2026-10-31. 상태 표기: **Pass**(실행·확인) / **Fail** / **Not Tested**(실행하지 않음 — 통과로 간주하지 않는다).

## 1. 자동 테스트 (`cd Notch_Management && npm run ci`, 2026-10-31 16:53 전체 통과 → 2026-11-01 07:00 수리 후 재실행 전체 통과)

| 묶음 | 결과 | 내용 |
|---|---|---|
| Core(비호스팅) | **495 / 495**(수리 전 483) | NotchBridge 23건: DTO·버전·지문·상태 코드 매핑·업로드 응답 대기, 파일 이름 정리·상태 머신·기록 복원·기록 닫기·신뢰 저장소, 스테이징 확정·손상 거부·잔여물 정리, HTTP 파서, 신원 재사용·0600, 루프백 mTLS E2E(4KB+6MB), 거부, 지문 고정, 422·403, 승인 대기 중 송신자 취소. **수리 후 +12**: 인증서 v3·확장·critical(openssl 독립 확인), 프로필·유효기간, 주체 이스케이프, v1 신원 교체·실패 시 유지·비준수 생성물 미저장·만료 임박 갱신, chunked 파서·디코더(1바이트·임의 경계·형식 오류), Content-Length 없는 chunked 업로드 mTLS E2E |
| 앱 호스트 | **551 / 551** | NotchBridge 7건: 트레이 ID 고정, xattr 출처, 기본 꺼짐·테스트 런타임 포트 미개방, 엔진 없을 때 안전, QA 환경 변수는 QA ID만, 패널 생성이 브리지를 시작하지 않음, 보내기 대상 순서 |
| 게시 파이프라인 | **47 / 47** | APK 게시 8·검증 3·manifest 2 포함(versionCode 증가, 인증서 변경 거부, 해시 불일치 시 dist 무변경, rename 실패 롤백) |
| Android JVM | **60(59 통과 + 1 skip)** | DTO 키, sanitizer, 상태 머신, 토큰·IP·인증서 바인딩, 409/429/204/403/422, 승인 timeout, loopback 5MB, 느린 commit. skip 1 = 수동 host harness |
| 커버리지 gate | **통과** | 32건 위반 0 |
| 경고 gate | **통과** | 기준선 23 = 현재 23, 신규 0 |

앱 호스트 테스트는 마지막 수정(보내기 대상 순서) 뒤 다시 실행해 551/551 — 전체 CI는 그 수정 전 실행(483·550).

## 2. macOS GUI QA (QA 번들 `NTS.Notch-Management.qa`, `NOTCH_QA_DATA_ROOT` 격리, 상대 = Core 소스로 만든 CLI peer)

| 시나리오 | 결과 | 증거 |
|---|---|---|
| 상태 칩·기기 팝오버·신뢰/해제 | **Pass** | 칩 "Galaxy N대 연결", 팝오버 지문·포트·기기 목록 |
| Mac → 상대: 선택 → "보내기 → 기기" | **Pass** | SHA-256 일치 `8788263c…`, "보냈습니다 · SHA-256 확인됨", 원본 유지 |
| 상대 → Mac: 처음 보는 기기 승인 카드 | **Pass** | 같은 별칭이어도 다른 지문 → "처음 보는 기기 · 지문 3B4A 58D7", 수락 후 SHA 일치, "○○에서 받음", xattr, 임시 파일 0 |
| 거부 | **Pass** | 송신 측 `CONNECTION_REJECTED`, 저장 0 |
| 100개 파일 | **Pass** | 100/100 SHA 일치(4초) |
| 1GB | **Pass** | SHA 일치, 전송 4초, QA 앱 RSS 199MB |
| 오프라인 상대 | **Pass** | `DEVICE_OFFLINE` 안내 + "다시 시도" |
| 전송 중 취소 | **Pass** | 송신 `CANCELLED(TRANSFER_CANCELLED)`, 상대 `/cancel` 수신, 상대 Staging 0·트레이 추가 없음, 원본 1GB·선택 유지 |
| 실패 기록 닫기(✕) | **Pass** | 기록 2→1→0, 트레이 103개 불변 |

QA 중 발견·수정한 결함:
1. 같은 별칭의 신뢰 기기가 여럿이면 "보내기" 버튼이 이미 종료된 기기를 가리킴 → 온라인 먼저 + 중복 별칭에 지문 접미사.
2. 실패한 송신 기록을 닫을 수 없어 트레이를 가림 → 행별 ✕(`dismiss(id:)`, 진행 중 전송은 닫지 않음).
3. 모든 기기가 5분 뒤 오프라인이 되면 보내기 대상 순서가 저장 순서로 돌아가 지난 기기가 앞에 옴 → 온라인 → 최근에 본 순서.

## 3. Android ↔ Mac E2E (에뮬레이터 API 36 ↔ 실제 QA 앱)

경로: Android → Mac `10.0.2.2:53317`(에뮬레이터 NAT), Mac → Android `adb forward tcp:53417 tcp:53317` + `NOTCHBRIDGE_QA_PEERS`.

| 시나리오 | APK | 결과 | 증거 |
|---|---|---|---|
| 기기 등록·지문 교차 확인 | debug | **Pass** | Mac이 본 지문 `AC36 8977` = Android 표시, Android가 본 Mac 코드 `1BB5 7619` = Mac 표시 |
| Files 앱 공유 시트 → NotchBridge → Mac | debug | **Pass** | 3MB, SHA `398e526b…` 일치, "sdk_gphone64_arm64에서 받음", 임시·Staging 0 |
| Mac → Android, 2개(PNG·bin) | debug | **Pass** | 알림 → 승인 창 → 수락, `Pictures/NotchBridge/mac-e2e.png`·`Download/NotchBridge/mac-e2e.bin` SHA 일치 |
| Mac 송신 중 승인 대기 취소 → Android 창 닫힘 | debug | **Pass** | Android `prepare-upload decision: Cancelled`, 기록 "보낸 쪽이 취소함" |
| Android 송신 중 승인 대기 취소 → Mac 카드 닫힘 | debug | **Pass** | Mac 기록 `incoming CANCELLED(TRANSFER_CANCELLED)`, 저장 0 |
| Release 서명 APK 설치·실행·알림 권한·수신 켜기 | release | **Pass** | `flags=0x0`(debuggable 아님), 포트 53317 |
| Release: IP로 추가 → 신뢰 확인 창(코드 대조) | release | **Pass** | 코드 `1BB5 7619` |
| Release: Android → Mac, 처음 보는 기기 → 신뢰하고 받기 | release | **Pass** | "(1)" 이름 `galaxy-e2e (1).bin`, SHA 일치, Mac 신뢰 목록에 `AA9E919C` 추가 |
| Release: Mac 승인 60초 timeout → Android 안내·재시도 | release | **Pass** | Mac `CANCELLED(TRANSFER_INTERRUPTED)`, Android "상대가 전송을 받지 않았습니다" + 재시도 → 성공 |
| Release: Mac → Android | release | **Pass** | `Download/NotchBridge/mac-e2e (1).bin` SHA `07553188…` 일치 |

관찰(제품 결함 아님): adb shell이 직접 보낸 SEND intent는 URI 권한 위임이 되지 않아 이름이 "24"·크기 미상으로 보였다.
같은 파일을 Files 앱 공유 시트로 보내면 정상(`galaxy-e2e.bin · 3.0 MB`). 에뮬레이터 NAT 때문에 양쪽이 상대 주소를 127.0.0.1로 기록했다
(실제 LAN에서는 상대의 실제 IP).

## 4. 실기기 · LocalSend 교차 호환 — **Not Tested (Galaxy 연결 대기)**

| ID | 시나리오 | 결과 |
|---|---|---|
| A | Galaxy LocalSend → NotchManager | **Fail → 수리 → 재시험 대기**(2026-10-31 사용자 수동 연결: `UnsupportedCertVersion`, §6) |
| B | NotchManager → Galaxy LocalSend | Not Tested |
| C | Galaxy NotchBridge → NotchManager (실제 LAN, 자동 탐색) | Not Tested |
| D | NotchManager → Galaxy NotchBridge (실제 LAN, 자동 탐색) | Not Tested |
| — | macOS 로컬 네트워크 권한 창, Mac 멀티캐스트 탐색 | Not Tested |
| — | 갤러리·내 파일 실제 URI 권한 위임, Android 15 FGS 6시간 한도 | Not Tested |

## 5. Release 산출물 검증 (`./make_app.sh --stage-only`, 게시 안 함)

- APK: `apksigner verify` **Verifies**, v2, 인증서 SHA-256 `F8DC7C1C…DCCB`(키스토어와 일치, 이번 빌드에서 핀 파일 최초 생성), debug 구성 요소 없음.
- macOS 앱: 0.1.1 / 1, `NSLocalNetworkUsageDescription` 포함, Developer 서명·지정 요구사항 검증, ZIP 구조 검증.
- manifest: `working_tree_dirty: true` + `source_snapshot_sha256`, 비밀번호·키·민감 경로 없음. 빌드 로그 비밀 패턴 검색 0건.
- 스테이징 뒤 앱 코드 1건(보내기 대상 순서)이 바뀌었으므로 게시는 새 빌드로 한다.

## 6. TLS 인증서 수리 (2026-11-01) — v0.1.1 Build 1 결함 수리(버전·빌드 번호 변경 없음)

### 증상·원인
- 증상: Galaxy S25 Ultra LocalSend에서 Mac(172.30.1.72:53317)으로 수동 연결 시 `UnsupportedCertVersion`. 실행 중 서버 인증서는
  `Version: 1 (0x0)`, `sha256WithRSAEncryption`, 지문 `3234148A…19CC`(사용자 확인 + 같은 값 재확인).
- 근본 원인 1(인증서): 생성 명령 `openssl req -x509 …`이 설정을 지정하지 않아 macOS `/usr/bin/openssl`(LibreSSL 3.3.6)의
  `/private/etc/ssl/openssl.cnf`를 썼고, 여기에 `x509_extensions`가 없어 확장 없는 X.509 **v1**이 만들어졌다(같은 명령으로 재현).
  LocalSend 1.18.2(`packages/core`)는 `verify_server_cert`(x509-parser, v1 허용) 뒤 `verify_tls12/13_signature`를 `WebPkiServerVerifier`에
  맡기며, rustls-webpki는 v3가 아니면 `UnsupportedCertVersion`으로 거부한다. 서버 쪽 `WebPkiClientVerifier`도 같아 Mac → LocalSend도
  같은 원인으로 실패하는 경로였다. 에뮬레이터 E2E가 통과한 이유: Android Conscrypt는 v1을 받아들인다.
- 근본 원인 2(전송 형식, 소스 분석으로 발견): LocalSend 1.18.2 송신은 `reqwest::Body::wrap_stream`(길이 미상)이라
  `Transfer-Encoding: chunked`로 올린다. Mac 파서는 chunked를 거부(400)했다 → 인증서를 고쳐도 A의 파일 전송 단계에서 실패할 상태였다.

### 수정 검증
| 항목 | 결과 | 증거 |
|---|---|---|
| 회귀 테스트(인증서 8 · chunked 4 · 기존 수정 1) | **Pass** | Core 495/495, 앱 551/551, 릴리스 47, Android, 커버리지 위반 0, 경고 23=23 |
| 기존 v1 신원 자동 교체(Core CLI peer) | **Pass** | v1 `73FD E5F3` → v3 `4546 773F`, 로그는 짧은 코드·위반 항목만, 전송 기록 유지 |
| Clean build 후 실제 앱(0.1.1/1) 서버 인증서, OpenSSL `s_client` | **Pass** | 127.0.0.1·172.30.1.72 모두 `Version: 3`, CA:FALSE(critical), KU(critical) digitalSignature·keyEncipherment, EKU serverAuth·clientAuth, SKI, SAN 없음, 2026-10-30 21:59 ~ 2036-10-31 21:59 UTC. 지문 `3234148A…` → `B097C5DF…` |
| 개인키 노출 | **Pass** | 신원 폴더에 `identity.p12`(0600)만, 앱 번들 키 파일 0개, 로그에 키·암호 없음. Git: 신원은 저장소 밖(`~/Library/Application Support`) |
| 사용자 데이터 | **Pass** | 신뢰 목록·기록·File Tray 변경 없음(실제 앱에는 신뢰·기록 파일이 아직 없었음). 별칭·설정 그대로 |
| LocalSend 1.18.2 core(Rust) 하네스 — register·prepare-upload·chunked upload, LocalSend 서버 ← Mac 클라이언트 | **Not Tested** | 내려받은 crate 빌드가 자동 모드 안전 정책에 막힘 — 사용자 승인 필요. 대신 소스 대조로 판단(위 원인) |
| Galaxy LocalSend 직접 연결 → 등록 → 전송 (A), Mac → Galaxy LocalSend (B) | **Not Tested** | 사용자 재시험 대기 |

지문 변경 영향: 이 Mac을 신뢰했던 기기(에뮬레이터 QA 등)는 새 코드를 다시 확인해야 한다. 이전 지문으로 고정된 송신은
`TLS_VERIFICATION_FAILED`로 안전하게 실패한다(신뢰를 자동으로 옮기지 않음).
