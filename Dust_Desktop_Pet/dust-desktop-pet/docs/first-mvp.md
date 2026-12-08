# First MVP

## Included

- Desktop avatar Electron window.
- Dust states: Sleep, Idle, Listening, Planning, Executing, Restoring, Monitoring, Success, Warning, Error.
- Stdio JSONL bridge from Notch_Manager.
- CSS-rendered Dust avatar with state-specific motion and colors.
- HUD showing source, state, message, and active runtime events.
- HUD exposing active task count, blocking state, completion state, and last event.
- HUD task timeline rows showing source, phase transitions, duration, and failure point.
- Status bubbles for Success, Warning, and Error with optional actions.
- Stable task metadata: `taskId`, `sessionId`, `workspaceId`, `source`, `state`, and `timestamp`.
- `DustContextRouter` resolving notifications to task, session, workspace, source, or display context.
- `ClaudeTaskLocator` and `CodexTaskLocator` resolving exact task/session focus from Dust events.
- `DustActionRouter` sending context-enriched action requests back to Notch_Manager.
- Notch_Manager action handling for app/window activation, panel navigation, retry hooks, and source reveal.
- Observer mapping modules for Claude, Codex, Workspace, and Display events.
- Node tests for state machine, bridge protocol, animation resolver, observer mapping, and context routing.

## Deferred

- Hook auto-install for Claude/Codex.
- Codex pet atlas import.
- Packaged Electron binary embedding in Notch_Manager resources.
- User settings for size, position persistence, and launch behavior.
- Deep Claude/Codex terminal focusing when no task, session, bundle, or window identifier is provided.
