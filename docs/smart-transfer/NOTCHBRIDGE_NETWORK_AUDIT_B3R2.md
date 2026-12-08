# NotchBridge 네트워크 감사 (B3R2)

- 일자: 2026-11-03 ~ 2026-11-04 (KST)
- 범위
  - macOS: `Notch_Management/Notch_ManagementCore/NotchBridge/`, `Notch_Management/Notch_Management/Managers/NotchBridge/`, `Views/FileTrayBridgeViews.swift`
  - Android: `NotchBridge_Android/`
  - 과거 문서(`docs/notchbridge/`)는 참고만 했습니다.
- 방법: 현재 소스를 직접 읽고(file:line 근거), 이 Mac에서 읽기 전용 live 관측을 했습니다. 관측 시각은 2장에 적습니다.
- 성격: **감사 전용**입니다. 코드·설정·네트워크·앱 상태는 바꾸지 않았습니다.
- 마스킹: IP는 `a.b.x.d`로 적고, 지문·MAC·SSID·파일 이름·개인 이름은 생략했습니다.

## 핵심 결론

1. NotchBridge는 **LocalSend Protocol v2.2 호환 LAN 직접 전송**입니다.
   - 전송: HTTPS/mTLS, TCP 53317과 fallback 53318–53327
   - 탐색: UDP multicast 224.0.0.167:53317(TTL 1)
2. **NotchBridge 코드에는 외부 서버(relay, cloud, STUN, analytics, update check)로 가는 경로가 없습니다.** 파일 본문은 Mac IP와 휴대폰 IP 사이를 직접 오갑니다(VERIFIED by code).
3. 인증은 인증서 지문 pin(TOFU 후 사용자 확인)과 매 요청 사용자 승인으로 합니다. 무결성은 SHA-256과 크기 확인 후 확정하는 방식입니다. **resume은 없고, subnet scan fallback도 없습니다.**
4. 최신 live 관측(2026-11-04 09:25)에서 Mac은 **Galaxy 핫스팟**에 연결되어 있었습니다.
   - 근거: 기본 경로·DNS가 휴대폰을 가리켰고, DHCP에 `ANDROID_METERED`가 있었습니다.
   - NotchBridge는 휴대폰을 그 gateway IP에서 만난 기록이 있습니다.
5. 핫스팟에서 **NotchBridge 전송 바이트는 셀룰러로 나가지 않는다고 봅니다**(INFERRED). 반면 **Mac의 다른 모든 인터넷 트래픽은 휴대폰 uplink로 나갑니다**. 따라서 휴대폰 모바일 데이터 사용량이 0이라고 말할 수 없습니다.
6. 코드상 인터넷이 없어서 실패하는 단계는 없습니다. 오프라인 시나리오는 실측하지 않았습니다(UNVERIFIED).

## 1) 실제 구조(Actual Architecture)

경로 표기 규칙은 다음과 같습니다.
- Mac Core: `Notch_Management/Notch_ManagementCore/NotchBridge/` 아래 파일은 파일 이름만 씁니다(예: `BridgeService.swift`).
- Mac App: `Notch_Management/Notch_Management/` 아래 파일은 그 이하 상대 경로로 씁니다.
- Android: `NotchBridge_Android/app/src/main/java/com/nixuslab/notchbridge/` 아래 파일은 그 이하 상대 경로로 씁니다.

### 1.1 구성 요소

| 역할 | macOS (Swift) | Android (Kotlin) |
|---|---|---|
| 프로토콜 상수 | `BridgeProtocol.swift:8-26` | `core/protocol/Protocol.kt:4-49` |
| 탐색(UDP multicast) | `BridgeDiscovery.swift` (BSD socket) | `core/discovery/Discovery.kt`, `discovery/DiscoveryManager.kt` |
| 수신 서버(HTTPS) | `BridgeServer.swift` (Network.framework `NWListener`) | `core/server/LocalSendServer.kt` (`SSLServerSocket`) |
| 송신 클라이언트 | `BridgeClient.swift` (`URLSession`) | `core/client/LocalSendClient.kt` (raw `SSLSocket`), `core/client/Sender.kt` |
| 신원(TLS 인증서) | `BridgeIdentity.swift` (`/usr/bin/openssl`로 로컬 생성, PKCS#12 메모리 import) | `core/tls/TlsIdentity.kt`, `platform/Platform.kt:61-131` (BouncyCastle, Android Keystore로 래핑) |
| 신뢰 목록·기록 | `BridgeTransfer.swift:129-276` | `core/store/Stores.kt` |
| 수신 스테이징·확정 | `BridgeStaging.swift` | `LocalSendServer.kt:412-480`, `receive/MediaStoreSaver.kt` |
| 앱 연결부 | `Managers/NotchBridge/NotchBridgeController.swift` | `AppGraph.kt`, `receive/ReceiveController.kt`, `send/SendController.kt` |

### 1.2 전송 계층(Transport)

- **HTTPS over TCP**를 씁니다. 기본 포트는 53317이고, 사용 중이면 53318–53327 중 빈 포트를 씁니다.
  - Mac: `BridgeProtocol.swift:11-13`, `BridgeServer.swift:49-54`
  - Android: `Protocol.kt:6-7`, `LocalSendServer.kt:99-115`
- **TLS 1.2 이상**만 허용합니다.
  - Mac: `BridgeServer.swift:72`
  - Android: `TlsContexts.kt:131,144-147`, `LocalSendServer.kt:117`
- **mTLS(상호 인증서)**를 씁니다. 수신 서버는 클라이언트 인증서를 요구합니다.
  - Mac: `BridgeServer.swift:73`
  - Android: `LocalSendServer.kt:116`
- 송신 측은 항상 자기 인증서를 제시합니다.
  - Mac: `BridgeClient.swift:172-174`
  - Android: `TlsContexts.kt:17-45,138-141`
- 인증서는 RSA-2048 자체 서명 X.509 v3 leaf입니다.
  - 확장은 `basicConstraints`, `keyUsage`, `extendedKeyUsage`, `subjectKeyIdentifier`뿐입니다(`BridgeIdentity.swift:87-111`).
  - AIA·CRL distribution point 확장이 없으므로 TLS 중 OCSP·CRL 조회가 일어날 근거가 없습니다.
- API 경로는 `/api/localsend/v2/{register, info, prepare-upload, upload, cancel}`입니다.
  - Mac: `BridgeProtocol.swift:15`, `BridgeService.swift:378-392`
  - Android: `Protocol.kt:11-16`

### 1.3 탐색(Discovery)

- **UDP multicast `224.0.0.167:53317`**을 씁니다.
  - Mac: `BridgeProtocol.swift:14`, `BridgeDiscovery.swift:16-21`
  - Android: `Protocol.kt:8-9`
- 224.0.0.0/24는 link-local multicast 범위라 라우터를 넘지 않습니다.
- Mac은 `IP_MULTICAST_TTL = 1`을 명시합니다(`BridgeDiscovery.swift:51-52`).
- Android는 TTL을 설정하지 않으므로 Java `MulticastSocket` 기본값(1)을 씁니다(INFERRED: 플랫폼 기본값).
- 흐름은 다음과 같습니다.
  1. 켜면 `announce: true`를 보냅니다.
     - Mac: `BridgeService.swift:141,174-182`
     - Android: `DiscoveryManager.kt:69-75`. UDP 유실에 대비해 1.5초 뒤 한 번 더 보냅니다.
  2. 받은 쪽은 알린 지문으로 고정(pin)한 `POST /register`로 응답합니다.
  3. 그 응답이 실패하면 UDP `announce: false`로 응답합니다.
     - Mac: `BridgeService.swift:222-237`
     - Android: `Discovery.kt:176-188`
- **HTTP subnet scan fallback은 없습니다.** LocalSend 공식 앱에는 있는 기능입니다. 코드 전체에서 subnet 순회 로직을 찾지 못했습니다.
- 대신 쓰는 경로는 세 가지입니다.
  - **IP·포트 직접 입력**
    - Mac: `BridgeService.swift:184-198`, `Views/FileTrayBridgeViews.swift:121-132,158-162`
    - Android: `AppGraph.kt:105-123`
  - **신뢰 목록의 마지막 주소(`lastAddress`) 재사용**
    - Mac: `BridgeService.swift:616-622`
    - Android: `AppGraph.kt:97-103`
  - **register 역학습**: 상대의 `POST /register`를 받으면 TCP 원본 주소로 그 기기를 등록합니다.
    - Mac: `BridgeService.swift:394-409`
    - Android: `LocalSendServer.kt:277-283` → `ReceiveController.kt:123-137` → `DiscoveryManager.kt:45-48`
    - 그래서 한쪽에서 IP를 입력하면 반대쪽도 상대 주소를 알게 됩니다.
- 탐색 실패는 치명적이지 않습니다. 탐색 없이도 TCP 수신은 계속 동작합니다.
  - Mac: `BridgeService.swift:125-134`
  - Android: `Discovery.kt:93-126`, `DiscoveryManager.kt:76-79`
- **환경 변수 스위치(QA 전용)**는 모두 Bundle ID가 `.qa`로 끝날 때만 동작하며, 실제 앱은 무시합니다.
  - `NOTCHBRIDGE_QA_DISCOVERY=off`: multicast를 끕니다(`NotchBridgeController.swift:88-91`).
  - `NOTCHBRIDGE_QA_PEERS="host:port,..."`: 시작 시 주소를 자동 register합니다. 신뢰는 여전히 사용자가 정합니다(`NotchBridgeController.swift:100-106,261-270`).
  - `NOTCH_QA_DATA_ROOT`가 없는 QA 번들은 시작 자체를 막습니다(`NotchBridgeController.swift:137-140`).
- **기본 꺼짐**입니다.
  - 사용자가 켜기 전에는 포트와 multicast를 열지 않습니다(`NotchBridgeController.swift:8,41,48-51`).
  - 테스트 runtime에서는 열지 않습니다(`LaunchPolicy.swift:71-73`).

### 1.4 로컬 인터페이스·IP 선택

- **Mac은 인터페이스를 명시적으로 고르지 않습니다.**
  - `NWListener`는 인터페이스 제한 없이 모든 주소에서 listen합니다(`BridgeServer.swift:77-79`).
  - UDP는 `INADDR_ANY`로 bind하고(`BridgeDiscovery.swift:30-37`), group join도 `imr_interface = INADDR_ANY`입니다(`:44`).
  - 송신 시 `IP_MULTICAST_IF`를 지정하지 않습니다(`:70-85`). 따라서 kernel의 224/4 route가 인터페이스를 정합니다.
  - Mac 코드에는 `requiredInterface`, `getifaddrs`, `NWPathMonitor`를 쓰는 곳이 없습니다(grep 결과 0건).
- **자기 IP를 광고하지 않습니다.**
  - 상대 주소는 받은 UDP 패킷의 원본 주소(`BridgeDiscovery.swift:87-100`, `Discovery.kt:53-63`)나 TCP 연결의 원격 주소(`BridgeServer.swift:276-288`, `LocalSendServer.kt:199`)에서 얻습니다.
  - 그래서 "어느 IP를 알릴지" 판단이 필요 없고, 실제로 패킷이 도착한 링크의 주소를 씁니다.
- **Android multicast 인터페이스**는 다음 조건으로 고릅니다(`Platform.kt:149-164`).
  - 조건: up, loopback 아님, multicast 지원, IPv4 보유.
  - 순위: `wlan*`(0) → `swlan*`·`ap*`(1, 핫스팟 AP) → `eth*`(2) → 기타(5) → `rmnet*`·`ccmni*`(9, 셀룰러).
  - Android 수신 서버는 wildcard로 bind합니다(`bindAddress = null`, `LocalSendServer.kt:52,104`).
- Android 화면은 셀룰러(`rmnet`/`ccmni`)를 뺀 자기 IPv4 주소를 보여 줍니다(`MainActivity.kt:307-313`). Mac 화면은 자기 IP를 보여 주지 않습니다. 지문과 포트만 보여 줍니다(`Views/FileTrayBridgeViews.swift:146-152`).

### 1.5 페이로드 흐름(Payload Routing)

송신자가 Mac이든 Android이든 흐름은 같습니다.

1. 송신자가 원본 SHA-256을 계산합니다.
   - Mac: `BridgeService.swift:323-333`
   - Android: `Sender.kt:86-112`
2. 상대 지문을 pin합니다(Mac: `BridgeService.swift:334`).
3. `POST https://<상대 IP>:<port>/api/localsend/v2/prepare-upload`를 보냅니다.
   - 수신자가 사용자 승인을 받을 때까지 최대 60초 응답을 보류합니다. 송신자는 70초까지 기다립니다(`BridgeProtocol.swift:18-20`, `Protocol.kt:22-26`).
4. 승인되면 `sessionId`와 파일별 `token`을 돌려줍니다.
5. 파일마다 `POST .../upload?sessionId&fileId&token`으로 본문을 **순차 스트리밍**합니다.
   - Mac: `BridgeService.swift:345-356`, `BridgeClient.swift:62-80`
   - Android: `Sender.kt:160-195`, `LocalSendClient.kt:138-191`
6. 수신자가 크기와 SHA-256을 확인한 뒤 확정하고 200을 돌려줍니다.

- URL의 host는 항상 탐색·입력·신뢰 목록에서 얻은 **상대 기기 IP**입니다(`BridgeClient.swift:143-150`, `LocalSendClient.kt:293-301`). relay·proxy·중계 서버를 거치는 코드는 없습니다.
- 각 요청은 단일 TCP 연결 하나이며 `Connection: close`입니다(`BridgeServer.swift:118-119,268-274`).

### 1.6 인증·인가

- **지문**은 인증서 DER의 SHA-256(대문자 hex 64자)입니다(`BridgeIdentity.swift:15-20`, `Hashing.kt:46`).
  - 신뢰는 지문으로만 판단하고, 이름이나 IP로는 판단하지 않습니다(`BridgeTransfer.swift:211-276`).
  - IP가 바뀌면 마지막 주소만 갱신합니다(`:248-258`).
- **첫 연결(직접 입력 register)은 pin 없이 보냅니다.** TLS에서 관측한 지문을 돌려주고, 사용자가 짧은 코드(앞 8자)를 확인한 뒤 신뢰합니다(TOFU).
  - Mac: `BridgeClient.swift:41-49,164-171`, `BridgeProtocol.swift:120-124`
  - Android: `LocalSendClient.kt:89-114`
  - Android는 응답 본문의 지문과 실제 인증서 지문이 다르면 거부합니다(`LocalSendClient.kt:106-109`).
- **송신 인가(Mac)**: 신뢰한 기기에만 보냅니다(`BridgeService.swift:321`). 전송 전에 지문을 pin합니다. pin이 맞지 않으면 `TLS_VERIFICATION_FAILED`가 됩니다(`BridgeClient.swift:111-116`).
- **송신 인가(Android)**: `prepare-upload`, `upload`, `cancel` 모두 대상 지문으로 pin합니다(`Sender.kt:139,172`, `TlsContexts.kt:97-128`).
- **수신 인가**에서는 TLS 단계에서 자체 서명 클라이언트 인증서를 받아들이고, 애플리케이션 단계에서 지문으로 판단합니다.
  - TLS 단계: Mac `BridgeServer.swift:74-75`, Android `TlsContexts.kt:52-70`
  - `prepare-upload`는 클라이언트 인증서가 없으면 403입니다(`BridgeService.swift:412`, `LocalSendServer.kt:193`).
- **사용자 승인(accept prompt)**
  - Mac은 신뢰한 기기의 요청도 매번 묻습니다(`BridgeService.swift:463`).
  - Android도 TRUSTED·UNKNOWN 모두 승인 카드·알림을 띄웁니다(`ReceiveController.kt:139-159`). REVOKED는 즉시 403입니다(`LocalSendServer.kt:325-329`).
  - 자동 수락(auto-accept) 코드는 없습니다(grep 결과 0건).
- **upload token**은 `prepare-upload`를 보낸 IP와 클라이언트 인증서 지문에 묶입니다.
  - Mac: `BridgeService.swift:504-509`
  - Android: `ReceiveSessionManager.kt:179-181`. token은 constant-time 비교입니다.
- **PIN(LocalSend의 선택적 PIN)은 구현하지 않았습니다.** 코드의 `pin`은 인증서 지문 고정을 뜻합니다.
- **남용 방지**
  - 같은 IP에서 10초에 5회를 넘는 `prepare-upload`는 429입니다(`BridgeService.swift:421-426`, `LocalSendServer.kt:300-302`).
  - 동시 세션은 하나이며, 그 밖의 요청은 409입니다(`BridgeService.swift:427-428`, `LocalSendServer.kt:350-351`).
  - 저장 공간이 Σsize + 64MB보다 적으면 500입니다(`BridgeStaging.swift:99-104`, `LocalSendServer.kt:330-334`).

### 1.7 파일 무결성·실패 처리

- **해시**
  - 송신자는 항상 SHA-256을 계산해 `prepare-upload`에 싣습니다.
    - Mac: `BridgeService.swift:323-333`
    - Android: `Sender.kt:86-121`. 해시가 없는 파일은 보내지 않고 실패 처리합니다.
  - 수신자는 받으면서 스트리밍 해시를 계산합니다(`BridgeStaging.swift:44-51`, `LocalSendServer.kt:421-446`).
  - 크기가 다르면 실패입니다(`BridgeStaging.swift:56-59`, `LocalSendServer.kt:433,448`). 해시가 다르면 422로 응답하고 `.partial`을 지웁니다(`BridgeStaging.swift:60-64`, `LocalSendServer.kt:451-460`).
- **확정 전 격리**
  - Mac: 스테이징 폴더의 `.partial`(0600) → 검증 → 목적지 안의 숨김 임시 파일 → rename 순서입니다(`BridgeStaging.swift:4-8,90-132`).
  - Android: `.partial` → 검증 → MediaStore에 `IS_PENDING=1`로 쓴 뒤 0으로 바꿉니다(`MediaStoreSaver.kt:15-16,78-88`).
- **제3자 LocalSend 송신자가 sha256을 보내지 않으면** 크기만 확인합니다.
  - Android는 이 경우를 "크기만 확인됨"으로 표시합니다(`ReceiveController.kt:187,199`).
  - Mac은 표시하지 않습니다. 기록의 `sha256`은 수신 측이 계산한 값이며 송신자 해시와 대조했다는 뜻이 아닙니다(`BridgeService.swift:558-566`, `BridgeStaging.swift:61`).
- **이어받기(resume)는 없습니다.** 두 구현 모두 `Range`·`Content-Range` 처리가 없습니다(grep 결과 0건). LocalSend v2 프로토콜에도 resume이 없습니다(INFERRED: 프로토콜 일반 지식).
  - 실패하거나 앱이 재시작되면 `.partial`을 지웁니다(`BridgeStaging.swift:134-140`, `LocalSendServer.kt:563-565`).
  - 미완료 기록은 재시작 시 `FAILED(TRANSFER_INTERRUPTED)`가 됩니다(`BridgeTransfer.swift:121-124,180-186`).
- **재시도**
  - Mac은 실패한 기록 전체를 같은 항목으로 다시 줄 세웁니다. 이때 **모든 파일을 다시 해시하고 다시 보냅니다**(`BridgeService.swift:280-286`, `runSend` `:324-356`).
  - Android는 **실패한 파일만** 새 세션으로 보냅니다(`SendController.kt:101,182-193`).
- **세션 중단 범위**: Mac 수신에서 파일 하나가 검증에 실패하면 세션 전체를 중단합니다(`BridgeService.swift:575-585`).
- **대용량 timeout**: 본문을 다 보낸 뒤 200을 기다리는 시간은 max(120초, size ÷ 20MB/s)입니다(`BridgeClient.swift:91-95`, `LocalSendClient.kt:341-348`). 기본 요청 timeout은 30초입니다(`BridgeClient.swift:23`, `LocalSendClient.kt:84-85`).

### 1.8 외부(인터넷) 접속 여부 — NotchBridge 코드 한정

- **NotchBridge 경로에서 외부 host로 나가는 코드는 없습니다**(VERIFIED by code).
  - Mac NotchBridge 소스 3곳에서 `://`, `URL(string`, 도메인 문자열을 grep한 결과는 0건입니다. URL은 상대 IP로 `URLComponents`를 조립해 만듭니다(`BridgeClient.swift:143-150`).
  - Android에서 `://`, `HttpURLConnection`, OkHttp, Retrofit, firebase, crashlytics, analytics, DNS resolver를 grep한 결과, 걸린 것은 `InetAddress.getByName("224.0.0.167")` 하나입니다(`Discovery.kt:81`). IP literal이므로 DNS 조회가 아닙니다.
  - Android 의존성은 Compose, coroutines, kotlinx-serialization, BouncyCastle뿐입니다. analytics·crash reporting SDK는 없습니다(`app/build.gradle.kts:66-75`).
- **신원 생성은 로컬에서만 합니다.**
  - Mac: `/usr/bin/openssl` 프로세스를 실행합니다(`BridgeIdentity.swift:79,115-139`).
  - Android: BouncyCastle과 Android Keystore를 씁니다(`Platform.kt:61-131`).
  - 라이선스·계정·cloud 확인은 없습니다.
- **TLS 신뢰 판단은 custom verify로 끝나므로 시스템 trust store나 OCSP를 쓰지 않습니다.**
  - Mac: `BridgeServer.swift:75`, `BridgeClient.swift:156-171`
  - Android: `TlsContexts.kt:52-128`
- **예외: 직접 입력란에 IP 대신 호스트 이름을 넣으면 DNS 조회가 일어납니다.** 핫스팟에서는 DNS 서버가 휴대폰입니다(2장 live 관측).
- **같은 앱 프로세스의 다른 기능은 인터넷을 씁니다.** 이는 NotchBridge 범위 밖입니다.
  - NotchManager의 Weather 기능은 `api.open-meteo.com`에 접속합니다(`Managers/WeatherManager.swift:347`).
  - Dust 쿼터 수집기 등 다른 구성 요소는 이번 감사에서 보지 않았습니다(UNVERIFIED).

## 2) 로컬 네트워크 경로(Local Network Routing)

### 2.1 Live 관측(읽기 전용, 값 마스킹)

수집 방법은 `pgrep`, `lsof -nP -a -p <pid> -i`, `route -n get default`, `ifconfig`, `netstat -rn -f inet`, `ipconfig getpacket/getsummary en0`입니다. 휴대폰으로 보낸 트래픽, packet capture, curl은 없었습니다. 감사 중 Mac이 두 번 잠들었고 네트워크가 바뀌었으므로, 관측마다 시각을 적습니다.

| 시각 (KST) | 기본 경로 | Mac IPv4 | gateway / DNS | DHCP option 43 | 판정 |
|---|---|---|---|---|---|
| T1: 2026-11-03 저녁(1차 수면 전, 분 단위 시각 미기록) | `en0` (Wi-Fi) | 10.127.x.194/24 | gateway = DNS = 10.127.x.219 | `ANDROID_METERED` | Android 핫스팟 |
| T2: 2026-11-03 23:14 | `en0` | 172.30.x.12/24 | gateway 172.30.x.254, DNS 168.126.x.x (2개) | 없음 | Android 핫스팟 아님(다른 Wi-Fi) |
| T3: 2026-11-04 03:29 | `en0` | 172.30.x.12/24 | T2와 같음 | 없음 | T2와 같음 |
| **T4: 2026-11-04 09:25 (최신)** | `en0` | 10.127.x.194/24 | gateway = DNS = 10.127.x.219 | `ANDROID_METERED` | **Android 핫스팟** |

- 모든 시점에서 활성 IPv4 인터페이스는 `en0`(Wi-Fi) 하나였습니다. 그 밖에 `awdl0`(Apple 전용 AWDL)가 active였으며, NotchBridge 코드는 이를 쓰지 않습니다. Ethernet·Thunderbolt 포트는 비활성이었습니다.
- **앱 소켓(pid 12173, T1·T2·T3·T4 모두 같음)**: `UDP *:53317`(IPv4, 탐색)와 `TCP *:53317 (LISTEN)`(IPv6 dual-stack, `NWListener`)만 있었습니다. 관측 순간에 ESTABLISHED 연결은 없었고, 비로컬 주소로 향한 연결도 없었습니다.
  - 이는 순간 스냅샷입니다. 같은 프로세스에는 Weather 등 인터넷을 쓰는 다른 기능도 있습니다.
- `netstat`의 multicast route
  - T1에는 `224.0.0.167`의 cloned route가 `en0`에 있었습니다. 탐색 트래픽이 `en0`로 오갔다는 흔적입니다.
  - T4에는 `224.0.0/4 → en0`만 있었고 `224.0.0.167` 항목은 아직 없었습니다.
- **신뢰 목록(파일, 2026-11-03 19:03 저장)**: 두 항목의 `lastAddress`가 모두 10.127.x.219:53317입니다. 핫스팟 gateway와 같은 주소입니다.
  - `○○의 S25 Ultra`(model `SM-S938N`)는 NotchBridge Android companion으로 추정합니다.
  - LocalSend 형식의 무작위 별칭(model `Samsung`) 항목은 같은 휴대폰의 LocalSend 앱으로 추정합니다(INFERRED).
  - 결론: NotchBridge는 휴대폰을 **핫스팟 gateway IP에서 실제로 만났습니다**(VERIFIED live: 저장된 상태).
- **전송 기록(참고)**: 2026-11-03에 Android → Mac 수신이 COMPLETED였습니다.
  - 469개 파일, 약 9.73GB. 생성부터 완료까지 946초로, 승인 대기를 포함해 평균 약 10MB/s입니다.
  - 243개 파일, 약 2.16GB. 평균 약 10MB/s입니다.
  - 기록에는 상대 주소가 남지 않습니다. 따라서 **이 전송들이 핫스팟으로 이뤄졌는지는 확인할 수 없습니다**(UNVERIFIED). 시각상 T1 무렵이므로 핫스팟이었을 가능성은 추정에 그칩니다(INFERRED).

### 2.2 페이로드는 기기 간 직접 전송입니다

- 코드상 송신 대상은 상대의 IP literal이며(1.5), relay·cloud·중계 서버 경로는 없습니다(1.8). 핫스팟에서는 Mac(10.127.x.194)과 휴대폰(10.127.x.219)이 같은 /24에 있고, 휴대폰이 AP이자 gateway입니다. 따라서 Mac → 휴대폰 업로드의 목적지는 **휴대폰 자신의 핫스팟 인터페이스 주소**입니다.
- 이 패킷은 무선 한 hop으로 휴대폰에 도착해 그 자리에서 끝납니다. upstream(셀룰러)으로 forward될 이유가 없습니다(INFERRED: 목적지가 휴대폰 자신이라는 IP 라우팅 원리).
- 휴대폰 → Mac 방향(Android 송신)
  - Android 소켓은 특정 `Network`에 bind하지 않고 기본 라우팅을 씁니다(`LocalSendClient.kt:293-301`). `bindSocket`, `bindProcessToNetwork`, `requestNetwork` 사용은 grep 결과 0건입니다.
  - 목적지 10.127.x.194는 휴대폰이 직접 연결한 tethering subnet입니다. Android는 tethering 하위망을 local network 경로로 다루므로 AP 인터페이스로 나간다고 봅니다(INFERRED: Android 플랫폼 동작, 이번에 단말에서 확인하지 않음).
  - 2.1의 수신 기록과 저장된 `lastAddress`는 이 경로가 실제로 동작했다는 정황입니다.

### 2.3 핫스팟에서 깨질 수 있는 지점

1. **multicast**
   - 흔히 말하는 "핫스팟·공유기가 multicast를 막는다"는 문제는 주로 AP를 사이에 둔 **client끼리**의 문제(AP isolation)입니다. 여기서는 한쪽이 AP 자신이므로 그 제약은 직접 해당하지 않는다고 봅니다(INFERRED).
   - live 관측 T1에서는 224.0.0.167이 `en0`로 오간 흔적이 있었고, 휴대폰이 신뢰 목록에 핫스팟 주소로 갱신되었습니다.
   - 다만 그 갱신이 multicast로 이뤄졌는지 register 역학습으로 이뤄졌는지는 구분할 수 없습니다(UNVERIFIED).
2. **Android 인터페이스 순위 문제(INFERRED 위험)**
   - `wlan*`가 `swlan*`·`ap*`보다 우선입니다(`Platform.kt:158-164`).
   - 휴대폰이 **다른 Wi-Fi에 client로 붙은 채 핫스팟도 켠 경우**(Wi-Fi 공유 등), multicast join과 송신이 `wlan0`에서 일어납니다. 그러면 핫스팟 쪽 Mac과 서로 알림을 못 볼 수 있습니다.
   - 일반적인 핫스팟 상태(셀룰러 uplink)에서는 `wlan0`에 IPv4가 없으므로 `swlan*`·`ap*`가 선택된다고 봅니다.
3. **Mac 다중 인터페이스(INFERRED 위험)**
   - `INADDR_ANY` join과 `IP_MULTICAST_IF` 미지정 때문에, Ethernet과 Wi-Fi 핫스팟을 동시에 쓰는 Mac에서는 224/4 route가 가리키는 인터페이스로만 알림이 나갑니다.
   - live 관측 시점에는 `en0` 하나뿐이어서 해당하지 않았습니다.
4. **subnet 변경과 오래된 `lastAddress`(INFERRED)**
   - Android 11 이후 핫스팟은 subnet과 gateway 주소가 세션마다 달라질 수 있습니다(플랫폼 일반 지식).
   - 탐색이 실패한 상태에서 신뢰 목록의 지난 주소로 보내면 `DEVICE_OFFLINE`·`DEVICE_NOT_FOUND`가 납니다(`BridgeService.swift:320`, `SendController.kt:219-222`). 새로고침(재알림) 또는 직접 입력으로 복구해야 합니다.
5. **fallback 현황**
   - Android 화면에 자기 IP(셀룰러 제외)가 보이므로, Mac에서 그 IP를 입력하면 됩니다. 이후 register 역학습으로 휴대폰도 Mac 주소를 압니다(1.3).
   - 반대로 Mac 화면에는 자기 IP가 없어, 휴대폰 쪽에서 입력하려면 Mac IP를 따로 찾아야 합니다.
   - **subnet scan이나 gateway 후보 시도 같은 자동 fallback은 없습니다.**

### 2.4 정리

- NotchBridge의 탐색과 전송은 **같은 L2 링크(핫스팟 Wi-Fi) 위에서 Mac과 휴대폰 사이에만** 일어납니다.
  - 코드상 외부 경유 경로가 없습니다(VERIFIED by code).
  - 핫스팟에서 전송 바이트가 셀룰러로 나가지 않는다는 점은 라우팅 원리에 따른 추정입니다(INFERRED). 휴대폰 데이터 카운터로 실측하지 않았습니다(UNVERIFIED, 3.4의 검증 방법 참고).

## 3) 모바일 데이터 의존성(Mobile Data Dependency)

### 3.1 NotchBridge 자체

- NotchBridge의 탐색·전송·인증 어느 단계도 인터넷 서버를 필요로 하지 않습니다(1.8, VERIFIED by code).
- 핫스팟에서 NotchBridge 전송 바이트는 휴대폰의 핫스팟 인터페이스에서 끝나며 셀룰러 uplink를 쓰지 않는다고 봅니다(INFERRED, 2.2).
- 작은 예외 가능성이 하나 있습니다(INFERRED, 영향 미미).
  - Android에서 Wi-Fi·AP 인터페이스가 하나도 없고 `rmnet`이 multicast 지원으로 보고되면, 순위 9인 셀룰러 인터페이스가 multicast 인터페이스로 뽑힐 수 있습니다(`Platform.kt:149-164`).
  - 이 경우 수백 byte 단위의 link-local 알림(TTL 1)이 셀룰러 인터페이스로 나갈 수 있습니다.
  - 핫스팟을 켠 상태에서는 `swlan*`·`ap*`가 우선이므로 해당하지 않는다고 봅니다.
- **휴대폰의 전체 모바일 데이터 사용량이 0이라고 말할 수는 없습니다.** 아래 3.2와 3.3의 트래픽이 있기 때문입니다.

### 3.2 핫스팟 사용 중 NotchBridge 밖의 트래픽(사용자 우려와 직접 관련)

- live 관측 T1과 T4에서 Mac의 **기본 경로와 DNS가 모두 휴대폰(10.127.x.219)**이었습니다(VERIFIED live).
- 따라서 Mac의 **모든 인터넷 트래픽**이 휴대폰 uplink로 나갑니다. 휴대폰 uplink가 셀룰러라면 그대로 모바일 데이터입니다(INFERRED: DHCP `ANDROID_METERED`는 Android tethering 서버가 보내는 표시이나, 그 순간 uplink가 셀룰러였는지는 확인하지 않음).
  - macOS 시스템 트래픽: iCloud 동기화, 소프트웨어 업데이트, 사진·메일 등
  - 다른 앱의 트래픽
  - **같은 NotchManager 프로세스의 다른 기능**: Weather(`api.open-meteo.com`, `Managers/WeatherManager.swift:347`). Dust 쿼터 수집기 등 다른 구성 요소는 감사하지 않았습니다(UNVERIFIED).
- NotchBridge의 `URLSession`은 `ephemeral` 기본 설정입니다(`BridgeClient.swift:22-25`). `allowsExpensiveNetworkAccess`·`allowsConstrainedNetworkAccess`를 제한하지 않으므로, macOS가 이 Wi-Fi를 expensive로 보거나 사용자가 Low Data Mode를 켜도 NotchBridge 자체는 막히지 않는다고 봅니다(INFERRED). macOS가 `ANDROID_METERED`를 expensive로 인식하는지는 확인하지 않았습니다(UNVERIFIED).

### 3.3 받은 파일의 2차 업로드 가능성(NotchBridge 밖, 사용자 설정에 좌우)

- **Mac**
  - 받은 파일은 File Tray 폴더의 날짜 폴더로 확정됩니다. 기본 폴더는 `~/Library/Application Support/NotchIsland/FileTray`이며 iCloud 동기화 대상이 아닙니다(`Managers/FileTrayStore.swift:98-103`).
  - 다만 사용자가 iCloud Drive나, "데스크탑 및 문서" 동기화가 켜진 위치로 폴더를 바꿨다면, 받은 파일이 핫스팟을 거쳐 iCloud로 올라갈 수 있습니다. 현재 사용자가 지정한 폴더는 확인하지 않았습니다(UNVERIFIED).
- **Android**
  - 받은 이미지와 동영상은 `Pictures/NotchBridge`, `Movies/NotchBridge`에, 나머지는 `Download/NotchBridge`에 저장됩니다(`MediaStoreSaver.kt:15,29-39`).
  - `data_extraction_rules.xml`은 **앱 자신의 데이터**(신원·신뢰 목록·기록)만 Auto Backup과 기기 이전에서 제외합니다. Google Photos나 Samsung 갤러리 cloud 동기화 같은 다른 앱이 이 폴더를 백업하는 것은 막지 않습니다.
  - 그런 앱의 설정이 켜져 있고 모바일 데이터 사용이 허용되어 있으면, Mac → 휴대폰으로 받은 미디어가 셀룰러로 업로드될 수 있습니다(INFERRED, 단말 설정 UNVERIFIED).

### 3.4 사용자 측 실측 방법(제안)

1. Galaxy의 `설정 > 연결 > 데이터 사용 > 모바일 데이터 사용량`에서 큰 전송 전후 수치를 비교합니다. 앱별 항목에서 NotchBridge의 셀룰러 사용량을 봅니다.
2. 더 확실하게는 **휴대폰 모바일 데이터를 끈 채 핫스팟만 켜고** 같은 전송을 해 봅니다(4장의 오프라인 시나리오 A).
3. Mac의 백그라운드 사용을 줄이려면 macOS `시스템 설정 > Wi-Fi > (핫스팟 네트워크) 세부사항 > 저데이터 모드`를 켜는 방법이 있습니다. 사용자 조작 제안이며, NotchBridge 코드 변경은 아닙니다.

## 4) 오프라인 동작(Offline Capability)

### 4.1 인터넷 의존 요소 점검(코드)

| 항목 | 결과 | 근거 |
|---|---|---|
| 인증서·신원 생성 | 로컬(`/usr/bin/openssl`, BouncyCastle) | `BridgeIdentity.swift:79,115-139`, `Platform.kt:61-71` |
| 신원 비밀 보관 | macOS Keychain(로컬), Android Keystore(로컬) | `BridgeIdentity.swift:327-365`, `Platform.kt:92-105` |
| TLS 신뢰 판단 | 지문 비교(custom verify). OCSP·CRL 없음 | `BridgeServer.swift:75`, `BridgeClient.swift:156-171`, `TlsContexts.kt:52-128` |
| 주소 해석 | IP literal, multicast group literal. DNS 없음(호스트 이름을 직접 입력한 경우만 예외) | `BridgeClient.swift:143-150`, `Discovery.kt:81` |
| 계정·라이선스·cloud·analytics·update check | 없음 | 1.8의 grep 결과 |
| macOS Local Network 권한 | `NSLocalNetworkUsageDescription`이 있음. 앱은 non-sandbox. 최초 1회 OS 프롬프트이며 인터넷과 무관 | `Notch_Management.xcodeproj/project.pbxproj:474,483` |

결론: **코드상 인터넷이 없어서 실패하는 단계는 없습니다**(VERIFIED by code). 같은 IP 링크만 있으면 됩니다.

### 4.2 시나리오별 판단

| 시나리오 | 예상 | 상태 | 비고 |
|---|---|---|---|
| A. Galaxy 핫스팟, **휴대폰 모바일 데이터 꺼짐** | 동작할 것으로 봄 | INFERRED / live UNVERIFIED | 휴대폰이 AP이자 수신 서버이므로 uplink가 필요 없습니다. Samsung이 데이터 꺼짐 상태에서도 핫스팟을 유지하는지는 단말에서 확인해야 합니다. |
| B. 공유기, **WAN 없음**, 휴대폰 모바일 데이터 꺼짐 | 동작할 것으로 봄 | INFERRED / UNVERIFIED | 두 기기가 같은 subnet이면 직접 전송합니다. 공유기의 AP isolation이나 multicast 필터가 있으면 직접 IP 입력이 필요합니다. |
| C. 공유기, **WAN 없음**, 휴대폰 모바일 데이터 켜짐 | **불확실** | UNVERIFIED | 아래 설명 참고 |
| D. 핫스팟, 모바일 데이터 켜짐(현재 T4 상태로 추정) | 동작 | 기록상 정황(2.1), 경로 UNVERIFIED | NotchBridge 바이트는 셀룰러를 쓰지 않는다고 봅니다(INFERRED). Mac의 다른 트래픽은 셀룰러를 씁니다(3.2). |

- **시나리오 C 설명**
  - Android는 인터넷 검증에 실패한 Wi-Fi를 기본 네트워크에서 빼고 셀룰러를 기본으로 삼을 수 있습니다.
  - NotchBridge Android는 소켓을 Wi-Fi `Network`에 bind하지 않습니다(grep 결과 0건, VERIFIED by code). 그래서 이 상태에서 같은 LAN의 Mac으로 가는 연결이 Wi-Fi로 나가는지는 플랫폼 동작에 좌우됩니다.
  - 일반 지식으로는 연결된 subnet 경로가 유지된다는 설명과 기본 네트워크로 빠진다는 보고가 모두 있습니다. 이번 감사에서는 결론을 내리지 않습니다.
  - **테스트 케이스(제안)**
    1. WAN을 뽑은 공유기에 Mac과 Galaxy를 연결합니다.
    2. Galaxy에서 "인터넷 없음" 경고를 받은 뒤 모바일 데이터를 켭니다.
    3. 양방향으로 전송하고, Galaxy의 모바일 데이터 카운터를 함께 봅니다.
- 시나리오 A와 B도 이번 감사에서 실측하지 않았습니다. 네트워크 설정 변경과 휴대폰 조작은 감사 범위 밖이기 때문입니다.

## 5) 대안 비교(Alternative Comparison)

- 1~3행은 현재 엔진을 어떤 망에서 쓰느냐의 차이입니다. 4~7행은 다른 전송 기술입니다.
- 성능과 호환성 셀은 대부분 **플랫폼 일반 지식에 따른 추정(INFERRED)**이며, 이 저장소에서 측정한 값이 아닙니다.
- 측정값은 2.1의 전송 기록뿐입니다. 2.1의 평균 약 10MB/s는 승인 대기와 순차 처리를 포함한 종단 값이고, 망 경로는 UNVERIFIED입니다.

| 대안 | Feasibility | Implementation Cost | Maintenance Cost | Transfer Performance | Reliability | macOS Compatibility | Android Compatibility | Mobile Data Dependency | 근거 |
|---|---|---|---|---|---|---|---|---|---|
| **1. 기존 LocalSend 호환 LAN**(현재) | 높음(이미 동작) | 없음(구현 완료) | 중간. 두 코드베이스와 LocalSend 호환을 유지해야 함 | Wi-Fi 링크 속도에 좌우. 순차 업로드 | 좋음: mTLS, 지문, SHA-256, 승인. 약점: resume 없음, subnet scan 없음, Mac 재시도는 전체 재전송 | 지원(구현됨) | 지원(구현됨, minSdk 29) | 전송 자체는 없음 | 코드 VERIFIED, 성능 INFERRED |
| **2. Galaxy Wi-Fi 핫스팟**(1의 망 환경) | 높음. live 관측에서 휴대폰을 핫스팟 gateway IP로 만남 | 코드 0 | 낮음 | AP가 곧 상대 기기라 무선 1 hop. 핫스팟 대역(2.4/5/6GHz)과 발열에 좌우 | 대체로 좋음. subnet 변경 시 지난 주소 문제, Wi-Fi 공유 시 multicast 인터페이스 문제 가능 | 일반 Wi-Fi로 join | 핫스팟 켜기는 사용자 조작 | **NotchBridge 바이트는 없음(INFERRED). Mac의 다른 인터넷 트래픽은 휴대폰 uplink 사용(VERIFIED live: 기본 경로 = 휴대폰)** | 일부 live VERIFIED, 나머지 INFERRED |
| **3. 공유 Wi-Fi 공유기** | 높음 | 코드 0 | 낮음 | 기기 → AP → 기기의 2 hop(같은 공기 시간 공유). 공유기 성능에 좌우 | 좋음. 단 게스트망·AP isolation·multicast 필터가 있으면 직접 IP 입력 필요 | 지원 | 지원 | 없음(공유기 WAN이 셀룰러 라우터가 아닌 한) | INFERRED |
| **4. Bluetooth 단독 전송** | 낮음 | 높음. macOS는 OBEX 등 Classic 파일 전송용 현대적 공개 API가 사실상 없고, BLE(CoreBluetooth GATT/L2CAP)로 직접 프로토콜을 만들어야 함 | 높음 | **매우 낮음**. BLE 실효 수십~수백 KB/s 수준. 9.7GB급은 비현실적 | 중간. 연결 끊김과 재전송 설계 필요 | BLE만 현실적 | 지원(권한: `BLUETOOTH_SCAN/CONNECT/ADVERTISE`) | 없음 | INFERRED |
| **5. Bluetooth 탐색 + Wi-Fi 페이로드** | 중간 | 중~높음. 양쪽 BLE advertise/scan과 권한 UI. 탐색 결과(IP, 지문)를 BLE로 교환 | 중간 | 페이로드는 1과 같음 | multicast가 막힌 망의 탐색을 보완. **여전히 같은 IP 링크가 필요** | CoreBluetooth로 가능, Bluetooth 권한 필요 | 지원 | 없음 | INFERRED |
| **6. USB 기반 전송** | 낮음~중간(방식별) | 높음. MTP는 macOS 기본 지원이 없어 libmtp 계열 필요. ADB는 개발자 모드 필요라 일반 사용 부적합. USB tethering은 Samsung이 주로 RNDIS를 쓰고 macOS 기본 드라이버가 없을 가능성이 큼 | 높음 | 잠재적으로 가장 빠름(USB 3 기준) | 케이블 연결 시 안정적 | 방식별 제약 큼 | 지원(MTP, ADB, tethering) | MTP·ADB는 없음. **USB tethering은 핫스팟처럼 Mac 인터넷이 휴대폰 셀룰러를 탐** | INFERRED(드라이버 지원 UNVERIFIED) |
| **7. Wi-Fi Direct / Wi-Fi Aware** | **macOS에서 매우 낮음** | 매우 높음 | 높음 | 이론상 높음 | Android끼리는 성숙. Mac과의 상호운용 경로 없음 | Android와 상호운용할 공개 Wi-Fi Direct API 없음. AWDL은 Apple 전용. macOS용 Wi-Fi Aware 공개 API는 확인되지 않음 | Wi-Fi Direct 지원. Wi-Fi Aware는 단말별(S25 Ultra 지원 여부 UNVERIFIED) | 없음 | INFERRED / UNVERIFIED |

**해석**
- 현재 엔진(1)은 핫스팟(2)과 공유기(3) 모두에서 코드 변경 없이 동작하는 구조입니다.
- 핫스팟의 "모바일 데이터" 위험은 NotchBridge가 아니라 **Mac의 다른 트래픽**에서 생깁니다.
- 4와 7은 macOS 제약 때문에 이득에 비해 비용이 큽니다.
- 5는 multicast 탐색 실패가 실제로 잦을 때만 검토할 가치가 있습니다.

## 6) 개선 제안(Proposed Improvements — 제안만)

**판단: 현재 구현은 Mac ↔ Galaxy 직접 전송 목적에 충분합니다.**
- 핫스팟과 공유기 양쪽에서 프로토콜 변경 없이 동작하는 구조입니다.
- 인증(mTLS, 지문)과 무결성(SHA-256, 확정 전 격리)도 갖췄습니다.
- 아래 항목은 모두 **제안**이며, 이번 차수에서 구현하지 않았습니다.

### P1 — 낮은 비용, 핫스팟 사용성 개선

| # | 제안 | 이유와 근거 | 주의 |
|---|---|---|---|
| 1 | Mac 화면에 자기 LAN IPv4와 포트 표시 | 지금은 지문과 포트만 보여 휴대폰 쪽 직접 입력이 어렵습니다(`Views/FileTrayBridgeViews.swift:146-152`). Android는 이미 보여 줍니다(`MainActivity.kt:307-313`). | 셀룰러·VPN·loopback 제외 |
| 2 | 탐색 결과가 없을 때 **기본 gateway를 후보로 register 시도** | Android 핫스팟에서는 휴대폰이 gateway입니다. live 관측에서 gateway가 신뢰 기기의 `lastAddress`와 같았습니다(2.1). | 반드시 신뢰 지문으로 pin해야 합니다. 자동 신뢰는 금지합니다. 공유기 gateway에도 1회 시도하게 되는 부작용을 검토해야 합니다. |
| 3 | 전송 직전에 `lastAddress`가 응답하지 않으면 재알림 후 짧게 대기 | subnet이 바뀌어 지난 주소가 오래되었을 때 즉시 실패하는 문제를 줄입니다(`BridgeService.swift:616-622`, `AppGraph.kt:97-103`). | 대기 시간 상한 필요 |

### P2 — 신뢰성

| # | 제안 | 근거 |
|---|---|---|
| 4 | Mac 재시도를 **실패·미전송 파일만** 다시 보내도록 변경(Android와 같은 규칙) | `BridgeService.swift:280-286,324-356`과 `SendController.kt:101` 비교. 불안정한 핫스팟에서 수백 개, 수 GB 묶음을 처음부터 다시 보내는 비용이 큽니다. |
| 5 | Mac 수신에서 파일 하나의 검증 실패가 세션 전체를 중단하는 정책 재검토 | `BridgeService.swift:575-585`. LocalSend 공식 앱 동작과의 호환을 먼저 확인해야 합니다. |
| 6 | Mac 수신에서 sha256 없이 받은 파일(제3자 LocalSend 송신자)을 "크기만 확인됨"으로 표시 | Android에는 이미 있습니다(`ReceiveController.kt:187,199`). Mac 기록의 `sha256`은 수신 측 계산값이라 오해를 부를 수 있습니다. |
| 7 | multicast를 **활성 사설 IPv4 인터페이스마다** join하고 송신 | Mac: `BridgeDiscovery.swift:44,70-85`(INADDR_ANY, IF 미지정). Android: `Platform.kt:149-164`(인터페이스 하나만 선택). Wi-Fi 공유와 다중 인터페이스 상황을 대비합니다. |
| 8 | (4.2 시나리오 C를 실측해 문제로 확인된 경우에만) Android에서 LAN 상대로 가는 소켓을 Wi-Fi `Network`에 bind | 현재 bind 코드가 없습니다. 증상이 확인되기 전에는 바꾸지 않는 편이 맞습니다. |

### P3 — 검증과 안내

| # | 제안 |
|---|---|
| 9 | 오프라인 검증 체크리스트를 정식 QA 항목으로 만듭니다(4.2의 A·B·C, 그리고 Galaxy 데이터 카운터 전후 비교). |
| 10 | 사용자 안내 문서를 만듭니다. 핫스팟에서는 Mac의 다른 트래픽이 모바일 데이터를 쓴다는 점, macOS 저데이터 모드, Galaxy 갤러리 cloud 백업 설정을 설명합니다(3.2–3.4). |
| 11 | resume(byte-range)는 LocalSend v2에 없는 확장입니다. 호환성 위험이 있으므로 보류하고, 필요가 확인되면 별도 설계 차수로 다룹니다. |
| 12 | BLE 탐색 보조(5장 5행)는 multicast 실패가 실제로 잦다는 데이터가 쌓인 뒤에 검토합니다. |

## 7) 이번 차수에서 구현하지 않은 것(Explicitly Not Implemented)

이번 차수는 **감사 전용**입니다. 아래 항목은 의도적으로 구현하거나 변경하지 않았습니다.

| 항목 | 상태 |
|---|---|
| Protocol change(LocalSend v2.2 필드·경로·포트·resume 확장) | 하지 않음 |
| Engine replacement(Network.framework·URLSession·SSLSocket 엔진 교체) | 하지 않음 |
| Bluetooth(탐색 보조 포함) | 하지 않음 |
| Wi-Fi Direct / Wi-Fi Aware | 하지 않음 |
| Network settings UI(인터페이스 선택, 저데이터 모드 연동 등) | 하지 않음 |
| Auto-connect changes(gateway 후보, 자동 재연결, 자동 신뢰) | 하지 않음 |
| Hotspot management(핫스팟 켜기·끄기, SSID 관리) | 하지 않음 |
| 6장의 개선 제안 전부 | 제안만 하고 구현하지 않음 |

그 밖에 감사 중 지킨 사항은 다음과 같습니다.
- 소스·스크립트·빌드 설정·네트워크 설정·앱 상태를 바꾸지 않았습니다.
- 실행 중인 앱(pid 12173)과 상호작용하지 않았습니다.
- 휴대폰으로 보낸 트래픽, packet capture, 앱 endpoint에 대한 curl은 없었습니다.
- 새로 만든 파일은 이 보고서 하나입니다.
- 읽기 전용으로 앱 데이터 파일 두 개를 읽었습니다(`trusted-devices.json`, `transfer-history.json`). 보고서에는 마스킹한 요약만 실었습니다. 지문, 파일 이름, 전체 IP, MAC 주소, SSID는 싣지 않았습니다.

## 8) 검증 상태 표

상태 정의는 다음과 같습니다.
- **VERIFIED by code**: 현재 소스에서 직접 확인했습니다.
- **VERIFIED live**: 이 Mac에서 읽기 전용으로 관측했습니다(시각 표기).
- **INFERRED**: 플랫폼 일반 지식이나 정황에 따른 추정입니다.
- **UNVERIFIED**: 확인하지 못했습니다.

| # | 주장 | 상태 | 근거 |
|---|---|---|---|
| 1 | HTTPS(TLS ≥1.2, mTLS), TCP 53317, fallback 53318–53327 | VERIFIED by code | 1.2 |
| 2 | 탐색은 UDP multicast 224.0.0.167:53317, Mac TTL 1 | VERIFIED by code | `BridgeDiscovery.swift:44-52` |
| 3 | Android multicast TTL 1 | INFERRED | 코드 미설정, Java 기본값 |
| 4 | HTTP subnet scan fallback 없음. 직접 입력, `lastAddress`, register 역학습만 있음 | VERIFIED by code | 1.3 |
| 5 | QA 환경 변수(`NOTCHBRIDGE_QA_DISCOVERY`, `NOTCHBRIDGE_QA_PEERS`)는 `.qa` 번들 전용 | VERIFIED by code | `NotchBridgeController.swift:88-91,261-270` |
| 6 | 인터페이스를 명시 선택하지 않음(Mac). 상대 주소는 패킷 원본 주소 | VERIFIED by code | 1.4 |
| 7 | NotchBridge 코드에 외부 host·relay·cloud·analytics·update check 경로 없음 | VERIFIED by code | 1.8 |
| 8 | 페이로드는 상대 IP로 직접 전송, relay 없음 | VERIFIED by code | 1.5 |
| 9 | 지문 pin, TOFU 후 사용자 신뢰, 수신 시 매번 승인, 자동 수락 없음, PIN 미구현 | VERIFIED by code | 1.6 |
| 10 | upload token이 IP와 클라이언트 인증서에 묶임 | VERIFIED by code | `BridgeService.swift:504-509`, `ReceiveSessionManager.kt:179-181` |
| 11 | SHA-256과 크기 확인 후에만 확정. 실패 시 `.partial` 삭제 | VERIFIED by code | 1.7 |
| 12 | NotchBridge 쌍 사이에서는 모든 파일이 해시 대조됨(송신자가 항상 해시) | VERIFIED by code | `BridgeService.swift:323-333`, `Sender.kt:86-121` |
| 13 | 제3자 송신자가 해시를 보내지 않으면 크기만 확인. Mac은 표시 없음 | VERIFIED by code | `BridgeStaging.swift:61`, `ReceiveController.kt:187,199` |
| 14 | resume 없음. Mac 재시도는 전체 재전송, Android는 실패 파일만 | VERIFIED by code | 1.7 |
| 15 | TLS 중 OCSP·CRL 조회 없음 | VERIFIED by code (인증서 프로필, custom verify) | `BridgeIdentity.swift:105-109` |
| 16 | 코드상 인터넷 의존 단계 없음 | VERIFIED by code | 4.1 |
| 17 | 앱 소켓은 `UDP *:53317`, `TCP *:53317 LISTEN`만 있고 ESTABLISHED·비로컬 연결 없음 | VERIFIED live (T1, T2 23:14, T3 03:29, T4 2026-11-04 09:25. 순간 스냅샷) | 2.1 |
| 18 | 현재(T4) Mac은 Android 핫스팟에 연결됨: 기본 경로 `en0`, gateway = DNS = 휴대폰, `ANDROID_METERED` | VERIFIED live (T4 09:25, T1에도 동일) | 2.1 |
| 19 | T2·T3에는 Android 핫스팟이 아닌 다른 Wi-Fi였음 | VERIFIED live (T2, T3) | 2.1 |
| 20 | NotchBridge가 휴대폰을 핫스팟 gateway IP에서 만났음(`lastAddress` = gateway) | VERIFIED live (저장 상태, 2026-11-03 19:03) | 2.1 |
| 21 | 신뢰 목록 두 항목은 같은 휴대폰의 companion과 LocalSend 앱 | INFERRED | 2.1 |
| 22 | 2026-11-03의 9.73GB, 2.16GB 수신이 핫스팟 경유였음 | UNVERIFIED (시각상 가능성만 INFERRED) | 기록에 주소 없음 |
| 23 | 핫스팟에서 NotchBridge 바이트는 셀룰러로 나가지 않음 | INFERRED | 2.2(목적지가 휴대폰 자신, tethering local 경로) |
| 24 | 핫스팟 중 Mac의 다른 인터넷 트래픽(Weather 포함)은 휴대폰 uplink 사용 | 기본 경로·DNS는 VERIFIED live. uplink가 셀룰러인지는 INFERRED | 3.2 |
| 25 | 휴대폰 전체 모바일 데이터 사용량 0 | **주장하지 않음** | 3.1 |
| 26 | Dust 쿼터 수집기 등 NotchBridge 외 구성 요소의 인터넷 사용 | UNVERIFIED | 범위 밖 |
| 27 | 핫스팟에서 Mac–휴대폰 사이 multicast가 막히지 않음 | INFERRED (T1에 `224.0.0.167` route 흔적은 있으나, 신뢰 목록 갱신이 multicast와 register 중 어느 쪽으로 이뤄졌는지는 구분 불가) | 2.3 |
| 28 | Wi-Fi 공유(client와 핫스팟 동시 사용) 시 Android multicast 인터페이스 오선택 위험 | INFERRED (코드 순위는 VERIFIED) | `Platform.kt:158-164` |
| 29 | 오프라인 A(핫스팟, 데이터 꺼짐), B(WAN 없는 공유기) 동작 | INFERRED / live UNVERIFIED | 4.2 |
| 30 | 오프라인 C(WAN 없는 공유기와 휴대폰 데이터 켜짐) 동작 | UNVERIFIED (Android `Network` bind 없음은 VERIFIED by code) | 4.2 |
| 31 | Mac 받은 파일 기본 폴더는 iCloud 동기화 대상 아님. 사용자 지정 폴더는 미확인 | 기본값 VERIFIED by code, 현재 설정 UNVERIFIED | 3.3 |
| 32 | Android 받은 미디어가 갤러리 cloud 앱에 의해 업로드될 수 있음 | INFERRED / 단말 설정 UNVERIFIED | 3.3 |
| 33 | macOS가 `ANDROID_METERED`를 expensive로 다루는지 | UNVERIFIED | 3.2 |
| 34 | 대안 비교표의 성능·호환성 셀 | INFERRED (USB tethering 드라이버, Wi-Fi Aware macOS·S25 지원은 UNVERIFIED) | 5장 |
