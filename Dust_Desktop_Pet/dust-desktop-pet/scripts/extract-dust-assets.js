"use strict";

/**
 * Dust Avatar Runtime Asset Pipeline — frame extractor.
 *
 * Slices the source character sheets in assets/dust/ into normalized,
 * runtime-loadable PNG frame sequences and writes a manifest.
 *
 * Policy ("flag for regeneration"): only sheets that already have a
 * transparent background are extracted to runtime frames. Opaque/white
 * sheets are recorded in REGENERATION-TODO.md and marked ready:false in the
 * manifest until they are re-exported with transparency. Transparency is
 * auto-detected, so re-exported sheets are picked up on the next run with no
 * spec edits.
 *
 * Source files are never modified or overwritten. Existing output frames are
 * never clobbered unless --force is passed.
 *
 * Usage:
 *   node scripts/extract-dust-assets.js [--dry-run] [--force]
 */

const fs = require("fs");
const path = require("path");
const sharp = require("sharp");

const ASSETS_DIR = path.join(__dirname, "..", "assets", "dust");
const FRAME = 512; // normalized square canvas
const INNER = 480; // character fit box inside the canvas (16px margin)

// Declarative sheet spec. `layout` is cols x rows; frame index = row*cols + col.
const SHEETS = [
  { file: "master.png", role: "base", name: "master", out: "base/master", layout: { cols: 1, rows: 1 } },
  { file: "Blink.png", role: "overlay", name: "blink", out: "overlays/blink", layout: { cols: 4, rows: 1 }, fps: 8, loop: "once", global: true },
  { file: "Thinking.png", role: "state", name: "thinking", out: "states/thinking", layout: { cols: 6, rows: 1 }, fps: 6, loop: "loop", fallback: "idle" },
  { file: "Waiting.png", role: "state", name: "waiting", out: "states/waiting", layout: { cols: 4, rows: 1 }, fps: 4, loop: "loop", fallback: "idle" },
  { file: "Executing_Working.png", role: "state", name: "working", out: "states/working", layout: { cols: 5, rows: 1 }, fps: 8, loop: "loop", fallback: "idle" },
  { file: "Success.png", role: "state", name: "success", out: "states/success", layout: { cols: 5, rows: 1 }, fps: 8, loop: "once", fallback: "idle" },
  { file: "Error.png", role: "state", name: "error", out: "states/error", layout: { cols: 5, rows: 1 }, fps: 6, loop: "loop", fallback: "idle" },
  { file: "4x2_Character_Sheet.png", role: "poses", name: "poses", out: "poses", layout: { cols: 4, rows: 2 } },
];

function parseArgs(argv) {
  return {
    dryRun: argv.includes("--dry-run"),
    force: argv.includes("--force"),
  };
}

function log(...args) {
  process.stdout.write(`${args.join(" ")}\n`);
}

function ensureDir(dir) {
  fs.mkdirSync(dir, { recursive: true });
}

const BG_THRESHOLD = 30; // max per-channel distance from background colour to key out

// Produce a transparent-background PNG buffer ready for slicing, or null if the
// sheet's background can't be handled. Three cases:
//  - already transparent (alpha background) → returned unchanged
//  - light solid background (e.g. GPT-generated near-white sheets) → the
//    border-connected background is flood-filled to transparent, preserving
//    interior highlights (eye shine, belly highlight) that aren't edge-connected
//  - anything else (dark/busy background) → null, so the caller flags it
async function prepareSheet(srcPath) {
  const { data, info } = await sharp(srcPath)
    .ensureAlpha()
    .raw()
    .toBuffer({ resolveWithObject: true });
  if (transparentFraction(data, info) > 0.2) return fs.readFileSync(srcPath);
  const bg = sampleBackground(data, info);
  if (!bg) return null;
  floodFillBackground(data, info, bg, BG_THRESHOLD);
  return sharp(data, { raw: { width: info.width, height: info.height, channels: 4 } })
    .png()
    .toBuffer();
}

function transparentFraction(data, info) {
  const total = info.width * info.height;
  let transparent = 0;
  for (let i = 3; i < data.length; i += 4) if (data[i] < 16) transparent += 1;
  return transparent / total;
}

function maxChannelDiff(a, b) {
  return Math.max(Math.abs(a[0] - b[0]), Math.abs(a[1] - b[1]), Math.abs(a[2] - b[2]));
}

// Return the background colour from the corners that are opaque, bright, and
// mutually consistent (a light solid background). Already-transparent corners
// are skipped — they are background too (some GPT sheets clear only one side).
// Returns null when no opaque corner gives a clean light-background reference.
function sampleBackground(data, info) {
  const w = info.width;
  const h = info.height;
  const at = (x, y) => { const i = (y * w + x) * 4; return [data[i], data[i + 1], data[i + 2], data[i + 3]]; };
  const corners = [at(2, 2), at(w - 3, 2), at(2, h - 3), at(w - 3, h - 3)];
  const opaque = corners.filter((c) => c[3] >= 200);
  if (opaque.length === 0) return null; // no solid background reference
  for (const c of opaque) if (Math.min(c[0], c[1], c[2]) < 200) return null; // must be bright
  const avg = [0, 1, 2].map((k) => Math.round(opaque.reduce((s, c) => s + c[k], 0) / opaque.length));
  for (const c of opaque) if (maxChannelDiff(c, avg) > 20) return null; // consistent
  return avg;
}

// Flood fill (4-connected) from every border pixel, clearing alpha on pixels
// within BG_THRESHOLD of the background colour. Interior regions not connected
// to a border through background-coloured pixels are left intact.
function floodFillBackground(data, info, bg, threshold) {
  const w = info.width;
  const h = info.height;
  const total = w * h;
  const seen = new Uint8Array(total);
  const stack = [];
  const within = (idx) => {
    const i = idx * 4;
    return maxChannelDiff([data[i], data[i + 1], data[i + 2]], bg) <= threshold;
  };
  const visit = (idx) => {
    if (seen[idx]) return;
    seen[idx] = 1;
    if (within(idx)) stack.push(idx);
  };
  for (let x = 0; x < w; x += 1) { visit(x); visit((h - 1) * w + x); }
  for (let y = 0; y < h; y += 1) { visit(y * w); visit(y * w + w - 1); }
  while (stack.length) {
    const idx = stack.pop();
    data[idx * 4 + 3] = 0;
    const x = idx % w;
    const y = (idx / w) | 0;
    if (x > 0) visit(idx - 1);
    if (x < w - 1) visit(idx + 1);
    if (y > 0) visit(idx - w);
    if (y < h - 1) visit(idx + w);
  }
}

// Slice one grid cell, trim to content, recenter on a 512x512 transparent canvas.
async function buildFrame(srcBuf, cell) {
  const cellBuf = await sharp(srcBuf).extract(cell).toBuffer();
  let trimmed;
  try {
    trimmed = await sharp(cellBuf).trim().toBuffer();
  } catch {
    trimmed = cellBuf; // uniform/empty cell — keep as-is
  }
  const resized = await sharp(trimmed)
    .resize(INNER, INNER, { fit: "inside", withoutEnlargement: false })
    .toBuffer();
  return sharp({
    create: { width: FRAME, height: FRAME, channels: 4, background: { r: 0, g: 0, b: 0, alpha: 0 } },
  })
    .composite([{ input: resized, gravity: "center" }])
    .png()
    .toBuffer();
}

function evenCells(width, height, layout) {
  const cells = [];
  const cellW = Math.floor(width / layout.cols);
  const cellH = Math.floor(height / layout.rows);
  for (let r = 0; r < layout.rows; r += 1) {
    for (let c = 0; c < layout.cols; c += 1) {
      const left = c * cellW;
      const top = r * cellH;
      cells.push({
        left,
        top,
        width: c === layout.cols - 1 ? width - left : cellW,
        height: r === layout.rows - 1 ? height - top : cellH,
      });
    }
  }
  return cells;
}

// For single-row transparent sheets, find character boundaries from the
// transparent gaps between them instead of dividing evenly — this prevents a
// neighbour's edge from bleeding into a frame. Falls back to even slicing if
// the detected segment count doesn't match the expected frame count.
async function contentCells(srcBuf, width, height, layout) {
  if (layout.rows !== 1) return evenCells(width, height, layout);
  const top = Math.floor(height * 0.25);
  const bandH = Math.max(1, Math.floor(height * 0.5));
  const { data, info } = await sharp(srcBuf)
    .extract({ left: 0, top, width, height: bandH })
    .ensureAlpha()
    .raw()
    .toBuffer({ resolveWithObject: true });
  const filled = new Array(info.width).fill(false);
  for (let x = 0; x < info.width; x += 1) {
    for (let y = 0; y < info.height; y += 1) {
      if (data[(y * info.width + x) * 4 + 3] > 40) { filled[x] = true; break; }
    }
  }
  const minGap = Math.max(4, Math.floor(width * 0.01));
  const pad = Math.floor(width * 0.01);
  const segments = [];
  let start = -1;
  let gap = 0;
  for (let x = 0; x < info.width; x += 1) {
    if (filled[x]) {
      if (start < 0) start = x;
      gap = 0;
    } else if (start >= 0 && ++gap >= minGap) {
      segments.push([start, x - gap]);
      start = -1;
    }
  }
  if (start >= 0) segments.push([start, info.width - 1]);
  if (segments.length !== layout.cols) return evenCells(width, height, layout);
  return segments.map(([s, e]) => {
    const left = Math.max(0, s - pad);
    const right = Math.min(width - 1, e + pad);
    return { left, top: 0, width: right - left + 1, height };
  });
}

async function processSheet(spec, opts, report) {
  const srcPath = path.join(ASSETS_DIR, spec.file);
  if (!fs.existsSync(srcPath)) {
    report.missing.push(spec.file);
    log(`  ✗ missing source: ${spec.file}`);
    return { frames: [], ready: false };
  }

  const prepared = await prepareSheet(srcPath);
  if (!prepared) {
    report.flagged.push(spec);
    log(`  ⚠ ${spec.file}: unsupported background (not transparent or light solid) → skipped`);
    return { frames: [], ready: false };
  }

  const meta = await sharp(prepared).metadata();
  const cells = await contentCells(prepared, meta.width, meta.height, spec.layout);
  const outDir = path.join(ASSETS_DIR, spec.out);
  const frames = [];
  for (let i = 0; i < cells.length; i += 1) {
    const rel = `${spec.out}/frame-${String(i).padStart(3, "0")}.png`;
    const dest = path.join(ASSETS_DIR, spec.out, `frame-${String(i).padStart(3, "0")}.png`);
    if (fs.existsSync(dest) && !opts.force && !opts.dryRun) {
      throw new Error(`Refusing to overwrite ${rel} (pass --force to replace). No files written.`);
    }
    if (!opts.dryRun) {
      ensureDir(outDir);
      const buf = await buildFrame(prepared, cells[i]);
      fs.writeFileSync(dest, buf);
    }
    frames.push(rel);
  }
  log(`  ✓ ${spec.file}: ${frames.length} frame(s) → ${spec.out}/`);
  return { frames, ready: true };
}

function buildManifest(results) {
  const r = (name) => results[name] || { frames: [], ready: false };
  const stateEntry = (spec, fallback) => ({
    frames: r(spec).frames,
    fps: SHEETS.find((s) => s.name === spec).fps,
    loop: SHEETS.find((s) => s.name === spec).loop,
    fallback,
    ready: r(spec).ready,
  });
  return {
    version: 1,
    frameSize: { width: FRAME, height: FRAME },
    base: { master: { frames: r("master").frames, ready: r("master").ready } },
    overlays: {
      blink: { frames: r("blink").frames, fps: 8, loop: "once", global: true, ready: r("blink").ready },
      eyes: { reserved: true, frames: [], ready: false },
    },
    states: {
      idle: { compose: { base: "master", overlays: ["blink"] }, fps: 0, loop: "static", fallback: null, ready: r("master").ready },
      thinking: stateEntry("thinking", "idle"),
      working: stateEntry("working", "idle"),
      waiting: stateEntry("waiting", "idle"),
      success: stateEntry("success", "idle"),
      error: stateEntry("error", "idle"),
      blink: { ref: "overlays/blink", fallback: "idle", ready: r("blink").ready },
    },
  };
}

function writeRegenTodo(flagged, opts) {
  const dest = path.join(ASSETS_DIR, "REGENERATION-TODO.md");
  if (flagged.length === 0) {
    // Nothing pending — remove a stale TODO from an earlier run.
    if (!opts.dryRun && fs.existsSync(dest)) {
      fs.unlinkSync(dest);
      log("\nAll sheets extracted — removed stale REGENERATION-TODO.md");
    }
    return;
  }
  const lines = [
    "# Dust Asset Regeneration TODO",
    "",
    "These source sheets have an opaque (white) background and were **not** extracted",
    "to runtime frames. Re-export each with a transparent background, drop it back into",
    "`assets/dust/` under the same filename, then re-run `npm run assets:extract`.",
    "Transparency is auto-detected, so no code changes are needed afterward.",
    "",
    "| Source file | Role | Runtime target |",
    "|---|---|---|",
    ...flagged.map((s) => `| \`${s.file}\` | ${s.role} | \`${s.out}/\` |`),
    "",
  ];
  if (opts.dryRun) {
    log(`\n[dry-run] would write ${path.relative(process.cwd(), dest)} (${flagged.length} sheet(s))`);
    return;
  }
  fs.writeFileSync(dest, lines.join("\n"));
  log(`\nWrote REGENERATION-TODO.md (${flagged.length} sheet(s) pending re-export)`);
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  log(`Dust asset extractor${opts.dryRun ? " [dry-run]" : ""}${opts.force ? " [force]" : ""}`);
  log(`Source: ${path.relative(process.cwd(), ASSETS_DIR)}\n`);

  const report = { flagged: [], missing: [] };
  const results = {};
  for (const spec of SHEETS) {
    results[spec.name] = await processSheet(spec, opts, report);
  }

  const manifest = buildManifest(results);
  const manifestPath = path.join(ASSETS_DIR, "dust-assets.json");
  if (opts.dryRun) {
    log(`\n[dry-run] manifest preview:\n${JSON.stringify(manifest, null, 2)}`);
  } else {
    fs.writeFileSync(manifestPath, `${JSON.stringify(manifest, null, 2)}\n`);
    log(`\nWrote ${path.relative(process.cwd(), manifestPath)}`);
  }
  writeRegenTodo(report.flagged, opts);

  const ready = Object.entries(results).filter(([, v]) => v.ready).map(([k]) => k);
  log(`\nReady states: ${ready.length ? ready.join(", ") : "(none)"}`);
  if (report.missing.length) log(`Missing sources: ${report.missing.join(", ")}`);
}

main().catch((err) => {
  process.stderr.write(`\nExtraction failed: ${err.message}\n`);
  process.exit(1);
});
