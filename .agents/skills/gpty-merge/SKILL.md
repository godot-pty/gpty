---
name: gpty-merge
description: "Merge the accumulated dev work branch into main when the maintainer calls a merge: freeze dev, build the dev→main PR body from the rows and commits in origin/main..origin/dev, open the bot PR, watch the required checks, hand it to approval and the merge queue, then after the merge sync origin/main back into dev (or return to main for a short-lived branch), verify the remote heads and prune. Use only when the maintainer calls a merge to main."
---

# gpty merge (dev → main)

`skill://commit` owns the mechanics of commit, push, PR and CI triage;
`skill://gpty-session-close` ends a session at the pushed branch. This page is the
separate maintainer-called step that takes the accumulated `dev` branch (or a
short-lived branch) to `main`: freeze `dev`, the `dev→main` PR body, the remote gate,
the approval handoff, and the post-merge reset.

## 1. Start: freeze `dev` and verify the range

- **Maintainer-called only.** A session ends at `skill://gpty-session-close`'s push to
  `dev`; do not open a `dev→main` PR at session close. Open one here when the
  maintainer calls a merge.
- **Freeze `dev`:** no commits or pushes until the PR merges or is closed - a push
  dismisses the approval.
- **One queued PR at a time:** refuse if a `dev→main` PR is already open
  (`gh pr list --base main --head dev --state open`); report it and stop.
- Sync the local branch: `git fetch origin`, `git switch dev`,
  `git merge --ff-only origin/dev` (for a short-lived branch: that branch, synced the
  same way).
- `git status --porcelain` empty.
- **Signed tail:** `git log --format='%h %G?' origin/main..HEAD` shows `G` (or `U`)
  for **every** commit that will merge. `main`'s ruleset blocks unsigned commits at
  merge time even when all checks are green, and the queue gives no reason
  (`gh pr view --json mergeStateStatus` = `BLOCKED`). Re-sign with
  `git cherry-pick -S` before pushing - never `commit.gpgsign=false`.
- **Ledger/docs gates pass:** `python3 scripts/docs-check` and
  `./scripts/roadmap audit`.
- **OCR at the merge scope:** the per-session scans (`--from origin/dev`,
  `skill://gpty-session-close`) covered the sessions' new commits. Run the one-shot
  full `./scripts/ocr-review --from origin/main` scan **only** when the range carries
  commits no session scan covered (the first landing of pre-existing work, commits
  pushed from elsewhere, or pre-cadence history); never re-run it after fixes -
  follow-up commits are covered by the staged hook and the next session scan. Triage
  every HIGH/CRITICAL finding (fix on a new commit before the PR, or record the
  concrete reason in the PR body). File confirmed medium/low survivors as review-sweep
  rows per `docs/content/docs/agents/roadmap-workflow.md` ("Filing a review sweep")
  before opening the PR - never leave them raw in the report. If `ocr` or the local
  Basalt endpoint is unavailable, say so out loud in the report - never a silent pass.

## 2. Open the `dev→main` PR

Build the PR body from the accumulated range - not from one session's plan (plan docs
are deleted at session end, and the range spans several sessions):

- **Rows:** one table row per roadmap row closed since the last merge: ID, commit,
  subject. Collect row IDs from the `Roadmap: <ID>` trailers in the range
  (`git log origin/main..origin/dev --format='%h %s | %(trailers:key=Roadmap,valueonly,separator=%x2C)'`),
  or from the closed rows' `Commits:` lines in
  `docs/content/docs/roadmap/details/*.md` whose commits are in the range; pair each
  with its title from `./scripts/roadmap show <ID>`.
- **Findings taken up during the work** (defects found and fixed, rows added
  elsewhere).
- **Verification with real numbers:** the full-suite counts, the capture check's
  verdict, the audits' `over=0`/`unaccounted=0`/`unnamed=0`, the docs gates - never
  "should work".
- **OCR review result:** the report file(s), total/high/critical counts, the triage of
  each high/critical finding (or the skip/absence reason), and the confirmed
  medium/low survivors filed (or why none).
- **What is not in the PR and why** (rows left queued, a display refused a capture).

Never open the PR with the maintainer credential (a creator cannot approve its own
PR); `scripts/pr open` opens it as the bot:

```
scripts/pr open --base main --title "<type>: <subject>" --body-file FILE
```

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
- A release PR from `release-prep/vX.Y.Z` runs `CI`, `CodeQL` and `Secret scan` on
  the PR; that is `skill://release`'s runbook, not this page's.

## 4. Approval and the queue

Report the required-set verdict and stop; the maintainer approves and merges
(`scripts/pr land <PR> --approve` posts the maintainer's approval and enqueues
auto-merge - the queue rebuilds on latest `main` and runs the required checks there).
Do not click **Update branch**, do not `gh pr update-branch`, do not merge locally;
an approved PR that is `BEHIND` is enqueued as-is.

- Watch the queue entry with `scripts/pr wait <PR>`: it polls the PR and its queue
  entry, fails fast on a failed merge-group run, and prints the merge commit plus
  every merge-group run's conclusion - use it instead of hand-built `gh run list`
  loops (the `gh event listen` hint `gh` prints is not enabled for this account).
- If the queue is unavailable (release branches), sync locally with a signed
  `git merge origin/main`, push through `scripts/pr push --base release/vX.Y`, and
  re-approve; do not let GitHub create the merge commit.
- If a hand rebuild made you the last pusher (`require_last_push_approval`), your
  approval cannot count: `scripts/pr push --reclaim` pushes a same-tree commit as the
  bot (signed when `commit.gpgsign=true`), which makes the bot the last pusher again;
  `scripts/pr land` prints this remedy when an approval it posted did not take. Only
  use `--reclaim` for that last-pusher case - never to re-trigger missing CI checks
  when `gpty-bot` was already the last pusher.

## 5. After the merge: reset the checkout

For a `dev→main` merge, sync `main` back into `dev` before the next session:

```
git switch dev
git fetch origin
git merge --signoff origin/main -m "chore(dev): sync main after merge"
scripts/pr push
scripts/pr prune --dry-run
scripts/pr prune                   # deletes merged local branches, keeps dev and release/*
```

The merge fast-forwards when `dev` is already an ancestor of `main` (the usual case
right after its own merge) and otherwise records a signed merge commit with the DCO
sign-off. A sync-back carries no new code and needs no OCR scan.

For a short-lived branch merged to `main` (or `release/vX.Y`), return to the trunk:

```
git switch main
git fetch origin
git merge --ff-only origin/main    # main only ever fast-forwards
scripts/pr prune --dry-run
scripts/pr prune                   # deletes merged local branches, keeps dev and release/*
```

- **Remote heads:** `delete_branch_on_merge` deletes a short-lived PR's branch; verify
  with `git ls-remote --heads origin | grep <slug>` (empty) before declaring the
  merge done. The `dev` work branch is the opposite: its ruleset's `deletion` rule
  blocks the auto-delete, so after a `dev→main` merge verify
  `git ls-remote --heads origin dev` is **non-empty**; if it was deleted, report it
  and recreate it from the merge commit's second parent.
- `prune` refuses anything not merged into `origin/main`; if it keeps the branch the
  merge has not landed on `main` yet - re-check `gh pr view <PR> --json mergedAt`
  rather than deleting with `-D`. `dev` and `release/*` are never pruned.
- A side branch opened for tooling/skill edits carries its own PR: `prune` never
  touches an open branch, and the report names it with its PR number.

## 6. End state to report

Final `dev` and `main` SHAs and subjects; PR number, URL, conclusion; rows merged and
their commits; the OCR result; confirmation that `git status` is clean on `dev` (or on
the working branch) and the remote heads verified. Then stop: the next row is the
next session's `skill://gpty-session-plan`.
