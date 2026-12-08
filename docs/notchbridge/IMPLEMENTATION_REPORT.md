# NotchBridge v0.1.1 Build 1 — Implementation Report

기준 커밋: `e7b7749`(v0.1.0 B1~B4) 위의 작업 트리. 브랜치 `feat/quota-latest-cli-windows`.

## 1. 범위

| 요구 | 구현 |
|---|---|
| 기존 File Tray 확장(새 탭·Shelf 없음) | `FileTrayView`에 상태 칩·승인 카드·전송 줄·"보내기 → 기기"만 추가 |
| 드롭 = 보관만, 전송은 명시적 동작 | 드롭 경로 변경 없음. `SelectionActionsBar`의 "보내기 → <신뢰 기기>"로만 전송 |
| LocalSend v2.2 호환 Core | `Notch_ManagementCore/NotchBridge/` (UI와 분리, nonisolated) |
| HTTPS/TLS, 같은 LAN | NWListener TLS 1.2+ mTLS 필수, URLSession 지문 고정, UDP 멀티캐스트 탐색 |
| 암호학적 신원 기반 신뢰 | RSA-2048 자체 서명 인증서 SHA-256 지문 = 기기 ID. 별칭이 같아도 지문이 다르면 "처음 보는 기기" |
| 스테이징·SHA-256·원자적 확정, COPY만 | `.partial`(0600) → 크기·해시 검증 → 목적지 폴더 숨김 임시 파일 → rename. 원본은 읽기만 |
| 오류 코드 16종·상태 머신 | `BridgeErrorCode`, `BridgeTransferState`(전진만, 완료는 검증에서만, 실패 → 재시도) |
| Android Companion | `NotchBridge_Android/` — 아래 §4 |
| Release 서명 APK, 저장소 밖 JKS | `scripts/notchbridge-keystore.sh`, `scripts/build-android.sh`, 인증서 고정 |
| 통합 `make_app.sh` | `--mac-only` / `--android-only` / `--verify` / `--stage-only` |

## 2. macOS 구성 요소

| 파일 | 책임 |
|---|---|
| `BridgeProtocol.swift` | LocalSend 2.2 상수·DTO(register, info, prepare-upload, 오류 본문), 지문 비교·짧은 코드 |
| `BridgeError.swift` | 계약 오류 코드, 한국어 문구·복구 행동, HTTP 상태·URLError 매핑 |
| `BridgeTransfer.swift` | 파일 이름 정리, 상태 머신, 전송 기록(200건, 재시작 복원), 신뢰 저장소, 기록 닫기 |
| `BridgeStaging.swift` | 스트리밍 해시 수신 writer, 용량 확인(+64MB), 확정(xattr `app.notchbridge.source`), 남은 `.partial` 정리 |
| `BridgeHTTP.swift` | 최소 HTTP/1.1 파서(헤더 64KB 제한), `/upload` 전용 chunked 디코더(줄·트레일러 상한, CL+TE 거부) |
| `BridgeIdentity.swift` | `/usr/bin/openssl` + 명시적 설정으로 X.509 v3 생성(−1일~+10년, 랜덤 serial), PKCS#12 메모리 전용 가져오기, 암호는 키체인, 프로필 위반 신원 교체 |
| `BridgeCertificate.swift` | 인증서 프로필 검사 — 최소 DER 파서(버전·serial·유효기간·확장·critical) |
| `BridgeServer.swift` | 포트 53317 → 53318…53327 대체, mTLS, 업로드 본문을 받기 전 sink를 열어 스트리밍 |
| `BridgeClient.swift` | 지문 고정 URLSession, 업로드 진행률, 오류 매핑 |
| `BridgeDiscovery.swift` | 224.0.0.167:53317 멀티캐스트 송수신 |
| `BridgeService.swift` | 기기 목록, 신뢰, 직렬 송신 큐, 수신 승인(60초), 속도 제한(10초 5회), 동시 세션 1개, 취소·재시도 |
| `NotchBridgeController.swift` | MainActor 어댑터. 기본 꺼짐, 테스트 런타임에서는 포트를 열지 않음, 수신 요청 시 파일 탭 열기 |
| `FileTrayBridgeViews.swift` | 상태 칩·기기 팝오버, 승인 카드, 전송 줄(취소·재시도·닫기) |

기존 파일 변경: `FileTrayView`(브리지 요소 배치), `FileTrayStore`(경로 기반 고정 ID, `origin`), `NotchWindowController`(시작·종료),
`NotchRootView`(주입), `LaunchPolicy.allowsLocalNetwork`, `project.pbxproj`(`NSLocalNetworkUsageDescription`, 버전 0.1.1/1).

## 3. 중요한 설계 결정

1. **mTLS 필수(서버)** — LocalSend 1.18 서버와 같은 정책. 송신자 지문을 TLS에서 직접 얻어 신뢰 판단에 쓰므로 본문의 자기 주장
   지문을 믿지 않는다. 대가: 클라이언트 인증서를 내지 않는 오래된 LocalSend(≤ 2.1 프로토콜) 송신자는 NotchManager로 보낼 수 없다.
2. **CFNetwork 403 → -1206 변환 대응** — 클라이언트 인증서를 낸 연결에서 HTTP 403을 받으면 URLSession이 `URLError
   .clientCertificateRequired(-1206)`를 던진다(스파이크로 확인). 인증서를 냈다는 사실을 기록해 `CONNECTION_REJECTED`로 매핑한다.
3. **File Tray 데이터 모델 비중복** — 수신 출처는 DB가 아니라 파일 xattr. 전송 메타데이터는 엔진의 `transfer-history.json`에만.
4. **트레이 항목 ID 고정** — 수신 후 재스캔에서도 선택이 유지되도록 경로 SHA-256 기반 UUID.
5. **Drag to Device 보류** — 행 드래그 기본값이 "이동"이라 같은 패널 안 드롭 대상이 원본을 트레이에서 지울 수 있다.
   지시서의 COPY 원칙과 충돌하므로 명시적 "보내기"를 완성하고 다음 차수로 미뤘다.
6. **dist 배치** — 기존 규칙(`dist/` 루트 최신본 + `dist/old/`) 유지. 지시서 예시의 `dist/macOS/`·`dist/Android/` 대신 같은 루트.
7. **TLS 인증서 = X.509 v3 leaf (2026-11-01 수리)** — 이전 생성 명령(`openssl req -x509`, 설정 미지정)은 macOS LibreSSL 3.3.6의
   기본 `/private/etc/ssl/openssl.cnf`에 `x509_extensions`가 없어 **X.509 v1**을 만들었다. LocalSend 1.18(Rust)은 핸드셰이크 서명
   검증(`WebPkiServerVerifier`/`WebPkiClientVerifier`)에서 rustls-webpki로 인증서를 파싱해 v1을 `UnsupportedCertVersion`으로 거부한다
   (Galaxy LocalSend → Mac에서 실제 발생, Mac → LocalSend도 같은 원인으로 실패할 경로). 에뮬레이터 E2E가 통과한 것은 Android(Conscrypt)가
   v1을 받아들이기 때문이다. 수정: 시스템 설정에 기대지 않는 명시적 설정 + `req -new` → `ca -selfsign`(시작 시각 −1일), Android와 같은
   확장 프로필, SAN 없음. 저장된 신원은 실행 시 프로필을 검사해 어기면 새로 만들고(암호 → 원자적 파일 교체, 이전 키 사본 없음),
   실패하면 지금 신원으로 계속한다. 지문이 바뀌므로 상대는 새 코드를 다시 확인한다 — 신뢰는 옮기지 않는다.
8. **chunked 업로드 수신 (2026-11-01 수리)** — LocalSend 1.18 송신(`LsHttpClient::upload` → `reqwest::Body::wrap_stream`)은
   본문 길이를 밝히지 않아 `Transfer-Encoding: chunked`로 보낸다(소스 확인). 이전 파서는 이를 400으로 거부했다. `/upload`에서만
   점진 디코딩해 sink에 쓰고, 크기·SHA-256은 기존 writer가 확인한다. Content-Length와 chunked가 함께 오면 거부(request smuggling).

## 4. Android Companion

`NotchBridge_Android/` — Kotlin · Jetpack Compose, `com.nixuslab.notchbridge` 0.1.1 / 1, minSdk 29 · targetSdk 36. 상세는 `ANDROID_COMPANION_GUIDE.md`.

| 계층 | 책임 |
|---|---|
| `core/`(android import 없음, JVM 테스트) | 프로토콜 DTO, 파일 이름 정리, SHA-256·지문, 상태 머신, BouncyCastle 자체 서명 인증서, mTLS 서버(Conscrypt)·지문 고정 클라이언트, 수신 세션(토큰·IP·인증서 바인딩, 속도 제한, idle 만료), 탐색, 신뢰·기록 저장 |
| `receive/` | 수신 foreground service(dataSync), 승인, MediaStore 저장(IS_PENDING, 고유 이름, 실패 시 삭제, Download 대체) |
| `send/` | 공유 대상(`ACTION_SEND`/`ACTION_SEND_MULTIPLE`, `singleTask` + `onNewIntent`), 송신 foreground service, URI 권한 위임, 재시도 |
| `platform/` | Android Keystore AES-GCM으로 감싼 신원 저장, 네트워크·여유 공간 |
| `notify/`·`ui/` | 알림(승인 요청·진행·완료), 한국어 오류 문구·복구 안내, 신뢰 확인(코드 대조)·승인·IP 추가 대화상자 |

- 저장 위치: 이미지·동영상 → `Pictures/NotchBridge`·`Movies/NotchBridge`, 그 외 → `Download/NotchBridge`. 클라우드 백업·기기 이전 제외.
- Release 서명은 환경 변수 4개가 모두 있을 때만 구성(`build-android.sh`가 키체인에서 넣는다). R8은 B1에서 끔.
- debug 빌드 전용 adb 훅(`DUMP` 권한 보호)은 Release APK에 포함되지 않는다(`aapt2`로 확인).

### Mac ↔ Android 정합(통합 중 맞춘 것)

Android 구현 보고의 해석 항목을 Mac 코드와 대조해 다음을 Mac에 반영했다(에뮬레이터 E2E로 확인).
1. 승인 대기 중 송신자 취소: sessionId 없는 `POST /cancel` — Mac 수신기는 같은 송신자(IP·TLS 지문)의 대기 요청을 닫고,
   Mac 송신기도 승인 대기 중 취소하면 이를 보낸다. 다른 인증서의 같은 요청은 무시(테스트).
2. upload 응답 대기 `max(120초, 크기 ÷ 20MB/s)` — Galaxy는 MediaStore 복사 뒤 200을 준다. 스파이크로 URLSession은
   명시한 `URLRequest.timeoutInterval`이 세션 설정보다 우선함을 확인(기존 값 60초).
3. 상태 코드 400·405 → `PROTOCOL_INCOMPATIBLE`.

남은 차이: Android는 신뢰 해제를 `revoked`로 남겨 즉시 403, Mac은 기록을 지워 다시 "처음 보는 기기"가 된다.

## 5. 서명·배포

- JKS: `~/Library/Application Support/NotchBridge/signing/release.jks`(저장소 밖, 0600, RSA-4096, 30년). 암호는 로그인 키체인
  `NotchBridge.Android.Release`. Gradle에는 환경 변수로만 전달, 명령줄·로그·manifest에 남기지 않는다.
- 인증서 SHA-256 `F8DC7C1C222C52B20127A9B2BC4F48776D031E1F312A2DCB9C0E80AC0DC2DCCB` — 첫 게시 때 `scripts/notchbridge-android-cert.sha256`에
  고정, 이후 다르면 빌드·게시 중단.
- 게시: `publish_release.py`가 ZIP·APK를 한 journal로 원자적 게시, versionCode 증가·인증서 불변 검사, 실패 시 전체 롤백.

## 6. 알려진 제한

- macOS 수신은 앱 실행 중·브리지 켜짐일 때만.
- 부분 수락(파일별 선택)·PIN·LocalSend 다운로드 API는 미구현.
- 최초 실행 시 macOS 로컬 네트워크 권한 창이 뜬다(거부하면 탐색 불가, 수동 IP 추가도 막힐 수 있음).
- 인증서 생성은 시스템 `/usr/bin/openssl`(LibreSSL)에 의존한다 — 없거나 바뀌면 신원 생성이 실패한다(회귀 테스트가 프로필을 검사).
