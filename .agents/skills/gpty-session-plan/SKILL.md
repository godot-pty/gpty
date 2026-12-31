---
name: gpty-session-plan
description: "Start a gpty work session - a roadmap row set or an ad-hoc task: continue on the long-lived dev work branch (or create a short-lived branch off the latest main when required), for roadmap work pick the next row and judge which adjacent open rows share its context, write the disposable plan in TEMP/, and set the thread-logging and quality rules the session will follow. Use when starting any work session: told to proceed with the next task of a release, to pick up the ROADMAP, or to work an ad-hoc (non-roadmap) task."
---

# gpty session plan

The session lifecycle: this one opens it, `skill://gpty-roadmap-task` executes each
row, `skill://gpty-feature-wrap-up` audits what the work rippled into (expected before
closing a session), and `skill://gpty-session-close` pushes the branch and ends the
session. `skill://gpty-session-retro` is optional and grades how the session worked;
`skill://gpty-merge` is the separate maintainer-called step that opens and merges the
`dev→main` PR. Explicit stop: a session ends at the pushed branch - never open a PR to
`main` during a session. The canonical opening
prompt (any release): *"Proceed with the next task item from the `<release>` release
from the ROADMAP list - pull in more, if there are items that are related or relevant
such that it would benefit us from working on them in the same session in terms of
context, pick them up to implement together. During implementation, if you come across
anything that could benefit from being on the ROADMAP, make edits to that effect so we
never lose track of any threads. Use agents where necessary, and consider the bigger
picture (cohesion, modularity, reusability, documentation: reuse functionality or
create reusable interfaces and abstractions). Ask clarifying questions whenever
required, split the current task if context limits demand it, and log new tasks as
applicable."*

Ad-hoc (non-roadmap) sessions take the same shape without the row language: *"Work on
<task> - branch first (§1), plan per §4, and the thread rule (§5) and quality lens
(§6) apply unchanged."*

## 1. Branch: continue on `dev`, or cut a short-lived branch off current `main`

Day-to-day work accumulates on the long-lived `dev` work branch. Start there by default:

```
git fetch origin
git switch dev
git merge --ff-only origin/dev
```

`dev` freezes while its `dev→main` PR is queued (a push dismisses the approval); if `dev` has
an open PR, wait for the merge (`skill://gpty-merge`) or ask the maintainer before committing.

Cut a short-lived branch off current `main` when the task is an urgent fix, release-prep, or
the maintainer calls for one:

```
git fetch origin
git switch main
git merge --ff-only origin/main
git switch -c <type>/<slug>        # feat|fix|docs|chore + a kebab slug
```

If `--ff-only` refuses, diagnose first: a local branch holding commits the remote lacks is a
stop-and-report (nothing may be discarded), but a dirty tree whose uncommitted edits overlap
the incoming changes is not - `git stash push`, ff-merge, `git switch -c`, `git stash pop`,
and resolve an overlap by hand keeping both sides (measured 2026-12-11: an incoming skill
edit and a local Rules addition in the same file, disjoint hunks, popped clean). Never
commit on `main` (the ruleset rejects the push anyway); a mistaken main commit moves with
`git switch -c <branch> && git branch -f main origin/main`.

Ad-hoc (non-roadmap) sessions: skip §2-3, keep §1's branch discipline, and write the
plan (§4) with one phase per piece of the task instead of per row; §5's thread rule
and §6's quality lens apply unchanged.

## 2. Roadmap sessions: pick the head row and the adjacent ones

- `./scripts/roadmap next` is the head: the first ⬜ non-`REL` row of the earliest unfinished
  release (`REL` release-time rows sit last and are skipped mid-cycle).
  `./scripts/roadmap show <ID>` reads its record; `grep '⬜' docs/content/docs/roadmap/<chain>.md`
  lists the release's open rows.
- Pull an adjacent row into the session only when the shared context saves real work:
  it touches the same files or the same subsystem, one gate proves both, it needs the
  other's output (a capture state of a shipped feature), or its close-out text would
  otherwise strand this session's docs. Rows that merely sit nearby in the queue stay
  queued - priority order is the ledger's, not the session's convenience.
- Say the chosen set back before planning: the head, each pulled row and the one-line
  reason it shares context. This is also the split point: if the set spans more than
  two subsystems or its plan would outgrow one session's context, keep the coherent
  subset and log the rest as an explicit remainder in the plan.

## 3. Roadmap sessions: re-verify before planning

Rows go stale between writing and working. For every row in the set, reproduce its
claim on the current build and re-locate each `file:line` (numbers drift); `git log
--oneline origin/main.. -- <areas>` and the closed rows' `Landed:` paragraphs show
what has moved since. Already fixed closes with evidence; half-fixed gets its detail
rewritten to what remains; obsolete goes `🚫`, declined goes `❌` - never deleted.

## 4. Write the plan to TEMP/

`TEMP/<slug>_PLAN.md` (gitignored - **never the repo root**: an untracked root `.md`
fails `reuse lint` and blocks every commit in the session, measured 2026-12-01).
Shape (the v0.8.8 close-out plan is the reference):

- **Context** - what shipped, what remains, why these rows together, and the end state
  in one sentence ("every row ✅, one commit per row, release images from this build").
- **Phase 0** - the branch commands, plus the gate environment: check
  `godot --version`; when the system binary is 4.8, set `GODOT` to the pinned
  4.7.2 binary for every GUT/ci-check run (testing.md documents the two
  4.8-only failures), so the join does not pay a red rerun.
- **One phase per row** (ad-hoc sessions: per phase of the task) - edits named by file and function (signatures, not bodies -
  the reader has the repository), the tests by name, the acceptance command with its
  expected output, and pre-decided contingencies ("if the floor test names another
  row, do X; do not lower the floor"). A line that plans to *keep* existing code
  as-is is a rendering claim too: where flags interact (a size flag plus
  `clip_text`, an expand plus an alignment), the plan names a capture or a pinning
  test for the combination rather than trusting the read (measured 2026-12-01: the
  centered action's keep-the-clip-as-is line left a zero-width label, and the
  verification capture - not the suite - caught it).
- **Release close-out rows** - if the set contains a release's recapture or `REL`
  changelog row, read `skill://release`'s Screenshots and Cost checkpoints while
  planning the phases, not after: the `vX.Y.Z_1.png` launch grab, the per-preset
  cost-ledger move and the review-pause payload belong to that runbook, and a plan
  written from row text alone maps a staged state frame where the runbook wants a
  window grab (measured 2026-12-08: the v0.8.9 set needed renumbering after PR C
  was already open). Capture evidence with `scripts/ui-capture <state> --save
  docs/static/images/<name>.png` (`skill://gpty-ui-review` owns `--save`) instead of
  capturing to a scratch directory and copying.
- **Verification table** - phase, command, expected; run after that phase's last edit,
  never mid-edit. Do not put a hand-run `./scripts/ci-check` in it: the pre-push hook
  of `scripts/pr push` is the full gate (`skill://commit` owns it), and a hand run
  before the push makes the hook run it again (measured 2026-12-15: three full
  `ci-check` runs in one session, ~5 minutes each).
- **Verify the measurement's precondition, not just its command** - a timing or
  cold-cache row plans the probe that proves the condition held (the cache actually
  missed, the user dir was fresh, the process really started without the env var): a
  warm cache served to a dispatch on `dev` left a "cold" vcpkg run proving nothing
  (measured 2026-12-24, BUILD-308; trap in `pitfalls-platform-ci.md`).

- **Assumptions & contingencies** - the fallbacks chosen now so the session does not
  re-litigate them at 3 a.m.

Commit strategy (roadmap sessions): one commit per row, Conventional scope, `Roadmap: <ID>` trailer,
`Signed-off-by:` last (DCO hook), `Cause: <class>` for fixes; the ledger closes via
`./scripts/roadmap close <ID>` after each row's code commit. Docs and captures that
belong to a row ride in that row's commit. Before closing the session run `./scripts/ocr-review --from origin/dev` over the
session's new commits (fall back to `--from origin/main` when `origin/dev` does not
exist yet; a short-lived branch off `main` keeps `--from origin/main`) and triage
every HIGH/CRITICAL finding (fix it or record the concrete reason); if `ocr` or the
local Basalt endpoint is unavailable, say so out loud rather than skipping silently -
the pre-commit hook is staged-only and advisory. This pre-close scan belongs to an
interactive session; a `scripts/factory` worker yields after local close-out and its
driver runs hosted OCR over the exact round range instead. **Explicit stop:** a session ends at
the pushed branch - run `skill://gpty-feature-wrap-up` (expected before closing), then
`skill://gpty-session-close` pushes with `scripts/pr push` and stops there. Never
open the `dev→main` PR in the plan's last phase: that is `skill://gpty-merge`, called
separately by the maintainer; opening the PR during a session runs the lifecycle
backwards and puts a wrap-up commit on an already-open branch (measured 2026-12-15:
PR #162 was opened with the plan's last phase, then the wrap-up commit needed a
second bot push). `scripts/pr push`, never a raw `git push`: the ruleset requires the
bot as the last pusher of a PR branch, the pre-push guard refuses the hand push, and
`scripts/pr push --reclaim` undoes one that got through (BUILD-177). A branch with an
**open** PR integrates `origin/main` by merge, not rebase: `scripts/pr` never
force-pushes, so a rebased history cannot replace the remote head and the PR sits
CONFLICTING until a merge commit lands (measured 2026-12-08: the planned rebase
pushed-rejected after PR A merged); rebase freely only before the first push.

## 5. Thread rule

Anything found but not fixed becomes a row **the moment it is found**:
`./scripts/roadmap add <AREA> --body-file FILE` with the evidence that makes it
actionable, inserted in priority position (data-loss/correctness, reachable security,
headline features, robustness, polish). Not a comment, not a folded-in aside - the
ledger is what stops the thread from dying with the session's context.

## 6. Quality and reuse lens (planning-time, not review-time)

- Locate the owner first (`docs/content/docs/agents/repo-map.md`, or `find`/`lsp`
  references): the plan extends the owning abstraction - `UiWidgets` for controls,
  `SettingBands` for packing, `KeyboardFocus` for traversal, `UiPalette`/`UiTheme` for
  looks, one crate per core concern - instead of building a second one beside it.
- A new public surface (IPC method, CLI command, MCP tool, GDExtension export) goes
  through `skill://gpty-public-surface` in the same phase, not a follow-up.
- Each phase names the doc mirrors it will need (the wrap-up skill's table) so the
  mirror edit lands in the same commit as the behavior - including the owning
  public skill(s) under `.agents/skills/` when a closed table or contract changes,
  and every user-facing README/prose mention of a changed count or list. Skimming
  the wrap-up table only after the push turns a one-line mirror into a second
  full-gate push.
- Gate costs are planned: scoped gates per phase (`gut-check --select`,
  `cargo test -p <crate>`, one audit command), and the full suite once in the
  push's pre-push hook - not by hand at the join.

## 7. Delegation plan

Independent subsystems split to concurrent agents; shared files stay with one owner
(the integration owner applies cross-cutting edits). Agent tasks carry full slice
requirements (files, APIs, edge cases, acceptance) - agents start blank and inherit
no conversation. Sequenced dependencies run inline; a child that needs a sibling's
answer asks it directly rather than guessing. When a delegated slice runs
throwaway tests or probes, have the agent archive the exact files under TEMP
alongside its result before deleting them - the join re-runs each
evidence-producing command (measured 2026-12-15: three reproduction agents
deleted their temp tests per contract, and two had to recover them from their
transcripts before the join could re-run).
Before fanning out a `tasks[]` batch, confirm the local model endpoint its agents
use is serving (start per `AGENTS.local.md`); a dead endpoint shows up only as
children retrying for minutes (measured 2026-12-24). A wave's commits pass the
pre-commit `--fast` gate, which includes the `tooling` step (`tooling-smoke`):
when a row edits a script whose fixtures `tooling-smoke` exercises, the batch that
owns those fixtures lands in the same wave - else every commit attempt is rejected
after minutes (measured 2026-12-24: sixteen wave-1 commits queued behind a wave-2
fixture update).
While a `tasks[]` batch runs, never emit a status-only turn: pair each completion's
todo update and state probe with the next real call or `wait` (measured 2026-12-24:
0.97 tool calls per request over 244 main requests at a 267k mean prompt - every
solo bookkeeping round re-sends the whole context).


## 8. Acceptance for this skill

On `dev` or a named short-lived branch off current `origin/main`, `TEMP/<slug>_PLAN.md` exists with a phase
per row (ad-hoc sessions: per phase of the task), verification commands with expected
outputs, the thread rule restated, and todos seeded. Report the chosen set and the
remainder (roadmap sessions), then execute - the plan is disposable working memory,
not a deliverable; delete or archive it at close-out.
