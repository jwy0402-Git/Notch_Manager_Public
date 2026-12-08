# Virtual Display Driver (third-party, optional)

NotchBridge does not need this driver. It is offered as an optional install so a tablet can be an **extended** monitor
instead of mirroring the PC's own monitor.

- Project: https://github.com/VirtualDrivers/Virtual-Display-Driver (MIT — see `LICENSE.txt`, Copyright (c) 2024 Virtual Display)
- Release: 24.12.24 — asset `Signed-Driver-v24.12.24-x64.zip` (DriverVer 12/24/2024, 11.30.4.434;
  SHA-256 `f93e7ce3d640c83c419b1b72d2c83b2d8e34d83e8b7ba11f3328a40d2da82fa4`)
  - Why not the newest (26.12.3)? On Windows 10 22H2 (19045) the 26.12.3 driver starts but Windows never finishes
    setting up its adapter, so no monitor appears (seen on the user's PC 2026-12-08; same report in upstream issue #355,
    where 24.12.24 works). Revisit when upstream fixes Windows 10.
- Files (unmodified): `MttVDD.inf`, `MttVDD.dll`, `MttVDD.cat`, `vdd_settings.xml` (template only — NotchBridge writes its own copy)
- Signature: catalog signed by "SignPath Foundation" (GlobalSign code-signing chain). Not a Microsoft WHQL signature:
  Windows asks the user once whether to trust the publisher. NotchBridge never adds the certificate to a trust store.

## How these files were checked (2026-12-08)

github.com was not reachable from the build Mac, so the zip came through a mirror. What was verified locally:
the catalog's PKCS#7 signature verifies with the embedded SignPath Foundation certificate, and the catalog lists the
SHA-1/SHA-256 of `MttVDD.inf` (the DLL hash in the catalog was not re-checked for this release). Not verified here: the chain to a trusted
root (Windows does that at install time) and a direct download from github.com. Re-download from the URL above and
compare the SHA-256 before publishing.
