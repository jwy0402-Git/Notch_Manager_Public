# USB 직접 연결 — 케이블만으로 (v0.1.3 B12)

요구(2026-11-23 사용자): 케이블만 꽂으면 테더링 없이 이어지고 파일을 주고받는다 — Galaxy S25 Ultra · Windows PC · MacBook 모든 조합.

## 조합별 결론

| 조합 | 방식 | 상태 |
|---|---|---|
| Galaxy ↔ Mac | Android Open Accessory(AOA) — Mac이 USB 호스트 | **이 빌드에서 구현 · 실기 확인**(2026-11-23) |
| Galaxy ↔ Windows | 같은 방식(A안) — Windows에 USB 드라이버 설치 필요 | 다음 단계(같은 다중화 계층을 Rust로 옮기고 WinUSB로 통로를 연다) |
| Mac ↔ Windows | 일반 USB 케이블: 둘 다 호스트라 통신 불가(소프트웨어로 해결할 수 없음). Thunderbolt·USB4 케이블+포트면 자동으로 네트워크가 생긴다 | PC 포트 확인 필요 |

## 실기로 확인한 사실(2026-11-23, 이 Mac + Galaxy S25 Ultra SM-S938N)

- Galaxy는 AOA 프로토콜 조회(벤더 요청 51)에 **버전 2**로 답했다. Mac은 드라이버·root 없이 그 제어 요청을 보낼 수 있었다.
- 같은 Galaxy의 USB 테더링은 RNDIS(`sys.usb.config = rndis,adb`)이고 macOS에는 드라이버가 없다 → 테더링 방식은 Mac에서 쓸 수 없다.
- 전환(요청 52·53) 뒤 Galaxy가 `18D1:2D01`(ADB 포함) 또는 `18D1:2D00`으로 다시 잡혔고, 벌크 끝점은 IN 0x81 · OUT 0x01이었다.
- Galaxy는 "NotchBridge 열기" 확인 뒤 앱의 `UsbAccessoryActivity`를 열었고, 통로 위에서 양쪽이 mTLS로 서로를 등록했다.
- 설치한 Mac 앱(51e70d57)과 Galaxy(versionCode 12) 사이에서 파일·텍스트 송수신을 사용자가 확인했다. Mac 기록: 보낸 파일·텍스트의 경로 `usb`.
- 실기에서 찾은 결함 3건(아래 "통로 동기화", IPv4 문, 받은 텍스트 경로)은 고쳤다.

## 구조

```
Mac                                         Galaxy
엔진(BridgeService) ──TCP──▶ 문(127.0.0.1)   문(127.0.0.1) ◀──TCP── 엔진(LocalSendServer/Client)
        ▲                      │               │                       ▲
        └── 서버 포트 ◀──TCP── BridgeUSBMux ══ USB 벌크 통로 ══ UsbMux ──TCP──▶ 서버 포트
                               (BridgeUSBHost: AOA 전환)        (UsbLinkService: openAccessory)
```

- 다중화 계층(Swift `BridgeUSBLink.swift`, Kotlin `core/usb/UsbLink.kt`, 계약 `NotchBridge_Shared/contracts/usb_link_frames.json`):
  서문 `NBUSB1\n`, 프레임 = 종류(1) + 흐름(4) + 길이(4) + 본문(≤16384). HELLO · OPEN · DATA · CLOSE · RESET · PING · PONG · WINDOW.
  흐름마다 받는 쪽이 허락한 만큼만 보낸다(초기 256 KiB) — 메모리에 쌓지 않는다.
- 엔진은 문(루프백 포트)을 "그 기기로 가는 첫 번째 주소"로 쓴다. 그 위에서 평소와 같은 mTLS(지문 고정)로 말한다 — **USB라서 인증을 건너뛰지 않는다.** HELLO의 지문은 힌트일 뿐이다.
- 루프백으로 들어온 연결은 양쪽 엔진 모두 "신뢰한 기기만" 받는다(원격 터널과 같은 규칙).
- 기록의 경로: `usb`.

## 통로 동기화(`BridgeUSBSession.swift` · `core/usb/UsbSession.kt`)

통로에는 "연결"이 없다 — 한쪽 앱이 꺼졌다 켜지면 건너편이 이전에 써 둔 바이트가 남아 새 연결의 첫머리에 섞인다(실기: 남은 HELLO를 새 것으로 읽고 3초 뒤 끊겼다).
다중화기를 올리기 전에 `SYNC(내 난수)` / `ACK(건너편 난수)`를 주고받아 자리를 맞추고, 그 전의 바이트는 버린다. 다중화기가 프레임이 아닌 바이트를 만나면 끊고 같은 통로에서 다시 맞춘다(`LinkRunner`).
Android의 문은 `127.0.0.1`에 묶는다(`InetAddress.getLoopbackAddress()`는 `::1`). 앱을 열 때 이미 꽂혀 있으면 다시 잇는다.

## Mac 쪽(`BridgeUSBHost`, `BridgeUSBAccessory`)

1. USB 기기가 꽂히면 벤더 ID와 인터페이스 종류로 "Android 휴대폰으로 보이는가"를 본다. 저장 장치(8)·HID·허브·오디오·카메라가 있으면 건드리지 않는다(같은 회사의 외장 SSD 등).
2. 프로토콜 조회(51) → 식별 문자열(52: NixusLab / NotchBridge / … / 1) → 시작(53). 한 번 꽂을 때 한 번만.
3. 휴대폰이 `18D1:2D00/2D01`로 다시 잡히면 구성 설명자에서 액세서리 인터페이스(255/255/0)의 벌크 끝점을 찾아 통로를 연다(ADB 인터페이스는 건너뛴다).
4. 벌크 OUT 길이가 패킷 크기의 배수면 마지막 한 바이트를 따로 보낸다(휴대폰 쪽 읽기가 멈추지 않게).
5. 통로가 서면 `BridgeService.setUSBDoor`, 끊기면 지운다. 아직 신뢰하지 않은 기기는 기기 목록에 보이게 한다.

## Android 쪽(`usb/UsbLink.kt`)

- `accessory_filter.xml`(NixusLab / NotchBridge / 1)과 맞으면 시스템이 화면 없는 `UsbAccessoryActivity`를 연다 → `UsbLinkService`(포그라운드, 연결된 기기) → `UsbManager.openAccessory` → `UsbMux`.
- 통로가 선 동안 서버를 켜 둔다(받기 스위치가 꺼져 있으면 받기 요청은 평소처럼 거절 — 스위치는 사용자가 정한다).
- 분리(`ACTION_USB_ACCESSORY_DETACHED`·읽기 오류) → 통로와 문을 닫고 서비스를 끝낸다.

## 검증

| 항목 | 결과 |
|---|---|
| 틀이 계약과 같다(Swift·Kotlin) | PASS |
| 양방향·여러 흐름 동시·8MB(조각난 통로) | PASS(Swift), 6MB PASS(Kotlin) |
| 통로가 끊기면 양쪽이 닫힌다 | PASS |
| 엔진이 통로로 파일(3MB, SHA-256 일치)·텍스트(양방향)를 보내고 경로를 usb로 적는다 | PASS(Swift 엔진 둘 + 메모리 통로) |
| 신뢰하지 않은 기기는 이 길로도 거부 | PASS |
| 휴대폰 판별·끝점 찾기·쓰기 조각 규칙 | PASS |
| 통로 동기화: 남은 바이트 버림 · 같은 통로에서 다시 잇기 · 통로가 죽으면 끝 | PASS(Swift·Kotlin) |
| 실제 케이블: 전환 · 벌크 입출력 · 휴대폰의 확인 창 · 기기 등록 · 유지 · Mac 앱 재시작 뒤 다시 잇기 | PASS(실기) |
| 실제 케이블: 파일 · 텍스트 송수신 | PASS(사용자 확인 + Mac 기록 경로 usb) |
| 실제 케이블: 폴더 · 대용량 · 분리 뒤 Wi-Fi로 되돌아감 · Galaxy Wi-Fi를 끈 상태 | NOT TESTED |
