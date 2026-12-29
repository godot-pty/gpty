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

**The session lifecycle runs as a deterministic factory loop on dev** - originally filed in BUILD on
2026-12-15, moved to PROJECT-20 and rescoped after maintainer review on 2026-12-28. A roadmap
session still requires a human to start OMP and repeat the lifecycle: session-plan selects and
plans, roadmap-task implements and closes rows, feature-wrap-up audits the fallout, session-retro
handles concrete process findings, OCR reviews the session range, and session-close pushes. The
factory is repository development tooling launched from a terminal (including a gPTY pane); it is
not an application feature and requires no Godot, Rust, pane, IPC, MCP, CLI or GDExtension surface.

Scope is deliberately narrower than the original proposal. Every run uses the long-lived `dev`
branch, and every completed round ends with one verified push to `origin/dev`, where nightly builds
can expose regressions. The factory never opens or approves a PR, merges to `main`, or syncs
`origin/main` back into `dev`; those remain separate maintainer-called operations. OMP always uses
the user's configured default model: there is no factory model override. All model sessions are
fresh `omp -p` processes, so no round depends on transcript history.

Selection is explicit and bounded. With no selector, use global roadmap priority. `--row AREA-N`
runs exactly that row, without silently adding adjacent work. `--release vX.Y.Z` drains the open
rows under that exact release heading. `--area BUILD` (or any valid roadmap area such as PROJECT)
drains open rows in roadmap priority order whose ID prefix matches that area. The selectors are
mutually exclusive; `--rounds N` limits completed rounds, with zero meaning until the selected queue
is empty or a budget/stop condition fires. Re-read the ledger after every verified push. Newly
discovered work follows the existing thread rule and priority placement; it must not be reclassified
into an explicit row, release or area merely to expand the factory's scope. Extend `roadmap next
--json` with the required release/area filtering and make an empty selection return `[]` with exit 0
(human-readable `next` keeps its existing failure). Reuse `roadmap release-check` for release
completion rather than parsing Markdown in the factory.

The driver is a state machine, not a prompt around an open-ended shell loop. Initial preflight
requires the repository root, a clean worktree on `dev`, a fetched `HEAD == origin/dev`, no open
`dev` to `main` PR, no live factory lock or unfinished round, all required tools, a usable hosted
OCR configuration, and positive remaining budgets. Use an atomic lock and `umask 077`; persist the
round state and artifacts under `TEMP/factory/<round-id>/`, including selector, selected rows, start
SHA, current phase, OMP session directory, OCR reports and triage dispositions. A second writer,
detached HEAD, wrong branch, dirty tree, unpushed local commits, unavailable hosted OCR or invalid
state refuses before a model starts.

The implementation phase invokes fresh OMP with `--auto-approve --wait-async --output-schema`,
per-round time/cost bounds and a short `scripts/factory-round.md` prompt that references the
canonical skills instead of copying them. Its ordered local steps are: plan the selected row set;
implement each row through roadmap-task with its tests, trailers and commits; run feature-wrap-up;
run session-retro only for a concrete process finding (repeated gate failure, unclear contract,
tooling defect, context loss, avoidable rework or measured cost problem), otherwise record it as
skipped; then yield a strict `{status, rows, blockers}` result with `status` in `done|blocked`.
Headless workers never ask questions: a required human decision is `blocked` with the exact reason.
Workers make local commits only and never push, open a PR, approve or merge. Git, the ledger and
process exit codes are authoritative; model-reported commits, branches or pushes are not accepted as
evidence.

OCR is a separate deterministic phase after wrap-up/retro commits. The driver runs
`scripts/ocr-review` over exactly `round_start_sha..HEAD` using an explicitly configured hosted
provider/model, exported to workers so staged OCR uses the same hosted path. OMP's default and OCR's
provider configuration are separate CLI settings; use the same hosted model when their identifiers
are compatible, but never silently fall back to the local Basalt server. An unavailable provider,
invalid report or OCR failure blocks the push. When findings exist, a fresh OMP triage/fix session
uses the same configured default model as implementation. Triage completes before any fix: every raw
finding receives a recorded disposition. Unconfirmed findings, with the investigation evidence, are
logged to `TEMP/factory/<round-id>/ocr-triage.json`; confirmed findings enter a fix queue. Fix
confirmed findings one at a time: reproduce or inspect the cited path, make the smallest source fix,
update directly affected tests/docs, run the focused check, commit that fix, then advance to the
next finding. Do not batch several confirmed findings into an unreviewable repair commit or change
code for an unconfirmed finding. No finding may remain untriaged and no confirmed finding may remain
unresolved. After the fix queue drains, rerun hosted OCR over the complete session range; any new
confirmed finding enters the same bounded loop. Exhausting the repair-cycle, time or cost bound
stops before push and preserves the state for recovery. OCR has its own timeout and cost accounting
because OMP's per-session cap does not cover OpenCodeReview API usage.

Push is the driver's only remote mutation. After OCR, require a clean worktree, the expected round
base, a HEAD strictly ahead of that base, signed commits, valid roadmap trailers/ledger state, all
selected rows closed (or an explicit blocked outcome), and the complete OCR disposition record. Run
`scripts/pr push` exactly once for the completed round; its pre-push hook owns the full gate, so the
factory must not hand-run another full `ci-check`. Verify `origin/dev == HEAD` before reporting
success or selecting more work. A round that changed `scripts/factory*`, its prompt or schema,
hooks, CI/gate tooling, or lifecycle skills may commit and push, but the factory then stops with
`control plane changed; restart factory` rather than combining an old running driver with new
on-disk policy. There is no PR/merge phase.

Recovery is explicit. Every model, OCR, test, schema, budget, lock or push failure exits non-zero,
preserves the worktree/artifacts and records the failed phase; never reset, clean, stash, discard,
retry to fish for green, or start another row over an unfinished round. `--resume` is the only way
to continue: validate the persisted selector/base/phase and current Git state, then resume that
deterministic phase or its recorded OMP session. A fresh invocation without `--resume` refuses an
unfinished round. `--dry-run` prints the selected row and shell-quoted command without invoking a
model, network operation or repository mutation.

Implementation: add `scripts/factory` (bash 3.2-compatible, `set -euo pipefail`, sourceable pure
helpers, leading-comment help and unknown-option exit 2), `scripts/factory-round.md` and a strict
`scripts/factory.schema.json`; register every one in `TOOLING_PATTERNS` and add `check "factory
selftest" ./scripts/factory selftest` to `scripts/tooling-smoke`. Update the local versus remote
halves in `skill://gpty-session-close`, the factory usage/recovery contract in
`docs/content/docs/agents/roadmap-workflow.md`, and the command list in `CONTRIBUTING.md`; rebuild
`godot/docs.json`. The gPTY application stays unchanged.

Acceptance: temp-repository and PATH-stub selftests, with no real OMP/GitHub/network calls or
sleeps, prove global/row/release/area selection, exact scope, empty-queue success, round limits and
ledger re-reading; all preflight refusals happen before OMP; hosted OCR has no Basalt fallback; OCR
runs after wrap-up/retro over the exact session range; triage precedes fixes, unconfirmed findings
produce TEMP evidence only, confirmed findings produce individual fix commits and focused checks,
and unresolved/unavailable OCR never pushes; malformed JSON, schema exit 4, cost exit 3, generic
model failure and signals preserve resumable state; resume rejects a changed base or dirty tree;
exactly one push occurs per completed round and `origin/dev` must match HEAD; no test path
opens/approves/merges a PR or syncs `main`; control-plane changes stop after their verified push;
dry-run is inert; OCR and model budgets stop the loop. `./scripts/roadmap selftest`,
`./scripts/factory selftest`, `./scripts/tooling-smoke`, `python3 scripts/docs-check`,
`./scripts/roadmap audit` and `./scripts/build-docs --check` pass.
