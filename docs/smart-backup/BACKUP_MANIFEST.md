# Smart Backup 데이터 모델·매니페스트·증분 백업 (v0.1.3 Build 7)

코드: `Notch_Management/Notch_ManagementCore/SmartBackup/` — `BackupContracts.swift`(모델), `BackupManifestStore.swift`, `BackupEngine.swift`, `BackupJournal.swift`, `BackupStore.swift`(Mac DB v7).

## 1. 두 저장소

| 저장소 | 위치 | 내용 | 없어지면 |
|---|---|---|---|
| 매체 매니페스트(기준) | `<백업 루트>/BackupMetadata/` | 루트 id, 객체 색인, 세대 파일, 모음 트리, 정리 이력 | 복원 불가(그래서 `.bak`과 세대 파일을 둔다) |
| Mac DB v7 | `archive.sqlite`의 `backup_*` 표 | 대상(북마크·볼륨 UUID), 프로필, 작업 기록, 검사 요약, 정리 작업, 해시 캐시 | 매체만으로 복원 가능 — 프로필·기록만 잃음 |

## 2. 매니페스트 형식(schemaVersion 1)

- `backup_root.json` — `BackupRootIdentity{backupRootID, createdAt, createdBy, volumeUUIDAtCreation}`.
- `backup_manifest.json` — `BackupManifest{schemaVersion, backupRootID, sequence, writtenAt, generations[], objects{objectID: BackupObject}, collections[], cleanups[], checksum}`.
  - `BackupObject{objectID, physicalPath, size, sha256, state(present|trashed|missing|corrupted), createdGeneration, lastVerifiedAt, cleanupOperationID}` — 실제 파일 하나.
  - 쓰기: `.new` 작성·동기화 → 현재를 `.bak`으로 → `.new`를 제자리로. 읽기: 세 후보 중 checksum(checksum 칸을 비운 JSON의 SHA-256)이 맞는 것 가운데 sequence 최대.
- `generations/<순번>.json` — `BackupGenerationFile{sequence, sessionID, profile*, entries[], emptyDirectories, collections, complete}`. 확정 뒤 불변.
  - `BackupGenerationEntry{logicalPath, objectID, sourceRecordID, sourceType, collectionIDs, originalName, sourcePath, source{size, modifiedNs, fileIdentity}}`.
- 비밀키·토큰은 넣지 않는다. 원본 경로(`sourcePath`)는 복원 안내·증분 판단에 필요해 넣는다.

## 3. 증분 판단(원본끼리만 비교)

| 상태 | 동작 |
|---|---|
| 어느 세대에도 같은 논리 경로가 없음(모든 세대를 오래된 순으로 겹친 가장 최근 항목 기준 — 취소·중단으로 생긴 일부 세대가 앞선 항목을 가리지 않음) | 새로 복사 |
| 원본 지문(크기·mtime ns·dev:ino)과 경로가 같고 대상 사본 크기 일치 | 재사용(복사 안 함) |
| 원본 지문이 다름 | 복사하며 해시 → 내용이 같으면 재사용, 다르면 이전 객체를 `Versions/<세대>_<날짜>/…`로 밀어내고 새 객체 |
| 대상 사본이 없거나 손상(검증 결과) | 새 사본으로 복구(손상 사본은 `Versions/`로 옮겨 보존) |
| 원본 삭제 | 대상은 그대로(이전 세대가 계속 가리킴) |
| 대상 크기 한도 초과(FAT32 4GiB-1) | 건너뜀 + 사유 |

대상의 수정 시각은 비교하지 않는다(FAT32 2초·exFAT 10ms 정밀도 → 매번 다시 복사하게 됨).

## 4. 파일 하나 확정 순서와 복구

`.nmbk-<id>.part` 생성 → 1MiB 스트리밍 복사(SHA-256 동시 계산) → F_FULLFSYNC(실패 시 fsync) → 원본 지문 재확인(복사 중 변경이면 실패) → 다시 읽어 SHA-256 비교 → (같은 내용이면 재사용) → 자리 비우기(추적 객체 → `Versions/`, 모르는 파일 → 새 이름 `이름 (n).확장자` + `originalName`) → 저널 `commitIntent` → 이름 바꾸기 → 저널 `committed`.

매니페스트·세대는 작업 끝에 한 번 쓴다(취소·일부 실패면 `complete=false`, 확정한 항목이 하나도 없으면 세대를 만들지 않음). 매체가 분리되면 세대를 쓰지 않고(파일마다 `BackupMetadata` 존재 확인, 확정 전 `checkRoot`) 부트 디스크의 빈 마운트 폴더에 쓰지 않는다. 겹치는 이름에 붙이는 ` (n)`은 이름 길이 한도(NFD UTF-16 255) 안에 맞춘다. 앱 종료·매체 분리로 끝나지 않은 저널은 `BackupRecovery.recover`가: `committed` → 세대·색인에 넣음, `commitIntent`만 있음 → 임시 파일이 없고 대상 해시가 맞으면 확정, 아니면 버림, `displaced(Intent)` → 새 자리에 있으면 색인 갱신, `.nmbk-*` 임시 파일 삭제, 세대는 `complete=false`로.
