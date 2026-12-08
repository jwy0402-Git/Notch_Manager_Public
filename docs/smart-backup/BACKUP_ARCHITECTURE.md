# Smart Backup 구조 (v0.1.3 Build 7)

지시서: `qa/v0.1.3_B7/DIRECTIVE.md`. 공통 계약(이름·필드): `Notch_Management/Notch_ManagementCore/SmartBackup/BackupContracts.swift`.

## 1. 확정한 결정

1. **외장 매체가 기준.** 복원은 Mac DB 없이도 된다 — 매체의 매니페스트만으로 충분해야 한다. Mac DB(archive.sqlite v7, 표 추가만)는 기기 상태만: 프로필·대상(북마크·볼륨 UUID)·작업 기록·검사 요약·정리 작업·해시 캐시.
2. **객체 색인.** 실제 파일마다 고정 `objectID`. 세대 항목은 객체 id를 가리킨다. 이전 버전으로 밀어내기·복구·휴지통 정리는 객체 색인(`backup_manifest.json`의 `objects`) 한 줄만 바꾼다. 세대 파일(`generations/<순번>.json`)은 확정 뒤 바꾸지 않는다.
3. **매니페스트 쓰기(exFAT·FAT32는 원자적 덮어쓰기 rename이 보장되지 않음).** `.new`에 쓰고 fsync → 현재 파일을 `.bak`으로 → `.new`를 제자리로. 안에 `sequence`와 자기 checksum(checksum 칸을 비운 JSON의 SHA-256). 복구는 검증되는 것 중 가장 큰 sequence를 고른다.
4. **변경 판단은 원본끼리만.** 지금 원본 지문(크기·수정 시각 ns·dev:ino)과 매니페스트에 기록한 원본 지문을 비교한다. 대상의 수정 시각은 비교하지 않는다(FAT32 2초, exFAT 10ms). 대상 확인은 크기 + 기록된 SHA-256, 또는 다시 읽어 해시.
5. **데이터만 복사**(xattr·리소스 포크 없음 — FAT/exFAT에 `._*`가 쌓이지 않게). 모든 열거·검사에서 `BackupLayout.isIgnored`(`._*`, `.DS_Store`, `.Trashes`, `.Spotlight-V100`, `.fseventsd`, `.TemporaryItems`, 임시 `.nmbk-*`, `BackupMetadata`, `BackupJournal`)를 건너뛴다 — `.Trashes`를 빼지 않으면 휴지통으로 보낸 파일이 다음 검사에서 다시 중복으로 보인다.
6. **이름.** B4 폴더 경로 규칙(`BridgeFolder` — NFC·예약 이름·금지 문자·끝 점/공백·길이)을 기준으로 하되, 거부하지 않고 **바꾸고** 원래 이름을 매니페스트(`originalName`)에 남긴다. 겹침은 NFC 뒤 대소문자 무시로(세 파일시스템 모두 대소문자 무시 — APFS 기본 포함). FAT32 4GiB-1 한도는 `volumeMaximumFileSize`로 미리 검사.
7. **동기화.** `F_FULLFSYNC`(fskit 볼륨에서 실패할 수 있음) → 실패하면 `fsync`, 어느 쪽을 썼는지 기록. 닫은 뒤 다시 읽어 SHA-256 비교.
8. **대상 식별.** 루트 id 파일(`BackupMetadata/backup_root.json`의 `backupRootID`) + 볼륨 UUID. 이름이 같아도 루트 id가 다르면 진행하지 않는다. 비로컬·루트·내장 볼륨과 홈 폴더는 대상에서 뺀다. 원본·대상 겹침은 양쪽 `realpath`로 비교(보관 위치가 외장 매체에 있을 수 있다).
9. **작업 큐.** 백업·검사·정리·복원은 전용 큐(선반의 전역 `isWorking` 잠금을 쓰지 않음). DB `perform`/`transaction` 안에서 해시하지 않는다.

## 2. 매체의 폴더 구조

```
<백업 루트>/                          (사용자가 고른 폴더, 예: /Volumes/SSD/백업/NotchManager_Backup)
├── Collections/<모음>/<하위 모음>/…   모음 트리 그대로(파일은 깊은 쪽 하위 모음 한 곳에 — 상위·하위 모두 속한 파일)
├── Files/                             선택한 낱개 파일·실제 폴더(폴더는 하위 구조 그대로)
├── Versions/<세대 순번>_<날짜>/<논리 경로>   내용이 바뀌어 밀려난 이전 버전(Finder로 연다)
├── BackupMetadata/
│   ├── backup_root.json               루트 id
│   ├── backup_manifest.json (+ .bak)  객체 색인·세대 목록·모음·정리 이력
│   ├── generations/<순번>.json        세대별 논리 항목(확정 뒤 불변)
│   └── history/                       정리 작업 기록
└── BackupJournal/<작업 id>.jsonl      작업 저널(줄 단위 추가)
```

서로 관계없는 두 모음에 같은 파일이 있으면 각 모음 폴더에 따로 둔다(각 경로에서 바로 열린다 — 지시서 §8.3). 모든 경로를 채우는 검증된 사본이 이미 있으면 다시 복사하지 않는다.

## 3. 백업 한 파일의 순서(지시서 §8.4)

원본 확인 → 대상 확인 → 저널 시작 → `.nmbk-<id>.part` 생성 → 스트리밍 복사(1MiB, 동시에 SHA-256) → F_FULLFSYNC/fsync → 다시 읽어 SHA-256 비교 → 제자리 이름으로(이미 있으면: 매니페스트가 아는 객체면 `Versions/`로 밀어내고, 모르는 파일이면 건드리지 않고 새 이름) → 저널 기록. 매니페스트는 작업 끝(및 주기적 체크포인트)에 한 번 쓴다 — 파일마다 쓰지 않는다. 충돌·분리 뒤에는 저널로 매니페스트를 맞춘다.

## 4. 정리 모델(지시서 §10·§11)

- 관리형 백업: 같은 내용의 여러 사본은 의도된 모음별 사본 → 보호(PRESERVE_COLLECTION_STRUCTURE / PRESERVE_BACKUP_GENERATION). 안전 후보는 **매니페스트가 모르는 파일인데 같은 내용이 검증된 추적 객체로 남아 있는 것**.
- 관리 안 된 백업: 모두 REQUIRES_REVIEW. 수동 휴지통은 검사 루트 안(`.Trashes` 밖)에 검증된 다른 사본이 남을 때만, 실행 시점에 다시 해시.
- 공간: "예상 확보 공간"은 휴지통을 비우기 전까지 0. 휴지통으로 옮긴 논리 용량과 실제 여유 공간 변화를 따로 보인다.

## 5. 모듈과 담당 파일(`Notch_ManagementCore/SmartBackup/`)

| 모듈 | 파일 |
|---|---|
| 공통 계약 | `BackupContracts.swift` |
| 볼륨·대상·능력 검사·루트 id·겹침·이름 | `BackupVolumes.swift`, `BackupNames.swift` |
| 해시(캐시)·중복 분석 | `BackupHasher.swift`, `BackupDuplicates.swift` |
| DB(v7)·매니페스트·원본 스냅샷·엔진·저널·복구 | `BackupStore.swift`, `BackupManifestStore.swift`, `BackupSourceResolver.swift`, `BackupEngine.swift`, `BackupJournal.swift` |
| 기존 저장소 검사·의존성·정리 | `BackupAudit.swift`, `BackupCleanup.swift` |
| 복원 | `BackupRestore.swift` |
| 화면 | `Notch_Management/Views/SmartBackup/*`, `Managers/SmartBackup/*` |
