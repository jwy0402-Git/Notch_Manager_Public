# 텍스트 메시지 계약 v1 (v0.1.3 B11)

세 구현이 같은 규칙·같은 JSON 이름을 쓴다.

| 플랫폼 | 구현 | 시험 |
|---|---|---|
| Mac(Swift) | `Notch_ManagementCore/NotchBridge/BridgeMessage.swift` | `NotchBridgeMessageCoreTests.swift` |
| Windows(Rust) | `NotchBridge_Shared/nb-localsend/src/message.rs` | `src/message.rs` 단위 · `tests/message.rs` · `tests/swift_interop.rs` |
| Android(Kotlin) | `core/message/Messages.kt` | `MessageTest.kt` |

공통 벡터: `NotchBridge_Shared/contracts/message_vectors.json`(15종 — 세 구현이 같은 파일을 읽는다).

## 1. 왜 파일 전송 경로(prepare-upload)를 쓰지 않는가

LocalSend는 글을 `prepare-upload`의 파일 항목(`fileType: text/plain` + `preview`)으로 보낸다. 조사 결과 세 엔진 모두 `preview`를 읽기만 하고 버린다:
그대로 쓰면 받는 쪽이 파일 받기 승인 창을 띄우고, 오지 않는 업로드를 기다리며 다른 전송을 최대 120초 막는다(Mac `BridgeService.swift` 세션 게이트,
Rust `receive.rs` 세션, Android는 204 응답을 "거절"로 기록 — `Sender.kt`). 승인·세션·가져가기 흐름을 모두 고치는 대신,
B4 폴더 기능과 같은 방식으로 **NotchBridge 확장 경로**를 따로 둔다. 포트·TLS 신원·신뢰 기록은 그대로다(새 서버·새 포트 없음).

## 2. 경로

모두 기존 포트(53317…)의 HTTPS, 클라이언트 인증서 필수(mTLS). **신뢰한(해제되지 않은) 기기만** — 아니면 403. 받는 쪽은 승인 창을 띄우지 않는다
(신뢰한 기기의 글만 받고, 상한 1 MiB, 클립보드를 건드리지 않는다).

| 메서드·경로 | 용도 | 응답 |
|---|---|---|
| `POST /api/notchbridge/v1/messages` | 밀어 넣기 | 200 `Ack` |
| `GET /api/notchbridge/v1/messages/outbox` | 가져가기: 호출한 기기 앞으로 대기 중인 메시지 | 200 `{ "messages": [Message…] }` |
| `POST /api/notchbridge/v1/messages/ack` | 가져간 쪽이 저장한 뒤 확인 | 200 / 404(모르는 id·해시 불일치) |

능력 광고(`GET /api/notchbridge/v1/capabilities`)에 `textMessage: 1`, `maxTextBytes: 1048576`, `messageAck: true`를 더한다.
이전 버전은 메시지 경로에 404로 답한다 → 보낸 쪽 기록은 `FAILED / MESSAGE_UNSUPPORTED`.

## 3. Message

```json
{ "version": 1, "id": "uuid(소문자)", "body": "원문", "bytes": 68, "sha256": "소문자 hex",
  "title": null, "createdAt": 1795372184000, "senderAlias": "보낸 기기 이름" }
```

- `body`: 보낸 그대로. **다듬지 않는다**(앞뒤 공백·빈 줄 유지), **줄바꿈을 바꾸지 않는다**(CRLF 유지), **유니코드를 정규화하지 않는다**(NFD 한글 유지).
- `bytes`: `body`의 UTF-8 바이트 수. `sha256`: 그 바이트의 SHA-256.
- `id`: 영숫자와 `-`, 64자 이하. 재시도는 같은 id를 쓴다.
- 상한: `bytes` ≤ 1,048,576. 넘으면 **자르지 않고** 413. 보내는 화면은 보내기 전에 막고 파일로 보내기를 권한다. 빈 본문은 400(공백뿐인 글은 보낼 수 있다).

## 4. Ack와 거부

```json
{ "id": "…", "sha256": "…", "persisted": true, "duplicate": false }
```

받는 쪽은 **저장에 성공한 뒤에만** 200 Ack를 보낸다. 순서: 신뢰 확인 → 검사(id · 상한 · 바이트 수 · 해시) → 기록 파일에 원자적으로 저장 → Ack.

| 상황 | 응답 |
|---|---|
| 같은 id · 같은 해시 · 같은 기기(재시도) | 200, `duplicate: true` — 다시 저장하지 않는다 |
| 같은 id에 다른 본문(또는 다른 기기) | 409 `Message id conflict` — 기존 본문 유지 |
| 바이트 수 불일치 / 빈 본문 / 잘못된 id | 400 |
| 해시 불일치 | 422 |
| 상한 초과 | 413 |
| 저장 실패 | 507 — Ack 없음 |
| 신뢰하지 않음 · 해제됨 · (Android) 받기 꺼짐 | 403 |

## 5. 상태(보낸 쪽 기록)

`CONNECTING → SENDING → RECEIVED_AND_PERSISTED`(Ack의 id·해시가 일치할 때만) · `FAILED`(코드: `DEVICE_OFFLINE`, `UNTRUSTED_DEVICE`,
`MESSAGE_UNSUPPORTED`, `MESSAGE_TOO_LARGE`, `CHECKSUM_MISMATCH`, `MESSAGE_ID_CONFLICT`, `RECEIVER_STORAGE`, `REJECTED`) ·
`UNKNOWN_DELIVERY`(요청은 나갔는데 응답을 못 받음 — 도착 여부를 모른다. 같은 id로 다시 보내면 중복 없이 확인된다) ·
`QUEUED`(가져가기 대기) · `CANCELLED`(대기 중 취소). 받은 쪽 기록은 저장된 뒤에만 생기므로 항상 `RECEIVED`.
보내던 중 앱이 끝나면 다시 켤 때 `UNKNOWN_DELIVERY`로 둔다.

지시서의 상태 이름과의 대응: DRAFT = 화면의 작성 중(기록 없음), SENT = `UNKNOWN_DELIVERY`와 `RECEIVED_AND_PERSISTED` 사이의 순간(따로 저장하지 않음),
WAITING_FOR_APPROVAL = 쓰지 않음(승인 창이 없다).

## 6. 가져가기(들어오는 연결이 막힌 PC)

Windows는 신뢰한 Mac·Android에 먼저 접속해 파일 "보낼 목록"을 확인한다(B2·B3). 같은 확인 때 메시지 대기 목록도 읽는다(`pull.rs` `poll_once`).

1. 보낸 쪽: 밀어 넣기가 닿지 않고 상대가 가져가기를 쓰는 기기(Windows · 최근에 목록을 확인해 간 기기)면 `QUEUED`로 둔다. 그 밖의 기기는 `FAILED / DEVICE_OFFLINE`.
2. 받는 쪽: `GET …/outbox` → 메시지마다 §4의 검사·저장 → `POST …/ack`.
3. 보낸 쪽: Ack의 id·해시·기기가 맞으면 `RECEIVED_AND_PERSISTED`, 경로 `local-pull`(원격이면 `remote-*-pull`).
4. 대기 수명: 24시간(Android 앱은 서버를 켜 둘 수 있는 동안만 — `ANDROID` 문서 참고). 지나면 `FAILED / DEVICE_OFFLINE`.

## 7. 보안·기록

- 신원·신뢰: 기존 mTLS 인증서 지문과 신뢰 기록 그대로. 보내는 쪽은 상대 지문을 고정(pin)한다. USB 경로에서도 같다(인증을 건너뛰지 않는다).
- 본문은 로그에 쓰지 않는다(바이트 수와 지문 앞자리만). 알림에는 본문 전체를 싣지 않는다.
- 클립보드를 자동으로 읽거나 쓰지 않는다("붙여넣기"·"전체 복사"는 사용자가 누를 때만).
- 기록은 파일 전송 기록과 다른 파일(`messages.json`, 최근 500건, 원자적 쓰기)이다. 지우는 것은 사용자가 고른 기록뿐이다(보내는 중인 것은 지우지 않는다).
- 메시지를 파일로 바꾸어 저장하지 않는다.

## 8. 검증(2026-11-23, 이 Mac의 루프백)

| 조합 | 결과 |
|---|---|
| Rust ↔ Rust (벡터 15종 · 재시도 · 거부 · 가져가기) | PASS — `cargo test -p nb-localsend --test message`(3) + 단위(3) |
| Mac(Swift) ↔ Mac(Swift) | PASS — `NotchBridgeMessageCoreTests`(6) |
| Rust → 실제 Mac 엔진 · Mac 엔진 → Rust · Mac 엔진 대기 목록 → Rust 가져가기 | PASS — `tests/swift_interop.rs`(2), 저장된 본문의 SHA-256·바이트 수 일치 |
| Android(Kotlin) 서버·클라이언트(JVM 루프백 mTLS) | PASS — `MessageTest`(8) |
| 실제 기기 사이(Mac ↔ Galaxy ↔ Windows PC) | NOT TESTED |
