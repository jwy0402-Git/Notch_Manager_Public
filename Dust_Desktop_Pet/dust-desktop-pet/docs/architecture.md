# Dust_Desktop_Pet Architecture

Dust_Desktop_Pet is the desktop avatar and runtime observer companion for Notch_Manager.
It runs as a hybrid Electron companion owned by the Swift app.

```text
Notch_Manager
  DustCompanionController
  DustBridgeClient
      |
      | JSONL stdio dust.event
      v
Dust Electron Companion
  DustCore
    DustStateMachine
      DustTaskTimeline
    DustContextRouter
      ClaudeTaskLocator
      CodexTaskLocator
    DustActionRouter
    DustAnimationResolver
    DustAvatarWindow
    DustBubbleSystem
    DustHUD
    ClaudeObserver
    CodexObserver
    WorkspaceObserver
    DisplayObserver
```

## Boundary

Notch_Manager owns app lifecycle, voice events, memory state, workspace restore, and display preparation events.
Dust owns avatar rendering, runtime state aggregation, task timeline aggregation, observer mapping, HUD rows, transient bubbles, and action request routing.
Notch_Manager owns privileged execution for app/window activation, panel navigation, retries, and source reveal.

`DustContextRouter` sits between HUD/bubble actions and `DustActionRouter`.
It resolves the clicked notification back to the best known task, Claude/Codex session, workspace item, or display context before the action leaves the Electron companion.

## Bridge Message

```json
{
  "type": "dust.event",
  "source": "notch",
  "state": "Executing",
  "message": "Automation command executing",
  "severity": "info",
  "taskId": "restore:latest",
  "sessionId": "session-123",
  "workspaceId": "workspace-main",
  "phase": "Restore",
  "blocking": false,
  "completed": false,
  "ttlMs": 2500,
  "timestamp": 1781299200000,
  "actions": [
    {
      "type": "openPanel",
      "label": "Open Restore Panel",
      "panel": "workspaceRestore"
    }
  ]
}
```

`ttlMs: null` or an omitted `ttlMs` keeps the event active until replaced or cleared.
Task-aware events may include `focus` and `workspaceContext`:

```json
{
  "focus": {
    "bundleId": "com.apple.Terminal",
    "windowTitle": "Codex - Notch_Manager",
    "sourcePath": "/path/to/Notch_Manager"
  },
  "workspaceContext": {
    "name": "Investment Agent",
    "items": [{ "id": "safari", "name": "Safari", "bundleId": "com.apple.Safari" }],
    "failedItems": [{ "id": "safari", "name": "Safari", "bundleId": "com.apple.Safari" }]
  }
}
```

## Action Message

Renderer clicks are routed through `DustActionRouter` and sent back to Notch_Manager:

```json
{
  "type": "dust.action",
  "action": {
    "type": "retryOperation",
    "label": "Retry",
    "operation": "displayPreparation"
  },
  "context": {
    "state": "Error",
    "source": "display",
    "taskId": "display:sidecar",
    "sessionId": "codex-session-1",
    "workspaceId": "workspace-main",
    "phase": "Failed"
  }
}
```

Supported action types are `focusWindow`, `openApp`, `openPanel`, `retryOperation`, and `revealSource`.
Notch_Manager dispatches these actions because it owns the app lifecycle and platform privileges.

Before dispatch, `DustContextRouter` enriches actions with task/session/workspace focus metadata:

- Claude actions resolve through `ClaudeTaskLocator` by `taskId`, `sessionId`, then latest matching Claude task.
- Codex actions resolve through `CodexTaskLocator` by `taskId`, `sessionId`, then latest matching Codex task.
- Workspace actions resolve failed workspace items first, then fall back to the workspace-level action.
- Display actions keep panel routing in Notch_Manager while preserving the originating task context.

## Task Timeline

`DustTaskTimeline` tracks stable task records with `taskId`, `sessionId`, `workspaceId`, `source`, `state`, `phase`, `timestamp`, `focus`, `workspaceContext`, transitions, duration, completion state, and failure point.
The HUD exposes the latest timeline rows so Dust shows where work is in the lifecycle instead of only showing notifications.

Lifecycle phases are normalized to:

`Plan -> Analyze -> Edit -> Build -> Test -> Restore -> Prepare -> Running -> Complete/Failed`

## State Priority

`Error > Warning > Restoring > Executing > Planning > Listening > Success > Monitoring > Idle > Sleep`

`Success`, `Warning`, `Error`, and `Listening` are transient by default.
Snapshots expose `activeTaskCount`, `lastEvent`, `blockingState`, and `completionState`.
Snapshots also expose `tasks` and `taskTimeline` for task-aware HUD rendering and action resolution.

## clawd-on-desk Reuse Map

- `pet-window-runtime.js`: window placement, always-on-top behavior, display clamp concepts only.
- `state.js`: session aggregation, transient completion, and priority concepts only.
- `state-visual-resolver.js`: state-to-visual fallback model rewritten as `DustAnimationResolver`.
- `agent-runtime-main.js`: Codex duplicate suppression and permission/completion concepts only.
- `session-hud-renderer.js`: compact active-session HUD concept rewritten as `DustHUD`.
- `codex-pet-adapter.js`: asset package validation concept deferred beyond MVP.

Code is rewritten for Dust to avoid copying AGPL implementation details.
