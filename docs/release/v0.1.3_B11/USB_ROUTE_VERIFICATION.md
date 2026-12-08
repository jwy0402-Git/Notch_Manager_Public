# USB 경로 검증 — 방법과 현재 상태 (v0.1.3 B11)

**현재 상태: 세 조합 모두 NOT TESTED.** 기기가 케이블로 연결되어 있지 않았다. 아래는 실기 때 "정말 USB로만 갔는가"를 증명하는 절차다.

## 절차(Galaxy ↔ Windows 예)

1. Galaxy와 PC의 Wi-Fi를 끈다(또는 서로 다른 망에 둔다). VPN·원격 서버 설정을 끈다 — USB 말고는 길이 없게.
2. 케이블 연결, Galaxy USB 테더링 켜기. PC `ipconfig`에 새 어댑터(예: "Remote NDIS…")와 주소가 보이는지 확인.
3. PC NotchBridge › 기기 › IP로 추가에 Galaxy의 USB 주소 입력 → 지문 확인 → 신뢰(이미 신뢰한 기기면 주소만 갱신).
4. 텍스트 → 파일 → 폴더를 양방향으로 보낸다.
5. 증거:
   - 양쪽 활동·기록의 경로가 "USB".
   - PC `agent.log`의 전송 줄, Galaxy 기록의 route = "usb".
   - 받은 파일의 SHA-256(엔진이 확인) · 텍스트의 바이트 수·해시(기록).
6. 전송 중 케이블을 뽑는다 → `USB_DISCONNECT_RECOVERY.md`.

## 판정 기준

| 항목 | PASS 조건 |
|---|---|
| USB Capability | 어댑터가 생기고 주소를 받는다 |
| Application Handshake | `IP로 추가`가 상대 지문을 돌려준다(mTLS) |
| Trusted Device Verification | 신뢰하지 않은 상태에서는 거부된다 |
| Text / File / Folder · 양방향 | 각각 완료 + 해시 일치 |
| USB-only Route Proof | 다른 망이 없는 상태에서 완료 + 경로 "USB" |

이 표의 어느 칸도 아직 채워지지 않았다.
