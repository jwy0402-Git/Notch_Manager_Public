# USB 지원 범위 — 기기 조합별 (v0.1.3 B11)

**이 문서의 사실 구분**: [확인] = 이 Mac에서 직접 본 것 · [일반] = 운영체제의 알려진 동작(이 기기들에서 확인하지 않음) · [미확인] = 기기를 연결해 봐야 아는 것.
작업 중 이 Mac에는 Galaxy도 Windows PC도 케이블로 연결되어 있지 않았다([확인]: `adb devices` 빈 목록, Thunderbolt 포트 "No device connected"). **USB 실기 시험은 하나도 하지 못했다.**

| 조합 | 방식 | 지원 판단 | NotchBridge가 하는 일 | 실기 |
|---|---|---|---|---|
| Galaxy ↔ Windows | USB 테더링(휴대폰이 RNDIS/NCM 네트워크 어댑터로 보임) | [일반] Windows는 RNDIS·NCM 드라이버를 기본 제공 — 테더링을 켜면 PC에 네트워크 어댑터가 생긴다 | 그 망은 IP 망이다 — 기존 전송을 그대로 쓴다. 기록에 "USB"로 남긴다. 상대 찾기는 "IP로 추가"(또는 PC의 기본 게이트웨이 = Galaxy, B3) | **NOT TESTED** |
| Galaxy ↔ Mac | USB 테더링 | **[확인 2026-11-23] UNSUPPORTED** — Galaxy S25 Ultra(SM-S938N)의 USB 테더링은 RNDIS로 뜬다(`sys.usb.config = rndis,adb`, USB 인터페이스 클래스 224/1/3). Galaxy 쪽에는 `rndis0`(10.253.142.236/24)가 생기지만 macOS 27.0.1에는 RNDIS 드라이버가 없어 네트워크 인터페이스가 생기지 않는다(주소를 가진 인터페이스는 Wi-Fi뿐) | 할 수 있는 일이 없다 — Mac에 상대 주소가 없다. 비공식 드라이버(HoRNDIS 등)는 쓰지 않는다 | **실기 확인: 미지원** |
| Galaxy ↔ Mac | Android Open Accessory(AOA) | [일반] Android는 AOA를 지원하지만 Mac 쪽에 USB 호스트 구현(IOUSBHost)과 Android 쪽 액세서리 서비스가 필요하다 | **구현하지 않음** — IP 망이 아닌 직접 USB 통신(프레이밍·인증 재구현)이라 이번 범위에서 뺐다 | — |
| Mac ↔ Windows | USB4·Thunderbolt 네트워킹 | [확인] 이 Mac(Mac17,6)은 Thunderbolt/USB4 포트와 "Thunderbolt Bridge" 인터페이스가 있다. Windows PC 쪽 포트가 Thunderbolt/USB4인지, 케이블이 지원하는지는 [미확인] | 양쪽에 네트워크 링크가 생기면 IP 망이다 — 기존 전송 그대로, 기록에 "USB" | **NOT TESTED** |
| Mac ↔ Windows | 일반 USB-C 케이블(USB 2/3 데이터) | [일반] 호스트끼리는 통신하지 않는다 | **UNSUPPORTED** — 성공으로 표시하지 않는다 | — |
| 어느 조합이든 | MTP(파일 탐색기 복사) | 앱 간 통신이 아니다 | 해당 없음 | — |

## 사용자가 할 일(지원되는 경우)

1. 케이블 연결 → Galaxy: 설정 › 연결 › 모바일 핫스팟 및 테더링 › **USB 테더링** 켜기.
2. 상대 PC·Mac에 새 네트워크 어댑터가 생겼는지 확인.
3. NotchBridge에서 평소처럼 보낸다. 자동으로 보이지 않으면 Galaxy의 "내 기기 정보"·설정에 보이는 USB 주소를 상대의 "IP로 추가"에 넣는다.
4. 끝나면 활동·기록의 경로가 "USB"인지 본다.

ADB 디버깅이나 비공식 드라이버는 필요하지 않고 쓰지도 않는다.
