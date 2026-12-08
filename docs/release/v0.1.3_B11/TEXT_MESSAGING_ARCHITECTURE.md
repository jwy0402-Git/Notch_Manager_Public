# 텍스트 메시지 구조 (v0.1.3 B11)

```
화면(작성·목록)        Mac: BridgeMessagesView      Android: MessagesScreen/TextComposeDialog      Windows: send_page(텍스트)·activity_page
앱 흐름                Mac: NotchBridgeController   Android: MessageController                     Windows: Agent(IPC SendText·MessageBody…)
엔진 규칙              BridgeMessageCenter(Swift)   MessageCenter(Kotlin)                          nb-localsend::message(Rust)
기록                   messages.json (플랫폼마다, 최근 500건, 원자적 쓰기)
전송                   기존 mTLS 서버·클라이언트(같은 포트·같은 신원·같은 신뢰 기록)
```

## 모델(세 구현 공통)

`id` · `direction` · `peerFingerprint` · `peerAlias` · `title?` · `body`(원문) · `bytes` · `sha256` · `createdAt` · `sentAt?` · `ackedAt?` · `route?` · `state` · `retryCount` · `error?`
— 지시서의 `sender/receiver_device_id`는 방향 + 상대 지문으로, `transfer_session_id`는 없다(파일 세션을 쓰지 않는다).

## 흐름

- **밀어 넣기**: 보낸 쪽이 상대 지문을 고정해 `POST …/messages`. 받는 쪽은 신뢰 확인 → 검사 → 저장 → 확인 응답.
- **가져가기**: 닿지 않는 Windows에는 대기 목록에 두고, Windows가 파일 가져가기 폴링 때 함께 읽어 저장한 뒤 확인을 보낸다.
- **원격(Mac↔Windows)**: 원격 터널은 TCP를 그대로 나르므로 같은 요청이 그대로 간다(코드 구조상 — 실기 NOT TESTED).
- **Windows 창이 닫혀 있을 때**: Agent가 받고 저장하고 알린다. 창은 요약(본문 없음)만 받아 그리고, 본문은 "내용 보기"·"전체 복사" 때 Agent에 묻는다(기록 전체를 IPC로 계속 실어 나르지 않는다).

## 파일 전송과의 관계

- 파일 기록과 메시지 기록은 다른 파일·다른 모델이다. Windows만 화면에서 한 목록으로 **보인다**.
- 메시지를 파일로 바꾸어 저장하지 않는다. 받는 폴더에 아무것도 생기지 않는다.
- Mac의 Smart Archive(파일 이력 DB)에는 텍스트가 들어가지 않는다 — DB 스키마를 바꾸지 않았다.
