# Dust Asset Regeneration TODO

These source sheets have an opaque (white) background and were **not** extracted
to runtime frames. Re-export each with a transparent background, drop it back into
`assets/dust/` under the same filename, then re-run `npm run assets:extract`.
Transparency is auto-detected, so no code changes are needed afterward.

| Source file | Role | Runtime target |
|---|---|---|
| `master.png` | base | `base/master/` |
| `Thinking.png` | state | `states/thinking/` |
| `Waiting.png` | state | `states/waiting/` |
| `4x2_Character_Sheet.png` | poses | `poses/` |
