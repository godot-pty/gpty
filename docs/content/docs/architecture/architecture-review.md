---
title: "Architecture Review"
weight: 10
---

Reviewed 2026-12-14 against `main` at `65d1415` (measurements, counts, and roadmap re-sequencing updated
2026-12-18 against `dev` at `8834b31`). The review draws on four source-grounded module maps (Rust
backend, Godot frontend, trust boundaries, roadmap), direct spot-checks of load-bearing lines,
churn/size measurements, and the roadmap ledger. Citations are repository-relative.

## 1. Current-state system map

### Runtime topology
One Godot process is the application host:
- GDExtension `GptyTerminal` (Node2D) wraps `SpawnedTerminal`; process statics hold
  `ENGINE: WorkspaceEngine`, `RUNTIME` (2 tokio workers), `PENDING_REQUESTS`/`PENDING_RESPONSES`,
  event socket queues/subscriptions, `NEXT_TERMINAL_ID` (`crates/gpty-gdext/src/lib.rs:67-80`,
  `crates/gpty-gdext/src/ipc.rs:45-52`, `crates/gpty-gdext/src/omp_events.rs:251-341`).
- One Godot main thread runs `Workspace` (root Control), 17 autoload managers/stores, all panes,
  and — each frame — the control-plane poll loop (`godot/scenes/terminal/workspace.gd:3203-3217`,
  `3536-3565`).
- Rust crates: `gpty-core` (PTY/grid/parser/capture/history/vault/pure logic), `gpty-ipc`
  (JSON-RPC transport/server/client), `gpty-cli` (CLI+MCP over IPC), `gpty-gdext` (FFI edge +
  process-local state), `gpty-ai`, `gpty-media`, `gpty-plugin`.

### Data flows
| Flow | Path | Where it lives |
|---|---|---|
| PTY output | reader OS thread -> bounded channel -> engine task -> LineParser/OSC + capture matcher -> `TermGrid::feed` under grid mutex -> GDScript polls getters per frame -> `TerminalPane._draw` | `crates/gpty-core/src/engine.rs:350-417,905-1050`, `crates/gpty-core/src/pty.rs:608-676`, `crates/gpty-core/src/term.rs`, `godot/scenes/terminal/terminal_pane.gd:596-601,1078-1210` |
| PTY input | GDScript -> FFI `PtyTerminalHandle` -> stdin channel -> writer thread | `crates/gpty-core/src/engine.rs:100-125,1080-1115`, `crates/gpty-core/src/pty.rs:700-722` |
| Control plane | CLI/MCP/agent -> JSON-RPC socket -> `IpcServer` (peer-UID, optional secret, 64 KiB framing, 16 connections) -> native (`version`, `shutdown`, `vaultSearch`, `vaultRead`) or `PENDING_REQUESTS` -> GDScript per-frame drain -> `WorkspaceIpcHandlers` -> `respond_ipc` oneshot | `crates/gpty-ipc/src/server.rs:19-28,232-260,830-885`; `crates/gpty-gdext/src/ipc.rs:45-109,279-341`; `godot/scenes/terminal/ipc_handlers.gd:92-209,259-820` |
| Events | pane program -> event socket -> per-terminal capability (`ompEvent`) / session registration -> queues -> GDScript `drain_agent_events` -> Reasoning pane + agent badge | `crates/gpty-gdext/src/omp_events.rs:379-440,681-700`; `crates/gpty-gdext/src/bridge_api.rs:178-190` |
| History/vault | SQLite+FTS5 under `user://`; history writer thread per pane; vault ops on blocking pool | `crates/gpty-core/src/history.rs:545-590,740-807`, `crates/gpty-core/src/vault.rs:1422-1508`, `crates/gpty-gdext/src/vault_ipc.rs:48-63` |
| Media / cli-view / AI / markdown | own threads/sessions/parsers; FFI classes `GptyMedia`, `GptyCliView`, `GptyAi`, `GptyMarkdown` | `crates/gpty-media`, `crates/gpty-core/src/cli.rs`, `crates/gpty-ai`, `crates/gpty-gdext/src/{media_api,cli_view,ai,markdown}.rs` |

### State ownership
- **Rust/live:** per-pane PTY, grid (`Arc<Mutex<TermGrid>>`), capture queues, history SQLite
  handle, vault index, plugin/media backends, IPC/event servers; statics above.
- **GDScript/persisted (17 autoloads + panes):** `workspaces.json` (layout/tiles/workspace ids),
  `settings.json`, `concepts.json`, `profiles.json`, `pane_env.json`, `pane_cwd.json`,
  `pane_schemes.json`, `pane_inspector.json`, `trusted.json`, `vaults.json`, `link_weights.json`,
  `saved_commands.json`, knowledge cache; renderer override in `user://override.cfg`
  (`godot/project.godot:27-43`; `godot/scenes/autoloads/*.gd`; `godot/scenes/autoloads/workspace_store.gd:14-116`).
- **Policy in GDScript:** `PaneTypes` settings schema/source filters and plan-key/trust predicates
  (`godot/scenes/panes/pane_types.gd:146-300,318-500,530-532,655-658`), `Workspace` trust dialogs
  and activation (`godot/scenes/terminal/workspace.gd:2506-2578`), `TrustedStore`, `VaultRegistry`
  mirror, IPC param validation and handler dispatch (`godot/scenes/terminal/ipc_handlers.gd:61-209`),
  plugin review (`godot/scenes/terminal/workspace.gd:3752-3805`).
- **Restore:** `Workspace._init_workspaces` loads store -> trust gate -> `_build_workspaces` ->
  `_restore_into` -> `_attach_pane_into` (`godot/scenes/terminal/workspace.gd:2278-2496`); Rust
  `start_shell` reads SQLite history into the grid (`crates/gpty-gdext/src/lib.rs:310-350`).

### Measurements (baseline 2026-12-14 `65d1415`; refreshed 2026-12-18 `8834b31`)
- ~148k tracked lines (at `65d1415`): Rust ~45.7k (`gpty-core` 18.3k, `gpty-cli` 8.8k, `gpty-gdext`
  7.6k, `gpty-ai` 3.2k, `gpty-ipc` 3.1k, `gpty-media` 3.1k, `gpty-plugin` 1.5k); non-test GDScript
  ~40k; test GDScript ~42k.
- Largest Godot files (`8834b31`): `workspace.gd` 4499, `settings_panel.gd` 3060,
  `terminal_pane.gd` 2867, `wiki_pane.gd` 2266, `vault_graph_3d.gd` 2211, `sidebar.gd` 1427,
  `vault_graph_view.gd` 911.
- Churn since 2026-09-01 (1578 commits at `65d1415`), code files: `workspace.gd` 132,
  `ui_capture.gd` 78, `terminal_pane.gd` 78, `settings_panel.gd` 59,
  `crates/gpty-gdext/src/lib.rs` 56, `sidebar.gd` 41, `wiki_pane.gd` 41, `terminal_manager.gd` 40,
  `pane_types.gd` 40, `ipc_handlers.gd` 38 — the hub files are also the most-changed: change
  amplification is measured, not assumed.
- Control surface: 23 methods routed through GDScript in `crates/gpty-gdext/src/ipc.rs:293-328`
  and dispatched in `godot/scenes/terminal/ipc_handlers.gd` (3 special `if method ==` branches + 20
  `match method` arms, checked by `crates/gpty-cli/src/commands/mcp.rs:527-554`); 4 native on the
  control socket (`version`, `shutdown`, `vaultSearch`, `vaultRead`); 3 on the event socket
  (`ompEvent`, `subscribe`, `eventsPoll`).
- Roadmap (after 2026-12-18 re-sequencing): 402 open rows (v0.8: 205, v0.9: 84, v0.10: 34,
  v0.11: 10, v0.12: 28, v0.13: 8, v0.14: 16, v1.0: 6, future: 11); 741 done.

## 2. Load-bearing assumptions — stress test

1. **"Control surface is a thin client API over a Rust core."** False today. The Rust side is a
   queue + transport; most verbs execute in GDScript on the Godot frame
   (`crates/gpty-gdext/src/ipc.rs:45-109,283-341`; `godot/scenes/terminal/workspace.gd:3523-3558`).
   A stalled GUI turns valid API calls into 5s/70s/300s timeouts; API behaviour depends on rendering.
2. **"Rust owns the core; Godot is a renderer."** Partly true for PTY/grid/history/vault/media,
   false for policy and orchestration: trust, pane-type schemas, param validation, plugin review,
   vault allowlist mirror, restore ordering live in GDScript. This split is the root of both
   the monolith and the daemon-extraction cost.
3. **"The daemon extraction (v0.11) is a packaging step."** No. PTY lifetime is the GDExt node
   lifetime (`SpawnedTerminal::drop` aborts the task; `PtyHandle::drop` SIGKILLs the process
   group, `crates/gpty-core/src/engine.rs:148-180`, `crates/gpty-core/src/pty.rs:441-466`), identity/
   state are process statics, and policy/dialog coupling is GUI-bound. It is a state-ownership
   redesign, not a process split. Several roadmap rows already assume its result (see §4).
4. **"One persistence convention."** `BasePersistenceManager` is one convention, but the fallback
   writes directly through the target path after rename failure
   (`godot/scenes/autoloads/base_persistence_manager.gd:317-323,360-364`, contradicts
   `docs/content/docs/agents/security.md:25`), JSON reads are unbounded (`:210-225`), each store
   has ad-hoc schema/version handling, per-pane stores key by `attachment_id`/workspace id, and
   the vault allowlist mirror only refreshes at load/write
   (`godot/scenes/autoloads/vault_registry.gd:86-96`). Fine for GUI-only; under daemon/multi-client
   it is split-brain ready.
5. **"Same-UID is trusted, panes are separate."** Panes run as the same UID. The control socket
   accepts any same-UID peer; `GPTY_SECRET` is optional and macOS has no hiding mechanism
   (`crates/gpty-core/src/hardening.rs:16-18,113-117`). Event `subscribe`/`eventsPoll` have no
   capability check and fan out all terminals' events to any same-UID client, including pane
   children (`crates/gpty-gdext/src/omp_events.rs:379-440,681-700`). Plugin concepts load without
   `TrustedStore` gating (`godot/scenes/autoloads/concept_manager.gd:230-295`). Text reads are
   path-TOCTOU (`godot/scenes/panes/text_read.gd:29-46`). MCP exposes
   `pane-run`/`inject`/`broadcast`/`profile-load` as full local control
   (`crates/gpty-cli/src/commands/schema.rs:51-110`).
6. **"The closed pane registry is a simple table."** Registration is split between
   `PaneTypes.ALL` (`godot/scenes/panes/pane_types.gd:4-16`), `TerminalManager._PaneScripts`
   (`godot/scenes/terminal/terminal_manager.gd:22-31`), `PaneBody` contract, settings schema, IPC
   schema, and per-pane stores; adding a pane or setting touches 4–5 files
   (`godot/scenes/terminal/workspace.gd:221-288`).
7. **"Roadmap rows are independent."** Clusters share roots: GUI-owned state/frame-polled IPC
   (GUI-157, GUI-149, GUI-152, IPC-36/41, CORE-26/27/28, TERM-26); scrollback/history model
   (TERM-42/48/59, SEC-57, GUI-168, CORE-28); trust sprawl (SEC-57/60/61, PLUGIN-1..9, IPC-39,
   SEC-59, CORE-29/30/31, GUI-163/167); GDScript hot paths (v0.9.0 batch GUI-146..154, TERM-23..26/62,
   WIKI-32..36, MEDIA-13, AGENT-14, IPC-36); persistence duplication (CORE-25/32, PLUGIN store).

## 3. Risk register (ranked cost x likelihood)

| # | Risk | Evidence | Consequence | Horizon |
|---|---|---|---|---|
| R1 | Control plane coupled to Godot frame loop | `crates/gpty-gdext/src/ipc.rs:45-109,283-341`; `godot/scenes/terminal/workspace.gd:3203-3217,3536-3565` | API stalls/timeouts with a stalled/frozen GUI; headless impossible; every control feature is a UI feature | now; v0.9.0 / v0.11 |
| R2 | PTY/session lifetime tied to Godot node | `crates/gpty-core/src/engine.rs:148-180`; `crates/gpty-core/src/pty.rs:441-466` | GUI close/restart kills agents; no reattach/daemon; GUI-167 & CORE-28 unachievable without redesign | now; v0.11 |
| R3 | Policy/trust enforced in GDScript, split across layers | `godot/scenes/panes/pane_types.gd`, `godot/scenes/terminal/workspace.gd:2506-2583,3752-3805`, `godot/scenes/terminal/ipc_handlers.gd` | bypasses via new paths; daemon/headless must re-implement or lose refusals | now; v0.11.1 |
| R4 | Event stream global same-UID read fan-out; pane children can read all agent metadata/thinking | `crates/gpty-gdext/src/omp_events.rs:379-440,681-700`; `crates/gpty-gdext/src/lib.rs:220-227` | cross-pane information leak; agent prompt injection substrate | now |
| R5 | Grid mutex shared by engine + render poll; nested with SQLite in restore; per-pane threads | `crates/gpty-core/src/engine.rs:905-970`; `crates/gpty-gdext/src/lib.rs:313-349,416-450`; `crates/gpty-core/src/store.rs:24-52` | flood/slow store stalls rendering; thread/lock scaling per pane | now; TERM-26 etc. |
| R6 | Monolith change amplification | `workspace.gd` 4499 lines/132 changes; settings 3060/59; terminal_pane 2867/78; wiki 2266; vault_graph_3d 2211 | regressions across unrelated flows; slow delivery | now; GUI-157 (v0.9.0) |
| R7 | Persistence schema scatter + unsafe fallbacks | `godot/scenes/autoloads/base_persistence_manager.gd:210-225,317-323,360-364`; `godot/scenes/autoloads/vault_registry.gd:86-96` | symlink write-through, memory blowups, split-brain state on multi-client/daemon | now; v0.11 |
| R8 | Pane type / setting registration drift | `godot/scenes/panes/pane_types.gd`, `godot/scenes/terminal/terminal_manager.gd:22-31`, `godot/scenes/terminal/workspace.gd:221-288` | new panes/settings miss one layer; trust/schema bypass | now |
| R9 | Roadmap ordering/implicit decisions | v0.8.11 GUI-167/SEC-57, v0.9.7 IPC-39/SEC-59 vs v0.11 CORE-26; DCO-only vs PROJECT-9; GUI-170 vs TERM-57; CORE-29 vs v0.14 | rework, churn, or broken promises; decision debt compounds | next releases |
| R10 | Licensing/relicensing path gap | `docs/content/docs/roadmap/details/project.md:47,105`; PROJECT-9 moved to v1.0 per ADR-0007 | proprietary exception cannot be granted without contributor consent (DCO is not a CLA/grant) | deferred to v1.0 |
| R11 | macOS secret exposure | `crates/gpty-core/src/hardening.rs:16-18,113-117` | pane program reads GUI `GPTY_SECRET`; control socket auth weaker than documented | platform gap |

## 4. Roadmap stress test

### Ordering hazards (audited & re-sequenced 2026-12-18)
| Row | Release | Assumes / Constraint | Resolution |
|---|---|---|---|
| GUI-167 project workspaces (`docs/content/docs/roadmap/details/gui.md:4075`) | v0.8.11 | previously claimed daemon survival/reattach in v0.8.11 | Re-scoped: v0.8.11 delivers `gpty open` + profile binding; GUI-close survival/reattach stays in `CORE-28` (v0.11.0) |
| SEC-57 sensitive workspace (`docs/content/docs/roadmap/details/sec.md:1148`) | v0.8.11 | previously wrote "resting on the v0.11.1 permission item" | Re-scoped: enforced in-process at the single target resolver + `HistoryStore` (no exception for any socket caller), carried into Rust core by `CORE-33` (v0.9.0) and `SEC-60` (v0.11.1) |
| CORE-33, IPC-45, CORE-34 architectural foundation | v0.9.0 / v0.9.3 | previously sat in v0.11 after 324+ feature rows | Moved ahead to v0.9.0 (`CORE-33`, `IPC-45` after `GUI-238`) and v0.9.3 (`CORE-34` after `SEC-64`) so `v0.9.1+` and `v0.10` build on core authority and the manifest |
| IPC-39 headless mode + bearer auth (`docs/content/docs/roadmap/details/ipc.md:742`) | v0.11.1 | requires `gptyd` (`CORE-26` in v0.11.0) | Moved from v0.9.7 to v0.11.1 after `SEC-60`/`SEC-59` |
| SEC-59 admin policy (`docs/content/docs/roadmap/details/sec.md:1200`) | v0.11.1 | daemon/secret policy enforcement in core | Moved from v0.9.7 to v0.11.1 after `SEC-60` |
| IPC-40 text refers to "permission item above" (`docs/content/docs/roadmap/details/ipc.md:754-764`) | v0.11.1 | `SEC-60` listed after it previously | Reordered in `v0.11.md`: `IPC-41` → `SEC-60` → `IPC-40` |
| GUI-170 XWayland opacity unavailable (`docs/content/docs/roadmap/details/gui.md:4159`) | v0.8.11 | precedes `TERM-57` (v0.13.0) translucent backgrounds | Already in dependency order; `TERM-57` Wayland translucency depends on `GUI-170`'s driver decision landing first |
| CORE-29 pane vocabulary adds `game` to closed pane set (`docs/content/docs/roadmap/details/core.md:491`) | v0.14.0 | built-ins only | `CORE-29` already constrains `sanitize_tile` to a closed set of built-in game IDs (no third-party games or arbitrary files) |
| PROJECT-9 commercial/licensing exception (`docs/content/docs/roadmap/details/project.md:105`) | v1.0.0 | relicensing authority | DCO-only, CLA excluded (`docs/content/docs/roadmap/details/project.md:47`); deferred to v1.0.0 per ADR-0007 |

### Root-cause clusters (many rows, one engine fix)
- **GUI-owned state + frame-polled IPC:** GUI-157, GUI-149, GUI-152, IPC-36, IPC-41, CORE-26/27/28,
  TERM-26. The daemon/core-authority decisions clear or reframe these.
- **History/scrollback model:** TERM-42, TERM-48, TERM-59, SEC-57, GUI-168, CORE-28; grid-memory cap vs
  SQLite split without one read/replay model.
- **Trust/capability sprawl:** SEC-57/60/61, PLUGIN-1..9, IPC-39, SEC-59, CORE-29/30/31, GUI-163/167;
  each row invents a user-owned store/policy path.
- **GDScript hot paths:** v0.9.0 batch (GUI-146..154, TERM-23..26/62, WIKI-32..36, MEDIA-13,
  AGENT-14, IPC-36) — interpreter-bound loops and per-item FFI crossings.
- **Persistence duplication/safety:** per-store schema/version/caps/atomicity drift, vault mirror,
  plugin caps/skew, CORE-25/32 races.

### Rows that are actually architecture decisions
CORE-26/27/28 (daemon/wire/reattach), IPC-39 (auth/remote), IPC-41 (validation boundary), SEC-60
(caller permissions), SEC-57/58/59 (sensitive/audit/admin), GUI-157 (workspace decomposition),
TERM-58 (renderer), PLUGIN-1/2/9 (trust/execution), TERM-48 (HistoryStore marks), CORE-29/31
(pane vocabulary/daemon-local state), PROJECT-9 (licensing framework, deferred to v1.0).
Point fixes stay point fixes (e.g. TERM-33, TERM-49/50, GUI-162/165, WIKI-37/38/52, PLUGIN-17/18,
SEC-51, GUI-170).

### What the roadmap does not answer
1. Who owns mutable workspace state when GUI, `gpty attach`, CLI, and remote clients coexist; conflict
   resolution; where layout/profile/trust stores live.
2. Default permission policy + cross-platform caller identity (cgroups/proc vs proc_pidinfo vs Windows
   snapshot; "unsupported platform keeps today's behaviour"); grant admin for headless; identity
   across reattach.
3. Durable plugin capability/execution endgame (argv actions already executable; events/links/build/
   startup declared-not-run; signing/registry trust; will third-party pane code ever be allowed?).
4. Terminal rendering target: Control `_draw` vs instanced-quad; performance/quality contract across
   Forward+/Compatibility, X11/Wayland/XWayland, Accessibility/IME.
5. Commercial/support boundary: proprietary exception mechanics under DCO-only; guarantees for
   open vs enterprise/air-gapped builds and telemetry.

## 5. Positioning lens: Godot-GUI-first

**gPTY is a Godot-native visual workspace for running and observing terminal/agent/media/knowledge
panes; terminal/multiplexer parity is the floor, not the goal.** Project robustness is the primary
driver: prefer slower, methodical, architecturally evaluated changes over speed when they conflict.
Consequences for the architecture:
- Daemon/attach extraction stays essential — as the substrate that makes the GUI robust and
  multi-client/headless capable, not as a bid to out-multiplex terminal multiplexers. ADR-0001/0002
  make Godot a first-class client of the core, which also unlocks companion clients/remote later.
- The Godot surface is where the differentiator lives: graph/3D vault views, concept graph, media,
  overlays/effects, pane chrome, accessibility. ADR-0006 (UI modularity, single pane registry, FFI
  snapshots/diffs) is a product investment, not just cleanup.
- Roadmap filter: every new row/project names which of these it serves: (a) terminal parity floor,
  (b) substrate/daemon/control-surface trust, or (c) Godot visual differentiation. Rows that serve
  a companion project must strengthen that substrate or the wedge.

## 6. Accepted decisions

The review's decisions are recorded as accepted ADRs in this section. They bind through v1.0 and
are revisited at v1.0, alongside falsifiable early-revisit triggers recorded in each ADR:
1. [ADR-0001: Core authority and state ownership](adr-0001.md) — Rust core domain is the single
   authority for live session state (and defines ownership across all non-terminal bridges); Godot is
   the view; in-process first (`v0.9.0` `CORE-33`), then transport swap to `gptyd` (`v0.11.0`).
2. [ADR-0002: Daemon seam and wire protocol](adr-0002.md) — `gptyd` owns PTY/grid/history/registry/
   events plus `cli_view`/`inspector` sessions; control JSON-RPC + versioned attach channel with
   snapshots/diffs, slow-client resync, and reattach; UI attach vs control socket split.
3. [ADR-0003: Control-surface contract and versioning](adr-0003.md) — one machine-readable method
   manifest (covering the 23 GDScript-routed + 4 native control methods plus 3 event methods:
   schemas, capability class, handler location, version); Rust validation; CLI/MCP derived/checked.
4. [ADR-0004: Trust boundary and permission model](adr-0004.md) — caller classes (`user-UI` vs
   `local-control` vs `pane-child` vs `remote`), capability grants, default-deny + OS/cgroup
   classification + per-pane tokens for pane children, event scoping, strict no-exception sensitive
   workspaces (`SEC-57`), unified plugin consent, descriptor-safe file reads, macOS secret handling.
5. [ADR-0005: Persistence, schemas and migration](adr-0005.md) — split domain/session state vs user
   prefs vs trust records vs derived indexes (`v0.9.3` `CORE-34` alongside `SEC-64`); versioned
   schema + migration; bounded/atomic no-symlink writes; stable IDs; one store service.
6. [ADR-0006: Godot UI architecture and pane registry](adr-0006.md) — extract `Workspace`
   controllers, split `SettingsPanel`/`TerminalPane`/`WikiPane`/`VaultGraph3D`, core-backed schema
   + single UI `PaneDescriptor` registry, consolidate remaining per-frame FFI getters onto the
   existing generation-gated diff path, measured performance budgets.
7. [ADR-0007: Positioning, scope and companion projects](adr-0007.md) — Godot-GUI-first thesis;
   roadmap filter; companion projects only if they strengthen the substrate/wedge; PROJECT-9
   deferred to v1.0.
8. [ADR-0008: Open-source visibility policy](adr-0008.md) — public architecture/ADRs/skills/docs;
   private working material, unpatched security exploit PoCs, personal/commercial configs.
