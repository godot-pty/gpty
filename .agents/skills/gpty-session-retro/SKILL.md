---
name: gpty-session-retro
description: "Run an optional end-of-session retrospective when the session is long enough to have process findings: grade how the session worked rather than what it shipped - missed opportunities outside the feature spec, tooling and automation enhancements, token-cost findings, and nice-to-haves - and land each as an implemented fix, a roadmap row, or an explicit decline. Use after skill://gpty-feature-wrap-up and before skill://gpty-session-close closes the session."
---

# gpty session retro

The feature work is wrapped (`skill://gpty-feature-wrap-up`); the session is not yet
closed (`skill://gpty-session-close` pushes any commit this page adds - the
session-plan join may already have pushed the branch once, so same-branch fixes here
land in a follow-up `scripts/pr push`; opening the PR to `main` is `skill://gpty-merge`
when the maintainer calls a merge). This pass is optional: run it when the session is
long enough to have process findings, and say so when it is skipped.
This page asks the different question: not *is the code done* but *did the session
work well*, and it ends with every finding acted on - implemented, queued, or
declined in writing. Nothing may be left "noted".

## Inputs, read once

- The session plan (`TEMP/<slug>_PLAN.md`) and its Assumptions & Contingencies: which
  pre-decided fallbacks fired, which proved wrong.
- The todo list as it finished (what was added mid-flight = threads found) and the
  commit log of the branch (`git log origin/main..HEAD --format='%h %s%n%(trailers)'`).
  Scan the trailers for a repeated `Cause:` class: a class's second member with no
  mechanical control triggers `skill://gpty-defect-review`.
- The failures that cost time: re-run gates, the first red CI, the wrong tool used,
  the file read twice, the probe loops. They are the evidence; memory of effort is not.
- Cost, when the session was long: `skill://omp-session-cost-audit` for the API-side
  numbers.

## Categories

1. **Missed opportunities outside the spec.** Work the release would have benefited
   from that this session's context made obvious (a helper the row should have grown,
   a stale guide nobody re-read, a capture that should have been pinned). Each: a row
   via `./scripts/roadmap add <AREA> --body-file FILE` with priority position and
   evidence, or a same-branch fix if it is genuinely this feature's fallout.
2. **Tooling and automation enhancements.** The recurring manual sequence is the
   signal: a command chain typed twice, a check that needs a hand-built invocation, a
   gate that caught something too late (red CI that `--fast` could have caught, a
   parse-error class the static gates miss). Small ones become a script/hook/skill
   edit on its own branch or in this session if the scope is trivial; larger ones
   become BUILD/CI rows. Ask specifically: *what did I do manually that the harness
   could own?*
3. **Token-saving strategies.** Concrete findings only, not resolutions: a plan that
   was too thin (implementation-time decisions), whole-file re-reads, oversized tool
   output, polling where a watcher fit, delegating work that shared files then
   serialized. A strategy that repeats earns a line in the owning skill (this repo's
   cost discipline lives in `AGENTS.md` and the lifecycle skills), not in memory.
4. **Nice-to-haves.** Polish ideas, cosmetic captures, "would be nice" UX. Three
   legal outcomes: implemented now (if minutes), queued as a row (priority position),
   or declined with the reason written into the detail (❌ won't-fix / 🚫 obsolete).
   Silence is the one illegal outcome.
5. **Process lessons that belong to these lifecycle skills themselves.** If the plan
   shape, the wrap-up table, or this list would have read differently and saved the
   session work, edit the skill now - public skills at `.agents/skills/`, personal
   notes gitignored - and commit it as `docs(project)` (there is no `skills` scope) on
   its own branch or PR.

## Rules

- One finding, one artifact. A finding without a row, a commit, or a written decline
  is a lost thread - the failure mode the plan's thread rule exists for.
- Do not re-litigate the release queue: rows already in the ledger in queue order are
  not "missed opportunities"; only genuinely new threads count.
- Keep memory sparse: a durable cross-session fact (a decision, a user preference)
  may go to memory; a repo-doc copy never does, and a procedure goes to a skill.
- The retro's own cost is bounded: it reads the artifacts above, not the whole
  transcript, and its report is the last section of the session reply.

## Output

A short report: findings per category, each with its artifact (row ID, commit, or
"declined: <why>"), plus the skill/memory edits made. Then the session hands to
`skill://gpty-session-close` to push the branch; `skill://gpty-merge` takes `dev` to
`main` when the maintainer calls a merge.
