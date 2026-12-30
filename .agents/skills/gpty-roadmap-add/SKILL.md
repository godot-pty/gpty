---
name: gpty-roadmap-add
description: "File a gptY roadmap row through scripts/roadmap add: pick the area and release chain, write the evidence body for details/<area>.md, place it by priority, sync counts and the docs bundle, and close it from commit trailers. Use when asked to add/file a roadmap row or capture a defect, follow-up, or declined option."
---

# gpty roadmap add

`docs/content/docs/agents/roadmap-workflow.md` is normative for the ledger's shape and ID rules.
This is the procedure for **adding** a row (the working/closing half is
`skill://gpty-roadmap-task`). Never hand-edit an index row, a `## AREA-N` detail heading, a
`Commits:` line, or a release's open count; `scripts/roadmap` owns all four.

## 1. Choose area and chain

- **Area:** the uppercase prefix whose detail page owns the surface (`GUI` pane chrome,
  `TERM` PTY/grid, etc.; `scripts/roadmap add` rejects an unknown one and lists the valid set).
  The detail section lands in `docs/content/docs/roadmap/details/<area lowercase>.md`; an existing
  row's prefix is the join key and never changes.
- **Chain:** `scripts/roadmap add` with no `--chain` puts the row at the end of the working
  section of the earliest unfinished chain (`./scripts/roadmap next` names it). Pass `--chain
  vX.Y.md` only when the user or the release theme names one; `future.md` is reserved for work
  gated on an external event, never a parking lot.
- **Priority:** the default appends to the working section. Use `--before ROW` or `--after ROW` to
  put it in priority position (data-loss/correctness, security, release features, robustness/tests,
  hardening, polish, release-time). For a follow-up of a closed row, cite that row's ID in the body.
- **Release-time rows:** work that happens at one release's close-out (its changelog and captures)
  uses the `REL` area. A `REL` row stays last in its release section and is the section's only
  `REL` row; without an anchor `add` puts a non-`REL` row before trailing `REL` rows, a new `REL`
  row at the section end, and a second `REL` row is refused. Close a `REL` row only at release
  close-out, after its open release siblings close (unless `--force`).

## 2. Write the body file

Create a scratch file under `TEMP/` (gitignored). It must start:

```text
**Title** - evidence
```

- The `**Title**` span stays on one line, is a phrase (not a sentence), has no `|`, and the index
  row it produces must fit 768 bytes (`add` refuses an oversized row and prints the remaining title
  budget).
- Evidence is what makes the row actionable: the observed failure (date, build, command, capture
  or pixel reading), the owning `file:line`, measured vs inferred, the fix direction, the test to
  add, and the acceptance check. `**Title** - text` is the first paragraph; later paragraphs are
  plain prose.
- Never include a `Commits:` line (close owns it), a literal run of three backticks, or an image.
- Cite files by repo path whenever the basename repeats in the tree (`docs/content/docs/agents/testing.md:36`, `./README.md:123`); `docs-check` rejects an ambiguous bare-basename citation in a row body (`testing.md:36`, `README.md:123`) after the row is written, so `record` has to redo the section.
- For a **declined alternative inside a shipped row**, tag it explicitly in the detail:
  `**Declined — not implemented:** option, what it would have changed, why it was declined, and
  what would reopen it.` A whole declined row uses `❌` with the reason and no `Commits:`; a
  deferred cross-row piece names its owning row ID (for example `GUI-211`).

## 3. Add and verify

Preview, then add (it allocates the next ID, appends the index row, writes the detail section, and
refreshes `ROADMAP.md` open counts):

```bash
./scripts/roadmap add GUI --body-file TEMP/<slug>.md --dry-run
./scripts/roadmap add GUI --body-file TEMP/<slug>.md \
  [--chain v0.9.md] [--before ROW | --after ROW]
```

`add` prints the allocated ID and the detail path. Check `./scripts/roadmap show <ID>` and the
refusals (`the **Title** span must stay on one line`, a 768-byte index row, title mismatch).

## 4. Close it after the work lands

1. Commit the code/doc change with a `Roadmap: <ID>` trailer; a `fix` commit also needs exactly one
   `Cause: <class>` trailer from `docs/content/docs/agents/defect-classes.md`.
2. Write the record file (`TEMP/<ID>.md`) whose first line is the same `**Title** - ...` (no
   `Commits:` line), with what shipped, measured numbers, tests by name, and any declined options.
3. Close:
   ```bash
   ./scripts/roadmap close <ID> --record TEMP/<ID>.md
   ```
   `close` flips the index status and writes the `Commits:` line from commit trailers; `--force`
   is only for pre-ledger work. A `REL` row also refuses to close while another row under its
   release heading is open unless `--force`, and `audit` still rejects that early close. A refusal
   leaves the ledger untouched.

## 5. Gates and commit

After any roadmap detail/chain edit:

```bash
./scripts/roadmap audit
python3 scripts/docs-check
./scripts/build-docs
```

Commit the chain page, `details/<area>.md`, `ROADMAP.md` (counts), and the rebuilt
`godot/docs.json` with a `docs(roadmap): ...`/`chore(roadmap): ...` message (`skill://commit`).
A skill-only change also runs `python3 scripts/docs-check`; no wiki bundle is involved unless a
`docs/content/wiki/**` page changed.
