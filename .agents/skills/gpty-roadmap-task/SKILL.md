---
name: gpty-roadmap-task
description: "Work one gpty roadmap row end to end by its stable AREA-N ID: pick with scripts/roadmap next, read the detail section, re-verify, implement, run the area's gates once, close with scripts/roadmap close and the evidence. Use when told to proceed with the next roadmap task or to close a row."
---

# gpty roadmap task

19 of the 43 archived gpty sessions contain a "next roadmap item" prompt (30 prompts in total). This is that loop: one row, end to end. AGENTS.md and `docs/content/docs/agents/roadmap-workflow.md` stay normative for *which* row is next and how the ledger is shaped; testing.md for the internals of each gate. This page is the order of operations plus the mistakes that have actually cost time.

The roadmap is an index plus per-area evidence pages:
`docs/content/docs/roadmap/v<major>.<minor>.md` is the queue (`| status | [ID](details/area.md#id) | **Title** |`), and `docs/content/docs/roadmap/details/<area>.md` holds the `## ID` section that is the record.

## 1. Pick, then re-verify the row

- `./scripts/roadmap next` prints the first ⬜ on the earliest unfinished chain page: ID, release, title, detail path. Row order is the priority; the ID is identity, never order. `REL` release-time rows are skipped mid-cycle; select one explicitly with `next --area REL` or `show <ID>`.
- Read the record with `./scripts/roadmap show <ID>` - the detail section and its commits - not the whole chain page.
- **Rows go stale.** They are written on one build and implemented days later: reproduce the claim on the current build before writing code, and re-locate any `file:line` (numbers drift). The fidelity probe pass found rows already fixed, half-fixed, and describing code that had moved.
- Already fixed? Close it with the evidence. Narrowed? Rewrite the detail section to what remains. Obsolete or superseded? Mark it `🚫` and say why in the detail; declined by decision? Mark it `❌` and say why. Never leave a dead row open and never delete it. Never add a "corrections" row.

**Handing a row to another agent:** the plan names signatures, paths, edge cases, exact commands and the acceptance check - never code or prose bodies; the reader has the repository, and a pasted body goes stale.

## 2. Read the guides the area touches

AGENTS.md's table: `testing.md`, `rust.md`, `gdscript.md`, `concept-capture.md`, `inspector-reasoning-omp.md`, `plugins.md`, `security.md`, `pitfalls.md` (and `repo-map.md` for which module owns a behaviour). `security.md` is mandatory for IPC, PTY, filesystem, plugins, networking or secrets — read before editing, not after.

If the row leaves open UI or architectural design choices, settle them with the user in concise rounds (recommended option first) and keep a short **"Decided so far"** summary before writing code.

## 3. Bug rows: reproduce first

A fix without a failing-before observation is a guess. Reproduce on a fresh build, keep what you saw for the commit body, then fix. If a permanent regression test is impractical, say so and smoke the exact scenario instead.

## 4. Implement

- Smallest change that satisfies the row's contract. Migrate every caller, delete the obsolete path — no shims, aliases or re-exports left behind.
- If the row names a security property, close the *door*, not the symptom: the test opens the attack, it does not merely assert a flag is set.
- Cross-references to another roadmap row use its `AREA-N` ID, never `v<page>.md:line` (the line moves with the next edit).
- Scratch scripts and staged scenes are deleted before the commit; they are not committed unless a row says to promote them.

## 5. Gates — once, when the change is complete

| Touched | Gate |
|---|---|
| `crates/**` | `cargo fmt --all`, `cargo clippy --workspace -- -D warnings`, `cargo test -p <crate>`, then `cargo test --workspace` (ci-check runs it serial **and** parallel under an empty `TMPDIR` and fails on any leftover, so a test that writes a socket, store or scratch file needs a `tempfile::TempDir` guard — see `testing.md`) |
| `godot/**` | new `class_name` → `godot --headless --path godot --import` first (GUT resolves global classes only from the importer's cache), then `./scripts/gut-check` (it also compile-checks every `godot/tests/bench/*.gd` entry point); every new `.gd` ships its `.gd.uid` sidecar — `scripts/check-uid-pairs` fails a pair-less script in `ci-check` |
| `#[func]` exports | `./scripts/check-ffi-surface` — a renamed export fails only at runtime, in whichever pane calls it, often only in a log line |
| GDScript palette or widget colour | `./scripts/check-theme-tokens` — a class-body `UiPalette.active()` read or an `add_theme_color_override` pins the mode a widget was built under; `# theme-ok: <why>` is the reviewed exception |
| GDScript interactive control | `./scripts/check-ui-widgets` (+ `--self-test`) — a raw `Button`/`OptionButton`/`CheckBox`/`CheckButton`/`LineEdit`/`SpinBox`/`TextEdit`/`ScrollContainer`/`ColorPickerButton` `.new()` under `godot/scenes/` fails: they are built by `UiWidgets`, which stamps `UiWidgets.META`; `# widgets-ok: <why>` is the reviewed exception |
| Workspace decomposition (`workspace.gd` / coordinators) | `./scripts/check-workspace-extraction` (+ `--self-test`) — 13 `workspace_*` coordinators at their reviewed line/function ceilings, `workspace.gd` at its raw line cap and exact function allowlist; new workspace behaviour belongs in the owning coordinator, and changing the allowlist or a cap is a deliberate ratchet update |
| IPC method / MCP tool | `cargo test -p gpty` — the package is `gpty`; there is no `gpty-cli` package. `mcp.rs` reads the real registrations, the GDScript dispatch arms and every CLI call literal, and `wire.rs` checks translated argument keys against the handler's own |
| any doc/roadmap edit | `python3 scripts/docs-check`; when the edited page is one the documentation bundle carries (everything reachable from `README.md` - the root guides and the `docs/content/docs/{roadmap,changelog,agents}` pages), also `./scripts/build-docs` so `godot/docs.json` is not stale (`--check` names it); a `docs/content/wiki/**` edit runs `build-wiki` and commits `godot/knowledge.json` |
| closing a row | `./scripts/roadmap close <ID>` — it flips the index and writes the `Commits:` line from `Roadmap: <ID>` trailers; `python3 scripts/docs-check` proves the index/detail agreement |
| `docs/data/capabilities/**`, `scripts/check-capabilities`, `scripts/render-capabilities` | `./scripts/check-capabilities` — id grammar, status vocabulary, evidence paths at HEAD, `row` naming a roadmap ID, no URLs; the docs gates in `ci-check` and the `Docs` workflow run it, and the renderer is compiled there too |
| app-visible behavior | `python3 scripts/smoke_pane_api.py`, or `skill://gpty-live-gui-smoke`; UI claims → `skill://gpty-ui-review` (`scripts/ui-capture` stages a state; `scripts/ui-capture-check` proves the captures repeat, and needs a display) |
| README cost figure or the cost chart | `./scripts/measure-cost --check` with a built app (a GPU session; a debug build is not the thing being published), then `./scripts/measure-cost --record` to append the release to `docs/data/cost-history.json` and redraw the SVG — `ci-check` runs both GPU-free halves, `measure-cost --stamp` and `render-cost-chart --check --require-current`, and a change to a tooling script alone is a **tooling-class** range (the class and its script list live in `scripts/ci-classes.env`, described by `docs/content/docs/agents/testing.md`'s tooling-class paragraph): the local gate runs the docs and cost gates plus `run_tooling_scripts` (`bash -n`, a compile, the help/backfill/export-gate/gate-stamp/class-selection/merge-group/pre-push contract fixtures, and a planned backfill) in seconds; the tooling-class gates are local-only, while the workflows tha…
| anything | the push's pre-push hook runs the full `./scripts/ci-check --stamped` (`skill://commit` owns it); hand-run `./scripts/ci-check --summary` only for a gate-runner/app-driver change or when no push follows (full: fmt, workflow lint, docs, clippy, ffi surface, log hygiene, theme tokens, ui widgets, test guards, workspace extraction, the secret scan, the REUSE licence lint, the two GPU-free cost gates, cross-target checks, tests twice, gdext build, import, GUT, live smoke, `cargo audit --deny warnings` over both lockfiles with a `cargo metadata --locked` drift check, `cargo deny check`; `--summary` prints one named result per gate, logs in `/tmp/gpty-ci-check`) |

A missing toolchain SKIPs locally but FAILS under `CI`/`GITHUB_ACTIONS`, so a local PASS can be weaker than CI. Never `--no-verify`. Do not run the full suite mid-flight, do not re-run a gate that already passed, and do not hand-run it before `scripts/pr push` - the hook repeats it.

## 6. Close the row

- Rewrite the **detail section** as the record: what shipped, measured numbers (not adjectives), the tests by name, the failure mode now closed. A reader must be able to tell whether it is done without opening the commit. `./scripts/roadmap record <ID> --body-file FILE` writes it (wrapped, and the index row's title must match), `--append` adds a paragraph (it still needs `--body-file`); `./scripts/roadmap close <ID> --record FILE` writes the body and closes in one call (the title must match too). An `add <AREA> --body-file FILE` body is the whole section: it must open with `**Title** - text` on one line - the index row's title is that line - and prose without it is refused with `section new must start with **Title** - text`.
- `./scripts/roadmap close <ID>` flips `⬜`→`✅` in the index and writes the oldest-first `Commits:` list from `Roadmap: <ID>` trailers only. If it reports no commit, put the trailer in the fix commit's body and retry. `--force` is the opt-in for pre-ledger work: it records the title-line history the refusal prints, or `unrecorded` when even that is empty; a close with neither refuses. A `REL` row also refuses to close while another row under its release heading is open unless `--force`; `audit` fails an early close until the siblings close. Close a `REL` row at its release close-out.
- Closing a bug row means the fix commit declares its `Cause:` class (`docs/content/docs/agents/defect-classes.md`). If that class now has a third member and no mechanical control, add the control's roadmap row now - the class page's review loop owns the threshold.
- Corrections fold into that row's detail.
- Screenshots: the detail ends `Screenshot: *Caption* ([captures](../screenshots/v<page>.md#screenshots)).`; the file and its key live in the release's `screenshots/<page>.md` - numbered boxes where the image needs pointing at (the numbers live in the image and nothing else explains them), or the controls named in words where one capture shows a single surface whole. Never an image inside a row or a chain page.
- A defect found on the way gets **its own row** in priority position, with the evidence that makes it actionable and the fix direction — not a silent fix, not a comment, not folded into this row unless it is genuinely part of this row's contract.
- The changelog is written at release time (`docs/content/docs/changelog/vX.Y.Z.md`); a release's `REL` row carries that work and sits last in the release section, skipped by `next` mid-cycle. Do not write it mid-cycle — do record the user-facing summary the row will need.

## 7. Commit, then stop

Work on a branch, never on `main`: continue on the long-lived `dev` work branch by default, or cut a short-lived branch off `main` when required (`skill://gpty-session-plan` §1), then `skill://commit`; conventional scope; a behavior change and its test land in the same commit; an intentional behavior change gets the reason in the body. A commit that advances the row carries a `Roadmap: <ID>` trailer (e.g. `Roadmap: GUI-188`); the ledger CLI reads it. Push with `scripts/pr push` (`skill://gpty-session-close` closes the session at the pushed branch); merging to `main` is `skill://gpty-merge` when the maintainer calls a merge (`scripts/pr open`, then `scripts/pr land <pr> --approve`). A commit made on `main` by mistake moves to a branch with `git switch -c <branch>` and `git branch -f main origin/main` before the push - `main`'s ruleset rejects a direct push. Before the reply: every call site migrated, docs updated or a row queued for them, the changed path exercised for real (tests alone…

## Maintenance

- The gate table mirrors `scripts/ci-check`; when a step is renamed or added, the script wins — update the table rather than trusting it.
- Canonical public skills are committed at `.agents/skills/<name>/SKILL.md` (symlinked into `.omp/skills`, `.pi/skills`, `.claude/skills`, `.cursor/skills`, `.gemini/skills`, `.opencode/skills`, `.github/skills`, `.grok/skills`), so a clone carries them across harnesses. Keep that copy authoritative: `~/.omp/agent/managed-skills` is lower precedence, and an edit made there reaches nobody else. Personal/machine-only notes belong in gitignored `.agents/skills/personal-*/` or `AGENTS.local.md`.
- **Restructuring chains** - when releases are renumbered or split, preserve the old pages first (`git show HEAD:docs/content/docs/roadmap/<page>.md`), move index rows by their **ID** instead of retyping them (a single open row is `./scripts/roadmap move <ID> <release>`), and verify with a global ID-set diff: extract the `| status | [AREA-N]` IDs from the old and new trees and `comm -23` them. The 2026-11 remap lost one row until that diff caught it. Detail pages are per area and do not move on a chain change; a row whose area is wrong takes a new ID through `./scripts/roadmap rearea`. Then sweep `v0.<n>.<m>` outside the roadmap pages - guide text (`testing.md`, `security.md`), blog links and script comments all repeat release numbers - and finish with `scripts/docs-check`.
- **Never renumber or reuse an ID.** It is the join key for the capability catalogue, commit trailers, PR bodies and cross-page links; a renumber silently breaks all four.
