---
name: gpty-session-wrap-up
description: "Close a gpty working session: audit the documentation mirrors the work touched, verify the wiki bundle, decide whether a skill or memory should capture a lesson (public vs. personal gitignored), and leave no loose thread. Use when asked whether anything needs wrapping up before closing a session, or whether docs, wiki or skills need updates from the work just finished."
---

# gpty session wrap-up

`skill://gpty-roadmap-task` closes a *row*; `skill://commit` owns the commit, push and remote gate. This page closes a *session*: the fan-out a change rippled into, the lessons worth keeping, and the state you leave behind. Run it after the commits are pushed, before the final reply.

## 1. Documentation mirrors

The commit skill already lists README freshness (root phases, `crates/*/README.md`, `godot/README.md` structure). Check those first, then these, which a commit does not always prompt:

| What changed | Also check |
|---|---|
| A trust boundary (file-supplied data, env, spawn, sockets, IPC, plugins) | `SECURITY.md` (policy) **and** `docs/content/docs/agents/security.md` (implementation constraint) in the same commit; a change to one without the other means they now disagree |
| A contract other code relies on (attach hooks, per-pane state, restore paths, companion routing) | the owning guide under `docs/content/docs/agents/` (`rust`, `gdscript`, `inspector-reasoning-omp`, `concept-capture`, `plugins`) |
| A gate, command, or trap | `docs/content/docs/agents/testing.md` (what a pass means) or `pitfalls.md` (traps) - one owner, never a second copy |
| User-visible behavior | the wiki pages under `docs/content/wiki/**` that describe it, then the bundle step below |
| A demo clip or a README asset | regenerate it - `./scripts/record-demo <scenario>`, which needs a graphical session (x11grab), a built `target/debug/gpty` and Godot - and commit the `gif`/`mp4`/`webm` together with the script change; a rewritten script with old binaries is the half-commit this row exists for |
| A closed or narrowed roadmap row | detail section carries evidence/tests/measured numbers, then `./scripts/roadmap close <ID>` writes the status and commits; every new defect queued as its own row with a new ID |
| A count, a list, or a measured figure repeated in prose (autoloads, pane types, crates, the required-check list, the README's RSS table) | every place it appears - `grep` the number, not just the sentence you remember; for the required contexts that is `grep -rn 'Analyze (\|ci-gate' .agents/skills docs/content/docs/agents RELEASING.md CONTRIBUTING.md`, because a change to them strands whichever copy was not read. A measured figure is `scripts/measure-cost`'s to re-take, and the prose around it moves with it (its `--check` is the gate; `--stamp` holds the build it names) |

Changelog pages are release-time work: do not write one mid-cycle. Leave the release's DOCS row queued and keep the user-facing summary in the closed row.

## 2. Wiki and bundle

After any `docs/content/wiki/**` edit run `python3 scripts/build-wiki` and commit `godot/knowledge.json` - the bundle check fails otherwise, and it is what release builds read (`skill://gpty-wiki`). After any `AGENTS.md`, `CONTRIBUTING.md`, `RELEASING.md`, `MAINTAINERS.md`, or `docs/content/docs/{agents,roadmap,changelog}/**` edit, run `./scripts/build-docs` and commit `godot/docs.json`. Verify the docs tree with `python3 scripts/docs-check`. Neither replaces `./scripts/ci-check`; they are the docs half of it.

## 3. Skills, public vs. personal split, and memory

- **Is any existing skill now false?** `gpty-roadmap-task` carries the gate table (mirrors `scripts/ci-check`), `gpty-wiki` the bundle steps, `gpty-public-surface` and `gpty-add-pane-type` their registration surfaces. Fix the owning skill in the same session; do not fork it.
- **Did the work produce a repeatable procedure?** Add a skill only for a sequence worth re-running (setup, triage, review method), and extend an existing skill before creating a near-duplicate. A single fact is not a skill.
- **Public vs. personal placement (strict boundary):**
  - **Public (`.agents/skills/<name>/SKILL.md` + `docs/content/docs/agents/`):** Project-wide procedures, Godot/Rust traps, CI/release rules, and repository conventions that help any contributor or harness.
  - **Personal (gitignored — NEVER commit):** Local Ollama model rosters, personal provider tariffs/quotas, machine-specific quirks, and private session workflows go in `AGENTS.local.md`, `.agents/skills/personal-<name>/SKILL.md`, `.agents/skills/<name>.local/SKILL.md`, or `TEMP/`. All harness symlinks (`.omp/skills`, `.pi/skills`, `.claude/skills`, `.cursor/skills`, `.gemini/skills`, `.opencode/skills`, `.github/skills`, `.grok/skills`) automatically pick up `.agents/skills/personal-*` locally without risking a commit.
- **Trap or convention?** Traps go to `pitfalls.md`/`pitfalls-gdscript.md`/`pitfalls-rust.md`/`testing.md`; durable project conventions go to the topic guide. Memory is for cross-cutting facts that no guide owns - keep it sparse and do not copy a repo doc into it.
- Canonical public skills live at `.agents/skills/<name>/SKILL.md` and travel with the clone; `~/.omp/agent/managed-skills` is lower precedence and does not. Never fork a public project skill into the managed directory.

## 4. Loose threads and delivery

- Anything found but not fixed becomes a roadmap row in priority position (data-loss/correctness, then security, then features, then robustness, then polish). Not a comment, not folded into an unrelated row.
- `git status` clean: no scratch scripts, seeded stores, probes or screenshots. The only exception is an evidence image a row points at, named `issue-<build>-<slug>.png` under `docs/static/images/` and listed in the release's `screenshots/<page>.md`.
- The code PR has a green remote gate: the required checks are `ci-gate`, `codeql-gate` and Secret scan; the four `Analyze (…)` jobs still report, and the code-scanning summary `CodeQL` check is not required because it does not report on merge-group heads. A docs-only PR (the `DOCS_PATTERNS` list in `scripts/ci-classes.env`, including `.agents/*`, harness symlinks, and a `.github/workflows/**`-only change, where `lint-workflows` is the YAML gate) runs only the cheap `ci.yml` set (`changes`, `lint-workflows`, `docs`, `commit-lint`, `ci-gate`) and reports the heavy jobs as skipped; Secret scan still runs, and CodeQL's `codeql-gate` passes with every analysis skipped for a docs-only diff. A post-merge push to `main` runs no `ci.yml`; only `Docs` (matching paths), `Scorecard` and Secret scan fire, and release-branch pushes still run it. Report the workflows that actually fired or say none did. `./scripts/pr checks <PR>` prints the job class and the required-set summary; report the run id and conclusion, never just "pushed".
- **Branches.** `delete_branch_on_merge` removes the remote head; run `scripts/pr prune --dry-run` and then `scripts/pr prune` to remove local branches already in `origin/main` with no open PR. Never delete `release/*`, and never use `git branch -D` to force a branch the script kept as unmerged. An approved PR that is behind is enqueued, not updated; never use GitHub's **Update branch** or `gh pr update-branch`.
- `.agents/skills/**` and harness-symlink changes: a skills/Markdown PR is docs-only (`DOCS_PATTERNS`), so `ci.yml` runs only the cheap set and `docs.yml` still builds the site when its paths match. The pre-push `--stamped` hook classifies the pushed range too, so a skill edit's first push runs the docs gates, not the app matrix.
- Stop after the report. Do not start the next row unless asked.
