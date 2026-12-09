# NotchManager

A macOS notch-first workspace app, with a cross-device file tray and a self-hosted device bridge
that connects a Mac to Android and Windows machines over the local network, a USB cable, or an
optional relay.

NotchManager started as a personal productivity project: everything is written and maintained by
one developer together with AI coding agents, and the design notes, audit reports and test reports
behind each build are kept in [`docs/`](docs/).

---

## What is in this repository

| Path | What it is | Stack |
|---|---|---|
| `Notch_Management/Notch_Management` | The macOS app: notch interaction surface, automation, screenshots, File Tray, Smart Archive, Smart Backup, settings | Swift 5 / SwiftUI, AppKit |
| `Notch_Management/Notch_ManagementCore` | App-independent core logic. Runs without an app host, so it can be tested headless | Swift |
| `Notch_Management/Notch_ManagementCoreTests` | Host-free test target (Swift Testing) — the first CI gate | Swift Testing |
| `Notch_Management/Notch_ManagementTests`, `…UITests` | App-hosted and UI tests | XCTest |
| `Notch_Management/scripts` | Warning baseline gate, coverage gate, release/notification tooling | zsh, Python 3 |
| `Dust_Desktop_Pet/dust-desktop-pet` | "Dust", the Electron desktop companion (avatar window, bubbles, coding-quota observation) | Electron, Node 22 |
| `NotchBridge_Android` | NotchBridge companion for phones and tablets (receive files, message, use a Galaxy Tab as an extra display) | Kotlin, Jetpack Compose |
| `NotchBridge_Shared/nb-localsend` | LocalSend v2.2 transfer engine used by the Windows agent | Rust |
| `NotchBridge_Shared/nb-remote` | Remote-connectivity client (pairing, WebRTC tunnel) | Rust |
| `NotchBridge_Shared/nb-signal-proto` | Signaling wire format shared by client and relay | Rust |
| `NotchBridge_Windows` | NotchBridge agent for Windows (tray app, virtual display) | Rust |
| `NotchBridge_MacHelper` | Remote-connectivity helper bundled inside the macOS app | Rust |
| `NotchBridge_Relay` | Self-hostable signaling + STUN + TURN server (no default server) | Rust |
| `docs/` | Architecture, protocol, security model, and per-build release/test/audit reports | Markdown |
| `qa/` | QA tooling and evidence records (screenshots and screen recordings stay local) | Swift, Python, shell |

---

## Highlights

**Notch interaction and automation**
- A notch-centred transient surface for notifications, timers and quick actions
- Audio triggers (double clap, wake phrase) feeding a fixed-command dispatcher
- Workflow automation with window positioning and workspace snapshot / restore
- Screenshot capture, annotation, thumbnail cache and secure storage
- Explanatory design system: a token-based glass surface with an optional Liquid Glass path
  (macOS 26 and later)

**File Tray and NotchBridge**
- File Tray stays the single place received files land (`<save folder>/<yyyy-MM-dd>/`)
- Send and receive files and whole folders between a Mac, Android and Windows
- Mutual TLS with a self-signed X.509 identity per device: fingerprints are pinned and
  manual approval is required before the first transfer
- LAN discovery over UDP multicast (`224.0.0.167:53317`), a direct LAN path, a USB cable path,
  and an optional relay path for networks that block direct connections
- Screen extension / duplication to a Galaxy Tab, over cable or the same network
- Messages between devices, with the whole protocol documented in
  [`docs/notchbridge/NOTCHBRIDGE_PROTOCOL.md`](docs/notchbridge/NOTCHBRIDGE_PROTOCOL.md)

**Smart Archive / Smart Backup**
- Classify incoming files into collections, detect duplicates (exact and similar), and move or
  relink with undo
- Incremental, verified backup to an external volume (APFS / exFAT / FAT32): generation manifests,
  resume after an unexpected disconnect, recovery, audit and cleanup
- Every destructive step is planned, previewed and reversible

---

## Architecture at a glance

```text
NotchManager.app (SwiftUI)
├── Views / Components            presentation only
├── Managers (MainActor)          controllers: FileTray, SmartArchive, SmartBackup, NotchBridge, …
├── Notch_ManagementCore          pure logic, no app host: archive/backup engines, bridge engine,
│                                 agent-interop tool registry, prompt templates, handoff artifacts
└── Dust companion (Electron)     spawned child process; talks to the app over a local bridge

NotchBridge
├── Mac  : NWListener TLS + minimal HTTP/1.1, URLSession client, USB accessory link
├── Android: Kotlin client (files, messages, display stream receiver)
└── Windows: Rust agent (tray, LocalSend v2.2 engine, virtual display)
        ↕ optional notchbridge-relay (signaling · STUN · TURN)
```

The rules the code follows — layer separation, interruption safety, recoverability — are written
down in [`Notch_Management/AGENTS.md`](Notch_Management/AGENTS.md).

---

## Requirements

- macOS 12.3 or later (deployment target), Xcode 16 or newer
  - The Liquid Glass surface is compiled only with the macOS 26 SDK (Xcode 26); older SDKs build
    the token-based fallback surface
- Node.js 22 for the Dust companion
- JDK 21 and the Android SDK for the Android app
- Rust (edition 2024, `resolver = "3"`) for the NotchBridge workspace

---

## Build and test

### macOS app

```sh
# build, sign locally and stage (does not install)
./make_app.sh

# replace the installed app with this build and launch it
./make_app.sh --install --launch
```

Raw `xcodebuild` works too; the scripts in `Notch_Management/package.json` are the canonical entry
points:

```sh
cd Notch_Management
npm run test:core      # headless core tests (fast, deterministic) — first line of defence
npm test               # app-hosted tests with code coverage
npm run gate:warnings  # fail if a compiler warning appears that is not in the baseline
npm run gate:coverage  # fail on coverage regression
npm run test:release   # release tooling tests (Python)
```

### Dust companion

```sh
cd Dust_Desktop_Pet/dust-desktop-pet
npm ci
npm test               # node --test test/*.test.js
npm start              # run the companion with Electron
```

### Android

```sh
cd NotchBridge_Android
./gradlew testDebugUnitTest
./gradlew :app:assembleDebug
```

### Rust (NotchBridge)

```sh
cargo test --workspace --locked
cargo build --release -p notchbridge-relay
```

The relay is optional and self-hosted; see
[`NotchBridge_Relay/README.md`](NotchBridge_Relay/README.md) for its deployment notes (TLS
certificate, TURN secret, ports).

### CI

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) runs on every push and pull request:

| Job | What it proves |
|---|---|
| Core tests (host-free) | logic regressions, no app host needed |
| Warning baseline | no new compiler warning creeps in |
| Dust companion tests | the Electron companion's pure logic and window wiring |
| App tests + coverage gate | app-hosted behaviour and coverage (runs after core tests) |
| NotchBridge Windows tests | Windows-only behaviour — manual dispatch only |

---

## Repository layout

```text
.
├── Notch_Management/          macOS app, core module, tests, release tooling
├── Dust_Desktop_Pet/          Electron desktop companion
├── NotchBridge_Android/       Android companion app
├── NotchBridge_Shared/        Rust crates shared by the bridge (localsend engine, remote, proto)
├── NotchBridge_Windows/       Windows agent (+ vendored virtual display driver)
├── NotchBridge_MacHelper/     helper bundled in the macOS app
├── NotchBridge_Relay/         signaling / STUN / TURN server
├── docs/                      architecture, protocol, security, per-build reports
├── qa/                        QA tooling and evidence
├── Cargo.toml                 Rust workspace
├── make_app.sh                development build / install / launch script
└── make_app.command           the same script for Finder double-click (--run)
```

---

## Documentation

| Document | Contents |
|---|---|
| [`docs/notchbridge/NOTCHBRIDGE_ARCHITECTURE.md`](docs/notchbridge/NOTCHBRIDGE_ARCHITECTURE.md) | how the bridge is wired into the File Tray |
| [`docs/notchbridge/NOTCHBRIDGE_PROTOCOL.md`](docs/notchbridge/NOTCHBRIDGE_PROTOCOL.md) | wire protocol, message types, error codes |
| [`docs/notchbridge/DEVICE_PAIRING_SECURITY.md`](docs/notchbridge/DEVICE_PAIRING_SECURITY.md) | identity, pairing, trust model |
| [`docs/notchbridge/NETWORK_CONNECTIVITY.md`](docs/notchbridge/NETWORK_CONNECTIVITY.md) | LAN / USB / relay paths, TURN |
| [`docs/notchbridge/WINDOWS_ARCHITECTURE.md`](docs/notchbridge/WINDOWS_ARCHITECTURE.md) | Windows agent design |
| [`docs/release/`](docs/release/) | per-build release, test and audit reports |
| [`Notch_Management/RELEASES.md`](Notch_Management/RELEASES.md) | release history and known limitations |

Reports mark every claim as verified on hardware or `[자동]` (automated only), so unverified
behaviour is easy to find.

---

## Status

- Pre-1.0, developed in build-numbered steps (`v0.1.4_B2` is the current build)
- Some features are still marked as not verified on real hardware in `RELEASES.md` — those notes are
  kept as they are written rather than cleaned up
- Release artifacts (`dist/`), signing material, and QA screen recordings are
  intentionally not in this repository

## License

Proprietary, all rights reserved: no license is granted for reuse, redistribution, or derivative
works. The repository is published for review and reference.

Third-party components keep their own licenses — see
[`NotchBridge_Windows/vendor/vdd/LICENSE.txt`](NotchBridge_Windows/vendor/vdd/LICENSE.txt) (MIT,
virtual display driver).
