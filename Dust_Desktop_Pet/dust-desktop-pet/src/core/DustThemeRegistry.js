"use strict";

const fs = require("fs");
const path = require("path");
const { pathToFileURL } = require("url");

// Lists the avatar themes available to the renderer and loads each theme's
// manifest. The 3D theme keeps using the existing per-state pipeline
// (dust-assets.json / DustSprite); this registry only needs to surface it as a
// selectable option and to load the pixel theme manifest. Loading is tolerant:
// a missing/invalid manifest yields a null manifest so the renderer can fall
// back without throwing.
class DustThemeRegistry {
  constructor(options = {}) {
    this.assetsRoot = options.assetsRoot || path.join(__dirname, "..", "..", "assets");
    this.themes = options.themes || [
      { id: "dust-3d", label: "Dust 3D" },
      { id: "dust-pixel", label: "Pixel Dust", dir: "dust-pixel", manifestFile: "dust-pixel.manifest.json" },
    ];
  }

  // Returns serialisable theme descriptors for IPC. Themes with a `dir` get a
  // loaded `manifest` and a file:// `baseUrl` for their frames/master.
  list(options = {}) {
    const v3Entry = { id: "dust-v3", label: "Dust v3", engine: "cognition-v3", dir: "Cosmic-dust", master: "master.png" };
    const themes = options.includeV3
      ? [v3Entry].concat(this.themes)
      : this.themes;
    return themes.map((theme) => {
      if (theme.engine === "cognition-v3") {
        const dir = path.join(this.assetsRoot, theme.dir);
        return {
          id: theme.id,
          label: theme.label,
          engine: theme.engine,
          baseUrl: pathToFileURL(`${dir}/`).href,
          master: theme.master,
          masterUrl: pathToFileURL(path.join(dir, theme.master)).href,
          sheet: { columns: 3, rows: 2, cell: 4 },
        };
      }
      if (!theme.dir) return { id: theme.id, label: theme.label };
      const dir = path.join(this.assetsRoot, theme.dir);
      const manifest = this.loadManifest(path.join(dir, theme.manifestFile));
      // Drop a master reference whose file isn't present yet, so the renderer
      // falls back to the CSS avatar instead of a broken image.
      if (manifest && manifest.master && !fs.existsSync(path.join(dir, manifest.master))) {
        manifest.master = null;
      }
      return {
        id: theme.id,
        label: theme.label,
        baseUrl: pathToFileURL(`${dir}/`).href,
        manifest,
      };
    });
  }

  loadManifest(manifestPath) {
    try {
      return JSON.parse(fs.readFileSync(manifestPath, "utf8"));
    } catch {
      return null;
    }
  }
}

module.exports = { DustThemeRegistry };
