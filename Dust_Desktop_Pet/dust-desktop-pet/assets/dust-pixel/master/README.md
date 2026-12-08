# Pixel Dust master

Drop the pixel-style Dust master image here as `master.png`.

It is the static fallback shown whenever the `default` animation has no frames yet
(`animations/default/` empty or `dust-pixel.manifest.json` → `animations.default.frames: []`).

Next steps to bring the pixel theme to life:
1. Add `master.png` to this folder.
2. Add default frames to `../animations/default/` as `frame_01.png`, `frame_02.png`, …
3. List those frames in `../dust-pixel.manifest.json` under `animations.default.frames`.
4. Select the theme: set the `avatarTheme` setting to `dust-pixel` (or use the debug bar).

No runtime code changes are required — the harness loads everything from this manifest.
