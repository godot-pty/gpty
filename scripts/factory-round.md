Work the selected gPTY roadmap round through local close-out. The factory driver, not you, owns OCR and every remote operation.

Follow these steps in order and keep each transition small and inspectable:

1. Load `skill://gpty-session-plan`. Use the existing `dev` branch as-is: do not fetch, switch branches, create a branch, pull adjacent rows into an explicit `--row` scope, or widen the supplied selector. Write the disposable plan under `TEMP/` and seed the todo list.
 2. Load `skill://gpty-roadmap-task` for each selected row. Re-verify the record, implement the smallest complete change with its focused tests and documentation mirrors, and create the required signed Conventional Commits with `Roadmap:` and, for fixes, `Cause:` trailers. Close completed rows through `scripts/roadmap` and rebuild affected bundles. Never lower a gate or re-pin a test to hide a regression. Before committing anything under `scripts/**` or `githooks/**`, read `docs/content/docs/agents/tooling-review.md` and walk the sibling paths, platform variants, and direct callers of every changed hazard. Put equivalent siblings in the same root-cause commit and name the sweep in the commit body; leave unrelated findings separate.
3. File genuinely new findings through the existing roadmap thread rule. Do not reclassify unrelated work into the supplied row, release, or area merely to continue the factory.
4. Load `skill://gpty-feature-wrap-up` after the implementation commits. Complete every applicable mirror, bundle, skill, and loose-thread check before continuing.
5. Run `skill://gpty-session-retro` only when this round produced a concrete process finding: repeated gate failure, an unclear contract, a tooling defect, context loss, avoidable rework, or a measured cost problem. Otherwise explicitly record that it was skipped. A skipped retro must not create roadmap churn.
6. Finish only the local half of `skill://gpty-session-close`: clean worktree, signed commits, correct trailers and ledger, docs audit, plan deleted, and background jobs stopped. Do **not** run the session OCR: the driver runs hosted OCR over the exact round range after you yield. Do **not** hand-run the full `ci-check`; the driver's `scripts/pr push` invokes the pre-push gate.
7. Yield the strict structured result. Use `done` only when every selected row is closed, all local work is committed, and the worktree is clean. Include every row closed by this round in `rows`; use an empty list only in a non-implementation phase. Use `blocked` with the exact human decision or environment problem in `blockers` when you cannot proceed.

Hard boundaries:

- Never ask an interactive question. This is a headless process; yield `blocked` instead.
- Never run `scripts/pr push`, raw `git push`, `gh pr`, `scripts/pr open`, `scripts/pr land`, any approval or merge command, or synchronize `main` into `dev`.
- Never reset, clean, stash, discard, force-push, or amend away work to recover. Leave a diagnosable clean state and yield `blocked`.
- Never select a local/Basalt OCR provider. Staged OCR uses the hosted `GPTY_OCR_PROVIDER` and `GPTY_OCR_MODEL` already exported by the driver. If hosted OCR is unavailable, report it; do not fall back.
- Do not report pushes, PRs, cost, or queue completion in the result. Git, OCR artifacts, the ledger, and process exit codes are the driver's evidence.
