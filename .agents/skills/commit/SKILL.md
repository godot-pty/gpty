---
name: commit
description: "Find untracked/unstaged changes, group related diffs into Conventional Commits, then push and confirm CI (with triage on red)."
---

# Commit Workflow

Find all uncommitted changes, analyze and group them, then commit with meaningful Conventional Commits messages.

## Procedure

### 1. Discover changes

Run `git status --short` and `git diff --stat` to see what's pending. Include untracked files.

```bash
git status --short
git diff --stat
git diff --stat --cached
```

### 2. Review each file

For every changed file, read the diff to understand the nature of the change:

```bash
git diff -- <path>       # unstaged changes
git diff --cached -- <path>  # staged changes
```

For new (untracked) files, read the file content directly:
```
read <path>
```

### 3. Group related changes

Identify logical groups of changes that should be committed together:
- A feature implementation spanning multiple files
- A bug fix with its test
- Refactoring that touches several modules
- Independent cleanup or docs

Each group becomes one commit. Unrelated changes go in separate commits.

### 4. Determine commit type and scope

Use Conventional Commits format: `type(scope): description`

Types:
- `feat` — new feature or capability
- `fix` — bug fix
- `refactor` — code restructure without behavior change
- `chore` — maintenance, build, deps
- `docs` — documentation only
- `test` — test additions or fixes
- `style` — formatting, whitespace

Scopes: match the project's approved scopes per AGENTS.md (`githooks/commit-msg` enforces them): `settings`, `terminal`, `layout`, `workspace`, `sidebar`, `ui`, `gdext`, `core`, `cli`, `ipc`, `profiles`, `concepts`, `icons`, `ci`, `ai`, `inspector`, `media`, `plugin`, `wiki`, `deps`, `docs`, `build`, `sec`, `project`, `roadmap`. For cross-cutting core changes, use `core`. `scripts/pr` and the CI/workflow tooling take `ci` (there is no `pr` scope).

### 5. Commit

Every commit needs a DCO `Signed-off-by` trailer; `git commit -s` adds it and `githooks/commit-msg` refuses a commit without one.

Commit each group separately with a meaningful message:

```bash
git add <files in group>
git commit -s -m "type(scope): description" -m "Additional body details if needed"
```

**Under OMP's harness, never `git add`/`git commit`**: the worktree is shared with other agents and the user, so the `commit` namespace (`commit.draft()` then `d.commit(subject, …)`) is what selects only your own lines. Five traps there, each of which costs a round of failures: the JS signature takes an **options object** - `d.commit("type(scope): x", { body: ["- …"] })` - so a positional array commits a subject-only message in silence; the helper does not add `-s`, so the `Signed-off-by: Name <email>` line must be the last entry of that body array (the hook sees the message it is handed, so the omission reads as "missing a DCO sign-off"); and a binary file reported as "its shared-index entry holds someone else's staged changes" can be committed while the shared index keeps a staged **deletion** of it (`git status` shows `D` plus an untracked `??`); and, in JS, `only()` with several positional globs selects only the first (measured: eleven paths, one kept), so split a multi-file commit with `drop("**")` then `take(path)` per file, and use `drop(path, { units: [...] })` for the hunks of a shared file. Selection is per hunk and per actor, not per line: two adjacent changed lines (neighbouring roadmap rows whose status cells both flip) are one unit and cannot be split, so when one session closes several rows, put the roadmap flips in their own `docs:` commit instead of trying to attach each row to its code commit - and `drop(grep=...)` on one row takes its neighbour with it. The commit's blob is right - verify `git hash-object <path>` equals `git rev-parse HEAD:<path>` - then repair only the index with `git update-index --add --cacheinfo <mode>,<blob>,<path>`, never `git add`/`git reset`. Take `<mode>` from `git ls-tree HEAD <path>`, not from this example: a file edited through bash (heredoc, sed, codegen) is the usual trigger, and hardcoding `100644` for an executable script (`scripts/record-demo` is `100755`) leaves `git status` showing `MM` with a zero-line diff until the mode is restored. The same entry on a path with no content change still counts - check `git status --porcelain` is empty afterwards, not just that the diff is.

The pre-commit hook's `docs-stamp` (BUILD-170) regenerates `godot/docs.json` and
`godot/knowledge.json` from the **working tree** and folds them into any commit staging a
`DOCS_PATTERNS` path - including the docs-class scripts (`scripts/check-capabilities` is
one). Commit docs content together with or before a docs-class script change, or the
bundle rides ahead of its content and the intermediate commit fails `build-docs --check`;
a later `take("godot/docs.json")` then finds no changed path because the hook already
committed it (measured 2026-12-24: the bundle rode into a scripts-only fix commit).

A `fix` commit's message carries `Cause: <class>`, one value from
`docs/content/docs/agents/defect-classes.md` (`./scripts/fix-forensics --classes`
prints them). Under the OMP `commit` namespace the body array ends
`[…body, "Cause: <class>", "Signed-off-by: …"]` - the sign-off stays last.

Every helper call prints its summary, and in a long session that summary is the
largest avoidable output: pass `silent=True` to `draft`, `only`, `take` and
`drop` (JS `{ silent: true }`), keep one compact `d.commit(...)` record per
commit, and call `d.show(path)` only for a file that must be split by hunk.
**A cell that fails ran none of its lines.** A parse error or an exception in the
same cell as your `drop`/`take` means the selection never happened, and a commit
rejected by a hook leaves the draft exactly as selected - so a later bare
`d.commit(...)` in another cell ships whatever the draft currently holds, not
what you meant. Keep the selection edits and the `d.commit(...)` they feed in one
cell, and re-verify the selection after any failed commit (measured 2026-12-01:
two hook rejections and one parse error landed sixteen paths under a one-file
message and cost a `git reset` to split).
If `commit()` throws `Nothing selected; use take() first` right after `only()` had matched the path, do not retry the same selection: take a fresh draft and select with `drop("**")` + `take(path)` per file. (Measured once, 2026-12-10, and unreproduced since; the same session's edit tool mis-parsed two valid hashline patches, so read it as harness state, not selector semantics.)

In a chunked commit loop, unit ids in `d.show`/`take` refer to the current draft: after each `d.commit` the remaining hunks of a shared file renumber, so re-run `d.show(path)` before the next take (measured 2026-12-24: a stale id errored the commit and cost a re-map mid-chunk).


When a commit adds a file that staged docs then reference, `git add` that file into the real index first: `scripts/docs-check` strips `GIT_*` by design and resolves path references against the real index, not the synthetic index the namespace exports, so an unstaged new file fails the pre-commit hook (`path does not exist`) even though the commit carries it (measured 2026-12-10: `scripts/check-conflict-markers` and the `docs/content/docs/agents/testing.md` reference naming it).

**In Python the selectors are coroutines too**: a bare `d.take(...)`, `d.drop(...)` or
`d.only(...)` runs no selection at all - the cell parses, the call only warns, and the
following `d.commit(...)` ships whatever the draft pre-selected (measured 2026-12-07: an
un-awaited `drop` rode four unrelated ledger paths into a feature commit and cost an
amend). `await` every mutator, and give `take`/`drop` exactly one path per call - a
second positional argument reads as a unit id, so two files are two awaited calls.

### 6. Report

Summarize what was committed, in which groups, and why. Note any files deliberately left uncommitted and why.

### Bulk migrations

A mechanical reflow, rename or format change is one commit shaped by its destination, not a per-file review. Draft silently, select explicitly, and verify the delta:

```js
const d = await commit.draft({ silent: true })
await d.drop("**", { silent: true })
await d.take("crates/gpty-core/**", { silent: true })
await d.commit("refactor(core): reflow the core modules", { body: ["- …"] })
```

`only(...)` is the other split: select the first group, commit, then select what remains. `d.show(path)` is for the one file that must be split by hunk, not a tour of the diff. Verify the commit's **delta**, not the file: `git diff <base>..HEAD --stat` names what the commit touched, and after an amend `git diff ORIG_HEAD..HEAD` is the edit you actually made - the amend summary prints the whole commit, which says nothing about the new delta.

## Validate end to end

Commit is the half you can check locally. When the project validates on a remote (CI runs on push or PR), a local pass is necessary, not sufficient — the run is the evidence the change works on the platforms and toolchains the project actually ships. `main` is the only gated trunk, and changes land there through a pull request protected by a ruleset that requires an approval, last-push approval and the required checks. Day-to-day work accumulates on the long-lived `dev` work branch (direct commits; `dev` has its own signed-commits/no-delete/no-force ruleset and no PR rule) and lands through a `dev→main` PR when the maintainer calls a merge (`skill://gpty-merge`); after each merge or release, merge `origin/main` back into `dev`, and freeze `dev` while its PR is queued. Short-lived branches off `main` remain for urgent fixes and release-prep; `release/vX.Y` is maintenance-only. `scripts/pr push` pushes the work branch (splitting a workflow edit between the maintainer and the app), `scripts/pr open` opens the PR as `gpty-bot`, and `scripts/pr land <pr> --approve` posts the maintainer's approval, enqueues and waits. The staged pre-commit OCR hook is the per-commit scan; the session range scan (`--from origin/dev`) lives in `skill://gpty-session-plan`, and the one-shot merge check (full `--from origin/main` only when the PR carries unscanned commits) in `skill://gpty-merge`.

1. **Local gate first.** The pre-push hook is the local full gate; run `./scripts/ci-check` by hand only for a gate-runner or app-driver change, because the hook repeats a hand run. Do not push on a red local gate.
2. **Local model review before commit and push.** The pre-commit hook runs `./scripts/ocr-review --staged` on staged code files after `ci-check --fast`: it reviews the staged snapshot only, caches by staged tree (`TEMP/ocr-review-staged-<tree>.json`), skips docs-only commits, and stays advisory — raw local OCR output never blocks a commit, and an unavailable endpoint is reported and skipped. Fix or triage the high-value findings before committing when practical; `GPTY_OCR_SKIP=1` bypasses the hook step for emergencies. For bulk triage (roadmap dedup, true/false-positive classification, severity tagging, reproduction recipes, clustering) use `./scripts/ocr-triage --input ITEMS.json --instructions PROMPT.md --output RESULTS.json` — one-shot batch calls to the local model; keep agentic local verifier passes for correctness-critical findings (slow is acceptable there). Files over ~4k lines (or a file that fails local scanning with context compression) go to the default hosted provider or get sliced before scanning. `./scripts/ocr-review` (branch diff, default base `origin/main`) remains the pre-push review; findings land in `TEMP/ocr-review-<branch>-<ts>.json`, triage them before opening the PR; a reviewer whose server is down is a skipped step, said out loud, never a silent pass. `--strict` exits non-zero on a high/critical finding for runs that should gate.
3. **Push once per batch**, not once per commit: a **code PR** runs the full matrix (Rust, GUT, Windows, macOS, smoke) and is the remote gate. A **docs-only PR** (the `DOCS_PATTERNS` list in `scripts/ci-classes.env`: docs, Markdown, workflow YAML (lint-only), the seven docs scripts `docs-check`/`check-capabilities`/`build-wiki`/`build-docs`/`roadmap`/`roadmap_lib.py`/`docs_rules.py`, and the generated knowledge/docs bundles) runs only `changes`, `lint-workflows`, `docs`, `commit-lint` and `ci-gate`; the heavy jobs are skipped and report success. The merge queue classifies the group's own diff the same way, so a docs-only group skips the matrix before `main` too. A diff that edits `scripts/ci-classes.env`, `classify-changes` or `ci-changes` forces the full matrix, so the classifier never classifies its own edit. A workflow-only PR is docs-only; `lint-workflows` still runs. CodeQL and Secret scan still run on every PR. A post-merge push to `main` runs no `ci.yml`; only `Docs` (matching paths), `Scorecard` and Secret scan fire, and release-branch pushes still run it. Report the workflows that actually fired or say none did. If the changes are not meant to land yet, hold the commits and say so; do not push for review you were not asked for. Land a gate-runner or workflow edit as its own branch and PR and name the class in the PR body (`docs` vs `code`/`gate`): the gate PR pays the full matrix once, and the content PR stays docs-only.
4. **Identify the run for the pushed SHA and watch it**:

```bash
./scripts/pr push                # the split push - never a raw `git push` on an
                                 # open-PR branch: it records you as the last pusher
                                 # and blocks your approval; the pre-push guard
                                 # refuses it (BUILD-177), `--reclaim` undoes it
./scripts/pr checks <pr>         # run id, job class (ran/skipped), required summary; --json
./scripts/pr checks <pr> --wait  # block until the required set settles; prints only on change,
                                 # and names a wedged run (all jobs recorded, still in_progress)
gh run watch <id> --interval 20 --exit-status
```

A range that edits `.github/workflows/**` cannot be pushed by the app: the installation grants only `contents`, `metadata` and `pull_requests`, and GitHub refuses an App push that creates or updates a workflow ("refusing to allow a GitHub App to create or update workflow … without `workflows` permission") — measured 2026-11-17, after the whole pre-push gate had already run. `scripts/pr push` owns that split: it pushes the newest workflow-touching commit with the maintainer's `gh` token (through `GIT_ASKPASS`, never argv) and then pushes a final non-workflow commit as the app. It refuses when the newest commit is the workflow one, so add a non-workflow commit after it. Measured 2026-11-25: SSH dies with `SIGPIPE` (exit 141) right after the hook when the full gate keeps the connection idle for ~6 minutes; push that first range over HTTPS with the maintainer's `workflow`-scoped token instead - `gh auth token` into a 0600 file, `GIT_ASKPASS=scripts/git-askpass-token`, and `https://<login>@github.com/godot-pty/gpty.git` (the token stays out of argv). The later bot push is docs-only, so its hook is seconds. The app is the last pusher, so the maintainer's approval satisfies `main`'s last-push rule; `scripts/pr push` does both pushes, and `scripts/pr open` opens the PR. Do not grant the App Workflows write: a same-repository PR workflow runs with repository secrets before any human merges it.

**The last push must be a forward push by the bot, and the PR must be the bot's.** `main`'s ruleset also rejects an approval from the last pusher and has no bypass actors. A commit pushed with the maintainer's credential leaves the maintainer as the last pusher, so the approval cannot count - `gh pr merge` answers "New changes require approval from someone other than <login> because they were the last pusher" - and a later bot *force* push that rewrites that commit does not clear it; a forward bot push of a new commit does (measured 2026-11-22, dependabot PRs #18/#19). The new commit must change the diff: an empty bot commit is not a reviewable push, so the approval still reads "At least 1 approving review is required" (measured 2026-11-26, PR #58) - land a real non-workflow change as the bot's last push. A PR opened with the maintainer's credential can never be approved, because GitHub forbids approving a pull request you created: open it with `scripts/pr open` from the start, or close and recreate it as a bot PR, accepting that the closed original still counts in the merge-ratio metric (#22 -> #23).

A release PR from the `release-prep/vX.Y.Z` branch runs `CI`, `CodeQL` and `Secret scan` on the PR; watch those checks before the maintainer approves and merges it. A release's own runbook is `skill://release`.

4. **Land it.** Never click **Update branch** and never run `gh pr update-branch`. `scripts/pr land <pr> --approve` posts the maintainer's approval and enqueues the PR with `gh pr merge --auto --merge`, and the queue rebuilds it on the latest `main` and runs the required checks there. An approved PR that is `BEHIND` is not a problem — enqueue it. The queue half is `scripts/pr wait <pr>`: it polls the PR and its queue entry, fails fast on a failed merge-group run, and prints the merge commit plus every merge-group run's conclusion; use it instead of hand-built `gh run list` loops (the `gh event listen` hint `gh` prints is not enabled for this account). If the queue is unavailable (release branches), sync locally with a signed `git merge origin/main`, push through `scripts/pr push --base release/vX.Y`, and re-approve; do not let GitHub create the merge commit. If a hand rebuild made you the last pusher (`require_last_push_approval`), your approval cannot count: `scripts/pr push --reclaim` pushes a same-tree commit as the bot (signed when `commit.gpgsign=true`), which is what makes the bot the last pusher again; `scripts/pr land` prints this remedy when an approval it posted did not take. Only use `--reclaim` for that last-pusher case — never to re-trigger missing CI checks when `gpty-bot` was already the last pusher. After merge, the remote branch is deleted automatically; run `scripts/pr prune` for the local one and for any other branch already contained in `origin/main`.

5. **Report the run's conclusion and the SHA** with the work. Green on CI is part of the deliverable; "pushed" is not.

## When CI is red

Do not guess, and do not re-run until it passes by luck.

1. Read the failing **step** of the failing **job**, not the last line of the job:
   `gh run view <run> --job <job> --log-failed` (or `--log` for the whole job).
2. **Triage with the project's own procedure if one exists** — read the matching skill or doc before forming a hypothesis:
   - The Windows job (`windows`) and the macOS job (`macos`): `skill://gpty-windows-ci-triage` — it classifies ConPTY silence, cargo build failures, the `ETXTBSY` race, and cache regressions.
   - The gate itself (what runs, what a pass means): `docs/content/docs/agents/testing.md`.
3. **A green-but-slow run is usually a cache miss, not a code change.** Compare the step time to its warm value (this repo: Windows build 28 s warm / 150 s cold, media deps 0 s / ~105 s) and read the `Cache …` step for `Cache not found`. A miss right after a lockfile or build-script change is expected.
4. **Rerun only known transients**: `gh run rerun <run> --failed`. Never add retries to mask a deterministic failure — fix the cause.
5. **Fix the assertion first when the failure is a harness bug.** A step that cannot say whether its program ran is a defect in the step, and the next failure should explain itself.
6. Re-push the fix and confirm the new run green; the report names the final SHA.

## Rules

- **Branch before the first commit**: `git branch --show-current` must name a feature
  branch, never `main` - the ruleset rejects a direct push to `main`, and a mistaken
  main commit moves with `git switch -c <branch> && git branch -f main origin/main`
  (`skill://gpty-session-plan` §1).
- NEVER commit files that are throwaway/test scripts, generated build artifacts, or editor temp files (`test_key.rs`, `*.tmp`, etc.)
- In Godot 4 projects, `.uid` files MUST be committed — they are essential for stable resource referencing across renames. Always pair a new `.gd` file with its `.uid`. A selective commit contains only the paths you take, so after adding a `.gd` read `git status --porcelain` for its untracked `.uid` and take it in the same commit: the tree stays runnable without it, so nothing local fails, and the missing sidecar ships as a broken reference (v0.8.8 shipped one that way and needed a follow-up commit).
- NEVER commit `.godot/` or `.import/` directories unless explicitly asked
- Each commit MUST be self-contained and buildable
- Group by logical change, not by file type or directory
- If a file has both staged and unstaged changes, warn the user before staging
- Default to committing everything that looks intentional; ask only when genuinely ambiguous
- Before skipping a file, check if similar files are already tracked in the repo (`git ls-files`)
- **Check the index, not just your intent.** `git diff --cached --name-only` before committing: the index is shared with every other process touching this checkout (another agent, a script, a vendoring refresh), and work staged by someone else lands in your commit under your message. Stage explicit paths and confirm the staged list matches the commit's story; if it does not, unstage the extras or split them into their own commit.
- **README freshness**: Before committing, check if the change affects documentation. The README update MUST be in the same commit or an immediately following `docs(scope):` commit:
  - **API surface changes**: new/removed/renamed `#[func]` methods → update `crates/gpty-gdext/README.md` API table
  - **New/removed modules**: files added/removed from `src/` → update `crates/gpty-core/README.md` module table
  - **New GDScript files or autoloads**: → update `godot/README.md` structure section
  - **Feature completion**: phase checklist item marked done → update root `README.md` implementation phases
  - **Architecture changes**: data flow, concept system, new pitfalls → update root `README.md` and/or `AGENTS.md`
- **DCO**: every commit carries a `Signed-off-by` trailer (`git commit -s`); `githooks/commit-msg` refuses a commit without one. Existing commits are grandfathered.
- **Signature, not just trailer**: `main` merges only cryptographically verified
  commits (SSH key via `commit.gpgsign=true`); a `Signed-off-by` trailer is not one.
  Never commit or amend with `commit.gpgsign=false` - `githooks/pre-push` refuses an
  unsigned (`N`) tail before the gate runs (measured 2026-12-07:
  `docs/content/docs/agents/pitfalls.md`, gate-lies).
- **Roadmap trailer**: a commit that advances a roadmap row carries `Roadmap: <ID>` (e.g. `Roadmap: GUI-188`) in the body; `./scripts/roadmap close <ID>` reads it to fill the row's `Commits:` line. No ID for work that is not a roadmap row.
- **Pre-commit gate**: the pre-commit hook is the fast gate; the pre-push hook runs `scripts/ci-check --stamped` (a clean-tree gate). A hand run with a range classifies the changed paths (docs / tooling / code); the pre-push `--stamped` hook classifies the pushed range like a hand run (docs → docs gates, tooling → tooling gates, code → the full suite) and skips only a repeated push of the same clean tree. The pre-commit hook runs `--fast` on the staged index and classifies it: a docs/tooling range runs the docs/tooling subset, a code range the full fast set. Stage first and let the hook run; a hand `--fast` before staging sees an empty index and runs the whole fast set (`ci-check` prints a note). The pre-push hook is the full run; do not run the full suite by hand first. Run the **full** suite up front only when the change edits a gate runner or an app driver (`scripts/ci-check`, `scripts/gut-check`, `scripts/smoke_pane_api.py`, `scripts/media-deps`, `scripts/lint-workflows`) or anything the classifier calls code: a gate is validated by run…
- **Done means both halves**: local gate green *and* the PR's required checks green. A post-merge push to `main` does not re-run CI, so there is no separate main run to wait for. Never report a task complete while the PR's CI is red or never run.
