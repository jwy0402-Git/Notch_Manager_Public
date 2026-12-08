# notchbridge-relay — NotchBridge Native Remote Connectivity 서버

Signaling(WebSocket) · STUN · TURN을 한 프로세스로 제공한다. 운영 주체·배포 장소는 아직 정하지 않았다. 클라이언트는 설정한 서버 주소만 쓰고, 기본 서버는 없다.

- 서버가 다루는 것: 불투명 room·member 태그, 2~4자리 nameplate, 봉인된 메시지(64KB 이하), TURN 임시 자격, 중계 암호문.
- 서버가 다루지 않는 것: 파일, 페어링 비밀, 등록 코드 전체, 기기 이름·지문, SDP 내용. 로그에는 개수만 남긴다.

## 실행

```
cargo build --release -p notchbridge-relay
NB_TURN_SECRET=<32자 이상 무작위> NB_ACCESS_KEY=<선택> ./target/release/notchbridge-relay \
  --signal 0.0.0.0:8443 --tls-cert /etc/letsencrypt/live/<도메인>/fullchain.pem --tls-key /etc/letsencrypt/live/<도메인>/privkey.pem \
  --turn 0.0.0.0:3478 --public-ip <공인 IPv4> --public-host <도메인> --relay-ports 49160-49200
```

- 비밀은 환경 변수로만 넘긴다. 명령줄에 쓰면 `ps`에 보인다.
- 열 포트: TCP 8443(wss), UDP 3478(STUN/TURN), UDP 49160-49200(중계).
- TLS 없이(`--signal 127.0.0.1:…`) 띄우는 것은 루프백 시험이나 TLS 역방향 프록시 뒤에서만 한다. 클라이언트도 루프백이 아닌 평문 `ws://`는 거부한다.
- 자체 서명 인증서로 운영할 때는 클라이언트 설정에 인증서 SHA-256(`cert_sha256`)을 넣어 고정한다.
- 이 TURN 구현은 UDP만 지원한다. UDP가 막힌 망을 위한 TURN-TCP/TLS가 필요하면 coturn을 같은 `NB_TURN_SECRET`(`use-auth-secret`)으로 함께 운영할 수 있다(미시험).

## 시험

```
cargo test -p notchbridge-relay        # 상태 기계(room 2인 제한·재접속 대체·비회원 주입 차단·코드 1회·만료·TURN 자격)
cargo test -p nb-remote --test remote_e2e   # 이 서버를 프로세스 안에 띄운 종단 시험(P2P·강제 TURN·폐기·틀린 코드)
```

비용·호스팅 후보와 보안 모델은 `docs/notchbridge/NETWORK_CONNECTIVITY.md`, `DEVICE_PAIRING_SECURITY.md`에 있다.
