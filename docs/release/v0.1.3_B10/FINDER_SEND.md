# Finder에서 보내기 (v0.1.3 B10)

Windows NotchBridge의 탐색기 "보내기 › NotchBridge"에 해당하는 Mac 기능. Finder에서 파일·폴더를 고르고 우클릭 › 서비스 › **NotchBridge로 보내기**.

## 방식 — macOS 서비스(NSServices)
| 검토한 방식 | 판단 |
|---|---|
| 서비스 메뉴(NSServices) | **채택.** 새 타깃·확장 없이 앱 Info.plist와 제공자 객체만으로 동작한다. 앱이 꺼져 있어도 시스템이 실행해 넘긴다 |
| Finder Sync 확장 | 보류. 샌드박스 앱 확장 타깃·별도 서명·감시 폴더 지정이 필요하고, 본래 용도는 동기화 배지다 |
| 공유 확장(Share) | 보류. 확장 타깃이 필요하고 우클릭 › 공유 안에 들어간다 |
| 빠른 동작(Automator 워크플로) | 채택하지 않음. 사용자 `~/Library/Services`에 파일을 써야 한다 |

## 구성
- `Notch_Management/Notch_Management-Services.plist` — NSServices 한 항목(`NSMessage = sendViaNotchBridge`, `NSSendFileTypes = public.item` — 파일·폴더 모두).
  앱 타깃의 `INFOPLIST_FILE`로 지정해 생성되는 Info.plist(`GENERATE_INFOPLIST_FILE`)에 합친다. 버전 등 다른 키는 빌드 설정 그대로다(시험으로 확인).
- `Notch_ManagementCore/NotchBridge/FinderSend.swift` — 판단만: 경로 정리(파일 URL · 있는 것 · 중복 제거), 누구에게 보낼지, 요약 문구.
- `Notch_Management/Managers/NotchBridge/FinderSendService.swift` — 서비스 제공자(`NSApp.servicesProvider`). 호출은 바로 돌려주고 메인 큐에서 처리한다.
- 전송은 파일 트레이와 같은 `NotchBridgeController.send(_:to:)` — 기록·진행 표시·폴더 구조 전송·실패 처리가 같다.

## 받는 기기 규칙 (2026-11-23 수정 — 항상 그 자리에서 묻는다)

사용자 결정: 받는 기기를 앱에서 미리 골라 두고 우클릭해야 하면 흐름이 둘로 나뉜다. 우클릭에서 시작해 그 자리에서 끝나야 한다.

| 상황 | Mac(Finder) | Windows(탐색기 · 트레이) |
|---|---|---|
| 신뢰 기기 있음 | "어느 기기로 보낼까요?" 창 — 기기마다 단추, 누르면 바로 보낸다(첫 단추 = Enter, Esc = 취소, 4대 이상은 목록) | 창의 보내기 화면이 파일을 넣은 채 열림 — 기기마다 "…(으)로 보내기" |
| 순서 | 연결된 기기 먼저, 그 안에서 지난번에 고른 기기 먼저 | 화면의 기기 순서(지정 Mac은 "기본 대상" 표시) |
| 연결된 기기 없음 | 같은 창 + "지금 연결된 기기가 없습니다" | 기기 카드의 연결 상태 표시 |
| NotchBridge 꺼짐 · 신뢰 기기 없음 · 고른 항목 없음 | 보내지 않고 이유와 다음에 할 일을 알린다 | 보내기 화면의 안내("기기 관리") |

- 기기가 하나뿐이어도 확인 창을 띄운다(무엇을 어디로 보내는지 보이고, 잘못 누른 메뉴가 곧바로 전송이 되지 않는다).
- 메뉴 안에서 기기를 고르는 방식(하위 메뉴)은 넣지 않았다: macOS 서비스 메뉴는 Info.plist의 고정 항목이라 기기 이름을 담을 수 없다.
  하려면 Finder Sync 확장(별도 타깃 · 샌드박스 · 사용자가 시스템 설정에서 켜야 함)이 필요하다 — 후속 후보.
- Windows의 예전 동작: `--send`가 지정 Mac(또는 하나뿐인 Mac)으로 묻지 않고 보냈다. CLI(`notchbridge-cli send`)의 기본 대상 규칙은 그대로다.

"연결됨" = LAN에서 최근 5분 안에 보였거나 원격 연결됨(파일 트레이의 기기 표시와 같은 기준).

## 확인한 것
- 판단 로직 5개 시험(`FinderSendTests`), 앱 번들 Info.plist·제공자 선택자·안내 2개 시험(`FinderSendAppTests`).
- 시스템 서비스 목록(`pbs -dump_pboard`)에 "NotchBridge로 보내기"가 `NSSendFileTypes = public.item`으로 등록되는 것을 확인했다(시험용 빌드 기준 — `/Applications` 밖 경로에서도 등록된다).

## 확인하지 못한 것(실기 필요)
- Finder 우클릭 메뉴에 실제로 보이는지와 위치(서비스 하위 메뉴인지 바로 보이는지).
- 앱이 꺼진 상태에서 눌렀을 때 실행 뒤 전송까지 이어지는지(NotchBridge 시작 전에 호출이 오면 "꺼져 있습니다"로 안내될 수 있다).
- 실제 기기로의 전송, 기기 고르기 창.

## 실기 순서(설치 뒤)
1. 앱을 한 번 실행한다. Finder에서 파일을 우클릭 → 서비스 → "NotchBridge로 보내기"가 보이는가.
   안 보이면 시스템 설정 › 키보드 › 키보드 단축키 › 서비스 › 파일 및 폴더에서 켠다.
2. Galaxy의 NotchBridge를 켠 상태에서 파일 1개 → 묻지 않고 전송되는가(파일 트레이의 전송 줄·기록).
3. 폴더 1개, 여러 항목 → 폴더 구조대로 가는가.
4. Galaxy와 Windows가 모두 연결된 상태 → 고르는 창이 뜨는가.
5. NotchBridge를 끈 상태 → "NotchBridge가 꺼져 있습니다" 안내.
