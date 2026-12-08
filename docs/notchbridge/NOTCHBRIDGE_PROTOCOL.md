# NotchBridge Protocol Contract (v0.1.1 Build 1)

NotchBridge는 **LocalSend Protocol v2.2**의 송수신 부분집합을 그대로 구현한다. 프로토콜을 바꾸지 않으며,
LocalSend와 다른 동작은 아래 "NotchBridge 정책"에 따로 적는다. macOS(Swift)와 Android(Kotlin) 구현은 이 문서를 공통 계약으로 삼는다.

## 1. 출처와 확인 범위

| 항목 | 값 | 근거 |
|---|---|---|
| 프로토콜 문서 | LocalSend Protocol v2.2 (`localsend/protocol` README, CHANGELOG 2.2: upload 422 추가) | 2026-10-31 확인 |
| 공식 앱이 보내는 버전 문자열 | `"2.2"` (`packages/localsend_isolates/lib/constants.dart`, 앱 1.18.0) | 2026-10-31 확인 |
| 기본 포트 | TCP 53317 (HTTPS), UDP 53317 | 같은 파일 `defaultPort` |
| 멀티캐스트 그룹 | `224.0.0.167` | 같은 파일 `defaultMulticastGroup` |
| 지문(fingerprint) | 인증서 DER의 SHA-256, **대문자 hex**(64자) | 앱 `rust/api/http.dart` 주석 "(uppercase hex)" |
| 인증서 | 자체 서명, LocalSend는 RSA-2048·CN "LocalSend User" | `packages/core/src/crypto/cert.rs` |
| 서버 TLS | 웹 공유가 꺼져 있으면 **클라이언트 인증서 필수(mTLS)**, 서명·유효기간이 맞는 인증서는 모두 통과 | `packages/core/src/http/server/common/client_cert_verifier.rs` |
| 클라이언트 TLS | 서버 인증서를 알려진 지문으로 **핸드셰이크 중 고정(pinning)**, 탐색 단계에서만 미고정 | `rust/api/http.dart` |

확인하지 못한 것: LocalSend 앱이 prepare-upload 응답을 얼마나 기다리는지(타임아웃), UDP 응답의 목적지, register만으로 찾은 기기의 포트.

## 2. 신원 · TLS

- 각 기기는 처음 켤 때 자체 서명 X.509 인증서를 한 번 만들고 계속 쓴다.
  - 키: RSA-2048(LocalSend와 같은 알고리즘), 서명: SHA256withRSA, 주체 CN `NotchBridge <기기 이름>`(UTF-8).
  - **X.509 v3 leaf**: `basicConstraints` critical `CA:FALSE`, `keyUsage` critical `digitalSignature, keyEncipherment`,
    `extendedKeyUsage` `serverAuth, clientAuth`(같은 인증서를 서버·클라이언트 양쪽에 쓴다), `subjectKeyIdentifier`, 16바이트 양수 serial.
    LocalSend(Rust)는 핸드셰이크 서명 검증에서 rustls-webpki로 인증서를 파싱하므로 v1이면 `UnsupportedCertVersion`으로 끊는다.
  - SAN은 넣지 않는다 — 상대는 바뀌는 IP로 접속하고 모든 구현이 호스트 이름 대신 지문으로 확인한다(LocalSend
    `server_cert_verifier.rs` 주석, LocalSend 인증서도 SAN 없음).
  - 유효기간: 생성 시각 −1일 ~ +10년(LocalSend는 `validity.is_valid()`로 유효기간을 검사한다 — 하루 당겨 시계 차이를 흡수).
  - Mac: 저장된 인증서가 이 프로필을 어기거나 만료 30일 이내면 실행 시 새로 만든다. 지문이 바뀌므로 상대는 처음 보는 기기로
    다시 확인한다(이전 신뢰를 옮기지 않는다). Android Companion도 같은 프로필로 생성한다.
- `fingerprint` = SHA-256(인증서 DER)를 대문자 hex로 쓴 64자. 비교는 대소문자를 무시한다.
- 서버: TLS 1.2 이상, **클라이언트 인증서를 요구**한다(LocalSend 1.18 기본값과 같음). TLS 단계에서는 자체 서명도 받아들이고,
  신뢰 여부는 애플리케이션 단계에서 클라이언트 인증서 지문으로 판단한다.
- 클라이언트: 항상 자기 인증서를 제시한다. 서버 인증서는 탐색에서 받은 `fingerprint`로 고정하고, 다르면 연결을 끊는다(`TLS_VERIFICATION_FAILED`).
- 영향: 클라이언트 인증서를 내지 않는 구버전 LocalSend(프로토콜 2.1 이하 앱)는 NotchBridge 수신기에 보낼 수 없다.

## 3. 탐색 (Discovery)

UDP 멀티캐스트 `224.0.0.167:53317`로 아래 JSON을 보낸다. 브리지가 켜질 때 1회, 이후 사용자가 새로고침할 때.

```json
{
  "alias": "테스트 MacBook Pro",
  "version": "2.2",
  "deviceModel": "MacBook Pro",
  "deviceType": "desktop",
  "fingerprint": "3F9A…(64자 대문자 hex)",
  "port": 53317,
  "protocol": "https",
  "download": false,
  "announce": true
}
```

- `deviceType`: macOS `desktop`, Android `mobile`. 모르는 값은 `desktop`으로 본다.
- 받은 메시지의 `fingerprint`가 자기 것이면 무시한다(자기 발견 방지).
- `announce: true`를 받으면 보낸 기기에 `POST https://<보낸 IP>:<port>/api/localsend/v2/register`로 자기 정보를 보낸다.
  실패하면 같은 필드에 `"announce": false`를 붙여 멀티캐스트로 응답한다.
- 멀티캐스트가 막힌 망(공용 Wi-Fi·AP 격리)을 위해 **IP·포트 직접 입력**으로 register를 보낼 수 있어야 한다.

## 4. HTTP API (`/api/localsend/v2`)

모든 요청·응답 본문은 `application/json; charset=utf-8`(upload 본문 제외). 상태 코드는 LocalSend 표를 따른다.

### 4.1 `POST /register`
요청: 3장의 JSON에서 `announce`를 뺀 객체. 응답 `200`:
```json
{ "alias": "Galaxy S25 Ultra", "version": "2.2", "deviceModel": "SM-S938N", "deviceType": "mobile",
  "fingerprint": "…", "download": false }
```

### 4.2 `GET /info`
응답 `200`: 4.1 응답과 같은 형태(디버깅용).

### 4.3 `POST /prepare-upload`
요청:
```json
{
  "info": { "alias": "…", "version": "2.2", "deviceModel": "…", "deviceType": "desktop",
            "fingerprint": "…", "port": 53317, "protocol": "https", "download": false },
  "files": {
    "f1": { "id": "f1", "fileName": "photo.jpg", "size": 324531, "fileType": "image/jpeg",
            "sha256": "9b74…(64자 소문자/대문자 hex 허용)", "preview": null,
            "metadata": { "modified": "2026-10-31T12:34:56Z", "accessed": null } }
  }
}
```
수신기는 **사용자 승인**을 받을 때까지 응답을 보류한다(최대 60초). 응답:

| 코드 | 의미 | NotchBridge 사용 |
|---|---|---|
| 200 | `{ "sessionId": "…", "files": { "f1": "<token>" } }` | 승인 — 모든 파일 수락(부분 수락은 B1 범위 밖) |
| 204 | 전송할 파일 없음 | `files`가 비었을 때 |
| 400 | 본문 오류 | 파싱 실패, 파일 이름·크기 누락 |
| 401 | PIN 필요/틀림 | 사용 안 함(PIN 미지원, `pin` 쿼리는 무시) |
| 403 | 거부 | 사용자가 거부, 60초 무응답, 신뢰 해제된 기기 |
| 409 | 다른 세션 진행 중 | 수신 세션은 동시에 하나 |
| 429 | 요청 과다 | 같은 IP에서 10초에 5회 넘는 prepare-upload |
| 500 | 수신기 오류 | 저장 공간 부족 등(본문에 `{"message": "…"}`) |

- `fileName`은 그대로 쓰지 않는다: 경로 구분자(`/`, `\`)와 `..`, 제어 문자를 지우고 255바이트로 자르며, 비면 `file`.
- 저장 공간이 `Σ size + 여유 64MB`보다 적으면 500.

### 4.4 `POST /upload?sessionId=…&fileId=…&token=…`
본문: 파일 바이트 그대로(`Content-Type: application/octet-stream`). 파일마다 한 번, 병렬 호출 가능.
`Content-Length` 또는 `Transfer-Encoding: chunked` — LocalSend 1.18(reqwest `wrap_stream`)은 길이를 밝히지 않아 chunked로 보낸다.
Mac 수신기는 chunked를 `/upload`에서만 받고(다른 경로는 411), `Content-Length`와 함께 오거나 `chunked` 외 인코딩이면 400.
chunked 본문 크기는 FileDto `size`와 바이트 단위로 대조한다.

| 코드 | 의미 |
|---|---|
| 200 | 받기·검증·확정 완료(본문 없음) |
| 400 | 쿼리 누락, `Content-Length`가 FileDto `size`와 다름, 잘못된 chunked 형식 |
| 403 | 토큰이 틀리거나, prepare-upload를 보낸 IP·클라이언트 인증서와 다름 |
| 409 | 다른 세션 |
| 422 | `sha256`을 줬는데 받은 데이터와 다름 |
| 500 | 저장 실패 |

수신기는 `.partial`에 쓰고, 크기·SHA-256을 확인한 뒤 원자적으로 확정한다. `sha256`이 없으면 크기만 확인하고 "크기 확인됨"으로 표시한다.

### 4.5 `POST /cancel?sessionId=…`
응답 `200`. 진행 중 upload를 끊고 `.partial`을 지운다.

### 4.6 가져가기 받기 `/api/notchbridge/v1/inbox` (NotchBridge 확장, v0.1.3 Build 2 · Android Build 3)
들어오는 연결이 막힌 Windows로 보내기. 보내는 쪽(Mac — B2, Galaxy NotchBridge — B3)이 서버, Windows가 클라이언트(보내는 기기 지문 고정 mTLS, 클라이언트 인증서 지문이 신원)다.
Android는 받기를 꺼 둔 상태에서도 보낼 목록이 있는 동안만 서버를 켜고, 이때 prepare-upload는 403이다.
신뢰한(해제되지 않은) 클라이언트만 쓸 수 있고, 아니면 `403`. 어떤 요청이든 오면 Mac은 그 기기를 "최근 확인" 시각으로 기록한다.
Mac은 최근 20초 안에 확인한 기기에만 아래 방식으로 보내고, 나머지는 §5의 밀어 넣기를 쓴다.

| 요청 | 응답 |
|---|---|
| `GET /api/notchbridge/v1/inbox` | `200 {"offers":[{"id","senderAlias","senderFingerprint","files":[{"id","fileName","size","fileType","sha256"}],"state":"offered"\|"accepted"}]}` — 이 클라이언트 앞으로 온 열린 건만 |
| `POST /inbox/decision` `{"id","accept"}` | `204`. 결정은 한 번만, 남의 건·없는 건은 `404` |
| `GET /inbox/file?id=…&file=…` | 승인했고 아직 끝나지 않은 파일만 `200 application/octet-stream`(Content-Length = size, 원본 그대로). 그 밖은 `404` |
| `POST /inbox/done` `{"id","file","ok","error"?}` | `204`. `ok:false`면 `error`(§7 코드)로 Mac 기록을 실패 처리 |

- 원본 경로는 알리지 않는다(파일 id로만 고름). Windows는 받은 바이트를 staging에 쓰고 크기·SHA-256을 확인한 뒤 확정하고 나서 `done`을 보낸다.
- 보내는 쪽은 파일 응답을 보낸 뒤 바로 끊지 않고, 받는 쪽이 다 읽고 연결을 닫을 때까지 기다린다(최대 30초 — Mac은 쓰기만 닫음, Android는 남은 입력을 읽으며 대기).
- Mac 쪽 시간 한도: 승인 대기 최대 120초, 승인 뒤 90초 동안 요청이 없으면 `TRANSFER_INTERRUPTED`.
- Windows는 2초마다 확인하고, 이 경로를 모르는 Mac(`404`)은 30초 뒤, 닿지 않는 Android는 30초 뒤 다시 확인한다.
- Android 쪽 시간 한도: 목록에 올린 뒤 60초 안에 한 번도 확인하지 않으면 `DEVICE_OFFLINE`, 승인 대기 최대 120초, 승인 뒤 90초 무요청이면 `TRANSFER_INTERRUPTED`.

### 4.7 폴더 트리 (NotchBridge 확장, v0.1.3 Build 4)
전체 계약은 `FOLDER_TRANSFER_CONTRACT.md`, 경로 규칙의 정답은 `NotchBridge_Shared/contracts/folder_paths.json`(Swift·Rust·Kotlin 시험이 같은 파일을 읽는다).

- 기능 협상: `GET /api/notchbridge/v1/capabilities`(mTLS) → `{"protocol":"notchbridge","version":1,"folderManifest":1,"emptyDirectories",…}`. `404`·연결 실패면 폴더 구조 미지원 → 보내는 쪽은 파일만 펼쳐 보내고 기록에 "구조 없이 파일만"으로 남긴다.
- 밀어 넣기: prepare-upload 본문 최상위 `nbFolder`(manifestVersion·batchId·roots·entries[id,type,relativePath,size,modified,sha256]·totalBytes). `files` 맵·업로드 API는 그대로(파일 이름은 경로의 마지막 구성 요소) — LocalSend 앱은 모르는 키를 무시한다.
- 가져가기: Windows가 `GET /api/notchbridge/v1/inbox?caps=folder1`로 확인한 때만 제안에 `folder`(같은 내용)가 붙는다. 이전 서버는 쿼리를 무시한다(경로·쿼리를 나눠 읽음 — 확인함).
  Windows는 폴더 안 파일의 `done`을 폴더 확정 뒤에 보낸다(확정 실패면 `ok:false`).
- 받는 쪽: 승인 창 전에 manifest 전체 검사(어기면 `400`, 일부만 받지 않음) → 파일마다 기존 staging 확인 → 받는 쪽이 만든 무작위 id의 임시 트리 `.notchbridge-incoming-<id>/`에 모음 →
  모두 확인되면 루트를 한 번에 rename(겹치면 `이름 (1)`, 덮어쓰기·병합 없음). 실패·취소면 임시 트리를 지우고 최종 폴더를 만들지 않는다. Android는 MediaStore `Download/NotchBridge/<루트>/…`, 빈 폴더 없음(`emptyDirectories:false`).

## 5. 송신 순서 (NotchBridge 클라이언트)

1. 대상 기기의 지문을 탐색/직접 입력·register로 알고 있어야 한다.
2. `prepare-upload` — 모든 파일의 `sha256`을 계산해 넣는다. 응답을 최대 70초 기다린다(수신기 60초 + 여유).
3. 받은 토큰으로 파일마다 `upload`(B1은 순차). 진행률은 보낸 바이트 기준.
4. 사용자가 취소하면 `cancel`. 실패한 파일만 재시도할 때는 새 `prepare-upload`로 새 세션을 연다(같은 세션 재사용 금지).

## 6. 전송 상태 머신 (양쪽 공통)

```
READY → QUEUED → WAITING_FOR_DEVICE → WAITING_FOR_APPROVAL → TRANSFERRING → VERIFYING → COMPLETED
  어느 단계든 → FAILED(오류 코드) | CANCELLED
  FAILED → QUEUED   (사용자가 재시도 — 새 전송 ID가 아니라 같은 항목의 재시도 횟수 +1)
  COMPLETED, CANCELLED는 끝 상태(다시 시작은 새 전송)
```
- `COMPLETED`는 수신기의 200(송신 측) 또는 SHA-256·크기 검증 후 확정(수신 측) 뒤에만.
- 같은 완료 이벤트가 두 번 와도 상태는 한 번만 바뀐다.
- 앱이 다시 켜지면 끝나지 않은 항목은 `FAILED(TRANSFER_INTERRUPTED)`로 복원하고 `.partial`은 지운다.

## 7. 오류 코드 매핑

| 코드 | 발생 |
|---|---|
| `DEVICE_NOT_FOUND` | 탐색·직접 입력 실패 |
| `DEVICE_OFFLINE` | 연결 거부·호스트 응답 없음 |
| `NETWORK_UNREACHABLE` | Wi-Fi 없음, 경로 없음 |
| `PERMISSION_DENIED` | 로컬 네트워크·저장소 권한 없음 |
| `CONNECTION_REJECTED` | 403 |
| `TLS_VERIFICATION_FAILED` | 지문 불일치·인증서 오류 |
| `PROTOCOL_INCOMPATIBLE` | 버전 major ≠ 2, 404 |
| `TRANSFER_INTERRUPTED` | 전송 중 연결 끊김, 앱 종료 |
| `TRANSFER_CANCELLED` | 사용자·상대 취소 |
| `FILE_NOT_FOUND` / `FILE_ACCESS_REVOKED` | 원본 없음 / 권한 만료(Android URI) |
| `STORAGE_INSUFFICIENT` | 500(저장 공간) |
| `CHECKSUM_MISMATCH` | 422, 수신 측 검증 실패 |
| `PORT_CONFLICT` | 53317 사용 중 — 다음 빈 포트(53318~53327)를 쓰고 탐색 메시지에 그 포트를 알린다 |

## 8. NotchBridge 정책 (LocalSend 위에 더한 것)

- **켜기 전에는 아무것도 열지 않는다**: macOS 브리지는 기본 꺼짐, 켤 때만 포트·멀티캐스트를 연다.
- **신뢰는 지문으로**: 이름·IP로 신뢰하지 않는다. 처음 연결은 양쪽 화면에 지문 앞 8자를 보여 주고 승인받는다.
- **수신은 항상 승인**: 신뢰한 기기라도 파일마다(세션마다) 수락을 묻는다. 같은 LAN이라는 이유로 자동 수신하지 않는다.
- **복사만**: 원본은 바꾸지 않는다.
- 확장 기능은 이번 차수에 없다(프로토콜 그대로).
