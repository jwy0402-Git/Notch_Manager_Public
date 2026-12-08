# v0.1.2_B2 키체인 · NotchBridge 시작 수리 보고서

## 1. 재현과 원인

| 항목 | 증거 |
|---|---|
| B1 증상 | QA 번들(`NTS.Notch-Management.qa`, 0.1.2 / 1)에서 NotchBridge 시작 실패 — `permissionDenied`(`BridgeIdentity.swift:274` = `SecItemAdd` 실패) |
| 상태 증거 | QA 데이터 폴더 `Identity/`가 비어 있음(신원 파일을 쓰기 전에 실패) · QA 키체인 항목(`NTS.Notch-Management.qa.notchbridge`)의 생성·수정 시각이 10-31 그대로(삭제되지 않음) |
| ACL(읽기 전용 조회) | QA 항목의 Decrypt ACL은 10-31의 다른 QA 번들 `NotchManagerQA-nb2.app`만 신뢰 · 실제 앱 항목은 Apple Development 서명 `NTS.Notch-Management`를 신뢰 |
| B1 실행 OSStatus | B1 로그에는 남지 않았다(문구에 상태 코드를 담지 않음). 아래 재현으로 같은 경로를 확인 |
| 격리 재현 | 서로 다른 ad-hoc 서명의 프로브 2개, 일회용 서비스 항목, 사용자 입력 창 차단(`SecKeychainSetUserInteractionAllowed(false)`) — 다른 서명에서: 속성 읽기 0 · 데이터 읽기 **-25293** · `SecItemUpdate` **0** · `SecItemDelete` **-25244**(errSecInvalidOwnerEdit) · `SecItemAdd` **-25299**(errSecDuplicateItem) |
| 덮어쓰기 함정 | 다른 서명이 `SecItemUpdate`에 성공한 뒤 만든 앱이 다시 읽으면 -25293, 값도 바뀜 — 실제 앱 항목에 다른 서명 빌드가 "갱신"하면 실제 앱이 자기 인증서 암호를 잃는다 |

**원인**: `setSecret`이 "삭제 후 추가"였고 삭제 결과를 확인하지 않았다. 신원 파일이 없는 새 QA 데이터 폴더 → 새 신원 생성 → 다른 서명이 만든
같은 이름의 항목을 지우지 못함(-25244, 무시) → 추가가 중복(-25299)으로 실패 → `permissionDenied`.
**같은 뿌리의 더 큰 위험**: `secret(for:)`가 "항목 없음"과 "읽을 수 없음"을 모두 nil로 돌려줘, 신원 파일이 있어도 읽기 실패를 "없음"으로 보고
새 신원을 만들 수 있었다(서명이 바뀐 실제 앱 → 지문 변경 → Galaxy 재신뢰 필요). 단순 upsert로 고치면 위 덮어쓰기 함정이 된다.

## 2. 수리 (`Notch_ManagementCore/NotchBridge/BridgeIdentity.swift`, `NotchBridgeController.swift`, `FileTrayBridgeViews.swift`)

- `BridgeSecretRead` = `found` / `notFound`(-25300만) / `inaccessible(OSStatus)`(그 밖 전부).
- `BridgeKeychainSecretStore.setSecret`: 읽은 항목만 `SecItemUpdate`, 없을 때만 `SecItemAdd`, 읽을 수 없으면 거부. **삭제하지 않는다.** 저장 뒤 다시 읽어 확인.
- `BridgeFileIdentityStore.loadOrCreate`:
  1. 읽을 수 없음 → 키를 만들지도 파일을 바꾸지도 않고 `BridgeIdentityError.keychainUnreadable(OSStatus)`.
  2. 파일 + 암호로 열림 → 그대로(키체인 쓰기 0회). 프로필 위반은 기존처럼 교체(실패 시 지금 신원 유지).
  3. 파일이 있는데 열 수 없음(암호 없음·불일치) → `identity.p12.unusable-<UTC>`(0600)로 보존 후 새로 만듦. 저장 실패 시 원래 파일 복원.
- 오류 문구: OSStatus만 담고 비밀값·경로는 담지 않음. "기존 인증서와 신뢰한 기기는 그대로 두었습니다." 포트 충돌로 잘못 보이던 대체 문구 제거.
- 상태 칩: 시작 실패(엔진 상태가 `.stopped`로 남는 경우 포함) → "연결 오류".
- QA 보호: QA 번들은 데이터 폴더마다 키체인 서비스 `…qa.notchbridge.<폴더 해시 8자>` · `NOTCH_QA_DATA_ROOT` 없이 Bridge 시작 거부(실제 앱 신원 파일 보호).
- 키체인 접근 그룹: 해당 없음 — 엔타이틀먼트 없음, 파일 기반 로그인 키체인, 접근은 항목 ACL(코드 서명 요건).

## 3. 검증

| 시나리오 | 방법 | 결과 |
|---|---|---|
| 읽을 수 없는 항목 | Core 테스트(가짜 저장소 -25293) · **실제 키체인**: 수정된 소스를 그대로 컴파일한 CLI(다른 서명)로 일회용 항목 | 키 생성 0 · 쓰기 0 · 신원 파일 0개 · 원래 값·mdat 그대로 · 문구에 -25293 |
| 첫 실행 | Core 테스트 · 실제 키체인(자기 항목 add → 재읽기 → update → 재읽기) · QA 번들 | 1회 생성 · 재실행 같은 지문 `3222 D609`(CLI) |
| 정상 재실행 | Core 테스트(3회, 쓰기 0) · QA 번들 재시작 | 지문 `91A1D1F4…` · `identity.p12` 해시 · 키체인 mdat 동일 |
| QA 번들 실행(B1 실패 경로) | 새 QA 번들 0.1.2 / 2 | 시작 · 53317 대기 · TLS 핸드셰이크 지문 확인 · 레거시 기록 3건 이전 |
| 다른 경로의 같은 서명 앱(업데이트 설치 등가) | QA 번들 복사본을 같은 데이터 폴더로 실행 | 허용 창 없음 · 같은 지문 · mdat 동일 |
| 열 수 없는 파일 / 저장 실패 | Core 테스트 | 보존본 0600 · 실패 시 원래 파일 복원 |
| 실제 앱 기준값(B1 실행 중) | 53317 TLS · 파일 해시 · 키체인 속성 | 지문 `B097C5DF…DF13` · `identity.p12` `26d7e32d…` · mdat `20261031215943Z` · `trusted-devices.json` `cc6471a2…` — B2 설치 뒤 비교는 RELEASE_VERIFICATION |
| 권한 실패 시 | 실제 키체인 CLI(입력 창 차단) | `keychainUnreadable(-25293)`로 멈춤, 파괴 없음 |

명령: `npm run test:core`(`NotchBridgeKeychainRepairTests` 10건 포함), `npm test`(`BridgeStartSafetyTests`), 프로브·재현 도구는 세션 임시 폴더(일회용 항목은 모두 삭제 확인).
사용자 키체인의 기존 항목(실제 앱·10-31 QA)은 읽기 전용 조회만 했고 수정·삭제하지 않았다.

## 4. 남은 위험

- 앱 서명이 실제로 바뀌는 경우(인증서 교체·ad-hoc 빌드)의 macOS 허용 창 흐름은 실제 앱으로 시험하지 않았다(창은 사용자가 누르는 시스템 UI).
  거부하면 위 1번 경로로 멈추고 신원은 보존된다(CLI로 확인).
- 10-31 QA 키체인 항목은 그대로 남아 있다(새 QA 번들은 쓰지 않음). 지울지는 사용자 판단.
