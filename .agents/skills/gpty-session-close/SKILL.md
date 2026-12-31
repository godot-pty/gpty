---
name: gpty-session-close
description: "Close a gpty session cleanly: verify the wrapped state, push the work branch (dev, or a short-lived branch) as the bot, report the end state, and stop. Opening the dev→main PR and merging it is the separate maintainer-called skill://gpty-merge. Use when the work is wrapped and the session should end."
---

# gpty session close

`skill://commit` owns the mechanics of commit, push and CI triage;
`skill://gpty-merge` owns the PR to `main`. This page is the session's last mile:
verify the wrapped state, push `dev` (or the current short-lived branch), report the
end state, and stop. The work accumulates on `dev`, and the next session continues
from `origin/dev`.

Run it after `skill://gpty-feature-wrap-up` (expected before closing a session).
`skill://gpty-session-retro` is optional - run it when the session is long enough to
have a process finding, before this page deletes the plan doc (the plan and its
contingencies are the retro's inputs).

The two halves are explicit for automation. An interactive session performs local
close-out, OCR and §2's push. A `scripts/factory` worker performs only §1's local
checks, deletes its plan and yields; the driver runs hosted OCR and owns §2. A worker
never pushes. `scripts/factory-round.md` is the factory-specific override, not a
second lifecycle.

## 1. Local close-out

- `skill://gpty-feature-wrap-up` has run: mirrors walked, wiki/docs bundles current,
  threads queued - say so in the end-state report. Retro is optional; if one ran (or
  findings were filed), name the rows/commits.
- `git status --porcelain` empty: no scratch scripts, probes, seeded stores, plan docs
  or screenshots left in the tree (`TEMP/` is gitignored - scratch belongs there or
  `/tmp`, never the repo root, where `reuse lint` fails the tree).
- `git log --format='%h %G?' origin/main..HEAD` shows `G` (or `U`) for **every**
  commit: `main`'s ruleset blocks unsigned commits at merge time even when all checks
  are green, and the queue gives no reason (`gh pr view --json mergeStateStatus` =
  `BLOCKED`); `githooks/pre-push` refuses the push, but a `--no-verify` or an amend
  with `commit.gpgsign=false` slips through - re-sign with `git cherry-pick -S`
  before pushing (measured 2026-12-07).
- Every row's code commit carries its `Roadmap: <ID>` (and `Cause:` for fixes); the
  ledger flips and `Landed:` records land as their own `docs(roadmap)` commit after
  `./scripts/roadmap close <ID>` reads the trailers. `scripts/docs-check` and
  `./scripts/roadmap audit` pass.
- An interactive session runs §2's OCR before pushing. A factory worker leaves OCR
  to the driver: its hosted provider, exact range, triage records and repair cycles
  are artifacts under `TEMP/factory/<round-id>/`, not model-reported claims.
- The plan doc is deleted (its content now lives in the commits, the ledger and this
  reply) - after `skill://gpty-session-retro` has read it if a retro is running.

## 2. OCR and push, then stop

For an interactive session, run the OCR review at the session's scope (including the
GDScript mirror), written into `TEMP/ocr-review-<branch>-<ts>.json`; triage every
HIGH/CRITICAL finding (fix it on the branch or record the concrete reason) and report
the total/high counts. On `dev` the session scan is
`./scripts/ocr-review --from origin/dev` over this session's new commits (fall back
to `--from origin/main` when `origin/dev` does not exist yet); on a short-lived
branch it is `--from origin/main`. A scan over a long session range takes tens of
minutes on the local model (measured 2353 s for 47 commits / 64 files on
2026-12-24): start it in the background with a long deadline, not a 15-minute
foreground timeout that kills it with no report. If `ocr` or the local Basalt
endpoint is unavailable, say so out loud in the end-state report - never a silent
pass. The one-shot full `--from origin/main` scan at a `dev→main` PR open belongs to
`skill://gpty-merge`, not this page.

```
scripts/pr push                 # splits a workflow-touching commit to the maintainer key
```

Always `scripts/pr push`, never a raw `git push`: the ruleset requires the bot as the
last pusher of a PR branch, and the pre-push guard refuses a hand push
(`scripts/pr push --reclaim` undoes one that got through, BUILD-177). It pushes `dev`
(or the current short-lived branch) and the session ends there: no PR opens, no
merge. **Explicit stop:** opening the `dev→main` PR is not this page's job - when the
maintainer calls a merge to `main`, that is a separate `skill://gpty-merge` run.

## 3. End state to report

Final `dev` (or branch) SHA and subject; wrap-up statement; retro artifacts (rows or
decisions filed, or that retro was optional and skipped); rows closed (and any left
queued with the reason); OCR report/counts; watchers and background jobs from the
session stopped; `git status` clean. Then stop: the next row is the next session's
`skill://gpty-session-plan`; merging to `main` is `skill://gpty-merge`.
