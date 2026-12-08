# NotchBridge for Windows — 창이 열리지 않던 문제 (v0.1.3 B9)

## 증상
Windows 11 PC에서 트레이 아이콘은 뜨는데 "NotchBridge 열기"를 눌러도 창이 나타나지 않음. 자가 진단은 모두 통과.

## 원인(실기 감사로 확인 — Intel Iris Xe, 그래픽 드라이버 2021-08-06)
- 창 프로세스(`NotchBridge.exe --window`)가 시작 약 2초 안에 `igvk64.dll`(Intel Vulkan 드라이버) 안에서 `0xC0000005`로 죽었다. Windows 이벤트 로그에 같은 서명 15건(B6 5건 · B8 10건), 재현 9회 중 8회.
- `WGPU_BACKEND=dx12` 또는 `--glow`로는 창이 떴다(대조 실험 각 1회, 사용자 확인 1회).
- 코드: `window.rs` `options()`가 wgpu 백엔드를 정하지 않아 eframe 기본값(`Backends::PRIMARY | GL` = Vulkan·DX12·GL)을 모두 초기화했다. `Cargo.toml` 주석의 의도는 "DX12 우선"이었다.
- OpenGL 재시도는 `eframe::run_native`가 오류를 **돌려줄 때만** 동작했다. 드라이버 안의 네이티브 크래시는 프로세스가 통째로 죽어 그 코드에 닿지 않는다.
- Agent는 창 프로세스를 띄우기만 하고 지켜보지 않았다 → 안내 없음.
- 자가 진단은 창을 검사하지 않았다 → 모두 통과.
- 로그: 실행 파일 크레이트 이름이 `NotchBridge`(대문자)인데 필터가 소문자 접두사만 봐서 창 쪽 INFO가 전부 빠졌다.
- CI는 단위 시험만 돌렸고, 러너(GPU 없음 · Vulkan 드라이버 없음)에서는 이 경로가 재현되지 않는다.

## 수정
| | 파일 |
|---|---|
| Windows에서 wgpu 백엔드 = DX12만(`WGPU_BACKEND`는 그대로 따름) | `gui/window.rs` `backends` · `wgpu_options` |
| Agent가 창 프로세스 종료 코드를 감시: 시작 20초 안 비정상 종료 → OpenGL로 1회 재시도, 그래도 실패 → 종료 코드·로그 위치 안내 | `window_guard.rs`(판단) · `gui/launcher.rs`(프로세스) |
| OpenGL로 버틴 PC는 이 빌드 동안 OpenGL부터 연다(`window-renderer.txt`, 빌드가 바뀌면 다시 DX12부터) | `window_guard.rs` |
| 시작 중 "열기"를 여러 번 눌러도 창을 하나만 띄운다 | `gui/launcher.rs` |
| 자가 진단 "창 표시(그래픽)": 창을 실제로 띄워 첫 화면을 그리게 해 본다(`--window --probe`) | `gui/launcher.rs` · `selftest.rs` |
| 로그 필터 수정 + 창 시작·그래픽 장치·종료 코드 기록 | `logfile.rs` · `main.rs` · `window.rs` |
| CI: 창 검사(종료 코드 0 · DX12)와 결함 주입으로 Agent 재시도 확인 | `.github/workflows/ci.yml` |
| 설치 안내 문서 갱신 | `docs/notchbridge/WINDOWS_AGENT_SETUP.md` |

결함 주입: `NOTCHBRIDGE_FAULT=window-crash`(기본 렌더러만) · `window-crash-all`(OpenGL도) — 창 프로세스가 접근 위반 코드로 끝난다.

## 검증
- 단위 시험: 정책(재시도·보고·기억) 7 · 백엔드 선택 1 · 로그 필터 1 — 통과.
- Mac 개발 빌드: `--window devices --probe` 종료 코드 0, `window-probe.txt` 기록, `window.log`에 시작·장치 줄. 결함 주입 시 0이 아닌 코드로 종료.
- **Windows 러너: 실행하지 않음(push 승인 필요).** Agent 감시·재시도의 실제 Windows 동작은 미확인.
- **문제가 난 PC: 미확인.** B9 설치 뒤 (1) 그대로 창이 뜨는지 (2) `WGPU_BACKEND=vulkan`으로 크래시를 강제했을 때 OpenGL로 다시 열리는지 확인이 필요하다. 확인 전에는 그래픽 드라이버를 업데이트하지 않는 것이 좋다(유일한 재현 환경).

## 남은 위험
- DX12 경로는 그 PC에서 2회(감사 1 · 사용자 1) 성공만 확인됐다.
- DX12를 쓸 수 없는 PC는 OpenGL로 간다(Vulkan은 쓰지 않음).
- 자체 서명에 따른 SmartScreen 경고는 그대로다.
