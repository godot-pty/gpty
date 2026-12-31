---
name: gpty-feature-wrap-up
description: "Wrap up the feature work itself before a session closes: audit the documentation mirrors the work touched, verify the wiki and docs bundles, decide whether a skill or memory should capture a lesson (public vs. personal gitignored), and leave no loose thread. Use after the work's commits are made and before skill://gpty-session-close pushes the branch; expected at every session close."
---

# gpty feature wrap-up

`skill://gpty-roadmap-task` closes a *row*; `skill://commit` owns the commit and its
gates. This page is the fan-out the change rippled into - the copies that now disagree,
the evidence that must exist, the lessons worth keeping. Run it once the work's
commits are on the branch, before `skill://gpty-session-close` pushes the branch - it
is expected before closing a session. The session-level parts that used to live here
(CI verdicts, branch hygiene, PRs and the merge queue) moved to
`skill://gpty-session-close` (push dev) and `skill://gpty-merge` (the maintainer-called
`dev→main` PR, remote gate, approval and post-merge reset); the "how did the session
work" grading moved to the optional `skill://gpty-session-retro`.

## 1. Documentation mirrors

The commit skill already lists README freshness (root phases, `crates/*/README.md`,
`godot/README.md` structure). Check those first, then these, which a commit does not
always prompt:

| What changed | Also check |
|---|---|
| A trust boundary (file-supplied data, env, spawn, sockets, IPC, plugins) | `SECURITY.md` (policy) **and** `docs/content/docs/agents/security.md` (implementation constraint) in the same commit; a change to one without the other means they now disagree |
| A contract other code relies on (attach hooks, per-pane state, restore paths, companion routing) | the owning guide under `docs/content/docs/agents/` (`rust`, `gdscript`, `inspector-reasoning-omp`, `concept-capture`, `plugins`) |
| A gate, command, or trap | `docs/content/docs/agents/testing.md` (what a pass means) or `pitfalls.md` (traps) - one owner, never a second copy |
| User-visible behavior | the wiki pages under `docs/content/wiki/**` that describe it, then the bundle step below |
| A demo clip or a README asset | regenerate it - `./scripts/record-demo <scenario|all>`, which runs `godot/tests/bench/demo_director.gd` + `scripts/demo-compose` inside `scripts/ui-sandbox` (needs a display driver, a built `target/debug/gpty` and Godot; works on both Wayland and X11) - and commit the `gif`/`mp4`/`webm`/`-poster.webp` together with the script change; a rewritten script with old binaries is the half-commit this row exists for |
| A closed or narrowed roadmap row | detail section carries evidence/tests/measured numbers, then `./scripts/roadmap close <ID>` writes the status and commits; every new defect queued as its own row with a new ID |
| A count, a list, or a measured figure repeated in prose (autoloads, pane types, crates, the required-check list, the README's RSS table) | every place it appears - `grep` the number, not just the sentence you remember; for the required contexts that is `grep -rn 'Analyze (\|ci-gate' .agents/skills docs/content/docs/agents RELEASING.md CONTRIBUTING.md`, because a change to them strands whichever copy was not read. A measured figure is `scripts/measure-cost`'s to re-take, and the prose around it moves with it (its `--check` is the gate; `--stamp` holds the build it names) |

Changelog pages are release-time work: do not write one mid-cycle. Leave the release's
`REL` row queued (it sits last in the release section and `next` skips it) and keep the
user-facing summary in the closed row - unless the session *is* the release close-out,
in which case the release's `REL` row is the work item.

## 2. Wiki and bundle

After any `docs/content/wiki/**` edit run `python3 scripts/build-wiki` and commit
`godot/knowledge.json` - the bundle check fails otherwise, and it is what release
builds read (`skill://gpty-wiki`). After any `AGENTS.md`, `CONTRIBUTING.md`,
`RELEASING.md`, `MAINTAINERS.md`, or `docs/content/docs/{agents,roadmap,changelog}/**`
edit, run `./scripts/build-docs` and commit `godot/docs.json`. Verify the docs tree
with `python3 scripts/docs-check`. Neither replaces `./scripts/ci-check`; they are the
docs half of it.

## 3. Skills, public vs. personal split, and memory

- **Is any existing skill now false?** `gpty-roadmap-task` carries the gate table
  (mirrors `scripts/ci-check`), `gpty-wiki` the bundle steps, `gpty-public-surface` and
  `gpty-add-pane-type` their registration surfaces. Fix the owning skill in the same
  session; do not fork it.
- **Did the work produce a repeatable procedure?** Add a skill only for a sequence
  worth re-running (setup, triage, review method), and extend an existing skill before
  creating a near-duplicate. A single fact is not a skill.
- **Public vs. personal placement (strict boundary):**
  - **Public (`.agents/skills/<name>/SKILL.md` + `docs/content/docs/agents/`):**
    Project-wide procedures, Godot/Rust traps, CI/release rules, and repository
    conventions that help any contributor or harness.
  - **Personal (gitignored — NEVER commit):** Local Ollama model rosters, personal
    provider tariffs/quotas, machine-specific quirks, and private session workflows go
    in `AGENTS.local.md`, `.agents/skills/personal-<name>/SKILL.md`,
    `.agents/skills/<name>.local/SKILL.md`, or `TEMP/`. All harness symlinks
    (`.omp/skills`, `.pi/skills`, `.claude/skills`, `.cursor/skills`,
    `.gemini/skills`, `.opencode/skills`, `.github/skills`, `.grok/skills`)
    automatically pick up `.agents/skills/personal-*` locally without risking a commit.
- **Trap or convention?** Traps go to `pitfalls.md`/`pitfalls-gdscript.md`/
  `pitfalls-rust.md`/`testing.md`; durable project conventions go to the topic guide.
  Memory is for cross-cutting facts that no guide owns - keep it sparse and do not copy
  a repo doc into it.
- Canonical public skills live at `.agents/skills/<name>/SKILL.md` and travel with the
  clone; `~/.omp/agent/managed-skills` is lower precedence and does not. Never fork a
  public project skill into the managed directory.

## 4. Loose threads

- Anything found but not fixed becomes a roadmap row in priority position
  (data-loss/correctness, then security, then features, then robustness, then polish).
  Not a comment, not folded into an unrelated row. A thread that a *closed* row's
  evidence now contradicts (a guide still describing the old shape, a capture the
  fix invalidated) is repaired here, in this branch - not queued, because it is
  this feature's own fallout. The same repair covers a capture a *later
  same-branch change* invalidated: a frame pinned before a follow-up tweak is as
  stale as one a fix broke, so re-pin it here before push, not at close.
- `git status` clean: no scratch scripts, seeded stores, probes or screenshots. The
  only exception is an evidence image a row points at, named
  `issue-<build>-<slug>.png` under `docs/static/images/` and listed in the release's
  `screenshots/<page>.md`.
- Every new `.gd` pairs with its `.uid` (a selective commit silently drops an
  untracked sidecar; v0.8.8 shipped one broken this way).

Then hand off to `skill://gpty-session-close` (push `dev`). Run the optional `skill://gpty-session-retro` before it if the session is long enough to have a process finding; `skill://gpty-merge` runs only when the maintainer calls a merge to `main`.
