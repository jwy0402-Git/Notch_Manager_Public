# 릴리스 보고 (v0.1.3 B11)

## 상태: 게시·Mac 설치 완료(2026-11-23) — 푸시·Windows 러너·Galaxy 설치·실기는 남음

| 산출물(`dist/v0.1.3_B11/`) | 상태 |
|---|---|
| `NotchManager_macOS/NotchManager_v0.1.3_B11.zip` | 게시 · 검증 통과(SHA-256 = manifest) · Mac 설치(3ad47831 → 2267e920, DB v8, 기록 수 그대로, integrity ok) |
| `Android_NotchBridge/NotchBridge_Android_v0.1.3_B11.apk`(versionCode 11) | 이번에 새로 빌드 · 서명 유효(v2, 인증서 F8DC7C1C… — 이전과 같음 → 올려 설치 가능) · **Galaxy 설치 안 함**(케이블 미연결) |
| `Windows_NotchBridge/NotchBridge_Windows_v0.1.3_B11.exe` | 게시 · 자체 서명 유효 · **Windows에서 실행해 보지 않음** |
| `release_manifest.json` · `checksums.sha256` | 5개 파일 일치 |

- 커밋 `cd79a06`. **푸시하지 못했다** — 작업 네트워크에서 GitHub가 TLS 단계에서 시간 초과(다른 사이트는 정상). 그래서 **Windows 러너도 돌리지 못했다**: 알림·작업 표시줄·레지스트리 코드는 Mac의 Windows 대상 컴파일로만 확인했다.
- 이전 `dist/v0.1.3_B10`은 `dist/old/v0.1.3_B10`으로 옮겨졌다(지우지 않음). dist 위치는 저장소 규칙을 따른다(지시서의 `dist/releases/`가 아니다).
- Finder 서비스 등록: 설치본만(백업 사본의 지연 해제가 동작함).

## 영역별 판정

| 영역 | 판정 |
|---|---|
| Text Messaging | CONDITIONAL — 엔진·화면 구현, 자동 시험 통과, 실기 없음 |
| Galaxy ↔ Windows USB | NOT TESTED(경로 표기만 구현) |
| Galaxy ↔ Mac USB | UNSUPPORTED(2026-11-23 실기 확인 — Galaxy 테더링이 RNDIS, macOS에 드라이버 없음). Galaxy 설치: versionCode 7 → 11 올려 설치 완료 |
| Mac ↔ Windows USB | NOT TESTED / 지원 여부 미확인 |
| Windows UI/UX | CONDITIONAL — 감사 항목 수리·자동 화면 시험, 실기 없음 |
| Android UI/UX | CONDITIONAL — 구현·컴파일, 화면 확인 없음 |
| GUI Stability | CONDITIONAL — 규칙 시험, 실기 없음 |
| Data Integrity | PASS(자동) |
| Regression | PASS(자동) |
| Artifact Verification | PASS(게시 검증 4항목) · 설치 업그레이드는 Mac만 확인 |

**전체: CONDITIONAL PASS가 아니라 "구현 완료 · 실기 검증 전"이다.** P0 수용 기준(실제 기기 사이 텍스트 양방향, USB 실기, Before/After 화면, 3개 플랫폼 Clean Build·서명·게시)이 채워지지 않았다.
