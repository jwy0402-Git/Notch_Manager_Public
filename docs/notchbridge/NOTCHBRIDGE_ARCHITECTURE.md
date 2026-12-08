# NotchBridge Architecture (v0.1.1 Build 1)

NotchBridge는 **기존 File Tray를 Cross-Device File Tray로 확장**한다. 새 탭·Transfer Shelf·별도 보관함은 없다.
네트워크는 UI와 분리된 NotchBridge Core(엔진)가 맡고, File Tray는 엔진의 스냅샷을 그리는 보조 요소만 갖는다.

```text
NotchManager (macOS)
├── File Tray (기존)                          Notch_Management/Views/FileTrayView.swift, Managers/FileTrayStore.swift
│   ├── 보관·드롭·드래그 아웃·삭제 (변경 없음)
│   ├── 보내기 → <신뢰 기기>  [NEW]            기존 SelectionActionsBar에 동작 추가
│   ├── 기기 상태 칩 + 기기 관리 팝오버 [NEW]    Views/FileTrayBridgeViews.swift
│   ├── 수신 승인 카드 [NEW]
│   ├── 전송 진행 줄(취소·재시도) [NEW]
│   └── 수신 파일 표시 "○○에서 받음" [NEW]     파일 확장 속성 app.notchbridge.source
├── NotchBridgeController [NEW, MainActor]     Managers/NotchBridge/NotchBridgeController.swift
│   └── 켜기/끄기(기본 꺼짐), 스냅샷 게시, 수신 요청 시 File Tray 열기
└── NotchBridge Core [NEW, nonisolated]        Notch_ManagementCore/NotchBridge/
    ├── BridgeProtocol     LocalSend v2.2 DTO·상수
    ├── BridgeIdentity     RSA-2048 자체 서명 X.509 v3 인증서(명시적 openssl 설정, 메모리 전용 PKCS#12, 프로필 위반 시 교체)
    ├── BridgeCertificate  인증서 프로필 검사(최소 DER 파서: 버전·serial·유효기간·확장)
    ├── BridgeServer       NWListener TLS(mTLS 필수) + 최소 HTTP/1.1, 업로드 스트리밍
    ├── BridgeClient       URLSession(mTLS, 지문 고정), prepare-upload/upload/cancel
    ├── BridgeDiscovery    UDP 멀티캐스트 224.0.0.167:53317 (SO_REUSEPORT)
    ├── BridgeService      신뢰·송신 큐·수신 세션·승인·상태 머신·기록
    ├── BridgeStaging      .partial → 크기·SHA-256 검증 → 숨김 임시 파일 rename으로 확정
    ├── BridgeTransfer     파일 이름 정리, 상태 머신, 전송 기록, 신뢰 저장소
    └── BridgeError        계약 오류 코드·사용자 문구·복구 행동

Android
└── NotchBridge Companion                      NotchBridge_Android/ (Kotlin · Jetpack Compose)
```

## 재사용한 기존 구조

| 기존 | 재사용 방식 |
|---|---|
| File Tray 폴더(`saveFolderURL/yyyy-MM-dd/`) | 수신 파일의 최종 위치 — 별도 보관함을 만들지 않는다 |
| `FileTrayStore.scan()` | 수신 확정 후 다시 스캔(새 데이터 모델·DB 없음) |
| `SelectionActionsBar` | "보내기" 동작을 기존 복사·삭제 옆에 추가 |
| File Tray 드래그 아웃 | 수신 파일도 일반 파일과 같은 경로로 Finder·다른 앱에 끌어 놓을 수 있다 |
| `SecureFolderStorage.applicationSupportURL` | NotchBridge 데이터 폴더(QA 번들은 `NOTCH_QA_DATA_ROOT`로 격리) |
| `LaunchPolicy` | `allowsLocalNetwork` — 테스트 런타임은 포트를 열지 않는다 |
| Glass 디자인 토큰 | 카드(`glassSurface`)·칩(`GlassNavChipStyle`)·DS 색·글꼴 |

## File Tray 데이터 모델 확장

- `FileTrayItem.id`: 매 스캔마다 새로 만들던 `UUID()` → **경로에서 만든 고정 UUID**. 수신 파일이 들어와 다시 스캔해도
  사용자의 선택이 풀리지 않는다.
- `FileTrayItem.origin`: 수신 파일이면 보낸 기기 이름. DB가 아니라 **파일의 확장 속성**에 있으므로 파일과 함께 움직이고,
  전송 메타데이터를 File Tray 데이터와 중복 저장하지 않는다.
- 전송 메타데이터(전송 ID·상태·오류·SHA-256·기기)는 `transfer-history.json`(엔진)에만 있다.

## 동작 계약 (기존 동작 보존)

- Finder → File Tray 드롭 = **보관만**(기존과 같음). 드롭으로 Galaxy에 보내지 않는다.
- 전송은 파일을 선택한 뒤 "보내기 → 기기"로만 시작한다. 기본 동작은 **복사** — 원본을 바꾸지 않는다.
- 드래그 아웃의 기존 기본값(이동)은 그대로다 — 수신 파일을 Finder로 끌면 트레이에서 빠진다(설정에서 복사로 바꿀 수 있음).
- File Tray는 브리지가 꺼져 있거나 실패해도 그대로 동작한다(엔진 오류는 배너로만 보인다).

## 오류 경계

- 엔진은 MainActor 밖에서 돈다. 시작 실패(포트 충돌·신원 생성 실패)는 `lastError` 배너와 상태 칩에만 나타난다.
- 수신 파일은 `Staging/` → 검증 → File Tray 폴더 안의 숨김 임시 파일 → rename. 검증 전 파일은 트레이 스캔(숨김 제외)에 보이지 않는다.
- 앱이 다시 켜지면 남은 `.partial`을 지우고, 끝나지 않은 전송 기록은 `FAILED(TRANSFER_INTERRUPTED)`로 복원한다.

## 데이터 위치 (macOS)

| 항목 | 위치 |
|---|---|
| 신원 | `~/Library/Application Support/NotchIsland/NotchBridge/Identity/identity.p12`(0600) + 키체인 암호(`<번들 ID>.notchbridge`) |
| 신뢰 기기 | `…/NotchBridge/trusted-devices.json` |
| 전송 기록 | `…/NotchBridge/transfer-history.json`(최근 200건) |
| 스테이징 | `…/NotchBridge/Staging/*.partial`(0700 폴더) |
| 수신 파일 | File Tray 저장 폴더의 `받은 파일/<yyyy-MM-dd>/`(v0.1.3 B6부터 — 선반(직접 올린·보낼 파일)의 `<yyyy-MM-dd>/`와 분리, 규칙은 `TrayLayout`). B5 이하에서 받은 파일은 날짜 폴더에 그대로(수신 표시 xattr로 구분) |
| 켜기 설정 | UserDefaults `notchBridge.enabled`(기본 false) |

## 이번 차수에 하지 않은 것

- File Tray 행을 기기 타일로 끌어 보내기(Drag to Device): 행 드래그의 기본값이 "이동"이라 같은 패널 안의 드롭 대상이
  원본을 트레이에서 지울 수 있다. 명시적 "보내기"를 완성하고 다음 차수로 미뤘다.
- 부분 수락(파일별 선택), PIN, LocalSend 다운로드 API(브라우저 받기), 백그라운드 자동 수신(macOS는 앱 실행 중에만).
