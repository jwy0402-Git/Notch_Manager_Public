# CLAUDE.md — Notch_Management Project Rules

# Project Identity

This project is a macOS-native notch-centered productivity orchestration system.

Core goals:
- multimodal interaction
- voice-triggered workflows
- notch-based transient interaction UX
- macOS-native automation
- workspace orchestration
- recoverable workspace state
- extensible workflow architecture

The system is NOT:
- a generic chatbot
- a dashboard-heavy productivity app
- a monolithic automation script
- a pure voice assistant
- a one-shot utility app

The interaction loop itself is the core product.

---

# Core Interaction Philosophy

Primary validated interaction flow:

double clap
→ wake phrase
→ commandReady
→ fixed command
→ workflow execution
→ app/window orchestration
→ idle

Every new feature must preserve:
- predictable state transitions
- interruption safety
- recoverability
- modular orchestration
- runtime stability

Do not bypass the interaction loop casually.

---

# Phase-Based Development

Development must remain strictly phase-scoped.

Do not silently merge future phases into current implementation.

Current validated roadmap:

## Phase 1
- double clap detection
- audio trigger stabilization
- clap cooldown lifecycle

## Phase 2
- wake phrase recognition
- speech lifecycle stabilization
- commandReady transition

## Phase 3
- fixed command parsing
- CommandDispatcher
- timeout/cancel lifecycle

## Phase 4A
- AutomationEngine foundation
- workflow JSON loading
- app launch orchestration

## Phase 4B
- window positioning
- Accessibility-based window control

## Phase 4C
- workspace snapshot foundation
- snapshot capture/save/load
- workspace metadata modeling

Future phases:
- workspace restore
- monitor profiles
- gesture recognition
- contextual orchestration
- LLM intent parsing

Do not implement future phases early.

---

# Architecture Rules

Strict separation is mandatory.

Separate:
1. UI layer
2. Audio/speech layer
3. Command parsing
4. Command dispatch
5. Automation execution
6. Snapshot systems
7. Future restore systems

Avoid:
- UI directly launching apps
- speech services executing workflows directly
- AutomationEngine coupled to views
- SnapshotManager coupled to restore behavior

Prefer service-oriented architecture.

---

# AutomationEngine Rules

AutomationEngine executes workflows only.

It does NOT:
- parse commands
- manage UI state
- own speech logic
- own snapshot state

Validated workflow execution flow:

workflowID
→ WorkflowLoader
→ WorkflowDefinition
→ sequential step execution
→ success/failure event

Keep workflows JSON-driven.

---

# Workflow Rules

Workflow JSON must remain:
- human-readable
- extensible
- version-safe
- failure-tolerant

Currently validated workflow steps:
- launchApp
- wait
- activateApp
- positionWindow
- postEvent

Do not hardcode workflows into UI logic.

---

# Window Positioning Rules

Window positioning uses:
- AXUIElement
- NSRunningApplication
- Accessibility APIs

Do not default to AppleScript unless AX-based control is insufficient.

Coordinate systems may contain:
- negative coordinates
- scaled displays
- multi-monitor offsets

Do not assume single-display layouts.

Window positioning must:
- fail safely
- avoid crashing
- survive missing permissions
- survive missing windows

---

# Workspace Snapshot Rules

Snapshot and restore are separate concerns.

Snapshot phase captures only:
- bundleID
- appName
- windowFrame
- displayIdentifier
- timestamp

Do NOT assume restore behavior during snapshot design.

Snapshot schema must remain:
- extensible
- version-safe
- tolerant of unknown future fields

---

# Future Restore Rules

Restore systems must:
- be reversible
- survive monitor changes
- survive delayed app launches
- survive missing windows

Never implement destructive restore behavior without:
- dry-run capability
- rollback path
- validation stage

Avoid tightly coupling restore behavior to current monitor layouts.

---

# Display Ecosystem Philosophy

The system goal is not merely:
- app relaunch
- window movement

The long-term goal is:
- deterministic workstation reconstruction

This includes:
- external displays
- Sidecar/iPad displays
- display topology
- workspace arrangement
- window identity reconstruction
- display-relative positioning

However:
display preparation and display connection are separate concerns.

The system should distinguish:
1. display availability detection
2. display topology validation
3. workspace reconstruction
4. degraded restore handling

Do not tightly couple restore execution to direct display automation.

---

# Public Edition vs Personal Automation Edition

The project supports two conceptual deployment modes.

## Public Edition (App Store-safe)

Allowed:
- display detection
- topology validation
- restore readiness checks
- degraded restore handling
- user-guided display preparation
- deterministic workspace restore on currently connected displays

Avoid:
- private APIs
- GUI automation hacks
- automatic Sidecar connection
- menu-click automation
- AppleScript-heavy system manipulation

## Personal Automation Edition

May optionally support:
- local automation hooks
- advanced scripting integrations
- user-approved display preparation helpers
- experimental workstation preparation flows

This mode must remain separated from core restore architecture.

Do not allow experimental automation logic to contaminate:
- RestoreEngine
- DisplayMapper
- SnapshotManager
- deterministic reconstruction systems

---

# DisplayPreparation Rules

DisplayPreparation is a pre-restore validation layer.

Its responsibility is:
- detect connected displays
- compare topology against WorkspaceProfile
- detect missing displays
- determine exact/degraded restore viability
- provide retry/fallback guidance

DisplayPreparation is NOT:
- a direct monitor control system
- a GUI automation engine
- a private API orchestration layer

Restore must remain resilient even when:
- displays are missing
- topology changes
- Sidecar is unavailable
- monitor order changes

---

# Screenshot UI Rules

Screenshot selection UI must preserve accurate hit-testing.

Rules:
- visual card frame == hit-test frame
- use `.contentShape(Rectangle())` where needed
- avoid stale PreferenceKey frame accumulation
- avoid overlapping hit areas
- avoid geometry update loops

If using PreferenceKey:
- deduplicate by UUID
- avoid append-only frame accumulation

Selection behavior must remain deterministic.

---

# UI Philosophy

The notch UI is:
- transient
- contextual
- interaction-oriented

Avoid:
- oversized persistent controls
- dashboard-style clutter
- excessive permanent labels
- debug-heavy production UI

Temporary debug UI is acceptable during phase validation, but must remain removable.

---

# Logging Structure

Use subsystem-oriented logs.

Examples:
[AI]
[Speech]
[Automation]
[Snapshot]
[Window]
[Screenshot]
[Intent]
[Cmd]

Logs should:
- identify subsystem
- identify operation
- identify failure reason
- support runtime debugging

Avoid noisy permanent spam logging after stabilization.

---

# Runtime Validation Philosophy

Do not treat successful build as feature completion.

Feature completion requires:
- observable runtime behavior
- actual workflow execution
- actual state transitions
- actual window movement
- actual snapshot persistence
- actual permission behavior

Most recurring issues in this project are caused by:
- overlapping recognition sessions
- stale runtime state
- incorrect hit-testing
- geometry mismatch
- Accessibility permission issues
- multi-display coordinate assumptions
- state lifecycle leakage

Investigate runtime behavior first before redesigning systems.

---

# Backup Discipline

Before major phase transitions:
- git commit
- zip backup

Mandatory before:
- restore implementation
- monitor profile systems
- gesture systems
- LLM integration
- workflow schema redesign

The project must remain recoverable at every major milestone.

Backup and work-folder location (release work):
- Never create per-version folders on the Desktop (Start snapshots, PreInstall DB backups, Candidate copies, WIP tars).
- Put them under `<repo>/.release-work/<vX.Y.Z_BN>/` (git-ignored) via `python3 Notch_Management/scripts/release_workspace.py path <identity> <kind> [--stamp]`.
- Keep a staging candidate past reboot with `release_workspace.py keep-candidate <identity> <staging dir>` (keeps the latest 2).
- After a successful publish, `make_app.sh` prunes the published build and all older builds automatically, but keeps the published build's `preinstall_*` DB backups (rollback for the installed app).
- dist layout (user decision 2026-11-13): `dist/v<ver>_B<build>/{NotchManager_macOS, Android_NotchBridge, Windows_NotchBridge(+personal)}`; previous version folders and legacy root files move to `dist/old/` automatically; rebuilding the same version/build moves the existing folder to `old/<id>_<timestamp>/`. `--windows-personal` is a command-line option, not a file.
- A git commit already preserves source; do not make a separate WIP tar of committed work.
