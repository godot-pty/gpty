---
title: "Roadmap details - PROJECT"
weight: 900
build:
  list: never
---

Every PROJECT row, by ID and in allocation order. The queue and its priority live on the release chain pages; this page is the evidence behind each row.

## PROJECT-1

**Rebranding & positioning** - README, docs landing, and CLI copy reposition gPTY as an ADE
("graphical ADE: a PTY foundation with a public API"). De-OMP the shipped defaults: "OMP Workspace"
profile renamed to "Agent Workspace"; `@gpty/omp-events` remains the first adapter, not the
identity. Name stays `gpty` (positioning, not renaming); display name is `gPTY`. Same commit:
updated every "OMP Workspace" reference in AGENTS.md (structure comment + Inspector/Reasoning
section) and the docs site.

Commits: d17bac7

## PROJECT-2

**Relicensed to GPL-3.0-or-later** - the core is GPLv3 with two section-7 additional permissions
covering the parts that must stay permissive (bundled plugins and extensions ship MIT, and the
shipped `godot/*.json` data defaults are Apache-2.0), so third-party plugins, adapters and pane
types are not forced to be GPLv3. `LICENSE-EXCEPTIONS.md` states both permissions, every crate and
package declares `GPL-3.0-or-later`, the release workflow stages both license files into every
archive (GPLv3 §4/§6), and the docs site renders the license text and the exceptions. Shipped
without a roadmap item - recorded here because the section is the release's record.

Commits: d17bac7

## PROJECT-3

**Nothing measures which defect classes recur, so each one is re-learned from `pitfalls.md`** - shipped
2026-11-15 (build 0.8.4). 402 of 1440 commits across all refs are fixes (401 of 1255 on `main`) and
nothing aggregated their causes: `docs/content/docs/agents/defect-classes.md` names 14 mechanisms
and pairs each with the control that catches it (6 have one, 8 are prose today),
`githooks/commit-msg` requires a `Cause:` trailer on every `fix`, and `scripts/fix-forensics` counts
classes, hotspots and undeclared fixes over a range (`--check` in the release step).
`skill://gpty-defect-review` owns the procedure. The retrospective baseline and the first control it
produced (the grid caps, declared in three places and now compared by
`the_grid_caps_are_declared_once`) are in `TEMP/fix-forensics-baseline.md`.

Commits: 29d3538

## PROJECT-4

**DCO sign-off is enforced** - added 2026-11-04: `githooks/commit-msg` refuses a commit without a
`Signed-off-by` trailer while keeping the Conventional Commits check; CONTRIBUTING documents
`git commit -s` and the PR template carries the checklist. Existing commits are grandfathered (the
hook applies to new commits). Tested with a missing-trailer message (refused) and a signed message
(accepted). OSPS LE-01.01.

Commits: 25adc85

## PROJECT-5

**Maintainer, governance and code-owner files** - added 2026-11-04:
[MAINTAINERS.md](https://github.com/godot-pty/gpty/blob/main/MAINTAINERS.md) records the maintainer,
the organization-owner and repository-admin access, the organization's 2FA requirement, how access
is granted, reviewed and revoked, and the succession rule;
[GOVERNANCE.md](https://github.com/godot-pty/gpty/blob/main/GOVERNANCE.md) records roles,
decision-making, access changes and the security escalation path;
[.github/CODEOWNERS](https://github.com/godot-pty/gpty/blob/main/.github/CODEOWNERS) assigns every
path to [@1nv1n](https://github.com/1nv1n), which makes the branch protection's code-owner
requirement meaningful. Linked from CONTRIBUTING and README. Verified against the live settings: one
organization owner/admin and org 2FA `true`. `python3 scripts/docs-check` passes. Closes OSPS
GV-01.01/02 and GV-04.01.

Commits: e986c20

## PROJECT-6

**Code of conduct, issue/PR templates and SUPPORT.md** - added 2026-11-04: `CODE_OF_CONDUCT.md`
(Contributor Covenant 2.1, with the private-advisory contact),
`.github/ISSUE_TEMPLATE/bug_report.yml` and `feature_request.yml`
(version/platform/reproduction/logs and problem/proposal), `.github/PULL_REQUEST_TEMPLATE.md`
(ci-check, test, docs, security checklist, DCO) and `SUPPORT.md` (where to ask, supported versions,
what is not supported). Both issue forms parse as YAML and the community profile now has the code of
conduct, contributing guide and templates.

Commits: 25adc85

## PROJECT-7

**The entry is discoverable where people actually browse** - the official registry is
machine-readable; humans search aggregators. Find which ones ingest the registry automatically
(PulseMCP, Glama, mcp.so, Smithery) and submit to the rest, and open one PR to `awesome-mcp-servers`
- same descriptor, no new claim to make. Free, permanent, and aimed at people already looking for
exactly this. Verification: the listing URLs, recorded here.

## PROJECT-8

**A release announces itself** - every release is announced nowhere; promotion is a manual act that
has already been skipped for fourteen tags. Fix: an `announce` workflow on `release: published` that
posts the changelog page for the tag to r/gPTY (the subreddit stays as the community channel) with
the release link and the demo cut, the body generated from
`docs/content/docs/changelog/v<version>.md` so an announcement cannot disagree with the release
notes, and the Reddit credential (script app: client id, secret and refresh token) held as an
Environment secret restricted to release tags, per the registry workflow's secret-handling rule.
Failure must not fail the release: the release is published before the post is attempted, so the job
reports and can be re-run by hand.

## PROJECT-9

**Commercial offering framework (external plugins, services, and licensing compliance)** - per
[ADR-0007](../../architecture/adr-0007.md), gPTY accepts DCO-only contributions (`PROJECT-4`) with
no CLA, so retroactive proprietary relicensing of historical GPL-3.0-or-later core commits is out of
scope. Structure any v1.0 commercial offering around clean GPL-compatible boundaries: core remains
pure GPL-3.0-or-later (with the existing Section 7 permissions in `LICENSE-EXCEPTIONS.md`), while
enterprise value ships through external plugins/adapters (whose permissive/commercial plugin boundary
is already separate), support/SLAs, managed deployment/air-gapped packaging, or standalone
permissively/commercially licensed companion modules. Update `README.md` and `LICENSE-EXCEPTIONS.md`
with commercial support/licensing guidance and keep `reuse lint` / SPDX validation green across all
shipped bundles.

## PROJECT-10

**Community infrastructure** - plugin registry live, examples repo, community channel.

## PROJECT-11

**Launch criteria** - first-class agent adapters, example plugins, the reference workflow demo
(agent runs tests in a pane while the user watches in the GUI), and a working headless reattach
story - all verified before the public launch post.

## PROJECT-12

**Opt-in launch telemetry is the only install signal GitHub cannot provide** - the release badge
sums every asset's cumulative download count with no timestamps, uniques, referrers or geo, so it
counts the `SHA256SUMS` beside each archive, CI and mirror pulls, `gh release download`
confirmations and v0.7.0's 36-asset multiplication. Measured 2026-11-09: 431 across all releases,
while v0.8.0 (published 2026-11-06) showed 2 Linux, 0 macOS, 0 Windows and 0 checksum downloads - a
documented-path human verifies the sum, so those 2 are self or bot - and the repository drew 53
unique viewers and 3 releases-page views in 14 days (2,758 clones against 376 workflow runs are CI,
not people). Fix: move the existing startup update check (`update_checker.gd`, already one request
per launch) to an endpoint we own that returns the latest-release JSON, with a separate default-off
`cfg_telemetry` switch: when on, the request carries a locally generated, resettable UUIDv4 install
id plus app version, OS, arch and event name; when off, no id, and the update request is unchanged.
No IP, no machine id, no pane content; TLS with the existing timeout and body caps; aggregate
retention only; a privacy note in the settings UI and docs. Serverless (Cloudflare Worker + D1/KV
free tier) also stops every install spending GitHub's per-IP API rate limit. Answers what nothing
else does: unique installs, DAU/WAU, version and OS split, update adoption, and
download-to-first-launch conversion. Not scheduled because it creates an endpoint we must own and a
consent/privacy design; evidence to start: a decision that needs the number (a grant or application,
a launch retrospective, or a release whose download delta is cited).

## PROJECT-13

**OpenSSF Best Practices silver waits on a second maintainer** - measured 2026-12-05 from project
16201's JSON and its silver/gold pages: passing is 100%, but silver and gold sit at 9% only because
47 of silver's 50 criteria are never answered (40 MUST, 6 SHOULD, 1 SUGGESTED). About 34 of those
can be filed Met the same day from evidence already in the tree (GOVERNANCE.md, CODE_OF_CONDUCT.md,
ROADMAP.md, the SECURITY.md crediting and private-advisory process, dependabot, the committed
Cargo.lock and SHA-pinned actions, per-PR fmt/clippy -Dwarnings, cargo test + GUT, the SSH
ED25519-signed v0.8.8 tag, the build-provenance attestation). Silver nonetheless gates on criteria
gPTY cannot honestly meet without people or new work: access_continuity (MUST, no N/A) needs a
second named person holding GitHub org ownership, DNS and signing escrow; test_statement_coverage80
(MUST) needs >=80% statement coverage measured by a FLOSS tool over 45,552 lines of Rust (104 files,
670 test fns; cargo-llvm-cov is not wired and the real number is unmeasured); assurance_case needs a
published threat-model page; test_policy_mandated needs a policy sentence that AGENTS.md's "New
tests ONLY on request" rule currently contradicts; and the crypto_* block needs verified answers
about the app's outbound TLS. Gold is further out: two_person_review (main requires 0 approvals
today), contributors_unassociated, build_reproducible, hardened_site (gpty.dev is GitHub Pages and
sends no HSTS/CSP, verified 2026-12-05), and per-file copyright/license statements, which would
reverse the REUSE.toml path-mapping convention. Not scheduled because the hard gate is recruitment,
not code. Evidence to start: a second maintainer willing to hold org/DNS/signing access; then in
order - a committed .bestpractices.json filing the ~34 ready answers, one docs batch (threat model,
continuity section, test policy, signing process), cargo-llvm-cov in CI with the measured number
reported before any target, the coverage work, then the final silver save.

## PROJECT-14

**The silent-failure defect class has no mechanical control** - `defect-classes.md` pairs every
class with the control that catches it, and silent-failure ("a failure or absence that reaches
neither the user nor a gate") is one of the classes still prose-only. It is well past the
review loop's threshold for a control row: 13 `Cause: silent-failure` fixes sit on `main` (ui 5, ci
4, build/cli/core/ipc 1 each), three more on `feat/multi-session` (BUILD-180, BUILD-182, BUILD-293 -
the last closed this session), and `scripts/fix-forensics` counts the class but has no control to
point it at. The members share one mechanism - the code acts (reports success, keeps polling,
deletes the artifact) without checking the result its action depends on, so the failure reaches
neither user nor gate: BUILD-180's `pr push` claimed a refused push, BUILD-182's `pr land` polled a
CONFLICTING PR to its timeout, BUILD-293's `bundle-media` deleted the export archive before an
unverified rebuild.

Fix direction: a check in the house shape - a docstring naming silent-failure as the defect it was
born from, an `...-ok: <why>` marker for reviewed exceptions, registration in `scripts/ci-check` so
editing it runs it, and a `tooling-smoke` fixture proving it red-before/green-after - scoped to the
decidable, high-signal cluster: the shell scripts under `scripts/`, where the recent members
concentrate and the pattern is statically checkable (an operation's exit status or output discarded
before the script acts on it, or a destructive step running ahead of the verification that would
catch its failure). A repo-wide "silent failure" lint is not the goal and would be a false-positive
machine; the `ui`/`core`/`ipc` members are surfacing bugs whose control is a targeted test at the
surface, not a generic gate, and the row should scope them out rather than chase them.

The 2026-12-24 v0.8.10/v0.8.11 sweep landed 18 more `Cause: silent-failure` fix commits on `dev` in
one session (BUILD-184/185/186/188/189, 193, 319, 321, 325, 328, 330, 331, 333, 335, 348/349, 350,
353, 355/357/358, 360, 363 and the session review fix `f9e17c4`): unguarded `load()`/settle results
in the bench scripts, swallowed script exit codes and truncated parsers in the installers and
gates, stale-directory cleanup that missed its own state. Scope and mechanism are unchanged - the shell-script check this row asks for is the control.

Release-range measurement (v0.8.9..HEAD, 2026-12-24 defect review): 67 of 269 fixes
(24.9%) declare silent-failure, and the hotspots are the tooling scripts
(`scripts/tooling-smoke`, 22 fixes) - the cluster this row scopes to.

## PROJECT-15

**The untrusted-input defect class has no mechanical control** - `defect-classes.md` pairs every
class with the control that catches it, and `untrusted-input` ("file-, env- or socket-supplied data
reaching a dangerous operation unvalidated") lists only the review tool (`scripts/audit-probes.py`)
- nothing in the build or gate fails when a new member appears. The class is past the threshold
for a control row: six more members landed on `dev` in the 2026-12-24 v0.8.10/v0.8.11 sweep alone,
concentrated in the shell/python tooling where env values, CLI args and file paths become directory
or command inputs - BUILD-320 (CI_CHECK_LOG_DIR blocklist matched raw spellings), BUILD-323
(demo-compose frame paths escaping the frames dir), BUILD-340 (release-watch writable download dir),
BUILD-341 (render-capabilities catalogue encoding/emptiness), BUILD-342 (scripts/pr PR-number
validation), BUILD-351/362 (ui-capture-check --keep shared roots). `scripts/fix-forensics` counts
the class and has no control to point at.

Fix direction: the same house shape as PROJECT-14 and a scope small enough to avoid a false-positive
machine. The decidable slice is the tooling's trust boundary: a directory or path argument (env var,
CLI flag, file/archive member, downloaded catalogue) accepted as the input to a destructive or spawn
operation without the canonical/owned-dir/marker check the fixed members now apply. Either (a) an
`audit-probes.py` probe family that mechanically drives each script's path/env inputs with
shared-root, symlink, traversal and writable-dir payloads and fails on an accepted bad input,
registered so `ci-check --only tooling` runs it, or (b) a `check-untrusted-input` static check
limited to `scripts/` (canonical comparison, writable-ancestor absence) with the `...-ok:` marker -
choose by running the probe against the six closed members and proving it red-before and
green-after. The Rust/GDScript surface keeps its targeted seam tests; the row scopes them out.

Release-range measurement (v0.8.9..HEAD, 2026-12-24 defect review): 43 of 269 fixes
(16.0%) declare untrusted-input, all but a handful in the shell/python tooling this
row scopes to.

## PROJECT-16

**The stale-state defect class has no mechanical control** - `docs/content/docs/agents/defect-classes.md`
pairs every class with the control that catches it, and stale-state ("a cache, counter or flag not
invalidated when its subject changed") is prose-only
(`docs/content/docs/agents/pitfalls.md#stale-state`). Measured 2026-12-24 (v0.8.9..HEAD defect
review): 18 declared members, 13 in the release range, well past the review loop's third-member
threshold. Two clusters: tooling caches/stamps whose key outlived its input - b59330c/db5d556 (vcpkg
cache keyed by pinned version), 45ab609 (media-deps stamps), 8e402d9 (install-godot caches/aliases),
b35a2b8 (ui-capture-check --keep outputs), 780a6e6 (compile-probe class derivation), 6711f0b
(merged-PR status reported UNKNOWN); and GDScript visual state not invalidated when its subject
changed - 7fc4173/32ccd4c (aura repaint on badge change/hidden), 0ea0122 (particle pools frozen on
pin), 324e5c9 (orbital repaint), 7ab2c9b (Reasoning re-wrap on narrow), 5ac8b21 (palette replace),
8e5e644 (screen-move follow), 7b3c3df (aura pin edge).

Fix direction: a repo-wide stale-state lint is undecidable and would be a false-positive machine;
scope to the decidable cluster, the PROJECT-14/15 shape. The tooling cache/stamp members share one
invariant - a stamp or cache key must be derived from every input it claims to represent - testable
as a seam test that changes an input, recomputes the key and asserts invalidation (the grid-caps
seam pattern, `the_grid_caps_are_declared_once` in crates/gpty-gdext/src/lib.rs). The GDScript
members are surface bugs whose control is a targeted test at the state-change seam (visibility,
badge change), not a generic gate; the row scopes them out rather than chase them.

Acceptance: run the candidate check against the closed tooling members and prove
red-before/green-after, then ship in the house shape - a docstring naming stale-state as the defect
it was born from, a `stale-ok: <why>` marker for reviewed exceptions, registration in
`scripts/ci-check`, and a `scripts/tooling-smoke` fixture - or record the measured decline in this
section.

## PROJECT-17

**The race defect class has no mechanical control** - `docs/content/docs/agents/defect-classes.md`
pairs every class with the control that catches it, and race ("code that assumes an ordering or an
instant the platform does not guarantee") is prose-only
(`docs/content/docs/agents/pitfalls.md#race`, `docs/content/docs/agents/testing.md`). Measured
2026-12-24 (v0.8.9..HEAD defect review): 12 declared members, 9 in the release range. Clusters:
tooling lock ownership - a4731b6/88bbc0f/b52741b (accessibility-probe lock bounded, matched, polled
instead of slept), 241d18f (measure-cost/media-deps lock ownership), 93090ba (roadmap rev-list drain
and ledger rollback); settle-before-report - c745391 (approve proves the settlement before
reporting), 797e31a (workspace restart waits on the predecessor pid), 6abe460 (wiki drag handoff
asserted at its seam, not through a live rebuild); host-independent timing - e08a654 (GUT timing
assertions and audit selftest), e24e83f (nightly scheduled from main's current head).

Fix direction: the decidable slice is the tooling lockfiles - every acquisition must carry owner
identity and reject a stale or foreign lock, probeable with a stale-lock/foreign-owner fixture in
`scripts/tooling-smoke` (the interrupt-fixture pattern, 3735b47). The GDScript async members are
seam tests at the ordering boundary; 6abe460 is the model - assert at the seam, not through a live
rebuild - and the row scopes them to targeted tests rather than a generic detector. A repo-wide race
detector is not the goal.

Acceptance: run the candidate lock probe against the closed lock members and prove
red-before/green-after, then ship in the house shape - docstring naming race, a `race-ok: <why>`
marker for reviewed exceptions, registration in `scripts/ci-check`, a `scripts/tooling-smoke`
fixture - or record the measured decline in this section.

## PROJECT-18

**The lifecycle defect class has no mechanical control** - `docs/content/docs/agents/defect-classes.md`
pairs every class with the control that catches it, and lifecycle ("something created but never
released, finalized or reaped") is prose-only (`docs/content/docs/agents/pitfalls.md#lifecycle`).
Measured 2026-12-24 (v0.8.9..HEAD defect review): 17 declared members, 15 in the release range, and
the cluster is tooling cleanup on failure and signal paths: f05c194 (media-deps partial downloads on
signal), 8501a4b (install-cli extraction temp directory), b4c64e2/7a3827a (record-demo sandbox on
every failure path), 239eb24 (demo-compose encoder reaped on every failure path), aa3e86c/f10214f
(accessibility-probe cleanup on INT/TERM, fd 9 closed), 0d3cf48 (screenshot-gpty teardown), 6de2292
(dev-linker temp files), 84358b5 (staged library cleaned on early exit), e28fff6/513d55d (artifact
install rollback interrupt-safe), 47dd215 (preflight gate's process group killed on signal). The
GDScript member is 5eb7b6f (orbital graph disconnects its settings signal when it leaves the tree).

Fix direction: the decidable invariant is that every tooling script creating a temp directory or
spawning a child cleans up on every exit path including INT/TERM. Candidate control, the
PROJECT-14/15 shape: a derived `scripts/tooling-smoke` contract (the help-contract pattern,
scripts/tooling-smoke:5694) requiring an interrupt/cleanup fixture for every such script, or a
static trap-registration check over `scripts/` with a `lifecycle-ok: <why>` marker for reviewed
exceptions; the interrupt fixture already exists (3735b47: wall-clock deadline, stub child reaped).
The GDScript signal-disconnect member is a targeted teardown test, scoped out of the generic check.

Acceptance: prove the candidate red-before/green-after against the closed members, ship in the house
shape (docstring naming lifecycle, marker convention, `scripts/ci-check` registration,
`scripts/tooling-smoke` fixture), or record the measured decline in this section.

## PROJECT-19

**The wrong-constant defect class has no mechanical control** - `docs/content/docs/agents/defect-classes.md`
pairs every class with the control that catches it, and wrong-constant ("a protocol, geometry or
format constant or arithmetic that is wrong") is prose-only
(`docs/content/docs/agents/pitfalls.md#wrong-constant`). Measured 2026-12-24 (v0.8.9..HEAD defect
review): 14 declared members, 11 in the release range. Clusters: arithmetic - 5a4ee95 (draw_bench
sync cost divided by the damage-sync count), 6daaf8a/4bb5a0d (cost-chart panels scaled from the
ledger, headroom), 98bd5b4 (measure-cost die diagnostics); identity/format - 14ccbbe/7bb1819
(bundle-sbom crate package ids and unique SPDX ids), c76332b (2xx token mints), dfd9b2a (only failed
merge-group conclusions fatal); geometry - 0a20368 (pane frame borders drawn whole), 29dfaa9 (edge
sweep inset, pinned bursts inside the pane), a06b25d (palette/Settings cards sized to content),
b2ab52f (three-across grids re-base to two at the compact floor), b8c6bf0 (weather fields
scattered).

Fix direction: no generic gate - a constant is only wrong against its derivation, and a repo-wide
lint would be a false-positive machine. The arithmetic members are unit-testable at the function
seam against an independent recomputation (the grid-caps seam pattern,
`the_grid_caps_are_declared_once` in crates/gpty-gdext/src/lib.rs); the geometry members need
surface capture assertions (the `scripts/ui-capture --audit-focus` precedent for input-ownership).
This row asks for the measurement first: which members a seam-test convention would have caught,
then one rule in `docs/content/docs/agents/testing.md` with a named seam test per arithmetic member
- never a fourth prose bullet - or the measured decline.

Acceptance: the convention lands as a testing.md rule with the seam tests it names, registered so
editing them runs them, or this section records why no shared invariant exists and what targeted
tests cover the members instead.

## PROJECT-20

**The session lifecycle runs as a deterministic factory loop on dev** - implemented as repository
development tooling with no gPTY runtime, pane, IPC, MCP, CLI or GDExtension surface.
`scripts/factory` uses OMP's configured default model and always works on the long-lived `dev`
branch. Mutually exclusive `--row`, `--release` and `--area` selectors, global priority, `--rounds`,
per-process and total cost/time limits, OCR cycle/token limits, dry-run and explicit resume are
implemented. PR creation, approval, merges and main synchronization are not factory operations.

The driver owns an atomic lock and private versioned state under `TEMP/factory/<round-id>/`. Fresh
OMP workers perform planning, implementation, wrap-up and conditional retro through
`scripts/factory-round.md`, yielding the strict `scripts/factory.schema.json` result after local
close-out. The driver verifies Git and ledger state rather than trusting model claims. Hosted OCR is
mandatory (never Basalt fallback) over the exact round range; triage completes before fixes,
unconfirmed evidence stays in per-scan TEMP dispositions, and each confirmed finding receives one
fresh fix worker and one commit. Only confirmed fixes trigger a rescan. Interrupted fix commits and
landed pushes are adopted without duplication. A completed round pushes once through `scripts/pr
push`, fetches and requires `origin/dev == HEAD`; control-plane changes push then stop for a driver
restart.

`roadmap next --json` now accepts exact `--release` filtering alongside the existing area/chain
filters and returns `[]` with exit 0 for an empty selection. `ocr-review` gained `--output`,
`--timeout` and `--max-tokens-budget`, forwarded to both its main and GDScript mirror passes. OMP
dollar cost is measured from local OMP usage statistics; OCR has enforced timeout/token budgets
because its reports expose no dollar-cost telemetry. The lifecycle local/remote close-out split,
factory operation, recovery, testing and contributor command references are documented.

Verification: `./scripts/factory selftest` passed 20 isolated integration groups covering selection,
empty queues, preflight refusals, schema/exit-code failures, triage-before-fix, unconfirmed-only
dispositions, one-commit confirmed fixes, mandatory GDScript mirror reports, budgets, one verified
push per round, blocked/dirty/interrupted resume and control-plane stop. Fixtures use temporary
repositories and PATH stubs, never live OMP/OCR/GitHub/network calls or sleeps. `./scripts/roadmap
selftest` passed, including release/area filters and empty JSON. `./scripts/tooling-smoke` passed in
full, including factory, roadmap, help/unknown-option and OCR budget/forwarding fixtures. `python3
scripts/docs-check` passed (268 Markdown files, 1188 rows), `./scripts/roadmap audit` passed (1188
rows on 16 pages), `./scripts/build-docs --check` passed (96 documents), `git diff --check` passed,
and `reuse lint` passed (1630/1630 files with copyright and licence). Real dry-runs selected
PROJECT-20 and BUILD-369 without model, OCR, fetch, lock or repository mutation. No live
hosted-provider factory round was run as part of these deterministic tests.

Commits: 45c4f55, ddda4ba

## PROJECT-21

**Repair failed pre-push gates through a bounded factory phase** - The driver now preserves every
push attempt's stdout/stderr and `CI_CHECK_LOG_DIR` inside its private round directory. A recognized
local-gate failure enters the persisted `gate_repair` phase and starts at most one fresh repair
worker by default (`--max-gate-repairs` controls the bound). A retry requires new signed descendant
commits, a clean tree, and another hosted OCR scan over the complete round; no-commit/blocked
repairs, external push failures, and exhausted budgets never retry an unchanged tree. Resume adopts
completed repair commits without repeating their worker and verifies any reported roadmap-row
closures. The operator guide documents the new phase, option, artifacts, and recovery.

Verification: `scripts/factory selftest` passed all 27 groups, including fail-once recovery,
repeated failure, zero budget, external refusal, no-commit/blocked repairs, interrupted-repair
adoption, OCR rescan, and log preservation; `scripts/tooling-smoke` passed every factory and roadmap
fixture, with its later docs step rerun green after rebuilding the ledger bundle; `cargo test
--workspace` passed 738 tests with default parallelism; `python3 scripts/docs-check`,
`./scripts/roadmap audit`, `./scripts/build-docs --check`, `git diff --check`, and `reuse lint`
passed.

Commits: e555581

## PROJECT-22

**Make factory OCR budgets deterministic and recoverable** - The driver now distinguishes total OCR
scans from fix batches: `--max-ocr-scans` / state `max_ocr_scans` replace the ambiguous
`max-ocr-rounds` and `OCR repair-cycle` wording, error messages report scans used and why another is
required, and v1 rounds migrate in place. Explicit budget-limit flags supplied with `--resume`
override and persist into the active round; provider/model changes remain refused. OCR scan number
and token reservation are committed only after a valid report, so failed or malformed calls retry
the same scan without consuming budget. Output labels reservations explicitly and states that actual
OCR token/dollar telemetry is unavailable; OMP cost is reported as provider-reported spend (possibly
0 on an unpriced subscription).

`ocr-triage.json` is bound to its current scan. Prior dispositions are indexed across completed
scans by exact finding fingerprint: unconfirmed decisions carry forward without another triage
worker, carried entries are protected from worker edits, and an identical confirmed finding gets at
most two fix attempts before an explicit `OCR non-convergence` stop that does not count the
attempted scan. Resume now continues implementation, triage, fix, and gate-repair OMP sessions when
their session directory exists; a dirty worktree is accepted only for a resumable session/phase.
Recovery retains the no-reset/no-clean/no-discard guarantees.

Verification: `scripts/factory selftest` passed all 31 groups, including new isolated fixtures for
failed-OCR retry without budget use, persisted resume overrides plus v1 migration, carried
unconfirmed dispositions with skipped triage, bounded repeated-confirmed non-convergence, and
partial triage/fix continuation with `--continue`; `scripts/tooling-smoke` passed all
factory/roadmap/doc/tooling fixtures (177s); `python3 scripts/docs-check` passed 270 files and 1,192
rows; `./scripts/roadmap audit` and `./scripts/build-docs --check` passed; `git diff --check` and
`reuse lint` passed 1,660/1,660 files. The preserved BUILD-366 round was migrated without a
model/OCR call: state version 2, `max_ocr_scans` 4, scan 4, reservation 1,000,000. Cross-scan
analysis found all 25 OCR findings distinct (7/5/9/4 findings; 6/4/5/3 confirmed), proving no
repeated fingerprint caused its stop; explicit `--resume` budget overrides are required to continue
it.

Commits: 230f27b

## PROJECT-23

**Release-time rows carry the REL area and stay out of the implementation queue** - shipped the
`REL` release-time rules across the ledger tooling, the factory, the affected rows and the workflow
docs.

`scripts/roadmap` now treats `area == REL` as release-time work for one release: `next` skips `REL`
rows for global, `--release` and `--json` selection while `--area REL` still returns them and
`factory --row ID` selects one explicitly; anchorless `add` and `move` keep `REL` rows the last row
of a release section (non-`REL` rows land before trailing `REL` rows and `REL` rows land at the
section end); `close` refuses a `REL` row while another row under its release heading is open unless
`--force`; and `audit` fails a `REL` row that is not last in its section or a closed `REL` row that
still has open release siblings.

`scripts/factory` now passes `--open` to `release-check` on an empty release selection, so a drain
that leaves only `REL` release-time rows stops cleanly with `selected roadmap scope has no open
rows`; global and release drains both exit 0 without invoking OMP or a push.
`scripts/factory-selftest` covers both the only-`REL` release and global drain exits.

Ledger repair: converted the 19 open release-time rows in unreleased chains from `DOCS` to `REL`
with `rearea` (`REL-2` through `REL-20`), moved `REL-8` to the end of v0.9.4, added `REL-21` for the
v0.8.12 Godot 4.8 uplift changelog and captures, and rewrote PROJECT-23's citations so no removed
`DOCS` ID remains in the ledger. Updated `ROADMAP.md`,
`docs/content/docs/agents/roadmap-workflow.md`, `skill://gpty-roadmap-add`,
`skill://gpty-roadmap-task`, `skill://gpty-feature-wrap-up`, `skill://gpty-session-plan`,
`skill://release`, `RELEASING.md` §2/§4 and `scripts/factory-readme.md`; rebuilt `godot/docs.json`.

Tooling-review sweep: walked the sibling `scripts/roadmap` commands (`next`, `add`, `move`, `close`,
`audit`), the factory selection/release-drain path and its selftest stub, and the direct callers
(`scripts/tooling-smoke`, `scripts/ci-check`, `.github/workflows/docs.yml`,
`scripts/release-preflight`, `scripts/docs-check`/`check-capabilities` through `roadmap_lib.py`).
`release-preflight`'s `release-check` intentionally still requires every row closed at release time;
the docs consumers read only the shared row/area vocabulary. Python/shell path and line-index
handling is platform-independent.

Tests: `./scripts/roadmap selftest` (existing cases plus new REL selection, only-REL `next`,
anchorless add/move placement, non-last REL audit and REL close-sibling/force/audit cases),
`./scripts/factory-selftest` (new only-REL release and global drain cases), `./scripts/roadmap
audit` ok (1195 rows on 16 pages), `python3 scripts/docs-check` OK (273 markdown files, 1195 roadmap
rows) and `./scripts/build-docs --check` OK (101 documents); `./scripts/roadmap next --json
--release v0.8.11` omits `REL-2` and returns the first non-`REL` row, and the only-REL fixture
returns `[]` with exit 0.

Commits: 31c9c03

## PROJECT-24

**The factory driver rereads its rewritten script after a control-plane round** - fixed by exiting
from `main` before Bash can resume reading a script a control-plane round rewrote.

The 2026-12-30 PROJECT-23 factory run pushed and completed at 8674138, then printed `factory:
control plane changed; restart factory` and died with exit 2 and `scripts/factory: line 1152: syntax
error near unexpected token ')'`: the worker had added lines before the script's old EOF, and after
the non-resume loop `break`ed, the returning Bash parser read from its stale byte offset inside the
rewritten file and parsed `)` as a command. `scripts/factory` now runs `exit $?` inside the
`BASH_SOURCE[0] == "$0"` guard immediately after `main "$@"`, so the executed script never reads
further bytes after a round; the sourced path used by `factory-selftest` stays non-exiting. The
`control` selftest fixture now appends an invalid `)` beyond the old EOF: before the fix
`scripts/factory-selftest` failed `control plane pushes then stops` with `scripts/factory: line
1165: syntax error near unexpected token ')'`; after the fix the full `scripts/factory-selftest`
passes (all checks, including `control plane pushes then stops`), `bash -n scripts/factory
scripts/factory-selftest` passes, and `roadmap audit`, `docs-check`, and `build-docs --check` pass.

Commits: 5f73b8a

## PROJECT-25

**The factory hides subprocess failure output and aborts on one OCR probe timeout** - fixed
2026-12-30.

The failed `--release v0.8.10 --rounds 0` run surfaced only `factory: hosted OCR failed; state
preserved for --resume`; the cause was in `ocr-1.stderr.log` (`curl: (28) Connection timed out after
5001 milliseconds`, followed by the basalt-only endpoint message). The endpoint answered HTTP 200
later and `--resume` completed the scan and pushed `af984a6`.

`scripts/factory` now prints the captured stderr/stdout tail (last 20 lines, width-bounded, with log
paths) for a failed OMP phase, hosted OCR scan, push, or pre-push gate instead of only the generic
phase line; the OCR failure message also carries its exit code. `scripts/ocr-review` probes with
`--connect-timeout 5 --max-time 15 --retry 1 --retry-delay 1` and reports the URL, provider, curl
diagnostic and provider-agnostic repair hint. The duplicate unreachable push-failure condition
beside `push_round` was removed while walking the failure branches.

Tests: `scripts/factory-selftest` passes with new assertions that the fixture OMP exit-3 stderr and
fixture OCR failure stderr appear in driver output alongside their log names;
`scripts/tooling-smoke`'s `ocr-review budget fixture` passes with a stub failing curl asserting the
probe diagnostic and exit 2. Gates: `bash -n` on all four scripts, `python3 scripts/docs-check`,
`./scripts/build-docs --check`, `./scripts/roadmap audit`, `./scripts/ci-check --only docs
--summary`.

Commits: 6bb8363

## PROJECT-26

**The factory blocks when one fix commit resolves two confirmed OCR findings** - fixed 2026-12-31.

The MEDIA-18 round `20261231T000119Z-569728` stopped at fix index 1 because `7ef5ed6` fixed both the
source finding (disposition 0) and its directly affected test finding (disposition 1). The driver
recovered that round by recording `7ef5ed6` on disposition 1, advancing past fix index 1, and
resuming: scan 2 returned 0 findings and pushed `7ef5ed6`.

`scripts/factory.schema.json` now allows an optional `resolved` array of disposition indices.
`validate_result` validates its shape; `run_omp` exposes it as `OMP_RESOLVED`; `run_one_fix` rejects
out-of-range, non-confirmed, current or already-committed indices and records the fix commit on
every listed disposition; `run_fixes` skips resolved entries. `fix_prompt` instructs a worker whose
fix also resolves a separately confirmed finding (for example a test mirroring the same formula) to
list its disposition index in `resolved` instead of leaving a doomed second step;
`scripts/factory-readme.md` documents the contract.

Tests: `scripts/factory-selftest` adds a two-finding fixture asserting one fix worker, both
dispositions sharing the commit, one rescan and one push, plus a fixture refusing an out-of-range
resolved index (all checks pass). Gates: `jq` schema parse, `bash -n`, `python3 scripts/docs-check`
(273 files, 1198 rows), `./scripts/build-docs --check` (101 documents), and `./scripts/roadmap
audit`.

Commits: 675ef6a

## PROJECT-27

**The factory rejects a fix result that lists the current OCR disposition in resolved** - fixed
2026-12-30.

The v0.8.10 round `20261231T004348Z-985619` stopped after `fix-2-0` committed `7f24959` with
`{"status":"done","rows":[],"resolved":[0],"blockers":[]}` while `FIX_INDEX` was 0. `fix_prompt`
asked a worker whose fix resolved a separately confirmed finding to "list its disposition index in
the result's `resolved` array"; the worker included the finding it had just fixed. `run_one_fix`
required `$idx != $current` and died before recording the commit; `--resume` adopted the commit
because the worker phase was skipped, and the round then completed further OCR scans and pushed
IPC-46 at `05ecc4a`.

`scripts/factory` now treats the current index in `resolved` as an implied duplicate and skips it,
and warns and ignores any out-of-range, unconfirmed or already-committed index instead of aborting
the round after the fix commit exists. Valid other confirmed unresolved dispositions still receive
the same fix commit and skip their own fix steps; the next OCR scan continues to re-check every
finding. `fix_prompt` now says to list only those other disposition indices and explicitly not the
current `$FIX_INDEX`; `scripts/factory-readme.md` documents the tolerant contract.

Tests: `scripts/factory-selftest` adds `test_fix_resolved_current` (worker returns `resolved:[0]` at
index 0; round completes with one fix worker, commit recorded, one rescan and one push) and extends
`test_fix_resolves_sibling` with a mixed `resolved:[1,5]` fixture (valid sibling records the commit;
index 5 warns and is ignored; one rescan and one push). Gates: `bash -n`, `scripts/factory-selftest`
(all checks passed), `python3 scripts/docs-check` (273 files, 1199 rows), `./scripts/build-docs
--check` (101 documents), `./scripts/roadmap audit`.

Commits: 67efcf6

## PROJECT-28

**The factory stops on benign fix-worker commits and malformed prompt examples** - fixed 2026-12-30.

The review of `scripts/factory` found four round-stopping paths around worker metadata:
- `run_one_fix` required exactly one commit, so a two-commit fix or an adopted interrupted range failed forever on resume; it now accepts one or more descendant commits, checks that `before` is an ancestor of `after`, and records the resulting HEAD.
- A done fix worker with no new commit (the finding was already fixed at HEAD after an interrupted fix adopted a commit covering a sibling) now logs the no-commit record, records HEAD, and proceeds to the rescan that verifies it instead of dying; `fix_prompt` states the already-fixed case and tells workers not to yield blocked for it.
- `triage_prompt` and `gate_repair_prompt` now print valid `{"status":"done","rows":[],"blockers":[]}` examples instead of a malformed quote.
- `validate_triage` requires typed `index`, `fingerprint`, `status`, `evidence`, and `commit` fields and no longer rejects extra keys; `run_triage` canonicalizes the file to those fields. Fingerprints are computed from sorted JSON (`jq -cS`) through `finding_fingerprint`, so key reordering no longer breaks carry-forward or the non-convergence count.

Tests: `scripts/factory-selftest` passes all checks, including `test_fix_worker_commit_tolerance`
(multi-commit and zero-commit done fixes), `test_triage_tolerates_extra_keys`, and prompt assertions
in `test_confirmed_fix` and `test_gate_repair_recovers` that require valid JSON examples. Gates:
`bash -n`, `scripts/factory-selftest`, `python3 scripts/docs-check` (273 files, 1201 rows),
`./scripts/build-docs --check` (101 documents), `./scripts/roadmap audit`.

Commits: ffef588

## PROJECT-29

**The factory makes one hosted OCR attempt and stops on a transient failure** - fixed 2026-12-30.

`run_ocr_scan` now attempts each scan up to three times with a bounded delay
(`FACTORY_OCR_RETRY_DELAY`, default 5 seconds; selftest uses 0), removing stale report and mirror
files before each attempt and recomputing the outer timeout from the remaining total time. An
attempt is valid only with exit 0, a `comments` array in the main report, and (when `.gd` files
changed) a valid GDScript mirror report. Scan numbers and token reservations are still committed
only after a valid report; the final failure preserves the last attempt's logs and exit code.

Tests: `scripts/factory-selftest` passes all checks. `test_failed_ocr_retries_same_scan` now covers
a transient `unavailable-once` OCR completing in one invocation with two attempts and one scan
reservation, plus a persistent `unavailable` OCR making three attempts with scan 0 and zero
reservation before a successful `--resume`; `test_gdscript_mirror_required` asserts three attempts
for a missing mirror; `test_ocr_failure_stops` still covers propagated failure. Gates: `bash -n`,
`scripts/factory-selftest`, `python3 scripts/docs-check` (273 files, 1201 rows),
`./scripts/build-docs --check` (101 documents), `./scripts/roadmap audit`.

Commits: ffef588

## PROJECT-30

**The factory discards per-phase token, cost, duration, and finding statistics** - Shipped
append-only `TEMP/factory/<round>/events.jsonl` and rebuilt mode-`0600` `stats.json` (version 1)
with `scripts/factory-stats.py`. The driver emits round-start/end, limits/override, phase-start/end,
OCR attempt, triage, fix, push, and stop events; the helper aggregates OMP session JSONL token
usage/cost/request counts and per-phase models, OCR findings by source/severity/path/group,
dispositions, commits/signatures/files, push attempts, and UTC timestamps/durations. Stats are
metadata-only (no prompt/source/finding-content/environment values). Query with `scripts/factory
stats [ROUND|all] [--json]`; older rounds can be bootstrapped from their state.
`TEMP/factory/20261231T163000Z-3928586` was used to validate helper output during development.

Verification: `./scripts/factory selftest` passes 37 stdout-visible check lines including new `round
statistics are recorded and queryable` and `failed OCR and resume statistics are recorded` fixtures
(token/cost recording, privacy assertions, failed attempts excluding reservation, resumed round
completion); `./scripts/tooling-smoke` passed including compile of `scripts/factory-stats.py` and
the full factory suite; `python3 scripts/docs-check` OK (273 files, 1203 rows); `./scripts/roadmap
audit` OK; `./scripts/build-docs --check` OK (101 documents); `reuse lint` 1667/1667 compliant.
Files: `scripts/factory`, `scripts/factory-stats.py`, `scripts/factory-selftest`,
`scripts/factory-readme.md`, `scripts/ci-classes.env`, `docs/content/docs/agents/repo-map.md`,
generated `godot/docs.json`. Commit: `d605642ef6`.

Commits: d605642

## PROJECT-31

**The factory has no live control channel for pause, resume, reload, or self-healing** - The current
`scripts/factory` is a one-shot driver: its options are fixed at launch, it has no status/command
interface, and the only interruption path is a signal leaving manual `--resume`. While an OMP
implementation, hosted OCR scan, or pre-push gate is running, the operator cannot pause at a clean
boundary, inspect the active phase, grant a budget, reload updated scripts/skills, or stop without
guessing at a process signal. Control-plane changes stop the driver and require a human to restart
it; there is no supervisor to pick the next selector, preserve budgets, or retry only classified
transient failures.

Build a repository-local supervisor and command channel, leaving the existing state machine as the
one-round executor:

- Add `scripts/factory serve` as a long-lived supervisor that owns the selector, control endpoint, and lock; it launches one `scripts/factory` child round at a time and records the child PID/round ID. The child remains the only process that changes the worktree, commits, OCR, or pushes.
- Add `scripts/factory ctl status`, `pause`, `resume`, `restart`, `reload`, and `stop`. Use a Unix-domain socket under `TEMP/factory/` (mode `0700` dir, `0600` socket) or an atomic command file there if portability requires; accept allowlisted JSON only, bind to the same user and repository root, reject stale/PID-mismatched/unknown commands, and never expose a network listener or accept arbitrary shell/argv.
- `status` is read-only and reports supervisor/child PIDs, active/paused phase, round ID and selected row, remaining budgets, last child exit, control-plane/script hash, and the last few control events; it reads `state.json`/`stats.json` rather than mutating them.
- `pause` lets the current atomic phase/attempt finish, stops launching the next phase/round, leaves the active round resumable (`active.json` preserved), and releases the worktree for maintenance while a paused marker prevents a second driver. Never interrupt an in-flight commit, OCR scan, or push at an unsafe point; a forced stop uses the existing state-preserving signal path and is reported as interrupted.
- `resume` relaunches the one-round executor with `--resume` and the persisted selector/limits; it must accept the same explicit budget overrides as a direct resume and never silently change the selector or start a different row.
- `reload`/`restart` re-exec the supervisor from disk at a round/phase boundary after its script hash or a control-plane change, preserving selector, remaining budgets, and interrupted round state. Do not let a running Bash process reread a rewritten script; an incompatible state/schema stops and reports instead of guessing. `stop` exits after the current checkpoint and does not relaunch.
- Self-heal is opt-in and bounded: reuse the existing OCR retry and pre-push gate-repair paths, classify only transient transport/process exits for supervisor retries, persist attempt counts/backoff, and never auto-clean a dirty worktree, discard commits/state, or retry blocked/permanent failures. Expose the last failure and stop reason in `status` and `stats`.
- Record supervisor start/stop, control commands, pause/resume/reload, child launches/exits, retry decisions, and stop reasons in the existing per-round `events.jsonl`/`stats.json` (metadata only; no command secrets or prompt text). Extend `scripts/factory-readme.md` with the control lifecycle, permissions, recovery caveats, and examples:

```bash
scripts/factory serve --release v0.8.10 --rounds 0 --max-ocr-scans 0 --max-total-ocr-tokens 0
scripts/factory ctl status
scripts/factory ctl pause
scripts/factory ctl resume
scripts/factory ctl reload
scripts/factory ctl stop
```

- Keep the existing one-round CLI fully usable without `serve`; preserve `scripts/pr push` as the only push path and do not add PR/merge automation. Add selftests for allowlisted commands, stale/wrong-repo/wrong-PID rejection, boundary pause and resume, paused-lock refusal, reload/re-exec after script change, clean stop, transient-vs-permanent retry policy, dirty-worktree preservation, and statistics events. Update `scripts/factory-readme.md`, the repository map, `scripts/ci-classes.env` if new scripts are added, `docs/content/docs/agents/roadmap-workflow.md`, and generated docs.

**Follow-ups from the supervised v0.8.10 run** (32/32 rounds completed in ~19 h,
two gate repairs, two 8-hour budget stops):

- Add a planned round-boundary stop (`stop --after-round` or `drain`): finish the active row
  through its push and accounting, then exit without selecting the next row or leaving an
  abandoned `active.json`. A plain phase-boundary stop leaves the round resumable; stopping
  after a completed row must not create a new round that needs manual cleanup, and the operator
  must not need an external watcher script to implement it.
- Treat `--max-total-time` as a round-boundary stop: check it before selecting the next row
  instead of letting it fire inside an in-flight fix, OCR scan, commit hook, or push. Both hard
  stops in the supervised v0.8.10 run (`IPC-49` and `CORE-47`) were the default 8 h total-time
  cap killing an in-flight fix phase and leaving an orphaned pre-commit hook process group. On
  any timeout, terminate the whole worker process group and reap hook children; report the real
  reason (`total-time budget reached` vs `--max-time` phase timeout) in output, `status`, and
  `stats` instead of `OMP phase fix-x failed (exit 124)`.
- For `--rounds 0` (drain the selection), default `--max-total-time` to unlimited (`0`) or
  require an explicit budget; a resumed round must preserve the budget overrides applied to it
  (PROJECT-30 records the values).
- Close the recurring Windows cross-check gap in worker guidance or gates: test-only helpers and
  imports must be gated (`#[cfg(test)]`, `#[cfg(unix)]`, or `#[cfg(all(test, unix))]`) and/or
  checked with a cheap Windows-target `cargo check`/clippy step before commit. Two of 32 rows
  (`AGENT-36`: `dead_code` on `gpty-ai` `test_sink`/`take_queued`; `CORE-39`: unused `super::*`
  import in `crates/gpty-core/src/file.rs`) needed a gate-repair round solely for Windows lint
  failures in test code.
- Record the budget snapshot and stop reason in `stats` (PROJECT-30) and expose remaining
  budgets in `status` so a future supervisor run can be audited without scanning `ci-check`
  logs.
