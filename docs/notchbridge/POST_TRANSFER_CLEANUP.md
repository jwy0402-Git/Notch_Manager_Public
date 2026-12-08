# 보낸 원본 정리 (Safe Post-Transfer File Cleanup) — v0.1.3 Build 3

지시서 §3·§6. 플랫폼별 세부는 `WINDOWS_RECYCLE_BIN.md`·`ANDROID_TRASH_SUPPORT.md`.

## 1. 사용자가 고르는 세 가지(서로 다른 버튼·다른 확인 창)

| 동작 | 하는 일 | 하지 않는 일 |
|---|---|---|
| 원본 휴지통으로 | **이 기기의** 보낸 원본을 OS 휴지통으로 옮긴다 | 받은 기기의 파일·전송 기록을 건드리지 않음, 영구 삭제하지 않음 |
| 기록 삭제 | 전송 기록만 지운다 | 원본·받은 파일을 건드리지 않음, 진행 중 기록은 지우지 않음 |
| 취소 | 아무것도 바꾸지 않음 | — |

상대 기기에는 어떤 삭제·수정 요청도 보내지 않는다(원격 삭제 API 없음).

## 2. 자격(실행 직전에 다시 확인)

1. 보낸 기록이 `COMPLETED`
2. **그 파일의 받는 쪽 확인** — 밀어 넣기: 업로드에 200(NotchBridge 수신기는 크기·SHA-256 확인 뒤 200), 가져가기: 가져간 쪽이 확정을 알림(`done ok`).
   Windows 엔진은 수신기가 건너뛴 파일·204(받을 파일 없음)를 확인 없음으로 남긴다(이전에는 이런 경우도 기록이 `COMPLETED`였다 — REPAIR).
3. 전송 당시 SHA-256·수정 시각(Windows는 파일 식별자도)이 기록에 있음 — **이전 버전 기록은 증거가 없어 "전송 완료 확인 불가", 보완하지 않음**
4. 원본이 있고 접근 가능, 같은 원본을 보내는 중·대기 중이 아님, 같은 파일을 정리 중이 아님
5. 원본이 보낸 때와 같음 — 크기·수정 시각(·파일 식별자) → 실행 직전 SHA-256 재계산(Windows 항상, Android는 읽을 수 있을 때)
6. 휴지통을 쓸 수 있는 위치
7. 사용자 확인(앱 확인 창) — Android는 시스템 휴지통 창에서 한 번 더

파일 이름으로 다른 파일을 찾지 않는다. 기록에 남은 경로·URI의 항목이 위 조건을 모두 만족할 때만 옮긴다.

## 3. 데이터 모델(LocalSourceReference)

| 지시서 필드 | Windows(Rust `TransferFile`) | Android(Kotlin `TransferRecord`) |
|---|---|---|
| source_record_id / transfer_item_id | 기록 id + 파일 순번 | 기록 id(파일 1개 = 기록 1개) |
| original_path / platform_file_reference | `path`, `file_id`(볼륨 일련번호:파일 인덱스) | `location`(공유 URI), `trashUri`(MediaStore URI), `sourceKind` |
| file_size_at_transfer | `size`(해시 직전 실측) | `size` |
| modified_at_transfer | `modified_ns` | `sourceModifiedMillis` |
| checksum_at_transfer | `sha256` | `sha256` |
| transfer_completed_at | `completed_at` | `completedAt` |
| receiver_acknowledged | `acknowledged` | `acknowledged` |
| verification_status | 받는 쪽 확인(200·done) | 받는 쪽 확인 + `cleanup.identity`(VERIFIED·SYSTEM_PREVIEW) |
| cleanup_state | `cleanup.state` | `cleanup.state` |

새 필드는 모두 기본값이 있어 이전 기록 파일을 그대로 읽는다(이전 기록 = 정리 대상 아님).

## 4. 상태와 감사 기록

상태: `NOT_REQUESTED · ELIGIBLE · CONFIRMATION_REQUIRED · TRASHING · TRASHED · UNSUPPORTED · SOURCE_CHANGED · SOURCE_MISSING · PERMISSION_DENIED · FAILED`.
전송 상태와 따로 둔다 — `TRASHED`여도 기록은 `COMPLETED`이고 "전송 완료 · 원본 휴지통 이동됨"으로 보인다.

감사 기록(`cleanup`): 작업 id(16 hex), 사용자 확인 여부, 요청·완료 시각, 결과, 오류 코드. 경로·비밀은 넣지 않는다(대상은 기록 id로 가리킴).
로그에는 기록 id 앞 8자·파일 순번·상태만 남긴다.

재시작: 기록 파일에 그대로 남는다. 정리 도중 앱이 끝나 `TRASHING`으로 남은 항목은 다시 켤 때 `FAILED(INTERRUPTED)`로 바꾸고, 다음 판정이 실제 파일 상태를 다시 본다.

## 5. 코드 위치

- 엔진(Windows): `NotchBridge_Shared/nb-localsend/src/cleanup.rs`(판정·실행·기록만 삭제), `source.rs`(원본 신원), `send.rs`(신원·확인 기록), `transfer.rs`(모델·재시작 복구)
- Windows 휴지통: `NotchBridge_Windows/src/trash.rs`, IPC `CleanupPreview·CleanupExecute·RemoveHistory·Reveal`, 화면 `src/gui/history.rs`
- Android: `core/cleanup/Cleanup.kt`(판정), `cleanup/TrashController.kt`(MediaStore 휴지통), `send/SendController.kt`(원본 종류·근거 기록), `ui/CleanupUi.kt`·`MainActivity.kt`(화면), `core/store/Stores.kt`(모델·기록 삭제·재시작 복구)

## 6. 시험

- Rust `nb-localsend/tests/cleanup.rs` 6건(실제 두 엔진 전송 뒤): 근거 기록·휴지통 이동·받은 쪽 그대로·재실행 = 이미 이동, 변경·없음·미지원·부분 실패, 크기·시각이 같고 내용만 다른 원본(SHA-256으로 잡음), 기록만 삭제·재시작 유지, 같은 원본 대기 중 보호, 이전 기록·받은 기록 비대상. macOS와 Windows 러너에서 통과.
- Windows 러너 실제 휴지통 시험(`trash.rs`), Android 단위 시험(`CleanupAndOutboxTest`), 에뮬레이터 화면 흐름 — 각 문서와 `BUILD3_TEST_REPORT.md`.
