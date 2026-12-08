# Windows ↔ Mac QA (v0.1.3 Build 1)

검증 경계를 먼저 밝힌다.
- **[호스트]**: 이 Mac(macOS 27, Apple Silicon) 안에서 실제 Mac Swift 엔진(Core NotchBridge 소스로 만든 하네스), 실제 Mac helper 바이너리, 자체 Relay 서버, Windows Agent 코어(macOS 빌드)를 127.0.0.1로 연결해 시험했다. Windows OS·실제 LAN·실제 NAT·인터넷 경로를 증명하지 않는다.
- **Windows 실기**: Windows 실행 파일·설치 프로그램은 이 Mac에서 교차 빌드했다(unsigned). Windows PC에서는 실행하지 않았다 → **UNVERIFIED**. 사용자 실기 확인 순서는 §6에 있다.
- **외부망**: 운영 Relay 서버가 없다 → **BLOCKED**.

## 1. 자동 시험 목록

| 묶음 | 위치 | 내용 |
|---|---|---|
| Signaling 형식 | `nb-signal-proto` | 태그·필수/선택 필드·검증기·모르는 메시지 거부 |
| Relay 상태 기계 | `NotchBridge_Relay/tests/hub_tests.rs` | hello 필수·버전·접근 키, room 2인·같은 기기 재접속 대체, 비회원 주입 차단, TURN 자격 조건, 코드 1회·만료, 끊김 알림, 형식·한도 |
| 봉인·백오프·URL | `nb-remote` 단위 | 유도값 안정성, 방향·room·키·변조 거부, 키 Debug 숨김, 지수 백오프+지터, 평문 ws는 루프백만 |
| 페어링 | `nb-remote/tests/pairing_tests.rs` | 같은 K·SAS, 틀린 코드 실패(기기 정보 비노출), 한쪽 거부 → 양쪽 실패, 자기 자신 거부, 잘못된 입력 |
| 원격 E2E [호스트] | `nb-remote/tests/remote_e2e.rs` | 코드 페어링 → 직접 P2P 터널 양방향 SHA, 강제 TURN(서버가 본 바이트에 평문 표식 0건), 폐기 통지·포트 닫힘, 틀린 코드·재사용 불가, 서버 미설정 → 원격 꺼짐 |
| LocalSend 엔진 | `nb-localsend` 단위 | DTO(Mac JSON), 파일 이름(경로 조작·Windows 예약어·끝 점·스트림·한글·255바이트), 상태 머신(Mac 계약), 기록 재시작 복원, 신뢰 해제 유지, 사설 LAN 분류 |
| Rust ↔ Mac Swift [호스트] | `nb-localsend/tests/swift_interop.rs` | Rust 인증서가 Mac 프로필 검사 통과·같은 지문 규칙, Windows→Mac(한글 파일명 3MB SHA·COPY), Mac→Windows(승인 창·SHA·staging 잔여 없음), 해제 후 거부 |
| 전체 경로 [호스트] | `NotchBridge_Windows/tests/full_stack.rs` | 실제 `notchbridge-remote` 바이너리(JSON 줄) + Swift 엔진 ↔ Windows 코어: 코드 페어링·양쪽 승인, Windows→Mac `remote-direct`, Mac→Windows(페어링된 같은 신원, 신뢰 기기·원격 표시, 받는 폴더), Windows 해제 → Mac에 폐기 통지 → 해제 기기로 송신 거부, 강제 TURN `remote-relay` |
| Windows 코어 | `NotchBridge_Windows` 단위 | 신원 유지·키 저장·설정, 읽을 수 없는 신원 보존, 단일 실행 잠금, UiState 반영, IPC 전송 형식(모르는 명령 거부)·토큰 비교 |
| Windows Agent IPC | `NotchBridge_Windows/tests/ipc_agent.rs` | 다음을 확인한다(트레이 없는 Agent):<br>· 틀린 토큰은 무응답으로 끊김, 구독하면 상태가 옴<br>· 열린 창으로 Show(파일 포함) 전달, 기기 미선택 보내기는 `choose_device`<br>· 설정 저장·즉시 반영·다시 시작 필요 판정, 접근 키는 "설정됨"만 노출<br>· 서버 없이 등록하면 실패 상태<br>· 종료하면 창에 `quit`, `ipc.json` 삭제, 낡은 파일 무효<br>· 다시 시작은 창을 닫지 않음<br>· 상태 조회(Send To 대기)는 창으로 세지 않아 Show가 새 창을 띄움 |
| Windows GUI 순수 로직 | `NotchBridge.exe` 단위 | `--files` 인수 분리, `\\?\` 경로 표시, 오류 코드 → 한국어, 아이콘 그림(가운데 불투명·모서리 투명) |
| 배포 키트 인증서 고정 | `nb-remote/tests/tls_pin.rs` | 배포 키트와 같은 openssl 명령으로 만든 EC 인증서로 wss relay를 띄운다. 고정값(소문자·대문자 콜론 표기)이 맞으면 접속, 틀리거나 없으면 거부 |
| Mac Core | `NotchBridgeRemoteCoreTests.swift` | 받기 게이트 규칙, 사설 LAN 분류, 이전 신뢰 파일(Galaxy) 호환, 해제 유지·주소 미갱신·다시 신뢰, helper 이벤트·명령 계약(키는 로그 이름에 없음), 원격 후보 규칙, 루프백 미신뢰 거부(승인 창·기록 없음)·루프백 register 미기록, 해제 기기 거부(QA 루프백 승인 켜도), 원격 후보로 송신·경로 기록 |
| Mac 앱 | `NotchBridgeRemoteAppTests.swift` | 서버 미설정 → helper 미실행, ready → start(포트·지문)·peers, 페어링 표시·paired → 신뢰(windows)·키체인 키·peers, peer → 원격 후보, 상대 폐기 → 해제·키 비움·후보 제거·콜백, 이 Mac 해제 → revoke, helper 비정상 종료 → 재시작(detach 후 없음), 서버 설정 저장·끄기·접근 키 위치, 실패 문구·줄 읽기, 기기 행 아이콘·경로 문구 |
| 릴리스 | `scripts/tests/test_windows_release.py` | Windows 도구 없음 → 빌드 전 69(작업 폴더·dist 불변), 사용법·기본 모드 유지, Windows 게시 금지, manifest 플랫폼별 서명(이메일 없음)·helper 해시·Cargo 소스 dirty 추적·Windows 항목 정직성 |

명령: `NotchBridge_Shared/interop/run-host-tests.sh`(Rust 전체 + 하네스·helper 빌드), `npm run test:core`, `npm test`, `python3 -m unittest discover -s scripts/tests`.

## 2. 지시서 §13 대비

| 항목 | 상태 |
|---|---|
| Discovery·등록·페어링·지문 확인·해제 | [자동] LAN 탐색 메시지 형식은 기존 시험, 멀티캐스트 실제 수신은 UNVERIFIED(Windows) |
| Local·Remote 연결·준비·전송·취소·재시도·TLS 실패·체크섬 실패 | [자동] 취소·재시도·TLS 실패·422는 Mac 기존 시험, 원격은 [호스트] |
| Windows: 설치·첫 실행·트레이·로그인 시작·탐색기·알림·재설치·제거·설정 유지 | 구현·교차 빌드 완료(트레이·창·Send To·설치 프로그램). 설정 유지와 IPC 계약은 [자동]. Windows 실행은 **UNVERIFIED**(§6 체크리스트) |
| 다른 서브넷·NAT·원격 직접·중계 대체·IP·Wi-Fi 변경·끊김·복구·잠자기·인증 만료 | 원격 직접·중계는 [호스트](루프백 host·relay 후보만). **srflx·NAT 통과는 한 번도 실행되지 않음** → UNVERIFIED. 망 전환·잠자기 UNVERIFIED. TURN 자격 만료는 단위 시험 |
| 같은 이름·유니코드·한글·긴 경로·큰 파일·여러 파일·폴더·공간 부족·권한·잠김·중단·확정 중 충돌 | 같은 이름·한글·긴 이름·여러 파일·폴더·큰 파일 [호스트]. 공간 부족은 사전 검사 코드만(시험 없음). Windows 권한·파일 잠김·긴 경로 UNVERIFIED. 중단은 크기 초과·끊김 시험 |
| 회귀: Mac↔Android·Smart File Tray·모음·보관·Auto-Review·격리·노치 UI·릴리스 노트·설정·설치 잠금 | §5 |

## 3. Journey A–D (지시서 §14)

| Journey | 경로 | 상태 | 근거 |
|---|---|---|---|
| A MacBook → Windows PC(같은 LAN) | LAN | **UNVERIFIED** | 실행 파일은 있지만 Windows에서 실행하지 않음. 같은 계약을 [호스트]에서 확인(Mac Swift → Rust) |
| B Windows PC → MacBook(같은 LAN) | LAN | **UNVERIFIED** | 〃 (Rust → Mac Swift) |
| C MacBook(집) → Windows(다른 망) | 원격 | **BLOCKED** | 운영 Relay 없음(배포 키트는 준비, 미배포). [호스트]에서 원격 경로 Mac→Windows 확인 |
| D Windows(다른 망) → MacBook | 원격 | **BLOCKED** | 〃 Windows→Mac |
| Galaxy S25 Ultra ↔ MacBook | LAN | **UNVERIFIED**(이번 차수 실기 없음) | Android 소스 변경 없음. Mac 쪽 변경(게이트·경로 선택)은 Core 시험으로 Galaxy 첫 연결 승인 창 유지 확인 |

## 4. 측정 (§14.4) — 이 Mac 루프백 [호스트], 릴리스 빌드

| 경로 | 데이터 | 시간·처리량 | SHA-256 | CPU(송신 쪽 시험 프로세스) |
|---|---|---|---|---|
| LAN 직접: Windows 엔진 → Mac Swift 엔진 | 200MB | 0.7초 · 301.5MB/s | 일치 | 0.5초 |
| 〃 | 1GB | 3.2초 · 323.7MB/s | 일치 | 2.3초 |
| 원격 P2P(다중화 터널, host 후보) | 200MB | 5.5초 · 36.3MB/s | 일치 | 9.3초(Windows 코어+Mac Agent) |
| 〃 | 1GB | 15.6초 · 65.5MB/s | 일치 | 25.2초 |
| 원격 강제 TURN(자체 서버, 다중화 터널) | 200MB | 14.9초 · 13.4MB/s | 일치 | 10.0초 |
| LAN 여러 파일 | 100개(폴더 계층·한글·600바이트+ 이름·다른 폴더의 같은 이름·순환 링크) | 0.4초 | 100개 모두 일치, 같은 이름 "(1)", 링크 미추적 | — |

- 연결마다 채널을 쓰던 첫 설계는 1GB 131MB/s였다. 다중화 터널(채널 하나)로 바꾼 뒤 약 절반이 됐다(프레임 복사·단일 채널). 간헐 실패를 없애려고 처리량을 양보했다. 실제 인터넷 업로드(수~수십 MB/s)보다는 높다.
- 반복성: 다중화 전환 뒤 전체 경로 시험 20회 중 1회 실패가 남았다(강제 TURN). 원인은 루프백 시험 구성이다. TURN 서버가 127.0.0.1에 있는데 ICE가 LAN 주소를 기준으로 보내려다 `Can't assign requested address`가 났다. 직접 경로는 전환 뒤 실패 0회(36회).
- 탐색 시간·연결 시간: 원격 링크 성립(P2P)은 1초 안팎, 강제 TURN은 채널 개방까지 약 7초(spike 측정)였다. 실제 망 값은 UNVERIFIED다.
- 실제 인터넷 처리량은 회선 업로드 속도가 결정한다. 위 값은 엔진·터널의 상한이다.
- 메모리·성공률·재시도·망 장애 복구의 실측 없음 → UNVERIFIED.
- 측정 명령: `NB_PERF=1 [NB_PERF_MB=200,1024] cargo test -p notchbridge-windows --release --test perf_measure -- --nocapture`(`NB_PERF_TUNNEL_MB`, `NB_PERF_RELAY=1`).

## 5. 회귀

결과 수치는 `RELEASE_QUALIFICATION.md` Gate I에 적는다.

## 6. 사용자 실기 확인 순서(Windows PC)

준비:
- Mac에는 v0.1.3_B1 후보 앱을 둔다.
- Windows에는 `…_Setup.exe`를 둔다.
- 결과는 단계마다 PASS/FAIL로 적고, FAIL이면 `%LOCALAPPDATA%\NotchBridge\logs\agent.log`, `window.log`, `selftest.txt`를 함께 남긴다. 비밀은 들어 있지 않다.

**회사 PC 규칙**
- 실행 차단(SmartScreen 정책·AppLocker·EDR), 방화벽 허용 불가, UDP·도메인 차단은 **우회하지 않는다.**
- 이런 경우는 `POLICY_BLOCKED`로 기록하고 거기서 멈춘다.

| # | 단계 | 기대 결과 |
|---|---|---|
| A1 | 설치 프로그램 실행 | SmartScreen 경고가 뜰 수 있다(unsigned). 관리자 권한을 묻지 않는다. 구성 요소 기본값: 시작 메뉴·보내기 켬, 자동 시작·바탕 화면 끔 |
| A2 | 마지막 화면 "NotchBridge 시작" | 트레이 아이콘(회색)과 창이 열린다. 한글이 네모로 깨지지 않는다 |
| A3 | 트레이 › 자가 진단 | 데이터 폴더·받는 폴더·DPAPI·포트 PASS. 원격 서버는 "미설정"이다 |
| A4 | 같은 Wi-Fi: Mac 기기 목록에서 Windows 지문 확인 → 신뢰. Windows 창 › 기기 › 같은 네트워크의 Mac → 신뢰… | 양쪽 지문이 일치한다. Windows 기기 목록에 Mac이 "연결됨 · 같은 네트워크"로 보인다 |
| A5 | Mac → Windows 파일 보내기(Journey A) | Windows에 확인 창이 맨 앞에 뜨고, 창이 열려 있으면 띠도 뜬다. 받기 → `다운로드\NotchBridge`에 저장된다. 기록이 "완료"가 된다. 방화벽 확인 창이 뜨면 개인 네트워크만 허용한다(회사 PC에서 허용할 수 없으면 POLICY_BLOCKED) |
| A6 | 탐색기 › 파일 오른쪽 클릭 › 보내기 › NotchBridge (Mac으로 보내기)(Journey B) | 신뢰한 Mac이 하나면 바로 보내고 창 '기록'이 열린다. Mac에서 받기 승인 → 파일 트레이에 들어간다. 원본은 그대로다 |
| A7 | 창에 파일 2개를 끌어다 놓기 → 보내기 | 보내기 화면에 목록이 생기고 전송된다 |
| A8 | Agent 종료 상태에서 보내기 메뉴 사용(콜드 스타트) | Agent가 떠서 최대 15초 기다린 뒤 보낸다. 실패하면 "상대 기기가 응답하지 않습니다"가 뜬다 |
| A9 | 트레이 › 종료 → 시작 메뉴 NotchBridge | 열린 창도 닫힌다. 다시 실행하면 같은 지문이고 신뢰 기기가 유지된다 |
| A10 | 창 › 설정 › 자동 시작 켜기 → 로그아웃·로그인 | 트레이에만 뜨고 창은 열리지 않는다(`--background`) |
| A11 | 설치 프로그램 다시 실행(업그레이드) | 실행 중 Agent가 끝나고 덮어쓴다. `install.log`에 "파일 복사 완료"가 남고, 설정·신뢰가 유지된다 |
| A12 | 설정 › 앱 › 제거(데이터 지우기 "아니요") | 프로그램·바로 가기·보내기 항목이 사라진다. `%LOCALAPPDATA%\NotchBridge`와 받은 파일은 남는다 |
| C1~C4 | (원격 서버를 배포한 경우) 양쪽에 서버·인증서 고정값·접근 키 → Windows "지금 다시 시작" → 등록 코드 → 확인 코드 대조·양쪽 승인 → 다른 망(휴대폰 핫스팟 등)에서 양방향 전송(Journey C·D) | 기기 행 경로가 "원격 · P2P 직접" 또는 "원격 · 암호화 중계"로 보인다. 해제하면 반대쪽에서도 해제된다 |
