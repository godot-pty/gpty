---
title: "Roadmap details - REL"
weight: 900
build:
  list: never
---

Every REL row, by ID and in allocation order. REL rows are release-time work for one release: they
stay at the end of that release's queue and are done at its release close-out, not mid-cycle.

## REL-1

**The v0.8.10 changelog covers the atmosphere rows after DOCS-61** - release-time: rewrite
`docs/content/docs/changelog/v0.8.10.md` at the release close-out from the complete
`v0.8.9..v0.8.10` commit range, and update its `CHANGELOG.md` link and date then.

The page committed in `45c0219` and closed with `DOCS-61` in `4bf3d97` was written while 106 v0.8.10
rows were still open (`GUI-233` onward). It covers only rows closed through `45c0219` and carries a
pre-release date; treat it as a draft. Cover every v0.8.10 row closed after `45c0219` with a
user-facing claim and its row ID, re-verify measured figures and captures on the bumped build, and
do not claim unshipped rows. Acceptance: `python3 scripts/docs-check`, `./scripts/build-docs
--check`, `./scripts/roadmap audit`, and `./scripts/roadmap release-check v0.8.10` after
`PROJECT-23` lands and the release closes; close only at release time.

## REL-2

**The v0.8.11 changelog records the ergonomics work** - release-time: write
`docs/content/docs/changelog/v0.8.11.md`, link it from `CHANGELOG.md`, and cover input, sensitive
workspaces, clipboard and links, shell integration, notifications, pane rearrangement and
keybindings, project workspaces and recent directories. Pane rearrangement includes the minimized
pane's reclaimed grid space, sidebar marker and status count; the Float/Dock actions, title-bar drag
and edge/corner resize, z-order/raise and saved float rect/z-order; and the covered-pane pause. Name
the `pane-minimized` and `pane-floating` captures rather than re-deriving them. The changelog also
covers scrollback older than the grid cap, deleting a double-clicked word, optional event sounds,
and the Settings defaults tooltip/reset state.

The pane-rearrangement changelog also covers directional splitting, focused-pane splitting, layout
transpose, N-pane arrangement cycling, and the visual Layout Manager overlay (GUI-234, GUI-235).

## REL-3

**The v0.8.13 changelog and captures record Kanban boards** - the release needs user-facing evidence
after the Godot 4.8 uplift and all Kanban slices land. Write the v0.8.13 changelog from the actual
commit range, covering source-preserving boards, accessible virtualized views, safe
editing/recovery, file routing, nested directories, read-only roadmap indexes, and guarded roadmap
detail-prose editing. Do not claim roadmap index/title/status/provenance editing, WikiPane policy
enforcement, folder moves, multi-file atomicity, or orchestration.

Capture the real bumped application through the release screenshot workflow: single-file board/list,
card/detail editing, dense virtualized lanes, directory breadcrumbs with the folder-lane read-only
explanation, and the gPTY roadmap with protected indexes and a guarded detail-prose edit. Include
both themes where card/label contrast matters, run a vision sanity pass, and link the final
screenshot references from the relevant roadmap details. Re-record after the version bump; never
substitute GUT, a mock scene, or pre-uplift captures.

Acceptance: `python3 scripts/docs-check`, `./scripts/build-docs`, the release capture/vision checks,
and the release runbook's preflight pass. Close only after the real screenshots and user-facing
behavior are verified on the bumped build. The changelog records semantic/deterministic roadmap
generation rather than historical whitespace preservation.

## REL-4

**The v0.9.0 changelog records the instrumentation release** - release-time: write
`docs/content/docs/changelog/v0.9.0.md`, link it from `CHANGELOG.md`, cover the diagnostics pane,
the timer registry, the power-source rules, the idle render loop, the gated budget and the hot-path
scans, the benchmark statistics and `draw_bench` repeats, the PTY feed's second parse, and the
hidden-workspace agent measurement; capture the pane as `v0.9.0_<n>.png`.

## REL-5

**The v0.9.1 changelog records the rendering work** - release-time: write
`docs/content/docs/changelog/v0.9.1.md`, link it from `CHANGELOG.md`, cover the default shell, the
exit footer and restart, the drawn attributes, box/block/braille drawing, the font fallback chain
and the per-pane font fix, the TERM-25 fallback that moves row-run segmentation to Rust when the
gate misses, and capture them as `v0.9.1_<n>.png`.

## REL-6

**The v0.9.2 changelog records the protocol work** - release-time: write
`docs/content/docs/changelog/v0.9.2.md`, link it from `CHANGELOG.md`, cover the colour and text-area
replies, the bell, OSC 52, OSC 7, the kitty/focus/synchronized-output checks and the regression
suite, and use the `v0.9.2_<n>.png` captures.

## REL-7

**The v0.9.3 changelog records the security and release-integrity work** - release-time: write
`docs/content/docs/changelog/v0.9.3.md`, link it from `CHANGELOG.md`, and cover the repository
settings, the release-integrity controls that landed, the consolidated PR tooling and the
workflow-push path.

## REL-8

**The v0.9.4 changelog records the project-files and build-hygiene work** - release-time: write
`docs/content/docs/changelog/v0.9.4.md`, link it from `CHANGELOG.md`, and cover the project files,
the policies, the CI/test fixes, the release profile and dev linker, the CI cache and classifier
split, the macOS runner gating, the tooling-script smoke, the dependency-duplicate audit, the
session tooling (the stamped/narrowable local gate, the roadmap tool, the tooling help contract),
the capture-gate self-test and parallel check, the PTY writer-dead refusal and the input-refusal doc
seam, the review ledger and its gate, and the per-state capture annotation sidecar.

## REL-9

**The v0.9.6 changelog records the distribution and reach work** - release-time: write
`docs/content/docs/changelog/v0.9.6.md`, link it from `CHANGELOG.md`, and cover the installer, GUI
discovery, the MCP bundle and listings, the plugin registry metadata, the README corrections and the
recordings and posts.

## REL-10

**The v0.9.7 changelog records the enterprise readiness release** - release-time: write
`docs/content/docs/changelog/v0.9.7.md`, link it from `CHANGELOG.md`, and cover the immutable
audit logging and air-gapped packaging (administrative guardrails and headless token authentication
ride in v0.11.1).

## REL-11

**The v0.10.0 changelog records the agent backends work** - release-time: write
`docs/content/docs/changelog/v0.10.0.md`, link it from `CHANGELOG.md`, and cover the mid-protocol
failure stderr, multi-provider `gpty-ai` and AGY Inspector adapter, the generalized event socket and
Reasoning layer, the multi-configuration provider picker and hybrid Agent Workspace flow, the guided
Agent Setup wizard, the `godot-pty/gpty-agy` plugin, the host-tools bridge, and OpenAI-compatible
HTTP. Capture the Inspector/Reasoning backend and setup surfaces as `v0.10.0_<n>.png`. Acceptance:
`python3 scripts/docs-check` and `./scripts/build-docs --check` pass; the changelog index and the
release page agree on the version.

## REL-12

**The v0.10.1 changelog records the agent-observability work** - release-time: write
`docs/content/docs/changelog/v0.10.1.md`, link it from `CHANGELOG.md`, and cover blocked/waiting
state, no-integration harnesses, state streaming, the attention queue, turn cost/context,
retry/fallback, the session title, the session list, transcript view, subscription limits, pane
identity and the subagent count chip. Use the v0.10.1 captures. Acceptance: `python3
scripts/docs-check` and `./scripts/build-docs --check` pass; the changelog index and the release
page agree on the version.

## REL-13

**The v0.10.2 changelog records the program-status work** - release-time: write
`docs/content/docs/changelog/v0.10.2.md`, link it from `CHANGELOG.md`, and cover OSC 7501 parsing
and bounds, the capability answer, primary device attributes, `paneStatus` program details, the
blocked title bar and inactive attention, and the Windows ConPTY passthrough mode (TERM-51) the
channel rides there. Use DOCS-51's agent-state page and the v0.10.2 captures.
Acceptance: `python3 scripts/docs-check` and `./scripts/build-docs --check` pass; the changelog
index and the release page agree on the version.

## REL-14

**The v0.11.0 changelog records the daemon extraction** - release-time: write
`docs/content/docs/changelog/v0.11.0.md`, link it from `CHANGELOG.md`, and cover the extraction, the
grid wire protocol and attach/reattach.

## REL-15

**The v0.11.1 changelog records the permission and validation work** - release-time: write
`docs/content/docs/changelog/v0.11.1.md`, link it from `CHANGELOG.md`, and cover the Rust-side
validation, caller permission model, administrative guardrails, and headless bearer-token auth.

## REL-16

**The v0.12.0 changelog records the knowledge-base follow-ups** - release-time: write
`docs/content/docs/changelog/v0.12.0.md`, link it from `CHANGELOG.md`, and cover the heading-anchor
fixes, related-note suggestions, user-customizable templates (daily notes are one use, defaults
decided at pickup), the moved-note link-weight re-link, and shared graph nodes. Capture the shipped
vault, template and graph states as `v0.12.0_<n>.png`. Acceptance: `python3 scripts/docs-check` and
`./scripts/build-docs --check` pass; the changelog index and the release page agree on the version.

## REL-17

**The v0.12.1 changelog records the Markdown authoring work** - release-time: write
`docs/content/docs/changelog/v0.12.1.md`, link it from `CHANGELOG.md`, and cover the lint, toolbar,
outline, find-in-note, image rendering, table editor, wikilink autocomplete, preview depth, editor
conveniences and the near-cap paused preview. Capture the authoring surface as `v0.12.1_<n>.png`.
Acceptance: `python3 scripts/docs-check` and `./scripts/build-docs --check` pass; the changelog
index and the release page agree on the version.

## REL-18

**The v0.13.0 changelog records the platform and media depth** - release-time: write
`docs/content/docs/changelog/v0.13.0.md`, link it from `CHANGELOG.md`, and cover the narrowed
Windows media build, hardware decode, `libdav1d`, FFI fuzzing, the X11 focus fix, Windows
foreground-job detection and translucent/blurred backgrounds. Capture the
platform/media surfaces as `v0.13.0_<n>.png`. Acceptance: `python3 scripts/docs-check` and
`./scripts/build-docs --check` pass; the changelog index and the release page agree on the version.

## REL-19

**The v0.14.0 changelog records the game host and Snake** - release-time: write
`docs/content/docs/changelog/v0.14.0.md`, link it from `CHANGELOG.md`, and cover the pane type, the
host contract, Snake, focus and pause, and high scores.

## REL-20

**The v0.14.1 changelog records the games and release gate** - release-time: write
`docs/content/docs/changelog/v0.14.1.md`, link it from `CHANGELOG.md`, and cover Minesweeper,
falling blocks, the picker and settings, the attention pause, the control surface, the trust
boundary and the soak.

## REL-21

**The v0.8.12 changelog and captures record the Godot 4.8 uplift** - release-time: write
`docs/content/docs/changelog/v0.8.12.md`, link it from `CHANGELOG.md`, and cover the engine pin
bump, the two 4.8-only test fixes, the post-bump engine-surface audit, the cost and performance
re-baseline and the external scanner enrolment once the release's rows land. Capture the bumped
build through the release screenshot workflow as `v0.8.12_<n>.png`. Do not write it mid-cycle; close
only at release time after the complete row set lands. Acceptance: `python3 scripts/docs-check`,
`./scripts/build-docs --check`, `./scripts/roadmap audit` and the release preflight pass.
