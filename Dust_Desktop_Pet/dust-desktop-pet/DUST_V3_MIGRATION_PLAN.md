# Dust v3 Migration Plan

## Summary

Dust v2 presents Dust as an avatar/mascot: a character body with eyes, blink, sprite-frame states, pixel/3D theme selection, and state-specific animations such as thinking, waiting, success, and error.

Dust v3 should present Dust as a cognition entity:

- cosmic dust
- memory fragments
- particle aggregation
- information residue
- temporary thought node

The current runtime architecture can keep the event/state infrastructure, floating window controller, dashboard interactions, settings persistence, and IPC transport. The current visual implementation should not be extended. The sprite sheets, blink/character CSS, animal/mascot body, state-specific frame animation pipeline, and pixel/3D theme concept should be replaced by a new procedural visual system.

No code is implemented by this document. This is an architecture audit and migration plan only.

## Current Architecture Audit

### Reusable Without Modification

These systems describe runtime state or desktop behavior, not the mascot identity. They can survive Dust v3 as-is.

| Component | Current role | v3 decision |
|---|---|---|
| `DustStateMachine` | Converts observer events into canonical states: `Idle`, `Listening`, `Planning`, `Executing`, `Restoring`, `Monitoring`, `Success`, `Warning`, `Error` | Keep. These states remain useful as cognitive activity signals. |
| Observer layer | Claude/Codex/workspace/display event ingestion | Keep. It feeds state, severity, source, and timeline independently of visuals. |
| `DustAvatarWindow` window lifecycle | Transparent always-on-top floating window, drag, bounds clamping, expanded dashboard size | Keep. Dust v3 still needs a small floating entity and expandable dashboard. |
| `DustWindowGeometry` | Default bounds, drag bounds, work-area clamping | Keep. Visual redesign does not affect geometry policy. |
| IPC shell in `main.js` / `preload.js` | Snapshot, settings, drag, menu, dashboard expand/collapse | Keep. Add new visual IPC only if the v3 renderer needs asset/parameter loading. |
| Dashboard, idea capture, inbox, queue, ops/settings tabs | Productivity UI around the avatar | Keep. It is separate from mascot rendering. |

### Reusable With Adaptation

These systems contain useful contracts or mechanics, but their v2 character assumptions must be removed.

| Component | Current role | v3 adaptation |
|---|---|---|
| Runtime state vocabulary | Drives sprite state mapping and dashboard state text | Keep the state names, but reinterpret them as cognitive field modes: quiescent, sensing, aggregating, processing, restoring, observing, resolving, unstable, faulted. |
| Settings store and UX policy | Stores `avatarTheme`, animation preset/speed/scale, dashboard behavior | Keep settings infrastructure, replace avatar-specific settings with v3 visual controls such as density, motion intensity, field scale, reduced motion, and visual style. |
| Renderer interaction wiring | Left click dashboard, right click menu, drag, click-through, dashboard suppression of avatar hit testing | Keep mechanics, rename avatar concepts where helpful to `entity`, `node`, or `field`. |
| `DustThemeRegistry` concept | Lists visual themes and resolves manifest/base URLs | Reuse only the registry pattern. Replace pixel/3D avatar themes with v3 visual profiles or presets. |
| Manifest loading pattern | Main process loads JSON manifests and returns serializable descriptors | Reuse if v3 uses visual profile manifests. The schema must be new and not frame/sprite-oriented. |
| Speed/scale controls | Currently multiply frame playback and avatar CSS scale | Adapt to motion intensity and field radius. Speed should affect particle drift/aggregation, not frame timers. |
| State overlay idea | Pixel theme changes accent color/icon by state | Keep the concept of low-bandwidth state cues, but replace badges/icons with field color, turbulence, density, memory shard activity, or glow. |

### Should Be Removed

These are implementation details of the abandoned mascot direction.

| Component | Reason |
|---|---|
| Animal/character DOM: `.body`, `.eye`, `.mouth`, `.orbit` | Encodes a creature face and body. It conflicts with cognition-entity direction. |
| CSS blink/breathe/orbit/shake character animations | Tied to character physiology and mascot motion language. |
| `avatar-badge` icon overlay | Symbolic status badges feel like UI labels on a mascot, not cognition behavior. |
| `ICON_GLYPHS` | Emoji-like state icons are not part of cosmic dust/memory fragment language. |
| `avatar-accent-*` classes as the main visual state expression | Too shallow for v3. State should be represented by particle behavior and field qualities. |
| `assets/dust/old/*` source character sheets | Historical v2 artifacts. Keep only in archive if needed, not in runtime assets. |
| Extracted state frame directories under `assets/dust/states/*` | State-specific character animation frames are not reusable for v3. |
| Blink overlay frames under `assets/dust/overlays/blink/*` | Blink is a biological/mascot behavior. |
| Pose frames under `assets/dust/poses/*` | Character pose pipeline is obsolete. |
| `assets/dust/base/master/frame-000.png` | Static mascot body fallback is obsolete. |
| `assets/dust-pixel/*` pixel avatar assets/manifest | Pixel mascot direction should not survive as a v3 theme. |
| `scripts/extract-dust-assets.js` | Slices character sheets into sprite frames. Replace with a v3 visual profile/texture generator if needed. |
| Tests that assert sprite-sheet frames, blink fallback, or pixel mascot behavior | Replace with tests for visual state mapping and particle renderer contract. |

### Should Be Replaced

These components are central to v2 visual output and should be replaced rather than adapted in place.

| Component | Current role | Replacement |
|---|---|---|
| `DustAnimationResolver` | Maps runtime states to sprite asset states: idle/thinking/working/waiting/success/error | Replace with `DustCognitionVisualResolver`: maps runtime snapshots to particle field parameters. |
| `DustSprite` | Plays manifest frame sequences on an `<img>` overlay | Replace with a procedural renderer controller, likely canvas-based. |
| `DustAnimationPlayer` | Frame timer/player for theme animations | Replace with a continuous time-step simulation loop. |
| `DustAnimationManifest` / pixel animation manifest schema | Frame/master animation schema | Replace with a visual profile schema: particles, fragments, memory shards, color ramps, turbulence, aggregation, decay. |
| `DustVisualStateResolver` | Maps state to overlay color/icon | Replace with state-to-field parameter resolver. |
| Avatar renderer harness in `renderer.js` | Switches between 3D sprite and pixel theme | Replace with one v3 visual harness that receives snapshots and updates a cognitive field. |
| Avatar HTML structure | Button contains body/orbit/img/badge | Replace with a minimal host: button/container + `<canvas>` or lightweight DOM/SVG field layers. |
| Avatar CSS visuals | Character body, eyes, orbit dots, sprite hiding | Replace with particle field layout, canvas bounds, focus/hover/drag affordance, reduced-motion handling. |

## Required Dust v3 Systems

### 1. Cognition Visual Model

Create a state-independent conceptual model that describes Dust as a living information field rather than a character.

Minimum model:

- `mode`: cognitive mode derived from runtime state.
- `energy`: visual intensity.
- `density`: number or apparent concentration of particles.
- `coherence`: how tightly particles aggregate into a temporary thought node.
- `turbulence`: instability/noise level.
- `memoryFragments`: count/intensity of shard-like residue.
- `colorField`: palette tokens for calm/active/success/warning/error.

The resolver should treat state as input to a field, not as an animation name.

Suggested mapping:

| Runtime state | v3 visual interpretation |
|---|---|
| `Idle`, `Sleep` | Sparse cosmic dust, low energy, slow drift. |
| `Listening` | Particles subtly align toward the user/input direction. |
| `Planning` | Memory fragments orbit and begin clustering. |
| `Executing`, `Restoring` | High coherence, active aggregation, brighter core. |
| `Monitoring` | Thin scanning field, low density, periodic sweep. |
| `Success` | Short resolving bloom, particles stabilize then decay. |
| `Warning` | Unstable amber field, jitter, partial fragmentation. |
| `Error` | Red fracture/noise, broken aggregation, turbulent shards. |

### 2. Procedural Field Renderer

Replace frame playback with a continuous renderer.

Recommended v3 renderer:

- Canvas 2D for v3 initial implementation.
- One transparent `<canvas>` inside the existing floating button/container.
- `requestAnimationFrame` loop only while visible or animating transient states.
- Deterministic seeded particles so state changes feel continuous rather than random.
- No sprite sheet dependency.

Renderer responsibilities:

- Initialize particle/memory fragment pool.
- Interpolate current field parameters toward target parameters.
- Render cosmic dust, aggregation core, fragment trails, and residue.
- Respect hover, drag, presence inactive, dashboard hidden state, and reduced motion.

### 3. Visual Profile Schema

If manifests remain useful, replace v2 manifests with a v3 profile schema.

Example categories:

- palette tokens
- particle count ranges
- motion/noise coefficients
- fragment shape parameters
- state parameter presets
- accessibility/reduced-motion overrides

This should not contain frame paths, sprite states, blink overlays, master images, or character poses.

### 4. Runtime-to-Visual Adapter

Introduce a small adapter between `DustStateMachine` snapshots and the renderer.

Inputs:

- `snapshot.state`
- `snapshot.severity`
- `snapshot.activeTaskCount`
- `snapshot.source`
- `snapshot.blockingState`
- `snapshot.completionState`
- optionally recent timeline size/activity

Outputs:

- v3 field target parameters
- transient event pulses for success/error/warning
- accessibility-safe reduced-motion targets

The adapter should be pure and testable.

### 5. Asset Pipeline Replacement

Delete the sprite-sheet extractor path and replace it only if v3 needs generated textures.

Possible v3 asset pipeline:

- optional procedural noise texture generation
- optional shard mask generation
- optional palette/profile validation

No character sheet slicing should remain in the active pipeline.

## Area-by-Area Migration Notes

### Sprite System

Current:

- `DustAnimationResolver` resolves runtime state to `assetState`.
- `DustSprite` loads `dust-assets.json`, follows fallback chains, and plays PNG frames.
- Renderer uses an `<img id="avatar-sprite">` overlay.

v3:

- Remove sprite frame playback entirely.
- Keep the idea of a resolver, but change output from frame animation to field parameters.
- Remove `assetState` from renderer visual flow. If the backend still includes `snapshot.visual.assetState` temporarily, treat it as legacy until removed.

### Animation Player

Current:

- `DustSprite` and `DustAnimationPlayer` run `setInterval` frame loops.
- Pixel theme plays a default clip independent of state, with state only changing accent/icon overlays.

v3:

- Replace frame timers with one render loop.
- State changes should interpolate continuous parameters.
- Transient states should emit pulses, not switch to one-shot sprite clips.

### State Machine

Current:

- Strong and useful runtime abstraction.
- State priority and transient TTL behavior are independent of avatar implementation.

v3:

- Keep as the source of truth.
- Do not add cosmetic states to the state machine.
- Put visual interpretation in a separate v3 resolver.

### Renderer

Current:

- Mixes dashboard logic, click/drag/menu wiring, settings, and avatar visual harness in one file.
- Avatar DOM is mascot-specific.
- Visual harness supports both 3D sprite and pixel theme.

v3:

- Keep dashboard/interaction behavior.
- Replace only the visual host and visual harness.
- Consider extracting v3 visual code to a separate renderer module to prevent dashboard logic from growing around rendering internals.

### Asset Pipeline

Current:

- Character sheet slicing via `sharp`.
- Runtime assets are PNG frame sequences.
- Manifest expresses `base`, `overlays`, and `states`.

v3:

- Delete active dependency on character sheets and frame sequences.
- Replace with visual profile validation and optional procedural texture generation.
- Keep `sharp` only if v3 explicitly needs generated textures.

### Avatar Controller

Current:

- `DustAvatarWindow` controls BrowserWindow, size, drag, click-through, presence, reload, hide/show.

v3:

- Keep the controller.
- Rename later only if codebase vocabulary moves from `avatar` to `entity` or `field`.
- Window size may need tuning once the new field visual has a final footprint.

### Animation Transitions

Current:

- Transitions are mostly implicit frame restarts or CSS state effects.
- State-specific frames encode thinking/waiting/success/error.

v3:

- Replace with continuous interpolation:
  - calm drift to aggregation
  - aggregation to bloom
  - aggregation to fracture
  - decay back to residue
- Preserve runtime state transitions, but make visual transitions time-based and parameter-driven.

## Recommended Migration Sequence

1. Add v3 visual adapter tests that map runtime snapshots to field parameter targets.
2. Build the new renderer behind a feature flag or new setting value such as `avatarTheme: "dust-v3"`.
3. Add the canvas/field host while leaving v2 available as fallback.
4. Validate click, drag, dashboard hiding, inactive presence, and screenshot-capture behavior with smoke tests.
5. Make v3 the default once stable.
6. Remove v2 sprite/pixel assets, manifests, extractor, and tests.
7. Rename public UI vocabulary from avatar/mascot to Dust/entity/field only after visual behavior is stable.

## Test Replacement Plan

Keep:

- state machine tests
- window geometry tests
- dashboard smoke tests
- settings persistence tests, adapted for new visual settings

Replace:

- `animation-manifest.test.js`
- `avatar-sprite.test.js`
- mascot-specific parts of `theme-manifest.test.js`
- asset extraction expectations for character sheets

Add:

- visual resolver tests for every runtime state
- reduced-motion visual parameter tests
- renderer smoke test proving the canvas is non-blank and reacts to state changes
- lifecycle test proving render loop stops/pauses when not visible
- fallback test for missing/invalid visual profile

## Final Classification Snapshot

| Category | Components |
|---|---|
| Reusable without modification | `DustStateMachine`, observers, `DustAvatarWindow`, geometry, IPC transport, dashboard workflows |
| Reusable with adaptation | settings store, theme registry pattern, manifest loading pattern, state vocabulary, renderer click/drag/menu wiring |
| Should be removed | character DOM/CSS, blink/body/orbit visuals, sprite PNG assets, pixel mascot assets, character sheet extractor, emoji badge overlay |
| Should be replaced | animation resolver, sprite/player classes, v2 manifests, renderer avatar visual harness, state-to-frame transitions |

## Decision

Dust v3 should not evolve from the animal/sprite mascot. It should replace the visual layer with a procedural cognition field while preserving the existing runtime state, windowing, IPC, dashboard, and observer architecture.
