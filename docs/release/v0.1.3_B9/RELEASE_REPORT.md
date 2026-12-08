# v0.1.3 Build 9 — 릴리스 상태: 게시 전(BLOCKED)

| 항목 | 상태 |
|---|---|
| 버전 | 0.1.3 · Build 9(`project.pbxproj`) · 선반 DB v8 |
| 소스 | 커밋 전(작업 트리) — 기준 `1f02138` |
| Clean Build · 서명 | 하지 않음 |
| dist | 없음(`dist/v0.1.3_B8` 그대로) |
| Android | 변경 없음 — B8 APK(versionCode 8) 그대로 호환 |
| Windows | 변경 있음 — 다시 빌드 필요 |

## 게시 절차(승인 뒤)
1. 커밋 → 푸시.
2. Windows 러너: `ci.yml` 수동 실행(`windows=true`) — 창 검사·Agent 감시 단계 확인.
3. `Notch_Management/make_app.sh`(macOS + Windows, Android는 이전 게시본) → `dist/v0.1.3_B9/`.
   지시서의 `dist/releases/…` 구조 대신 저장소 규칙(2026-11-13 결정: `dist/v<버전>_B<빌드>/`)과 검증된 스크립트를 따른다.
4. `verify_release.py`로 산출물 재검증, SHA-256·manifest 기록.
5. Mac 설치(설치 전 CDHash·DB 버전 확인, v7-backup 생성 확인) → `GUI_QA.md` 순서로 실기.
6. Windows PC에 B9 설치 → `WINDOWS_WINDOW_RCA.md`의 실기 확인.
