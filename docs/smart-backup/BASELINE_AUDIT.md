# v0.1.3 Build 7 — Phase 0 기준 감사 (2026-11-18)

## 1. 저장소 상태

| 항목 | 값 |
|---|---|
| 작업 폴더 | `/path/to/Notch_Manager` |
| 브랜치 | `feat/quota-latest-cli-windows` |
| HEAD | `29ffa91`(B6 게시 상태 커밋, 소스 `be25eaf`) |
| 작업 트리 | 깨끗함(미커밋 변경 없음), stash 1개 보존(`63b722f` quota WIP — 건드리지 않음) |
| 빌드 번호 | 6 → 7(`CURRENT_PROJECT_VERSION`), 버전 0.1.3 그대로 |
| 외장 매체 | 연결 없음(`/Volumes`에 Macintosh HD만) → USB 실기 NOT TESTED, 파일시스템 시험은 `hdiutil` 디스크 이미지(APFS·exFAT·FAT32) |

## 2. 기존 구성요소 분류

| 구성요소 | 판정 | 근거·메모 |
|---|---|---|
| 모음 모델(`collections`, `collection_members`, `parent_id` v5, `primary_collection_id` v4) | REUSE | DB 그룹 + 선택적 물리 폴더. 한 파일이 여러 모음에 속할 수 있음(다대다). 세부 모음 이름은 "상위 · 세부" 저장, `displayName`으로 세부 이름 |
| 중첩 모음 목록 UI(손자 모음이 목록에 안 보일 수 있음 — 코드 추정) | REPAIR(이번 범위 밖) | 백업 선택은 resolver가 `parent_id`를 깊이 제한 없이 따라가 영향 없음 |
| 선반의 실제 폴더(`is_directory=1` 레코드) | EXTEND | 분석·보관 계획은 건너뜀 → 백업은 resolver가 재귀로 |
| 스트리밍 해시 `ArchiveHashing.sha256(of:cancelled:)` | REUSE | 1MiB·취소 지원. `BridgeChecksum`은 중복(취소 없음) |
| 기존 `file_records.sha256` 캐시 | REPAIR 대상(이번엔 쓰지 않음) | 유효 키(크기·mtime·식별자) 없이 COALESCE로 한 번만 저장 → 백업은 v7 `backup_hash_cache`(경로+크기+mtime ns+dev:ino) |
| 완전 중복 계획 `ArchiveDuplicateDetector.exactPlan` | 패턴 REUSE | 보관 레코드 전용(Auto-Review) — 바꾸지 않음. 경로 기반 통합 엔진은 NEW(`BackupDuplicates.swift`) |
| `ArchiveMover` 저널·복구·결함 주입 | 패턴 REUSE | 이동 전용(원본 삭제) → 백업 엔진·저널은 NEW |
| `ArchiveFileSystem`(정적 enum) | REUSE 일부 | 테스트용 FS 프로토콜 아님 → 백업은 결함 주입(`BackupFaults`)으로 |
| 휴지통 | NEW(Core) | Core에 휴지통 경로 없음(격리 최종 삭제는 영구 삭제) → `BackupTrash` 주입 |
| 스키마 마이그레이션(v6, VACUUM INTO 백업) | EXTEND | v7은 표 추가만. B6 이하가 v7 DB를 열면 `guard version < current`로 그대로 동작 |
| `SmartArchiveController` 작업 큐·`isWorking` 전역 잠금 | 참고 | 백업은 전용 큐 |
| 선반 UI(`TrayMode` inbox·collections·history, `TraySheet`, Auto-Review 독립 창) | EXTEND | `TrayMode.backup` + Smart Backup 독립 창 |
| 볼륨 판별(`ArchiveVolumes`) | EXTEND | 이동식·형식·최대 파일 크기·루트 id는 NEW(`BackupVolumes.swift`) |
| 워크스페이스 `RestoreEngine`, NotchBridge 등록 export | OUT OF SCOPE | 백업 복원과 무관 |
| Android·Windows NotchBridge | OUT OF SCOPE(미변경) | 회귀 시험만 |

## 3. 실측(디스크 이미지, 이 Mac)

| 항목 | APFS | exFAT | FAT32 |
|---|---|---|---|
| removable/ejectable/internal | true/true/false | true/true/false | true/true/false |
| 볼륨 UUID | 있음 | 합성 | 합성(재포맷 시 바뀜) |
| 최대 파일 크기 | 매우 큼 | 매우 큼 | 4,294,967,295 |
| 배타 rename 지원 보고 | true | false | false |
| `trashItem` | `.Trashes/501` | `.Trashes/501` | `.Trashes/501` |
| xattr | 됨 | AppleDouble | AppleDouble |
