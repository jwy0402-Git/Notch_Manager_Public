# NotchBridge Android 사용 안내 (v0.1.1 Build 1)

Galaxy S25 Ultra 같은 Android 폰과 Mac 사이에서 파일을 주고받는 앱입니다. 통신 규칙은
[`NOTCHBRIDGE_PROTOCOL.md`](NOTCHBRIDGE_PROTOCOL.md)(LocalSend Protocol v2.2 부분집합)를 그대로 따릅니다.
그래서 Mac의 NotchBridge 브리지뿐 아니라 LocalSend 앱(프로토콜 v2.2, 클라이언트 인증서를 내는 버전)과도 통신하도록 만들었습니다.
이 문서는 이번 빌드에 실제로 구현된 내용만 적습니다.

- 패키지: `com.nixuslab.notchbridge`, 최소 Android 10(API 29), target API 36
- 저장소 권한 없이 동작합니다. 받은 파일은 MediaStore로 저장합니다.

## 1. 설치

| 빌드 | 경로(빌드 후) | 설치 |
|---|---|---|
| debug | `NotchBridge_Android/app/build/outputs/apk/debug/app-debug.apk` | `adb install -r app-debug.apk` |
| release | `.../apk/release/app-release.apk`(서명됨) 또는 `app-release-unsigned.apk` | 서명된 APK만 설치할 수 있습니다 |

- release 서명은 환경 변수 `NOTCHBRIDGE_KEYSTORE_FILE`, `NOTCHBRIDGE_KEYSTORE_PASSWORD`, `NOTCHBRIDGE_KEY_ALIAS`,
  `NOTCHBRIDGE_KEY_PASSWORD`가 **넷 다** 있을 때만 켜집니다. 하나라도 없으면 서명하지 않은 APK가 나옵니다(macOS 배포 스크립트가 게시를 거부합니다).
- 빌드: `export JAVA_HOME=/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home ANDROID_HOME=/opt/homebrew/share/android-commandlinetools`
  후 `./gradlew --no-daemon assembleDebug assembleRelease testDebugUnitTest`.

## 2. 처음 실행

1. 앱을 열면 이 기기 이름과 **기기 코드**(인증서 지문 앞 8자, 예: `AC36 8977`)가 보입니다.
   첫 실행 때 이 폰만의 인증서(RSA-2048, 10년)를 만들어 앱 내부에 암호화해 둡니다. 앱을 지우면 코드가 바뀝니다.
2. 앱 화면이 열려 있는 동안에는 같은 Wi-Fi의 기기를 찾습니다(UDP 멀티캐스트 224.0.0.167:53317).
3. **수신** 스위치를 켜면 Android 13 이상에서 알림 권한을 묻습니다. 허용해야 수신 요청이 알림으로 뜹니다.

## 3. 첫 페어링(기기 신뢰)

신뢰는 이름이나 IP가 아니라 **인증서 지문**으로 기억합니다. 처음 연결할 때 양쪽 화면의 기기 코드가 같은지 확인하세요.

- **주변 기기에서**: 메인 화면 "주변 기기" 목록에서 Mac을 찾아 `신뢰` → 코드 확인 → `신뢰`.
- **IP로 추가**(멀티캐스트가 막힌 공용 Wi-Fi·AP 격리망, 에뮬레이터): `IP로 추가` → Mac의 IP와 포트(기본 53317) 입력 → `연결`.
  앱은 Mac에 register를 보내고, Mac이 알린 지문이 실제 TLS 인증서와 같은지 확인한 뒤 코드를 보여 줍니다.
- **Mac이 먼저 보내는 경우**: 받기 요청 창에서 `이 기기 신뢰하기`를 체크하고 수락하면 신뢰 목록에 들어갑니다.
- **신뢰 해제**: "신뢰한 기기"에서 `신뢰 해제`. 해제한 기기가 보내는 요청은 묻지 않고 자동으로 거절합니다(HTTP 403).
  다시 받으려면 `다시 신뢰`, 목록에서 지우려면 `삭제`(삭제하면 다음 요청 때 처음 보는 기기로 다시 묻습니다).

## 4. 보내기(갤러리·내 파일의 공유 메뉴)

1. 갤러리나 내 파일에서 파일을 하나 또는 여러 개 고르고 **공유** → **NotchBridge로 보내기**.
2. 받을 기기를 누릅니다. 처음 보는 기기는 코드 확인 후 `신뢰 후 보내기`.
3. 앱이 각 파일의 SHA-256과 실제 크기를 계산한 뒤("확인 중"), Mac에 보낼 목록을 보냅니다.
   Mac 화면에서 수락할 때까지 "상대 수락 대기"로 기다립니다(최대 70초).
4. 수락되면 파일을 하나씩 보냅니다. Mac이 크기·SHA-256을 확인하고 저장을 마쳐야 "완료"가 됩니다.
5. 화면을 닫아도 전송은 계속됩니다("보내기 진행" 알림, 알림의 `취소`로 멈춤).
6. 실패한 파일만 `실패한 n개 재시도`로 다시 보냅니다(매번 새 세션). 공유 화면이 열려 있을 때 재시도하세요.
   메인 화면 기록의 `재시도`는 공유 화면을 닫은 뒤라 원본 읽기 권한이 끝났을 수 있습니다(`FILE_ACCESS_REVOKED` → 다시 공유).

텍스트·링크 공유는 지원하지 않습니다. 원본 파일은 읽기만 하고 바꾸지 않습니다.

## 5. 받기

1. 메인 화면의 **수신** 스위치를 켭니다. "NotchBridge 수신 켜짐" 알림이 떠 있는 동안 받을 수 있습니다.
   기본 포트 53317이 사용 중이면(예: 이 폰의 LocalSend 수신) 53318~53327 중 빈 포트를 자동으로 쓰고 화면에 알립니다.
   메인 화면에 이 폰의 주소(`10.x.x.x:53317` 형태)가 보입니다. Mac에서 직접 입력할 때 쓰세요.
2. Mac이 보내면 **받기 요청** 알림과 앱 안의 창이 뜹니다. 보낸 기기, 파일 수, 전체 크기, 파일 이름, 기기 코드를 보여 줍니다.
   신뢰한 기기라도 매번 묻습니다. 60초 안에 응답하지 않으면 자동으로 거절합니다.
3. 받는 동안 진행률 알림이 뜹니다. 알림이나 화면의 `받기 취소`로 멈출 수 있습니다.
4. 끝나면 완료 알림에서 `열기`(파일 1개일 때)와 `공유`를 쓸 수 있습니다. 메인 화면 기록의 `열기`도 같습니다.

## 6. 받은 파일 위치

| 종류(확장자로 판단) | 위치 |
|---|---|
| 이미지 | `Pictures/NotchBridge` |
| 동영상 | `Movies/NotchBridge` |
| 그 밖의 모든 파일 | `Download/NotchBridge` |

- 같은 이름이 있으면 `이름 (1).확장자`처럼 바꿔 저장합니다.
- 파일 이름의 `/`, `\`, `..`, 제어 문자는 지우고 255바이트로 자릅니다(비면 `file`).
- 받는 중에는 앱 캐시의 임시 파일(`.partial`)에 쓰고, 크기와 SHA-256이 맞을 때만 위 폴더로 복사합니다.
  맞지 않으면 저장하지 않습니다. 보낸 쪽이 SHA-256을 주지 않으면 크기만 확인하고 기록에 "크기만 확인됨"으로 표시합니다.

## 7. 권한

| 권한 | 쓰는 곳 |
|---|---|
| 인터넷, 네트워크·Wi-Fi 상태 | 같은 LAN 기기와 HTTPS 통신 |
| Wi-Fi 멀티캐스트 | 주변 기기 탐색 |
| 포그라운드 서비스(데이터 동기화) | 수신 대기와 보내기를 화면 밖에서도 유지 |
| 알림(Android 13+ 실행 중 요청) | 받기 요청·진행·완료 알림 |

저장소 권한과 위치 권한은 요청하지 않습니다. 인증서·신뢰 목록·기록은 백업과 기기 이전에서 제외됩니다.

## 8. 문제 해결

| 화면 메시지(오류 코드) | 할 일 |
|---|---|
| 기기를 찾지 못했습니다 (`DEVICE_NOT_FOUND`) | 같은 Wi-Fi인지 확인, `새로고침`, 안 되면 `IP로 추가` |
| 기기가 응답하지 않습니다 (`DEVICE_OFFLINE`) | Mac의 NotchBridge 브리지(또는 LocalSend) 수신이 켜져 있는지 확인 |
| 네트워크에 연결할 수 없습니다 (`NETWORK_UNREACHABLE`) | Wi-Fi 연결 확인. 게스트망은 기기 간 연결을 막을 수 있음 |
| 상대가 전송을 받지 않았습니다 (`CONNECTION_REJECTED`) | Mac에서 거절·60초 무응답·다른 전송 중(409)·요청 과다(429). 상대 화면 확인 후 재시도 |
| 기기 인증서가 신뢰한 것과 다릅니다 (`TLS_VERIFICATION_FAILED`) | 같은 Mac인지 확인. Mac 쪽 인증서가 바뀌었다면 신뢰 해제 → 삭제 → 다시 페어링 |
| 호환되지 않는 기기입니다 (`PROTOCOL_INCOMPATIBLE`) | 상대 앱 업데이트(프로토콜 v2, HTTPS 필요) |
| 전송이 중단되었습니다 (`TRANSFER_INTERRUPTED`) | 연결 확인 후 재시도. 앱이 꺼졌던 전송도 이 상태로 남습니다 |
| 파일 접근 권한이 만료되었습니다 (`FILE_ACCESS_REVOKED`) | 갤러리·내 파일에서 다시 공유 |
| 원본 파일을 찾을 수 없습니다 (`FILE_NOT_FOUND`) | 파일이 지워지거나 옮겨지지 않았는지 확인 |
| 저장 공간이 부족하거나 저장에 실패했습니다 (`STORAGE_INSUFFICIENT`) | 받는 쪽 공간 확보(필요: 전체 크기 + 64MB) |
| 파일 무결성 검증에 실패했습니다 (`CHECKSUM_MISMATCH`) | 다시 보내기 |
| 기본 포트(53317)를 다른 앱이 쓰고 있습니다 (`PORT_CONFLICT`) | 자동으로 다른 포트를 씀. 계속 문제면 이 폰의 LocalSend 수신 끄기 |

- **수신 요청 알림이 안 뜸**: 알림 권한이 꺼져 있으면 요청은 앱 화면에서만 보입니다. 앱을 열어 두거나 설정에서 알림을 켜세요.
- **주변 기기가 안 보임**: 멀티캐스트를 막는 망입니다. 양쪽에서 IP로 추가하세요.
- **수신이 저절로 꺼짐**: Android 15 이상은 데이터 동기화 서비스를 하루 6시간까지만 허용합니다. 꺼지면 알림이 뜨고, 앱에서 다시 켜면 됩니다.
- **구버전 LocalSend**: 클라이언트 인증서를 내지 않는 LocalSend(프로토콜 2.1 이하)는 이 앱으로 보낼 수 없습니다(계약 §2).

### 개발·통합 테스트(디버그 빌드)

- 로그: `adb logcat -s NB.App NB.Server NB.Client NB.Discovery NB.Receive NB.Send NB.Debug`
- 에뮬레이터 → Mac: `IP로 추가`에 `10.0.2.2`와 Mac의 포트. 멀티캐스트는 에뮬레이터 NAT를 넘지 못합니다.
- Mac → 에뮬레이터: `adb forward tcp:<호스트 포트> tcp:53317` 후 Mac에서 `127.0.0.1:<호스트 포트>`로 연결
  (Mac 브리지가 53317을 쓰고 있으면 호스트 포트는 다른 번호로).
- 디버그 전용 adb 훅(릴리스 APK에는 없음, adb shell만 보낼 수 있음):
  - 수신 켜기: `adb shell am start -n com.nixuslab.notchbridge/.MainActivity --ez nb_debug_start_receiving true`
  - 대기 중인 받기 요청 수락/거절: `adb shell am broadcast -p com.nixuslab.notchbridge -a com.nixuslab.notchbridge.debug.APPROVE [--ez trust true]` / `...debug.REJECT`
  - 다시 알리기: `adb shell am broadcast -p com.nixuslab.notchbridge -a com.nixuslab.notchbridge.debug.ANNOUNCE`
  - IP로 추가(+신뢰): `adb shell am broadcast -p com.nixuslab.notchbridge -a com.nixuslab.notchbridge.debug.ADD_PEER --es host 10.0.2.2 --ei port 53317 --ez trust true`
- Mac 쪽 대역 서버(JVM 테스트 도구): `NB_HOST_HARNESS_SECONDS=180 NB_HOST_HARNESS_OUT=/tmp/nb-out NB_HOST_HARNESS_PORT=53399 ./gradlew testDebugUnitTest --tests '*HostHarnessTest*' --rerun`
  → 127.0.0.1:53399에 이 앱과 같은 서버를 띄워 자동 승인하고 받은 파일을 OUT 폴더에 저장합니다.

### Mac 구현과의 정합(계약에 없거나 해석이 필요한 동작)

v0.1.1 B1에서 Mac(NotchManager)도 아래 규칙에 맞췄습니다 — sessionId 없는 취소(양방향), upload 응답 대기
`max(120초, 크기 ÷ 20MB/s)`, 400·405 → `PROTOCOL_INCOMPATIBLE`. 에뮬레이터 ↔ Mac E2E로 양방향 승인 대기 중 취소를 확인했습니다.
차이: Mac은 신뢰 해제 시 기록을 지우므로 다시 "처음 보는 기기"가 됩니다(Android의 `revoked` 403과 다름).
2026-11-01 수리: Mac도 chunked upload 본문을 받습니다(LocalSend 1.18 송신은 chunked — 소스 확인). Mac 인증서는 Android와 같은
X.509 v3 프로필로 바뀌었고, 이전 빌드(v1)의 Mac 신원은 실행 시 교체됩니다 — 이 Mac을 신뢰했던 폰에서는 새 코드를 다시 확인해야 합니다.

- 송신자가 승인 대기 중 취소하면 `POST /api/localsend/v2/cancel`을 **sessionId 없이** 보냅니다. Android 수신기는 같은 송신자(IP + 클라이언트 인증서)의 승인 대기를 닫습니다.
- Android 수신기는 크기·SHA-256 검증과 MediaStore 복사를 마친 뒤 upload에 200을 줍니다. 송신 측은 본문을 다 보낸 뒤 `max(120초, 크기 ÷ 20MB/s)`까지 응답을 기다립니다.
- 송신 측 상태 코드 → 오류 코드: 401·403·409·429·prepare 70초 무응답 → `CONNECTION_REJECTED`, 400·404·405 → `PROTOCOL_INCOMPATIBLE`,
  500 → `STORAGE_INSUFFICIENT`, 422 → `CHECKSUM_MISMATCH`, 204·일부만 수락 → 해당 파일 `CANCELLED`.
- 수신 세션: 진행 중 upload 없이 60초가 지나면 남은 파일을 `FAILED(TRANSFER_INTERRUPTED)`로 닫고 자리를 비웁니다.
  같은 fileId를 다시 올리면 409, 세션 ID가 다르거나 없으면 409, IP·클라이언트 인증서·토큰이 다르면 403입니다.
- 수신기는 chunked upload 본문도 받아 바이트 수를 `size`와 비교합니다. `/info`는 GET과 POST 모두 응답합니다.

## 8-1. v0.1.3 Build 3에서 바뀐 것

- **Windows PC와 바로 주고받기**: PC의 NotchBridge(Windows)를 주변 기기·IP로 추가로 신뢰하면 Mac 없이 주고받는다. 회사 PC처럼 들어오는 연결이 막힌 PC로 보낼 때는
  이 폰이 "보낼 목록"에 올리고 PC가 가져간다(자동 — 기록에 "PC가 가져감"). 그동안 받기를 꺼 두었어도 목록용 서버만 잠깐 켜진다(받기 요청은 거절).
  PC가 이 폰을 찾을 수 있게 받기를 켜면 첫 화면에 주소가 보인다(PC: 기기 › IP로 추가).
- **처음 보는 기기는 신뢰해야 받는다**: 승인 창은 "신뢰하고 받기 / 거절"만, 알림의 "수락"은 신뢰한 기기에만.
- **보낸 원본 휴지통으로**: 전송 기록에서 보낸 파일을 골라 "원본 휴지통으로…" → 시스템 창에서 허용(Android 11+). 사진·동영상 등 MediaStore 항목만,
  그 밖은 원본을 그대로 둔다. 앱을 다시 켠 뒤에는 원본을 자동으로 확인할 수 없어 시스템 창의 미리보기로 확인한다. "기록 삭제…"는 기록만 지운다.
  자세한 규칙: `ANDROID_TRASH_SUPPORT.md`, `CROSS_PLATFORM_LAN_TRANSFER.md`.
- 디버그 훅 추가: `…debug.IDENTITY`(전체 지문을 logcat NB.Debug에 남김 — 에뮬레이터 상호운용 시험용).

## 9. 알려진 제한(이번 빌드)

- 한 번에 받는 세션은 하나입니다(다른 기기의 요청은 409). 부분 수락(일부 파일만 받기)은 없습니다.
- 보내기는 파일을 하나씩 순서대로 보냅니다. HTTP(암호화 끔) 모드의 LocalSend 기기로는 보낼 수 없습니다.
- PIN, 다운로드(웹 공유), 미리보기 이미지는 지원하지 않습니다.
- 앱이 열려 있으면 수신이 꺼져 있어도 탐색 메시지를 보냅니다. 이때 다른 기기는 이 폰을 보낼 대상으로 보여 줄 수 있지만 전송은 실패합니다.
- 실제 Galaxy 기기와 LocalSend 1.18 앱 사이의 동작은 이 빌드에서 아직 확인하지 않았습니다(에뮬레이터와 JVM 테스트로만 확인).
