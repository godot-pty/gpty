---
name: gpty-session-close
description: "Close a gpty session cleanly: push dev (or a short-lived branch), open the dev→main PR with the row-commit table when the maintainer calls a landing, watch the remote gate, hand it to approval and the merge queue, then after the merge sync origin/main back into dev (or return to main for a short-lived branch) and verify the remote head's state. Use when the work is wrapped and the session should end."
---

# gpty session close

`skill://commit` owns the mechanics of commit, push and CI triage; this page is the
session's last mile: the push of `dev` (or a short-lived branch), the PR as the
session's delivery contract when a landing is called, the remote gate, the handoff to
approval, and the local reset so the next session starts on a current, clean `dev` (or
`main`). Run it after `skill://gpty-feature-wrap-up`; when the session was long,
`skill://gpty-session-retro` finishes *before* this page deletes the plan doc - the
plan and its contingencies are the retro's inputs, and they exist nowhere else.

## 1. Pre-push state

- Handoff chain answered before the push (the session-plan join may already have
  pushed the branch; this page pushes any later commit): `skill://gpty-feature-wrap-up`
  has run (mirrors walked, threads queued), and `skill://gpty-session-retro` has run
  or the session was too short for one - say which in the end-state report (§6). A PR
  opened first strands retro findings that belong on the branch.
- `git status --porcelain` empty: no scratch scripts, probes, seeded stores, plan docs
  or screenshots left in the tree (`TEMP/` is gitignored - scratch belongs there or
  `/tmp`, never the repo root, where `reuse lint` fails the tree).
- `git log --format='%h %G?' origin/main..HEAD` shows `G` (or `U`) for **every** commit:
  `main`'s ruleset blocks unsigned commits at merge time even when all checks are green,
  and the queue gives no reason (`gh pr view --json mergeStateStatus` = `BLOCKED`);
  `githooks/pre-push` now refuses the push, but a `--no-verify` or an amend with
  `commit.gpgsign=false` slips through - re-sign with `git cherry-pick -S` before
  pushing (measured 2026-12-07).
- Every row's code commit carries its `Roadmap: <ID>` (and `Cause:` for fixes); the
  ledger flips and `Landed:` records land as their own `docs(roadmap)` commit after
  `./scripts/roadmap close <ID>` reads the trailers. `scripts/docs-check` and
  `./scripts/roadmap audit` pass.
- The OCR review has run before the push at the session's scope (including the
  GDScript mirror), written into `TEMP/ocr-review-<branch>-<ts>.json`; triage every
  HIGH/CRITICAL finding (fix it on the branch or record the concrete reason in the PR
  body) and report the total/high counts. On `dev` the session scan is
  `./scripts/ocr-review --from origin/dev` over this session's new commits (fall back
  to `--from origin/main` when `origin/dev` does not exist yet); on a short-lived
  branch it is `--from origin/main`. When the maintainer calls a landing and the
  `dev→main` PR opens, run the full `./scripts/ocr-review --from origin/main` scan
  once only if the PR carries commits no session scan covered (the first landing of
  pre-existing work, commits pushed from elsewhere, or pre-cadence history); otherwise
  skip it. If it runs, triage every HIGH/CRITICAL into the PR body and do not re-run
  the full range after fixing - follow-up commits are covered by the staged hook and
  the next session scan. The pre-commit hook's staged review is advisory and its
  output is not a session gate, so these range reviews are the coverage; if `ocr` or
  the local Basalt endpoint is unavailable, say so out loud in the end-state report -
  never a silent pass.
- The plan doc is deleted (its content now lives in the commits, the ledger and this
  reply) - but only once `skill://gpty-session-retro` has read it, if it is running.

## 2. Push, and open the landing PR

```
scripts/pr push                 # splits a workflow-touching commit to the maintainer key
```

`scripts/pr push` pushes `dev` and ends the session there when the maintainer has not
called a landing: the work accumulates on `dev`, and the next session continues from
`origin/dev`. When the maintainer calls a landing (freeze `dev` - no commits until the
merge lands), open the `dev→main` PR:

```
scripts/pr open --base main --title "<type>: <subject>" --body-file FILE
```

The PR body is the session's contract, written from the plan:

- One table row per roadmap row: ID, commit, subject.
- Findings taken up during the work (defects found and fixed, rows added elsewhere).
- Verification with real numbers: the full-suite counts, the capture check's verdict,
  the audits' `over=0`/`unaccounted=0`/`unnamed=0`, the docs gates - never "should
  work".
- OCR review result: the report file, total/high/critical counts, and the triage of
  each high/critical finding (or the skip reason when the endpoint/CLI was absent).
- What is *not* in the PR and why (rows left queued, a display refused a capture).

Never open the PR with the maintainer credential (a creator cannot approve its own
PR); `scripts/pr open` opens it as the bot.

## 3. The remote gate

```
scripts/pr checks <PR> --wait      # prints only on change; names a wedged run
```

- Code PRs run the full matrix; docs-only PRs run the cheap set with the heavy jobs
  reported skipped (`DOCS_PATTERNS` in `scripts/ci-classes.env`). Required:
  `ci-gate`, `codeql-gate`, Secret scan; the four `Analyze (…)` jobs still report.
- Red: read the failing step of the failing job (`gh run view --log-failed`), triage
  with the owning skill (Windows/macOS → `skill://gpty-windows-ci-triage`), and rerun
  only known transients - a runner-cancelled job with an empty log (`gh run rerun
  <run> --failed`) - never to fish for green. A harness assertion that cannot say
  whether its program ran is fixed first.
- "Checks settled" right after push often means the run was not yet registered -
  re-read with `gh pr checks <PR>` before believing a `0/3`.

## 4. Approval and the queue

Report the required-set verdict and stop; the maintainer approves and lands
(`scripts/pr land <PR> --approve` enqueues auto-merge - the queue rebuilds on latest
`main`). Do not click **Update branch**, do not `gh pr update-branch`, do not merge
locally. An approved PR that is `BEHIND` is enqueued as-is.

## 5. Local reset (after the merge lands)

For a `dev→main` landing, sync `main` back into `dev` before the next session:

```
git switch dev
git fetch origin
git merge --signoff origin/main -m "chore(dev): sync main after landing"
scripts/pr push
scripts/pr prune --dry-run
scripts/pr prune                   # deletes merged local branches, keeps dev and release/*
```

The merge fast-forwards when `dev` is already an ancestor of `main` (the usual case right
after its own landing) and otherwise records a signed merge commit with the DCO sign-off.
A sync-back carries no new code and needs no OCR scan.

For a short-lived branch merged to `main` (or `release/vX.Y`), return to the trunk:

```
git switch main
git fetch origin
git merge --ff-only origin/main    # b874eb5-style: main only ever fast-forwards
scripts/pr prune --dry-run
scripts/pr prune                   # deletes merged local branches, keeps dev and release/*
```

- Remote heads: the repo has `delete_branch_on_merge` on, so the merge deletes a
  short-lived PR's branch; verify with `git ls-remote --heads origin | grep <slug>`
  (empty) before declaring the session ended. The `dev` work branch is the opposite:
  its ruleset's `deletion` rule blocks the auto-delete, so after a `dev→main` landing
  verify `git ls-remote --heads origin dev` is **non-empty**; if it was deleted, report
  it and recreate it from the merge commit's second parent.
- `prune` refuses anything not merged into `origin/main`; if it keeps the feature
  branch, the merge has not landed on `main` yet - re-check `gh pr view <PR> --json
  mergedAt` rather than deleting with `-D`. `dev` and `release/*` are never pruned.
- A session that also opened a side branch (retro categories 2/5 recommend it for
  tooling/skill edits) carries a second PR: `prune` never touches an open branch,
  and the end-state report (§6) names it with its PR number.

## 6. End state to report

Final `dev` and `main` SHAs and subjects; PR number, URL, conclusion (or "pushed
`dev`, no PR opened - landing not called"); rows closed (and any left queued with the
reason); retro artifacts (rows/declines filed); watchers and background jobs from the
session stopped, and the confirmation that `git status` is clean on `dev` after a
landing (or on the working branch). Then stop: the next row is the next session's
`skill://gpty-session-plan`.
