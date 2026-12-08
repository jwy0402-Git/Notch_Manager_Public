# 기기 신뢰 확장 — v0.1.3 Build 3

지시서 §9·§10.3.

## 1. 신원

신뢰의 기준은 TLS 인증서 지문(SHA-256, 대문자 hex) 하나다. 이름·별칭·IP·포트·호스트 이름으로 신뢰하지 않는다(기존 구현 재사용).
화면의 확인 코드(지문 앞 8자 "ABCD 1234")는 지금 연결에서 받은 실제 인증서의 지문이라 신원에 암호학적으로 묶여 있다.
이후 연결은 그 지문을 고정(pinning)한다 — 인증서가 바뀌면 연결이 실패하고(`TLS_VERIFICATION_FAILED`) 자동으로 신뢰를 넘기지 않는다.

## 2. 받기 규칙(Android·Windows 공통)

| 보낸 기기 | 처리 |
|---|---|
| 처음 보는 기기(같은 LAN) | 승인 창 "신뢰하고 받기 / 거절"만 — **이번만 받기 없음**(페어링 필요). 엔진도 강제: 신뢰 없이 수락하면 거절로 처리(Rust `require_pairing`, Kotlin `ServerConfig.requirePairing`) |
| 신뢰한 기기 | 매번 승인 창(자동 받기는 기본 꺼짐 — 기존 설정을 켠 경우만 자동) |
| 신뢰 해제한 기기 | 승인 창 없이 거부 |
| 루프백(원격 터널)·공인 주소의 미신뢰 기기(Windows) | 승인 창 없이 거부(기존) |
| 받기를 꺼 둔 Galaxy | 받기 요청 거부(보낼 목록만 열려 있을 때) |

변경된 기존 동작: Galaxy가 처음 보는 기기(다른 LocalSend 앱 포함)에서 "이번만 받기"를 하던 흐름이 없어졌다. Galaxy 알림의 "수락"은 신뢰한 기기에만 있다(처음 보는 기기는 앱에서 코드를 확인하고 신뢰).
신뢰 기록에는 플랫폼 표시(android·windows·macos·ios)를 함께 남긴다 — LocalSend 기기 종류·모델 이름에서 짐작한 것이고 신원 판단에는 쓰지 않는다(가져가기 대상·주소 후보 선택용).

## 3. Windows 개인용 설치(지정 Mac)

- 지정 Mac은 그대로 기본 대상이다: 보내기 화면의 "기본 대상", 탐색기 "보내기 › NotchBridge"는 Galaxy를 신뢰해도 지정 Mac으로 바로 간다(시험 `default_target_stays_the_designated_mac_after_trusting_galaxy`).
- 받기 허용은 "지정 Mac 또는 사용자가 신뢰한 기기"로 바뀌었다(이전: 지정 Mac 외 모두 403 — Android는 "상대가 거절"로 보였다).
- 처음 보는 기기는 승인 창에서 지문을 보고 신뢰해야 받는다. 원격 방(relay room)은 페어링 키가 있는 기기만이라 LAN에서 신뢰한 Galaxy는 원격 대상이 아니다.
- 신뢰 추가 경로: 기기 › 다른 기기 › 같은 네트워크에서 보이는 기기 "신뢰…" 또는 IP로 추가 → 지문 확인 → 신뢰. 해제: 기기 행 "신뢰 해제…".
- Mac 신뢰 기록은 그대로 보존된다.

## 4. 유지

- 신뢰 목록은 파일에 저장(Windows `trusted-devices.json`, Android `trust.json`) — 앱을 다시 켜도 유지.
- 주소가 바뀌어도 지문이 같으면 같은 기기(별칭 유지, 마지막 주소만 갱신).

## 5. 검증

- Rust `tests/peers.rs`: 처음 보는 기기의 "이번만 수락" 거절·파일 없음 → "신뢰하고 받기" 수신·신뢰 기록 → 신뢰한 기기 매번 승인 → 해제 뒤 승인 창 없이 거부, 가져가기 대상·게이트웨이 후보(신뢰한 Android만).
- Kotlin↔Rust `RustInteropTest`: Galaxy가 미신뢰 Windows의 전송을 "이번만 수락"하면 거절(CONNECTION_REJECTED), 신뢰 뒤 수신, 해제 뒤 Windows가 Galaxy 목록을 볼 수 없음(403).
- 지문 불일치: `pull_inbox_refuses_wrong_mac_identity`(B2, 같은 고정 규칙), 기존 Swift·Kotlin TLS 시험.
- 실기(Galaxy·Windows 화면에서 코드 비교·IP 변경 뒤 재연결) NOT TESTED.
