# Dust Observers — Real Runtime Signals

Dust 모니터링 대상 (범위):

- Claude Code (Terminal)
- Codex (Terminal)
- Workspace Restore
- Display Preparation
- Notch runtime events

> 범위 외(모니터링 안 함): Claude Desktop, ChatGPT Desktop, 일반 데스크톱 앱 프레즌스.

---

## 입력 경로 (Input paths)

### 1. Notch_Manager → stdio 브리지 (Workspace / Display)
Workspace Restore와 Display Preparation의 실신호는 Notch_Manager가 소유한
`RestoreViewModel`의 실제 상태에서 나온다. Notch가 `dust.event`(JSONL)를
`source: "workspace"` / `source: "display"`로 stdin에 보낸다.

- Workspace: `Restoring` / `Success` / `Error`, `workspaceContext.name`,
  `workspaceContext.failedItems`(실패 항목명) 포함.
- Display: `Planning`(preparing/waking) / `Success`(ready) / `Warning`(waiting display) /
  `Error`(failed), 메시지에 모니터 수 포함.

### 2. 파일 기반 이벤트 스트림 (Claude Code / Codex)
터미널 CLI는 훅/세션 로그를 JSONL 파일에 한 줄씩 append하면 Dust가 tail로 수신한다.

| 소스 | 기본 경로 | 환경변수 오버라이드 |
|---|---|---|
| Claude Code | `~/.dust/claude-events.jsonl` | `DUST_CLAUDE_EVENTS` |
| Codex | `~/.dust/codex-events.jsonl` | `DUST_CODEX_EVENTS` |

이벤트 객체는 옵저버 매퍼(`mapClaudeEvent` / `mapCodexEvent`)가 인식하는 형태:

```jsonl
{"event":"PreToolUse","sessionId":"abc","cwd":"/path/to/repo"}
{"event":"Stop","sessionId":"abc"}
```

#### Claude Code 훅 자동 설치 (권장)
`HookInstaller`가 `~/.claude/settings.json`에 Dust 훅을 **비파괴적·멱등**으로 병합한다(설치 전 백업 생성, 다른 훅/설정 보존, `# DUST_OBSERVER_HOOK` 마커로 식별·제거).

CLI:
```sh
npm run hooks:status      # 설치/가시성 상태(JSON)
npm run hooks:install     # ~/.claude/settings.json 에 Dust 훅 병합(백업 생성)
npm run hooks:uninstall   # Dust 훅만 제거
```
또는 Dust 아바타 **우클릭 → Settings**에서 상태 확인 및 Install/Uninstall.

설치 후 Claude Code를 재시작하면 `limited visibility` → `full visibility`로 전환된다.
설치되는 훅 이벤트: SessionStart, UserPromptSubmit, PreToolUse, PostToolUse, Stop, SubagentStop, Notification(승인 대기).

> 한계: 훅 command는 `$CLAUDE_SESSION_ID`가 노출될 때만 sessionId를 기록한다. 없으면 단일 글로벌 태스크로 집계된다(상태 전이는 정상 추적).

#### Codex (실제 세션 로그)
`DUST_CODEX_EVENTS`가 미지정이고 `~/.codex/sessions/`(또는 `DUST_CODEX_SESSIONS_DIR`)가 있으면, CodexObserver가 **가장 최근 세션 `.jsonl`을 직접 tail**한다(새 세션 생성 시 자동 전환). rollout 라인 `{type,payload}`은 `normalizeCodexRolloutLine`이 `event_msg:task_started` 형태로 평탄화해 매핑한다. 별도 설치 불필요.

### 3. 프로세스 프로브 (보조 신호, 가짜 idle 방지)
이벤트 스트림이 없을 때, CLI(`claude`/`codex`) 프로세스가 떠 있으면
`Monitoring · limited visibility`로 표시한다. **데스크톱 앱(`.app/`)은 제외**한다.
- 미실행 + 이벤트 없음 → `no signal` (정직한 무신호)
- 실행 중 + 상세 신호 없음 → `running · limited visibility`
- 절대 가짜 `idle`을 표시하지 않음.

오버라이드: `DUST_CLAUDE_PROCESS`, `DUST_CODEX_PROCESS` (pgrep 패턴).
