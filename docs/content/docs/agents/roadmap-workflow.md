---
title: "Roadmap Workflow"
weight: 12
---

The roadmap is a prioritized queue. `ROADMAP.md` is the root index; each release chain is a page under `docs/content/docs/roadmap/` (`v0.1.md` … `v1.0.md`, `future.md`); each row's evidence is a section on `docs/content/docs/roadmap/details/<area>.md`. The Hugo site renders the chain pages as children of the Roadmap section, and `docs/content/docs/roadmap/_index.md` renders `ROADMAP.md` as the section's front page. The stable ID is the join key: the capability catalogue, commit trailers and cross-references name a row by `AREA-N`, never by its title.

`scripts/roadmap` is the reader and writer. Start a task with `./scripts/roadmap next`; read `./scripts/roadmap show <ID>` instead of the chain page - the page is the queue, the detail section is the record. The other commands are `next-id`, `add`, `move`, `record`, `close`, `rearea`, `stats`, `release-check` and `audit`.

## Anatomy

Index row, on a chain page:

```markdown
| ⬜ | [GUI-188](details/gui.md#gui-188) | **The app reports its own cost: frame time, CPU, memory and power** |
```

Detail section, on `details/gui.md`:

```markdown
## GUI-188

**The app reports its own cost: frame time, CPU, memory and power** - the failure
observed, the fix, the measured numbers and the tests by name.

Commits: 1a2b3c4, 5d6e7f8
```

- **Status:** `⬜` open, `✅` completed, `🚫` dropped or superseded, `❌` won't fix. A dropped row keeps its detail and says why; a won't-fix row records why the work was declined and carries no `Commits:` line. Neither is picked and neither is closed as done.
- **IDs:** an uppercase area prefix plus a number (`GUI-188`). The prefix is the area, which is why there is no Area column. An ID is allocated once (`./scripts/roadmap next-id GUI`) and is never renumbered or reused. A row that moves between releases or chains keeps its ID, and its detail section does not move: detail pages are per area, the index is per release. A wrong area is a new ID through `./scripts/roadmap rearea <ID> <AREA>`, open rows only; a `REL` target places the row at the end of its release section.
- **Release-time rows (`REL`):** the `REL` area owns work for one release's close-out (its changelog and captures). A `REL` row stays last in its release section and is the section's only `REL` row: `add`, `move` and `rearea` refuse a second one. `next` skips it mid-cycle, while `next --area REL` returns it and `factory --row ID` selects one. `close` refuses a `REL` row while another row under the same release heading is open unless `--force`, and `audit` fails a `REL` row that is not last or was closed with open siblings.
- **Priority:** position on the chain page is the priority. IDs are identity, not order; never sort the queue by ID.
- **Title:** a pointer, not the record. Keep it a phrase; the sentence, evidence and commit list belong to the detail.

## Queue rules

- **The queue is the priority:** within a release, row order *is* the priority, and the first unchecked non-`REL` row (⬜) in the earliest unfinished release is the answer to "what's next" (`./scripts/roadmap next`). `REL` release-time rows are skipped unless `--area REL` is named; `--json` returns `[]` when only `REL` rows remain. `next --limit N` lists more, `--chain PAGE`, `--release RELEASE` and `--area AREA` narrow the same query, and `--json` prints a list for a tool to read.
- **Release-time rows stay last:** a release's `REL` row sits at the end of its section and is not picked mid-cycle; `add` without an anchor, `move` and `rearea` keep `REL` rows last and refuse a second `REL` row in the section. Close it at the release close-out after its siblings close.
- **Open counts are data, not prose:** `ROADMAP.md`'s release-chain list carries each page's open count (`- planned, 114 open`). `./scripts/roadmap stats --write` writes it, `add`, `move` and `close` refresh it, and `./scripts/roadmap audit` fails a stale line.
- **Release chain order:** open the chain pages in version order; `future.md` is never picked from.
- **Read the record, not the page:** `./scripts/roadmap show <ID>` prints one row's section and its commits, and `next --json`/`stats --json` print data for a tool. Pasting a whole chain or detail page spends context on rows the task does not touch.
- **No separate grouping:** no headings by origin or carry-over. Finished rows stay in place, and the changelog carries the user-facing release notes.

## Factory rounds

`scripts/factory` automates local roadmap sessions on the long-lived `dev` branch. It
uses OMP's configured default model and is development tooling, not a gPTY runtime
feature. It never opens or approves a PR, merges to `main`, or syncs `main` back into
`dev`. The [factory operator guide](../../../../scripts/factory-readme.md) covers
credentials, hosted OCR setup, every option, budgets, artifacts and recovery. Run
`scripts/factory --help` for the concise limit summary; the common selections are:

```bash
scripts/factory --row PROJECT-20       # exactly one open row
scripts/factory --release v0.8.12      # drain this release's open rows
scripts/factory --area BUILD           # drain BUILD rows in roadmap priority order
scripts/factory --rounds 0             # drain the selected scope, subject to budgets
scripts/factory --dry-run              # local selection only; no fetch/model/OCR/writes
scripts/factory --resume               # resume one interrupted round, then stop
```

The selectors are mutually exclusive; without one, global roadmap priority applies.
`roadmap next --json --release RELEASE` and `--area AREA` are the machine selection
interface, and an empty JSON selection is `[]` with exit 0. Global and `--release`
selection skip `REL` release-time rows, so a drain stops cleanly when only `REL`
rows remain; `--area REL` still selects them and `--row ID` picks one explicitly. A
round may pull related rows only where the lifecycle permits and within the selected
scope. New findings still follow the thread rule; they are not relabelled to widen a
factory selection.

The driver owns the state machine and private artifacts under
`TEMP/factory/<round-id>/`. A fresh worker plans, implements, commits, wraps up and
runs a retro only for a concrete process finding. It performs the local half of
`skill://gpty-session-close` and yields without pushing. The driver then runs hosted
OCR over exactly `round_start_sha..HEAD`. Configure its provider/model with
`--ocr-provider`/`--ocr-model` or `GPTY_OCR_PROVIDER`/`GPTY_OCR_MODEL`; local Basalt
fallback is refused. OMP and OCR provider settings are separate, even when the same
hosted model is desired. OCR timeout and token budgets are independent of OMP's cost
cap because OCR reports do not expose dollar-cost telemetry. The auto-approved worker
is not a sandbox and hosted OCR receives the selected source diff; the trust boundary
and credential rules live in [Security rules](security.md).

Every worker that changes `scripts/**`, `githooks/**`, or a tooling schema/test applies
the [Script & tooling review](tooling-review.md) checklist before committing: walk
sibling paths, platform variants, and direct callers for each hazard, and put
directly equivalent fixes in the same root-cause commit. Triage records sibling
locations in a confirmed finding's evidence; a separately confirmed finding still
gets its own fix step and commit.

Every OCR finding is triaged before any fix. A triage-only worker records confirmed
or unconfirmed dispositions with evidence in `ocr-triage.json`; per-scan copies
preserve earlier evidence, and identical findings carry their prior disposition
forward by fingerprint without re-running triage. Unconfirmed findings produce no
code change. Each confirmed finding gets a fresh fix worker, one focused check and
one commit. Only a confirmed fix triggers another OCR scan. Missing/failed OCR, an
untriaged finding, an unresolved confirmed finding, a repeated confirmed finding
after two fixes, or an exhausted budget prevents the push. Budget-limit flags can
override persisted limits on `--resume`.

A completed round has a clean tree, signed descendant commits, closed selected rows
and complete dispositions. The driver runs `scripts/pr push` once, fetches and
requires `origin/dev == HEAD`; the pre-push hook owns the full gate, so there is no
second hand-run `ci-check`. A round that changes the factory, hooks, CI/gate tooling
or lifecycle skills stops after its verified push with `control plane changed;
restart factory`.

Every failure preserves the round state and artifacts. The next new invocation
refuses an unfinished round; inspect the state, repair the environment or decision,
then use `--resume`. Resume validates the original selector/base and current Git
state, adopts a completed fix or landed push without repeating it, and never resets,
cleans, stashes or discards work. One factory lock excludes concurrent writers.

## Priority ordering rules

When adding or re-prioritizing rows, follow this strict precedence:

1. **Data-loss and correctness:** bugs causing data corruption, accidental deletion, or broken core behavior.
2. **Security with reachable path:** exploitable or exposed security defects.
3. **Release headline features:** the primary differentiating features scoped for the release.
4. **Robustness and automated tests:** flake fixes, test coverage, race elimination.
5. **Low-reachability hardening:** defense-in-depth and static verifications.
6. **Polish and aesthetics:** visual consistency, theme alignment, copy improvements.
7. **Release-time tasks:** packaging, tagging, deployment verification, and a release's `REL` changelog/capture row. They use the `REL` area, sit last in the release section and are skipped by `next` mid-cycle; close them at the release close-out.

Ties break toward the smaller item.

- **Future is a gate, not a parking lot:** a row stays in `future.md` only when its start depends on
  an external event it names: an upstream engine or release fix, a user report or demand, a
  recurrence of a measured failure, a platform capability, or a reversed architecture non-goal. A
  row with a chosen fix and no such dependency is scheduled in the earliest release whose theme it
  fits, even if its tests or edge cases are not written. "Not fully designed" alone is not a gate.

## Handoff

A plan handed to another agent is an execution spec: signatures, paths, edge cases, exact commands and the acceptance check - never code or prose bodies. The reader has the repository, and a pasted body is re-read on every later turn and stale the moment the code moves. Quote only a load-bearing literal - a message, a wire key, a search token, a section that must be exact - and name paths and symbols for the rest.

## Session cost

A long session re-sends its whole transcript on every turn, so the savings that repeat belong here. Batch two or three rows per session and close them in one call (`./scripts/roadmap close ID ID --record-dir DIR`). Ask a scout for a 2 KB report of findings and `file:line` locations; open an agent's full report only for the row in hand. Selection output is the largest avoidable spend in the commit loop - the commit skill's `silent=True` rule and its "`show` only for a file that must be split" rule are the gate, not a preference. Filter a long audit at the source (`grep` one summary key, read the `--summary` block) instead of tailing the control list. Run the full `./scripts/ci-check` once, after the last edit; the checks that run per row are the targeted gates in `gpty-roadmap-task`'s table.

## Screenshots

Screenshots live on their own page per chain, `docs/content/docs/roadmap/screenshots/<page>.md`, under `## Screenshots`. The chain page is the queue and carries no captures; it links the release page in one line, and a capture that covers rows from several areas stays there instead of being duplicated into each area file. A row's detail links the caption and the page anchor:

```markdown
Screenshot: *The light chrome over four terminal panes* ([captures](../screenshots/v0.8.md#screenshots)).
```

Never embed an image in an index row, a detail section or a chain page. Release screenshots are `v<version>_<n>.png`; roadmap evidence is `issue-v<build>-<slug>.png`, both under `docs/static/images/`.

## Commit provenance

- A commit that advances a row carries a `Roadmap: <ID>` trailer (e.g. `Roadmap: GUI-188`).
- `./scripts/roadmap close <ID> [<ID> ...]` reads those trailers only and writes the oldest-first `Commits:` list per row; several rows close in one call, with `--record-dir DIR` supplying a `<ID>.md` per row. Pre-ledger work takes `--force`, which falls back to the row's title-line history and is printed in the refusal; a close with neither refuses. Never hand-type a hash.
- `Commits: unrecorded` is written only under `--force`, when no commit can be attributed. It is a gap to fix, not a value to reuse.
- `./scripts/roadmap release-check vX.Y.Z` fails a release that still has an open row in its section, or a closed row without a `Commits:` line; `--open` lists the open rows (id and title) instead of failing on them.

## Adding a row

The procedural checklist is `skill://gpty-roadmap-add`; the ledger rules below are normative.

1. Write the detail body to a file. Its first paragraph is `**Title** - evidence`, and the evidence is what makes the row actionable: the failure observation (build, date, command), the code location, the fix direction, the tests to add, the measured numbers. Label a diagnosis as measured or inferred: an unmarked inference reads as fact in the next session (TERM-66's "so consent is not the stall" was a guess that was wrong, and it nearly steered that session to instrument the teardown instead of the quit walk).
2. Add it: `./scripts/roadmap add <AREA> --body-file FILE`. It allocates the next ID, writes the `## <ID>` section and places the index row at the end of the working section of the *earliest unfinished* chain; a section's `REL` row stays last - anchored or not, a non-`REL` row lands before it and a new `REL` row lands at the end. `add` refuses a `REL` row in a section that already has one. `--after ROW` and `--before ROW` put it at its priority position (the anchor must be a row on that page; a `REL` row still lands at the anchor section's end and a non-`REL` row stays before any `REL` row), `--chain PAGE` names another release chain (`--chain v0.9.md` for a row in v0.9.4), and `--dry-run` prints the row and writes nothing. The body is wrapped at 100 columns, but the `**Title**` span must stay on one line and the index row it makes must fit 768 bytes; `add` refuses such a file before writing anything and names the bytes a title may still use. Never put a literal run of three or more backticks in a row body (describe a code fence in words): `scripts/docs-check`'s `strip_code()` pairs fence markers across the whole detail page, so an unmatched run strips every heading after it and the anchor checks fail for unrelated rows on that page.
3. Rewrite a row's evidence later with `./scripts/roadmap record <ID> --body-file FILE`, or add a paragraph with `--append`. A retitle is a two-file edit: `record` refuses a body whose title differs from the index row's.
4. `./scripts/roadmap move <ID> <release>` moves an open row between releases or chains; the ID and the detail section do not change. A move keeps `REL` rows last in the target release section: a `REL` row lands at the section end and a non-`REL` row stays before any `REL` row. Moving a `REL` row into a section that already has one is refused.
5. A defect or follow-up discovered while working another row gets its own row in priority position - never a silent fix, a comment, or a fold into an unrelated commit.
6. `./scripts/roadmap audit` proves the ledger's evidence: every `Commits:` hash is reachable, no detail or screenshot line is over 768 bytes, every ID cited in prose is a row, a dropped or won't-fix row states why, each `REL` row is last in its release section and was not closed with open siblings, and the release-chain list's open counts match. `ci-check` and the `Docs` workflow run it.

### Filing a review sweep

A review sweep (a full-file ocr pass, a manual audit) yields findings in
batches; file them as a queue fix sessions consume, not as prose:

- **Row shape:** one row per confirmed critical/high finding - merge adjacent
  same-mechanism findings into one row - and one per-script cluster row per
  confirmed medium/low set, its body listing members as `- :NNN
  [severity/category] gist`. Label each member's evidence: mechanism verified
  against the cited code, consequence inferred unless reproduced.
- **Placement:** `./scripts/roadmap add <AREA> --body-file FILE --before <the
  target section's last row>` - the default placement targets the earliest
  unfinished section and lands before any trailing `REL` row; anchoring before
  a section's `REL` row also keeps that row last. Insertion order is priority:
  file criticals first.
- **Refusals to pre-empt:** the `**Title**` span on one line (pre-wrap at 100
  columns; never break the span), the index row within 768 bytes, no `|` in a
  title. `add` names the violation before writing anything.
- **Bulk-rewriting filed rows:** `record <ID> --body-file FILE` replaces the
  section body. Generated evidence text that truncates must cut at the word
  boundary first and enforce the backtick balance last - a cut landing inside
  a code span re-opens it, and docs-check fails a literal `![` outside code
  spans in a row detail.
- **Batch close:** `./scripts/roadmap close ID ID --record-dir DIR` once the
  fix commits land (Closing a row, below).

## Closing a row

1. Write the record to a file whose first line is the row's `**Title** - ...`; `./scripts/roadmap close <ID> --record FILE` validates and writes it and closes in one call. A batch closes in one call too: `./scripts/roadmap close ID ID --record-dir DIR` reads `<ID>.md` per row (a row without a file keeps its body), validates every row and every record before writing anything, and prints one summary - a refusal leaves the ledger untouched. The title must match the index row and the body cannot carry a `Commits:` line; a refusal leaves the row open. `record` remains for rewriting an open row without closing it.
2. If close cannot find a trailer, add the `Roadmap: <ID>` trailer to the fix commit and retry. `--force` is the opt-in for pre-ledger work: it records the title-line history the refusal prints, or `unrecorded` when even that is empty. A close with no trailer and no `--force` refuses. A `REL` row also refuses to close while another row under its release heading is open unless `--force`; `audit` still fails that early close until the siblings close.
3. If the row closed a bug, the fix commit carries a `Cause: <class>` trailer matching [Defect classes](defect-classes.md).
4. A screenshot reference links the release's `screenshots/<page>.md` as above.
5. Gates: `python3 scripts/docs-check`, `./scripts/build-docs`; a catalogue edit also runs `./scripts/check-capabilities`.
6. **Ship it:** name the PR's class in its body (`docs` for roadmap, screenshot and guide content; `code`/`gate` for a runner or workflow edit) and land gate-runner (`scripts/ci-check`, `scripts/gut-check`, `scripts/check-ffi-surface`, `githooks/**`) or workflow changes as their own PR, never inside the content PR - the gate PR pays the full matrix once, and the content PR stays docs-class.

## Adding a release chain

1. Create `docs/content/docs/roadmap/<slug>.md` with front matter (`title`, `weight` incremented from the previous chain).
2. Add a brief paragraph summarizing what the release chain achieves.
3. Add `## vX.Y.Z - Name` sections with three-column index tables.
4. Link the new chain page from `ROADMAP.md` as `docs/content/docs/roadmap/<slug>.md`.

Detail pages are per area, not per chain, so a new chain needs no detail file.

## Restructuring chains

When releases are renumbered or split, preserve the old pages first (`git show HEAD:docs/content/docs/roadmap/<page>.md`), then move index rows by **ID** instead of retyping them. Detail sections do not move unless the area changes.

Verify with a global ID-set diff: extract the `| status | [AREA-N]` IDs from the old and new trees and `comm -23` them. The 2026-11 remap lost one row until that diff caught it. Then sweep `v0.<n>.<m>` outside the roadmap pages - guide text (`testing.md`, `security.md`), blog links and script comments all repeat release numbers - and finish with `scripts/docs-check`.
