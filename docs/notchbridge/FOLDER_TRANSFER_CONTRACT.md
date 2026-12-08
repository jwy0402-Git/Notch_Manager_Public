# 폴더 트리 전송 계약 (v0.1.3 Build 4)

Mac(Swift)·Windows(Rust)·Android(Kotlin)가 똑같이 따르는 계약. 경로 규칙의 실행 가능한 정답은 `NotchBridge_Shared/contracts/folder_paths.json`이다 — 세 구현의 시험이 같은 파일을 읽는다.
LocalSend v2.2 기본 계약(`files` 맵, 업로드 API)은 바꾸지 않는다. 폴더 구조는 NotchBridge끼리만, 기능 협상 뒤에만 쓴다.

## 1. 기능 협상

`GET /api/notchbridge/v1/capabilities` (mTLS — 클라이언트 인증서 필수, 신뢰 여부와 무관하게 답한다. 비밀 없음)

```json
{"protocol":"notchbridge","version":1,"folderManifest":1,"emptyDirectories":true,"hashVerification":true,"resume":false,"atomicCommit":true}
```

| 필드 | Mac | Windows | Android |
|---|---|---|---|
| `folderManifest` | 1 | 1 | 1 |
| `emptyDirectories` | true | true | **false**(MediaStore는 빈 폴더를 만들 수 없음) |
| `atomicCommit` | true | true | **false**(파일마다 MediaStore에 넣으므로 폴더 단위 원자성 없음 — 대신 모두 확인된 뒤에만 넣고 실패하면 넣은 것을 지움) |
| `resume` | false | false | false |

404·연결 실패·JSON 오류 = 폴더 구조 미지원(이전 NotchBridge·LocalSend 앱). 이때 보내는 쪽은 폴더를 **"구조 없이 파일만"으로 펼쳐** 보내고 기록·화면에 그렇게 표시한다(구조를 지원하는 것처럼 표시하지 않음).

가져가기(`/api/notchbridge/v1/inbox`)는 반대 방향이다: 목록을 확인하는 쪽(Windows)이 `GET /api/notchbridge/v1/inbox?caps=folder1`로 알린다. 보내는 쪽(Mac·Android)은 그 기기가 마지막 확인에서 `folder1`을 보냈을 때만 제안에 `folder`를 넣고, 아니면 펼쳐서 제안한다.

## 2. Manifest

prepare-upload 본문의 최상위 확장 키 `nbFolder`(가져가기 제안에서는 제안 객체의 `folder`, 내용 같음):

```json
{
  "info": { … }, "files": { "f0": {"id":"f0","fileName":"README.md","size":12,"fileType":"text/markdown","sha256":"…"}, … },
  "nbFolder": {
    "manifestVersion": 1,
    "batchId": "6F1C…",
    "roots": ["Project_Package"],
    "entries": [
      {"id":"f0","type":"file","relativePath":"Project_Package/README.md","size":12,"modified":"2026-11-16T10:00:00Z","sha256":"…"},
      {"id":"d0","type":"dir","relativePath":"Project_Package/docs/empty"}
    ],
    "totalBytes": 12
  }
}
```

- `type:"file"` 항목의 `id`는 반드시 `files`의 키이고 `size`·`sha256`이 같아야 한다. `files[id].fileName`은 `relativePath`의 마지막 구성 요소.
- `type:"dir"` 항목은 `files`에 없다. 빈 폴더를 위해 쓰며(파일이 있는 폴더는 생략 가능), `emptyDirectories:false`인 상대에게는 보내지 않는다.
- `files`에 있지만 manifest에 없는 파일 = 폴더 밖의 낱개 파일(지금처럼 받는 폴더에 평탄하게).
- 모든 `relativePath`의 첫 구성 요소는 `roots` 중 하나, `roots`는 서로 대소문자 무시로 달라야 한다.
- `modified`는 ISO-8601 UTC(선택). `totalBytes` = manifest 파일 크기 합.

받는 쪽은 승인 창을 띄우기 **전에** manifest 전체를 검사한다. 하나라도 어기면 prepare-upload를 `400`(`{"message":"invalid folder manifest: <이유>"}`)으로 거절한다 — 일부만 받지 않는다.
승인 창에는 폴더를 묶어 "폴더 Project_Package · 파일 148개 · 2.3 GB"처럼 보인다.

## 3. 경로 규칙(`folder_paths.json`이 정답)

1. NFC로 정규화한 뒤 판정한다(macOS는 NFD를 준다). 구분자는 `/`만.
2. 거부: 빈 경로, 앞·뒤 `/`, 빈 구성 요소(`a//b`), `.`·`..`, `\`, `:`(드라이브·ADS), `< > " | ? *`, NUL·제어 문자(U+0000~U+001F, U+007F), 끝이 `.` 또는 공백인 구성 요소, Windows 예약 이름(`CON PRN AUX NUL COM1~COM9 LPT1~LPT9`, 대소문자 무시, 확장자가 붙어도 — `con.txt`), UTF-8 255바이트를 넘는 구성 요소, 구성 요소 64개 초과, 전체 UTF-8 1024바이트 초과.
3. 충돌(대소문자 무시, NFC 뒤): 같은 경로 두 번, 파일 경로가 다른 항목의 상위 폴더(`a/b` 파일과 `a/b/c`), 대소문자만 다른 루트(`Root1`·`root1`) → manifest 전체 거부. 각 경로의 첫 구성 요소는 `roots`의 이름과 정확히 같아야 한다.
4. 보낼 때: 심볼릭 링크·Junction·별칭은 따라가지 않고 건너뛰며, 건너뛴 항목과 읽을 수 없는 항목의 수를 사용자에게 보여 준다(조용히 빠뜨리고 "완료"라고 하지 않음). 파일 10,000개 초과는 거부.
   Finder 메타데이터 `.DS_Store`는 사용자 데이터가 아니므로 보내지 않는다(건너뜀 수에도 넣지 않음).
5. 마지막 업로드 응답: 받는 쪽은 마지막 파일 때 폴더 전체를 확정하고 답한다(Android는 MediaStore로 옮김). 보내는 쪽은 그 업로드만 `max(120초, 폴더 전체 바이트 ÷ 20 MB/s) + 파일당 50ms`까지 기다린다.

## 4. 받는 쪽 반영

- 파일마다 기존 staging(크기·SHA-256 확인)은 그대로.
- 루트 이름이 받는 폴더에 이미 있으면(대소문자 무시) `Project_Package (1)`, `(2)`… — 덮어쓰기·병합 없음.
- Mac·Windows: 확인된 파일을 임시 트리 `<받는 폴더>/.notchbridge-incoming-<받는 쪽이 만든 무작위 id>/<루트>/…`로 옮기고(보낸 쪽 `batchId`는 경로에 쓰지 않는다 — 기록·로그용) 빈 폴더를 만든 뒤, **모든 파일이 확인되면** 루트를 최종 이름으로 rename(한 번에 나타남). 하나라도 실패·취소·시간 초과면 임시 트리를 지우고 최종 폴더를 만들지 않는다.
- Android: 모든 파일이 확인될 때까지 `.partial`로 두고, 다 모이면 MediaStore `RELATIVE_PATH = Download/NotchBridge/<루트>/<하위>/`로 넣는다. 넣던 중 실패하면 이번에 넣은 항목을 지운다. 빈 폴더는 만들지 않는다(협상에서 false).
  MediaStore는 점(.)으로 시작하는 파일·폴더 이름 앞에 `_`를 붙여 저장한다(`.git` → `_.git`, `.gitignore` → `_.gitignore` — 에뮬레이터 API 36에서 확인). 폴더 전체는 되돌리지 않는다. 앱이 막을 수 없는 플랫폼 규칙이다.
- 상태: 기존 전송 상태(대기·승인 대기·전송 중·확인 중·완료·실패·취소)를 쓰고, 폴더는 "모든 파일 확인 + 최종 반영"이 끝나야 완료다. 일부만 받은 폴더를 완료로 표시하지 않는다.

## 5. 기록·원본 정리

- 보낸 기록·받은 기록은 파일 단위(기존 모델) + 파일마다 `relativePath`, 기록에 폴더 루트 이름(화면에서 폴더 하나로 묶어 보임).
- 원본 정리(B3)는 파일 단위 규칙 그대로다. 폴더 단위 휴지통은 이번에 넣지 않는다.

## 6. 오류 코드

기존 코드 재사용: 잘못된 manifest → 받는 쪽 400 → 보내는 쪽 `PROTOCOL_INCOMPATIBLE`, 공간 부족 `STORAGE_INSUFFICIENT`, 파일 확인 실패 `CHECKSUM_MISMATCH`, 끊김 `TRANSFER_INTERRUPTED`.
