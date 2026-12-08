# USB 전송 구조 (v0.1.3 B11)

```
파일 · 폴더 · 텍스트
        ↓
전송 세션(기존) · 메시지(신규)
        ↓
신뢰 기기 인증(mTLS 지문) — 경로와 무관하게 항상
        ↓
주소 후보 → 경로 이름
   같은 네트워크 주소 ──┬─ 그 서브넷이 Wi-Fi·유선 랜 인터페이스   → "local"
                        └─ USB 테더링·USB4/Thunderbolt 인터페이스 → "usb"
   원격 터널(Mac↔Windows) → "remote-direct" / "remote-relay"
   가져가기               → "<경로>-pull"
```

## 구현한 것

| 플랫폼 | 경로 가르기 | 적용 |
|---|---|---|
| Mac | `BridgeRoute`(getifaddrs + SystemConfiguration의 인터페이스 이름): Thunderbolt Bridge·RNDIS·NCM·휴대폰 이름 → usb. USB로 꽂은 유선 랜 어댑터는 local | 파일 전송 기록의 route, 메시지의 route |
| Windows | `platform::route_for`(GetAdaptersAddresses의 어댑터 설명): Remote NDIS·UsbNcm·Thunderbolt Networking·USB4 P2P → usb | 엔진의 주소 후보(`Service::set_route_classifier`) — 보내기·받기·가져가기·메시지 |
| Android | `Routes.transport`(인터페이스 이름 rndis·usb·ncm) + 서브넷 일치 | 파일 전송 job.route, 메시지의 route, 설정의 "연결 경로" |

- 기기 신원은 지문이다 — USB로 보이든 Wi-Fi로 보이든 같은 신뢰 기기 한 개다(중복 기기가 생기지 않는다).
- USB 장치 정보(벤더·제품 ID)는 신뢰 근거로 쓰지 않는다.
- 데이터를 메모리에 모두 올리지 않는 기존 스트리밍 전송을 그대로 쓴다.

## 구현하지 않은 것(사유)

| 항목 | 사유 |
|---|---|
| USB_NATIVE(AOA 등 IP가 아닌 직접 통신) | 인증된 프레이밍·세션을 새로 만들어야 하고, 실기 없이는 검증할 수 없다. 지원 여부도 [미확인] |
| 경로 정책(자동 · USB 우선 · LAN 우선 · 명시) | 기기마다 주소를 하나만 기억한다(탐색된 주소 + 마지막 주소). 여러 경로를 동시에 추적하는 구조 변경이 필요하다. 지금은 "닿는 주소로 보내고, 실제로 쓴 경로를 적는다" |
| USB 전용 선택 시 LAN으로 몰래 전환 방지 | 정책이 없으므로 해당 없음. 경로는 **보낸 뒤 기록으로 확인**한다(몰래 바꾸지 않고, 쓴 길을 적는다) |
| USB 인터페이스의 자동 탐색 | 멀티캐스트 탐색이 USB 인터페이스로 나가는지 [미확인]. 수동 "IP로 추가"는 된다 |

## 검증

분류 규칙 단위 시험: Rust `route_tests`(2) · `a_usb_network_address_is_recorded_as_usb` · Swift `routeNamesFollowTheInterface` · Kotlin `routesAreNamedByTheInterfaceTheyLeaveThrough` — PASS. 실제 USB 링크 위의 전송: **NOT TESTED**.
