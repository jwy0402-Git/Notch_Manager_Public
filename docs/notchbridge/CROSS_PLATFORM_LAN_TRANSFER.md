# Android ↔ Windows 같은 네트워크 직접 전송 — v0.1.3 Build 3

지시서 §7·§8·§10~§12. 신뢰 규칙은 `DEVICE_TRUST_EXPANSION.md`.

## 1. 구조

Mac은 끼지 않는다. 두 기기 모두 LocalSend v2.2 서버(HTTPS mTLS, 53317~)·클라이언트·탐색·신뢰 목록·전송 기록을 이미 갖고 있었고(REUSE), 이번에 바뀐 것은 아래뿐이다.

| 방향 | 들어오는 연결이 되는 망(집 Wi-Fi·핫스팟) | 들어오는 연결이 막힌 PC(회사 PC — Symantec 관리 방화벽) |
|---|---|---|
| Windows → Galaxy | Windows가 Galaxy로 보냄(밀어 넣기) | 같음 — Windows의 **나가는** 연결 |
| Galaxy → Windows | Galaxy가 Windows로 보냄(밀어 넣기) | Galaxy가 **보낼 목록**에 올리고 Windows가 가져감 — 역시 Windows의 나가는 연결 |

회사 PC는 Symantec 설정으로 통제되지만 B2 가져가기로 Mac과 모든 방향이 된다(사용자 확인, 2026-11-15). 같은 방식을 Galaxy에도 썼다. 방화벽 설정은 바꾸거나 우회하지 않는다.

### Galaxy 보낼 목록(`/api/notchbridge/v1/inbox`)

Mac(`BridgePull.swift`)·Rust(`pull.rs`)와 같은 계약. Android `core/server/Outbox.kt`·`LocalSendServer.handleInbox`·`core/client/OutboxSender.kt`.

- 신뢰한(해제되지 않은) 클라이언트만(아니면 403), 자기 앞으로 온 건만 보임, 결정은 한 번, 원본 경로 대신 파일 id
- 파일 응답은 선언한 크기만큼 스트리밍하고, 상대가 다 읽고 닫을 때까지 기다린 뒤 소켓을 닫는다(Mac B2에서 재현한 끝 조각 유실 방지)
- 받기를 꺼 둔 Galaxy도 보낼 목록이 있는 동안만 서버를 켠다 — 이때 받기 요청(prepare-upload)은 403으로 거절
- Galaxy가 고르는 방식: 이 PC가 최근 20초 안에 목록을 확인해 갔으면 처음부터 가져가기, 아니면 밀어 넣기를 시도하고 **연결 단계에서 실패**(DEVICE_OFFLINE·NETWORK_UNREACHABLE·주소 없음)하면 Windows PC(모델 "Windows PC" 또는 목록을 확인한 적 있는 기기)일 때 자동으로 목록에 올림. 거절·중간 끊김은 그대로 실패로 둔다.
- 기다림: 목록을 올린 뒤 60초 안에 PC가 한 번도 확인하지 않으면 DEVICE_OFFLINE, 승인 대기 최대 120초, 승인 뒤 90초 동안 요청이 없으면 TRANSFER_INTERRUPTED. 파일은 PC가 크기·SHA-256 확인 뒤 확정을 알릴 때 COMPLETED.

### Windows 가져가기 대상

`pull_targets` = 지정 Mac + 신뢰한 macOS·Android 기기. 2초마다 확인, 닿지 않는 Android는 30초마다 다시 찾는다(이전 버전 Mac 404는 30초).

## 2. 발견과 주소

- 자동 발견: 기존 UDP 멀티캐스트(224.0.0.167:53317) 재사용 — Windows는 1분마다, Galaxy는 시작·새로고침 때 알림. 같은 SSID라도 멀티캐스트·AP 격리·방화벽으로 막힐 수 있다고 보고 의존하지 않는다.
- **수동 연결(IP로 추가)**: Windows 개인용 설치 화면에도 추가(지시서 §8.3). 그 주소로 TLS 연결해 **실제 인증서 지문**을 받아 보여 주고, 사용자가 확인한 뒤에만 신뢰한다. IP·이름은 신원이 아니다. Galaxy는 기존 "IP로 추가"(응답 지문 = 실제 TLS 인증서 지문 확인).
- 주소 기억: 신뢰 기록의 마지막 주소. Galaxy 핫스팟에 붙은 PC는 기본 게이트웨이가 Galaxy이므로, **신뢰한 Android에 한해** 기본 게이트웨이(사설 주소만):Galaxy 포트를 후보로 확인한다(지문 고정 — 다른 기기는 연결 실패). 망을 훑지 않는다.
- Galaxy 주소: 받기를 켜면 첫 화면에 "주소: 192.168.x.x:53317".

## 3. 회사 PC에서 처음 연결하기

1. Galaxy: 받기 켜기 → 첫 화면의 주소 확인
2. Windows: 기기 › 다른 기기 › IP로 추가에 그 주소 → 보이는 지문이 Galaxy 첫 화면의 "이 기기 코드"와 같은지 확인 → 신뢰
3. Galaxy: 주변 기기에 Windows가 나타남(2의 register) → 신뢰(코드 비교)
4. Windows → Galaxy: 보내기 화면에서 Galaxy를 고름 / Galaxy → Windows: 공유 시트 → Windows → (PC가 가져감) Windows에 승인 창

## 4. 무결성·실패

- 2GB 넘는 파일: 64비트 크기·스트리밍(Rust u64·Kotlin Long, 64KB 버퍼). 2.2GB 양방향 SHA-256 일치(호스트, 가져가기 5초·밀어 넣기 7초).
- 받는 쪽: staging(.partial) → 크기·SHA-256 확인 → 확정, 이름이 겹치면 "(n)"으로 — 덮어쓰지 않음(기존 정책).
- 실패는 원본을 지우지 않는다(원본 정리는 사용자가 따로 고르는 동작이고, 완료·받는 쪽 확인이 있어야만 가능).
- 기록: 양쪽이 각자 남긴다(Mac에는 남지 않음). Android 기록에 "PC가 가져감"(route `local-pull`).

## 5. 검증

| 항목 | 결과 | 근거 |
|---|---|---|
| Rust(Windows 엔진) ↔ Kotlin(Android core) 양방향 밀어 넣기, Galaxy → Windows 가져가기(2파일), 페어링 필요 거절, 신뢰 해제 뒤 가져가기 불가 | PASS [호스트] | `RustInteropTest.galaxyAndWindowsBothWays…` |
| 2.2GB 양방향 | PASS [호스트] | `RustInteropTest.largeFileBothWays` |
| 에뮬레이터 앱(실제 Android 런타임) → Rust: 공유 시트 밀어 넣기, 받기 켠 상태의 가져가기("완료 · PC가 가져감") | PASS [에뮬레이터] | `screens_emulator/02·10` |
| Rust 엔진: 처음 보는 기기 신뢰 필요·개인용 설치가 신뢰한 Galaxy 수신·해제 거부·가져가기 대상·게이트웨이 후보 | PASS [자동] | `nb-localsend/tests/peers.rs` |
| Galaxy·Windows 실기(같은 Wi-Fi·핫스팟·회사 PC), 멀티캐스트 실제 발견, AP 격리 | NOT TESTED | 실기 단계 |
