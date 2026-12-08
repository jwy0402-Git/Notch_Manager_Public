# NotchBridge Native Remote Connectivity (v0.1.3 Build 1)

이 문서는 다른 네트워크에 있는 Mac과 Windows PC를 잇는 원격 연결을 설명한다.
- 근거: 사용자 결정 `qa/v0.1.3_B1/DIRECTIVE_ADDENDUM_REMOTE.md`(Tailscale·VPN 불가, 자체 연결)와 지시서 §3.3~3.6, §6.
- 표기: **[구현]** 코드와 자동 시험이 있음 · **[제안]** 아직 구현하지 않음 · **[BLOCKED]** 외부 조건 때문에 검증 불가.

## 1. 원칙 — 전송 프로토콜과 네트워크 경로를 분리한다

```
NotchManager(macOS)                                      NotchBridge for Windows
  File Tray / Transfer Shelf                               트레이·명령줄 Agent
  BridgeService (Swift, LocalSend v2.2 mTLS)  ◀──────▶  nb-localsend (Rust, 같은 계약)
          │                                                      │
          │ 경로 ① 같은 LAN: TCP 직접 (멀티캐스트 탐색)               │
          │ 경로 ② 원격: 127.0.0.1:N ─ notchbridge-remote ═══ WebRTC DataChannel ═══ nb-remote ─ 127.0.0.1:53317
          │                 (Mac helper)        P2P 우선 / TURN 암호문 중계        (Agent 안)
          ▼                                                      ▼
     Signaling 서버(NotchBridge_Relay) — 연결 정보(봉인)만 중개, 파일 없음
```

- 파일 전송, 승인, mTLS 지문 신뢰, SHA-256 검증, staging은 LAN과 원격에서 **같은 엔진**이 처리한다. [구현]
- 원격은 "주소 하나 더"로만 들어온다. 기기마다 루프백 포트를 하나 열고, 그 포트로 들어온 TCP 연결들을 링크당 DataChannel 하나(`nb-mux`) 위에 연결 id로 다중화해 상대 LocalSend 포트까지 터널링한다. 프레임은 OPEN·DATA·FIN·RST다. [구현] `nb-remote/src/tunnel.rs`
  - 연결마다 채널을 열고 닫던 첫 설계는 webrtc 0.21의 채널 개폐 경합으로 간헐 실패를 재현했다. 그래서 offer 전에 만든 채널 하나를 링크가 끝날 때까지 쓴다(경과: `qa/v0.1.3_B1/LEDGER.md`).
- 터널의 도착지는 **상대의 LocalSend 포트 하나뿐**이다. OPEN 프레임의 대상은 "localsend"만 받는다. 임의 포트·호스트 전달, 원격 명령, 원격 탐색 통로는 없다. [구현]

## 2. 경로 선택(Connection Router)

보낼 때마다 후보를 차례로 고정 지문 `GET /info`로 확인하고, 처음 응답한 곳을 쓴다. [구현] Mac `BridgeService.sendCandidates`, Windows `nb-localsend/src/send.rs`

1. 같은 LAN에서 최근(5분) 탐색된 주소 — "Local Direct"
2. 원격 터널(상대가 서버에 온라인이거나 링크가 살아 있을 때만)
3. 신뢰 목록의 마지막 LAN 주소

- 후보가 하나뿐이면 확인 없이 그대로 쓴다(Galaxy 등 기존 동작 보존).
- 기록하는 경로 라벨은 **실제로 성립한 ICE 후보 쌍**에서 나온다. 한쪽이라도 relay면 `remote-relay`, 아니면 `remote-direct`다. 링크가 생기기 전 값은 `remote`(미확정)로 두고, 끝난 뒤 다시 적는다. 확인하지 못한 경로를 Direct라고 쓰지 않는다. [구현]
- 사용자가 원격을 끄면(서버 주소를 비우면) helper·Agent는 서버에 접속하지 않는다. [구현]

## 3. 원격 링크의 구성

| 구성 | 역할 | 기술 | 상태 |
|---|---|---|---|
| Signaling | 같은 room의 두 기기 사이에 봉인 메시지(SDP·종료·폐기)만 전달, 접속 표시(presence), 등록 코드 nameplate | WebSocket(운영은 TLS `wss://`) | [구현] `NotchBridge_Relay/src/{hub,lib}.rs` |
| STUN | 기기가 자기 공인 주소를 알아 구멍 뚫기(hole punching) | TURN 포트가 Binding에 응답(webrtc-rs `turn`) | [구현] |
| TURN | 직접 연결이 안 될 때만 쓰는 중계. DTLS 암호문만 지난다 | TURN UDP, 임시 자격(REST 방식, HMAC-SHA1, coturn `use-auth-secret`과 같은 규칙) | [구현] UDP만. TCP/TLS 443 중계는 [제안](coturn으로 운영 가능) |
| P2P | ICE(host·srflx·relay 후보) → DTLS → SCTP DataChannel | `webrtc` 0.21(Rust, sans-IO 코어) | [구현] |

- offer는 member 태그가 작은 쪽이 만든다. 다른 쪽은 `Want`로 요청하므로 동시 offer 충돌이 없다.
- 링크는 필요할 때(첫 TCP 접속 시) 맺는다. 5분 동안 터널이 없으면 닫는다(`Bye`). 다음 접속 때 다시 맺으며 루프백 포트는 그대로다. [구현]
- 재연결: Signaling은 지수 백오프와 지터를 쓰고(1초 → 최대 60초, 50~100%), 다시 연결되면 room에 재가입한다. 같은 기기가 다시 접속하면 서버에서 이전 연결을 대신한다. P2P 링크는 Signaling이 끊겨도 ICE가 살아 있는 동안 유지된다. 실패 팝업은 띄우지 않고 상태 줄로만 알린다. [구현]
- Mac 잠자기·Wi-Fi 변경·IP 변경: ICE 실패 → 링크 Failed → 다음 전송 때 새 링크(새 후보). 자동 ICE restart는 [제안]. 실제 망 전환에서의 동작은 **UNVERIFIED**다.

## 4. 종단 간 암호화(E2EE) — 서버가 파일을 볼 수 없는 이유

1. **페어링 비밀 K**(32바이트): 등록할 때 두 기기가 SPAKE2 세션 키에서 같은 값을 계산한다. 전송하지 않는다. → `DEVICE_PAIRING_SECURITY.md`
2. **room ID** = HKDF(K, "notchbridge/room/v1"). 서버는 불투명한 64 hex만 보고 K를 모르므로, 어떤 두 기기가 짝인지 연결할 수 없다.
3. **Signaling 봉인**: XChaCha20-Poly1305(키 = HKDF(K, "notchbridge/signal/v1")). AAD는 room과 보낸 member이고, 봉투에는 받는 지문·순번·시각이 들어간다. 서버는 SDP(IP·DTLS 지문)를 읽거나 바꿀 수 없다. 다른 방향으로 되돌려 보내거나 재전송하면 거부된다. [구현·시험] `crypto.rs`, `peer.rs`
4. **DataChannel**: DTLS 1.2로 기기 간 암호화된다. DTLS 인증서 지문이 봉인된 SDP 안에 있으므로 서버·중계가 중간자(MITM)가 될 수 없다.
5. **안쪽 mTLS**: 터널 안에서 다시 LocalSend HTTPS(mTLS, 서버 지문 고정 + 클라이언트 인증서 지문 신뢰)를 쓴다. WebRTC 계층이 뚫려도 신원 확인이 한 번 더 있다.

- 시험 근거: 강제 TURN 경로로 2MB를 보낸 뒤, TURN 소켓이 받은 바이트 전체에서 평문 표식이 0건이었다. 같은 파일이 실제로 중계를 지났다(관측 바이트 > 파일 크기). [구현·시험] `nb-remote/tests/remote_e2e.rs::forced_turn_relay_carries_only_ciphertext`
- 서버가 아는 것: 접속 IP, room·member 태그(불투명), nameplate(2~4자리), 메시지 크기·시각, 중계 트래픽 양.
- 서버가 모르는 것: K, 등록 코드 전체, 기기 이름·지문, SDP 내용, 파일 이름·내용.

## 5. 회사·관리형 Windows 정책

- 원격 경로는 Windows에서 **나가는(outbound) 연결만** 쓴다: wss(TLS) 1개 + UDP(STUN/TURN/P2P). 들어오는 포트를 열거나 포트포워딩·방화벽 규칙 변경을 요구하지 않는다.
- 같은 LAN 수신(53317 TCP)은 Windows 방화벽 첫 실행 확인이 필요할 수 있다. 정책상 막히면 원격 경로(outbound)로 같은 LAN에서도 전송이 될 수 있다(ICE host 후보). 실제 Windows 동작은 **UNVERIFIED**다.
- 막힌 경우에는 우회하지 않는다: UDP 차단, 알 수 없는 도메인 차단, TLS 검사 프록시 거부, 설치 정책.
  - 이런 차단은 `Offline`/서버 연결 실패로 보이며, 보고서에는 `POLICY_BLOCKED`로 분류한다.
  - TURN-TLS 443으로 위장하는 우회는 기본으로 넣지 않았다. 운영자가 정책에 맞게 택할 수 있는 [제안]으로만 둔다.
- 서버 인증서는 OS 신뢰 저장소로 확인한다. 회사 TLS 검사 프록시의 루트를 그대로 따르는데, 이는 조직 정책을 존중하는 것이다. Signaling 내용은 봉인돼 있어 프록시도 읽을 수 없다.

## 6. 서버 — 운영 주체 미정 (서버와 클라이언트 분리)

- 서버 코드 `NotchBridge_Relay`(Rust 단일 바이너리 `notchbridge-relay`)와 클라이언트(`nb-remote`)는 따로 빌드·배포한다. 공유하는 것은 전송 형식 crate(`nb-signal-proto`) 하나다. [구현]
- 클라이언트는 서버 주소를 설정에서만 받는다. 기본값이 없으므로 원격은 꺼져 있고, 특정 제3자 서버를 박아 넣지 않았다. [구현]
- 실행 예(비밀은 환경 변수로만 넘긴다):
  ```
  NB_TURN_SECRET=<32자 이상> NB_ACCESS_KEY=<선택> notchbridge-relay \
     --signal 0.0.0.0:8443 --tls-cert fullchain.pem --tls-key privkey.pem \
     --turn 0.0.0.0:3478 --public-ip <공인 IP> --public-host relay.example.org --relay-ports 49160-49200
  ```
  - 열 포트: TCP 8443(또는 443, wss), UDP 3478, UDP 중계 범위.
  - 접근 키(`NB_ACCESS_KEY`)를 두면 이 키를 가진 내 기기만 쓸 수 있다.
- 배포 키트: `NotchBridge_Relay/deploy/`. 사용자가 자기 서버에서 직접 실행한다.
  - 구성: Ubuntu 설정 스크립트, systemd 유닛(권한 최소화), 소스 묶음 스크립트, 안내서.
  - 자체 서명 인증서와 클라이언트 고정값으로 도메인 없이 wss를 쓴다(`nb-remote/tests/tls_pin.rs`로 같은 명령 확인).
- 외부망 실기 검증: **BLOCKED**. 운영 서버가 없고, 사용자 승인 없이 외부 서비스에 배포하지 않았다.

### 6.1 비용·호스팅 후보 (사용자 결정: 무료만 고려 · 조사 2026-11-12 — 조건은 바뀔 수 있다)

| 후보 | Signaling | TURN | 비용 | 무료로 유지할 수 없는 조건·주의 |
|---|---|---|---|---|
| Oracle Cloud Always Free(E2.1.Micro 2대 또는 A1 2 OCPU·12GB) | 가능 | 가능(UDP 공개 IP) | 0원 | 공식 문서로 확인(2026-11-12): 나가는 데이터 월 10TB, 홈 지역만, 블록 200GB. **7일 동안 CPU p95·네트워크(A1은 메모리도) 20% 미만이면 유휴로 회수될 수 있다** → 개인용 중계는 회수 위험이 높다. A1 한도는 2026년에 절반으로 줄었다는 보도가 있다. 카드 확인이 필요하고 지역 용량이 부족할 수 있다. 자세한 내용은 `NotchBridge_Relay/deploy/README.md` §1 |
| 소형 VPS(예: Hetzner·Vultr 등 월 4~6달러급) | 가능 | 가능 | 월 수천 원~1만 원 | 유료. 트래픽 한도는 상품마다 다름 |
| 집 Mac·NAS에서 직접 운영 | 가능 | 포트포워딩 필요 | 0원 | **지시서 금지 사항(불필요한 포트포워딩)** — 채택하지 않음 |
| 관리형 TURN(제3자) | — | 가능 | 무료 한도 후 GB당 과금 | 제3자 의존(사용자 결정상 최종 구조로 채택하지 않음) |
| 서버리스 WebSocket(Workers 계열) | 이 코드 그대로는 불가(포팅 필요) | 불가 | 무료 한도 | TURN을 따로 둬야 함. [제안] |
| Google Cloud e2-micro(Always Free) | 가능 | 가능하지만 무료 나가는 데이터가 월 1GB 수준(제3자 자료, 공식 미확인) | Signaling 전용이면 0원일 수 있음 | 중계를 쓰면 무료 한도를 쉽게 넘는다. Signaling 전용(P2P만)이면 대칭 NAT에서 연결이 안 될 수 있다 |

- 트래픽 추정: Signaling은 연결당 수 KB다. TURN은 P2P가 안 될 때만 쓰며, 중계한 파일 1GB당 서버 송수신이 약 2GB다. 개인용(월 수십 GB 이하)이면 무료 한도 안일 가능성이 높지만 실측은 없다.

## 7. 측정 (이 Mac 루프백 — 실제 인터넷 아님)

| 경로 | 크기 | 결과 |
|---|---|---|
| WebRTC host↔host(64KB 메시지) | 32MB | 18.8MB/s, SHA 일치 |
| 강제 TURN relay(자체 서버, 64KB) | 32MB | 3.5MB/s, SHA 일치, 채널 개방 약 7초 |
| 원격 전체 경로(LocalSend mTLS over 다중화 터널) | 1GB(P2P)·200MB(TURN) | 65.5MB/s · 13.4MB/s, SHA 일치 |

대용량(200MB~1GB) 측정은 `WINDOWS_MAC_QA.md` §4에 따로 적는다. 실제 NAT(서버 반사 후보, srflx) 경로는 **한 번도 실행되지 않았다**. 모든 시험은 루프백의 host·relay 후보만 썼다.
