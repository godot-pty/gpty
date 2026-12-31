# Factory operator guide

`scripts/factory` runs bounded gPTY roadmap sessions on the long-lived `dev`
branch. It is maintainer tooling that can be launched from any terminal, including
a gPTY pane; it is not part of the gPTY application.

A successful round selects roadmap work, runs a fresh OMP implementation worker,
closes the selected rows locally, triages new hosted OCR findings (carrying prior
fingerprints forward), fixes each confirmed
finding in its own commit, and pushes `dev` exactly once. The factory never opens
or approves a PR, merges to `main`, or synchronizes `main` back into `dev`.

**Every successful round is published to `origin/dev` and can therefore reach the
nightly build without a separate human review.** Use the budgets and selectors to
bound what you are willing to publish.

## 1. Prerequisites

Run from inside the gPTY repository. The driver requires these commands on `PATH`:

- `git`, `jq`, `python3`, `gh`, `omp`, `ocr`, and `shasum`.
- The repository's executable `scripts/pr`, `scripts/roadmap`, and
  `scripts/ocr-review` helpers.
- The tools those helpers use, including `curl` and `openssl` for GitHub App
  authentication.
- Network access to the hosted model provider, the OCR provider, and GitHub.

Bash 3.2-compatible syntax is used, but all listed external commands must still be
installed on the host.

You also need:

1. An OMP installation with a working default model and provider credentials.
2. A separately configured **hosted** OCR provider and model.
3. GitHub authentication suitable for `scripts/pr push`.
4. Git commit signing and a DCO identity configured for the repository.

Use a dedicated, clean checkout for unattended runs. Do not edit the same checkout
from another agent or interactive session while the factory is running.

## 2. Configure OMP

The factory does not accept an OMP model option. Each worker inherits OMP's
configured default model. Confirm the default and available models with:

```bash
omp models
omp config list --scope global
```

The factory reads cumulative cost from:

```bash
omp stats --json
```

That command must work before a round starts. Avoid running unrelated OMP sessions
concurrently when exact factory cost accounting matters: the driver measures the
change in OMP's global total during each worker, so concurrent usage can be counted
in the factory's total.

Workers run with `--auto-approve`. They can execute commands with your user's
permissions; this is not a sandbox.

## 3. Configure hosted OCR

OMP and OpenCodeReview have separate configuration. Setting OMP's default model
does not configure OCR.

Set both once in the repository's gitignored `.env` file:

```bash
cp .env.example .env
chmod 600 .env
$EDITOR .env
```

```dotenv
GPTY_OCR_PROVIDER=opencode-go
GPTY_OCR_MODEL=deepseek-v4.1-flash
OPENCODE_API_KEY=your-console-api-key
```

The factory loads `.env` automatically for normal runs and dry-runs. `.env`,
`.env.local`, and other `.env.*` files are already gitignored; `.env.example` is the
intentional tracked template. Keep the real file private and do not commit it.

An existing exported environment value overrides `.env`; `--ocr-provider` and
`--ocr-model` override both for a new round. A resumed round reuses its persisted
provider and model; its budget limits can be explicitly overridden on the resume
command and are persisted for that round. This precedence also means an explicitly
exported empty variable wins over the file and then fails validation.

The loader supports blank lines, whole-line `#` comments, `KEY=VALUE`, optional
`export`, and matching single or double quotes. It does not execute the file,
expand variables or command substitutions, or process inline comments/escape
sequences. Use literal values; for example, `$` and backticks remain ordinary
characters.

The factory refuses empty provider/model values and the local provider names
`basalt`, `ollama`, `local`, and `lmstudio`. It does not silently fall back to local
Basalt OCR. An unavailable hosted provider stops the round before the push.

The provider must also exist in OCR's own configuration, normally
`~/.opencodereview/config.json`, with working credentials. Use OCR's interactive
setup for a built-in provider:

```bash
ocr config provider
ocr config model
ocr llm test
```

The factory still requires `GPTY_OCR_PROVIDER` and `GPTY_OCR_MODEL` even when OCR
has a configured default.

### Using the default OMP model through OpenCode Go

OCR has no built-in `opencode-go` provider. Configure it once as an
OpenAI-compatible custom provider. Obtain an OpenCode Console API key; OMP's
existing sign-in is not automatically available to OCR.

The example below uses `deepseek-v4.1-flash`. Replace it with the model ID from
your OMP default, removing OMP's provider prefix and any effort suffix. For
example, OMP's `opencode-go/deepseek-v4.1-flash:high` becomes OCR provider
`opencode-go` and model `deepseek-v4.1-flash`.

Put `OPENCODE_API_KEY=your-console-api-key` in `.env`; the factory exports it to
OCR automatically. To test OCR standalone in your current shell, load that trusted
local file once for this test:

```bash
set -a
. ./.env
set +a

ocr config set custom_providers.opencode-go.url \
  'https://opencode.ai/inference/go/openai/v1'
ocr config set custom_providers.opencode-go.protocol openai
ocr config set custom_providers.opencode-go.api_key_cmd \
  'printenv OPENCODE_API_KEY'
ocr config set custom_providers.opencode-go.extra_headers \
  '{"User-Agent":"open-code-review/1.15","x-opencode-session":"gpty-factory-ocr"}'

ocr llm test
```

OpenCode Go asks external clients to identify themselves and send a stable
`x-opencode-session` header. The example header is a stable factory identifier;
use a different value for a separate factory installation if desired.

References:

- [OpenCode Go](https://opencode.ai/docs/console/go/)
- [Console API keys and base URLs](https://opencode.ai/docs/console/harnesses#base-urls)

### OCR credentials and source disclosure

Hosted OCR sends the selected source diff to the configured provider. Use a
provider whose data handling is appropriate for this repository. OCR reports and
worker output can contain source text; the factory stores them privately under the
gitignored `TEMP/factory/` directory.

## 4. Configure GitHub pushes

The driver pushes through `scripts/pr push`, never raw `git push`. This preserves
the required bot-last-pusher behavior and invokes the pre-push gate.

The GitHub App helper uses:

| Variable | Required | Meaning |
| --- | --- | --- |
| `GPTY_BOT_PRIVATE_KEY` | Usually | Path to the app PEM, or the PEM itself. If unset, `~/.config/gpty/gpty-bot.pem` is used. |
| `GPTY_BOT_APP_ID` | No | App ID; the repository helper has its own default. |
| `GPTY_BOT_REPO` | No | `owner/repo`; defaults to `godot-pty/gpty`. |

The conventional PEM file must be readable by you and should have mode `0600`.
Check the app configuration without printing a token:

```bash
scripts/bot-token --check
gh auth status
```

Maintainer `gh` authentication is needed for repository checks and the exceptional
workflow-push split handled by `scripts/pr`. Do not replace the driver's credential
handling with a personal-token push.

Every worker commit must have a valid or unknown-validity cryptographic signature
and the repository's required DCO/roadmap trailers. Confirm your normal Git commit
and signing setup works before starting an unattended run.

## 5. Quick start

Inspect selection without fetching, creating a lock, calling a model, or writing
repository state:

```bash
scripts/factory --dry-run
scripts/factory --dry-run --area BUILD
scripts/factory --dry-run --row BUILD-369
```

Dry-run checks selection, not provider credentials or availability.

Run one round using global roadmap priority:

```bash
scripts/factory
```

Common bounded invocations:

```bash
# Exactly one open row; adjacent rows are not pulled into its scope.
scripts/factory --row PROJECT-20

# One BUILD round.
scripts/factory --area BUILD --rounds 1

# Drain BUILD rows, subject to all budgets and stop conditions.
scripts/factory --area BUILD --rounds 0

# Drain one exact release heading.
scripts/factory --release v0.8.12 --rounds 0

# Override hosted OCR for this new round and tighten the budgets.
scripts/factory --area PROJECT \
  --ocr-provider opencode-go \
  --ocr-model deepseek-v4.1-flash \
  --rounds 2 \
  --max-cost 15 \
  --max-total-cost 50 \
  --max-time 30m \
  --max-total-time 3h

# Raise a stopped round's scan/token reservation limits and resume it.
scripts/factory --resume --max-ocr-scans 6 --max-total-ocr-tokens 1500000

# Leave scan count and total OCR reservation unbounded.
scripts/factory --area BUILD --rounds 0 --max-ocr-scans 0 --max-total-ocr-tokens 0
```

## 6. Selection semantics

Selectors are mutually exclusive:

| Selector | Behavior |
| --- | --- |
| None | Use global roadmap priority: the first open non-`REL` row in the earliest unfinished release. |
| `--row ID` | Run exactly this open row, including an explicit `REL` row. Closed, nonexistent, or malformed IDs are refused. Adjacent rows may not be added. |
| `--release RELEASE` | Select open non-`REL` rows under this exact release heading, in ledger order. This is not a version range. |
| `--area AREA` | Select open rows whose IDs have this uppercase area prefix, using global roadmap priority. Examples: `BUILD`, `PROJECT`; `REL` selects release-time rows. |

In global, release, and area modes, a worker may pull in related rows only where
the lifecycle rules permit and only inside the selected scope. Newly discovered
findings still follow the normal roadmap thread rule; they are not relabelled just
to widen the factory's selection.

`--rounds` counts completed roadmap rounds, not commits or OCR findings. The
default is one. `--rounds 0` keeps going until the selected scope has no open rows
or another stop condition fires. The ledger is read again for each new round.

A release's implementation scope is complete when no unchecked non-`REL` row
remains. `REL` release-time rows stay last in their release section and are
skipped by global, `--release` and `--json` selection, so a drain stops cleanly
when only `REL` rows remain; `--area REL` still selects them and `--row ID`
picks one explicitly. Rows already marked done, obsolete, or declined are
terminal and do not keep the factory running.

## 7. Options and defaults

```text
scripts/factory [--row ID | --release RELEASE | --area AREA] [options]
scripts/factory --resume
scripts/factory selftest
```

| Option | Default | Meaning |
| --- | --- | --- |
| `--rounds N` | `1` | Completed rounds. `0` drains the selected scope. |
| `--max-cost USD` | `25` | Cost cap passed to each OMP process: implementation, triage, and every individual fix. |
| `--max-time DURATION` | `45m` | Timeout passed to each OMP process. |
| `--max-total-cost USD` | `100` | Total measured OMP cost across the invocation. OCR dollars are not included. |
| `--max-total-time DURATION` | `8h` | Total factory wall-time budget, including OCR and push phases. |
| `--max-ocr-scans N` | `4` | Maximum OCR scans in one round, including the initial scan and every rescan after confirmed fixes or gate repairs. `0` means unlimited. |
| `--max-gate-repairs N` | `1` | Fresh pre-push gate-repair workers per round. `0` disables repair; every retry requires new commits. |
| `--ocr-provider NAME` | `GPTY_OCR_PROVIDER` | Hosted OCR provider. Required for a new round unless the environment supplies it. |
| `--ocr-model NAME` | `GPTY_OCR_MODEL` | Hosted OCR model ID. Required for a new round unless the environment supplies it. |
| `--ocr-timeout MINUTES` | `15` | Timeout passed to each OCR pass. A GDScript mirror is a second pass. |
| `--ocr-max-tokens N` | `250000` | Token budget reserved for each OCR pass. Must be positive. |
| `--max-total-ocr-tokens N` | `1000000` | Total OCR token reservation across an invocation. `0` means unlimited; each pass still reserves its `--ocr-max-tokens` cap. |
| `--resume` | Off | Resume the unfinished round recorded in `TEMP/factory/active.json`, then stop. Budget-limit flags supplied with it override and persist into that round. |
| `--dry-run` | Off | Print selection and representative commands without side effects. |
| `selftest` | — | Run isolated factory integration tests with temporary repositories and stubs. |
| `-h`, `--help` | — | Print the concise built-in option summary. |

Durations accept a positive bare number of seconds or compound `s`, `m`, `h`, and
`d` units, such as `90s`, `45m`, `1h30m`, or `1d`.

### Budget details

- Each new OMP process must fit its full `--max-cost` reservation inside the
  remaining `--max-total-cost` budget. This is deliberately conservative.
- OCR token accounting is reservation-based, not measured usage. A round touching
  `.gd` files reserves a main pass and a GDScript mirror pass from each pass cap.
  The reservation counter is committed only after a valid OCR report; a failed or
  malformed attempt keeps the same scan number and does not consume the reservation
  and is retried up to two more times (three attempts total) with a short delay.
  With a finite `--max-total-ocr-tokens`, the next scan is refused when the
  remaining reservation cannot support it; `0` removes that total cap while keeping
  the per-pass cap. The driver logs the denominator as `unlimited` and still reports
  the cumulative reserved count.
- Actual OCR token counts are unavailable in OCR's JSON report, so the factory
  prints and stores only reserved caps. OCR dollars are likewise unavailable; use
  `--ocr-max-tokens` and `--max-total-ocr-tokens` for OCR limits.
  `--max-total-cost` covers provider-reported OMP spend only and may remain `0` for
  an unpriced subscription plan.
- The remaining total wall-time budget can shorten a child process's outer
  timeout. If OCR reaches its internal or outer timeout, increase the appropriate
  limit after inspecting the logs rather than hiding the failure with retries.
- `--resume` restores the persisted selector, provider, model, and limits. Explicit
  budget flags on the resume command override those limits and are written back to
  state: `--max-cost`, `--max-time`, `--max-total-cost`, `--max-total-time`,
  `--max-ocr-scans`, `--max-gate-repairs`, `--ocr-timeout`, `--ocr-max-tokens`, and
  `--max-total-ocr-tokens`. Provider/model changes are refused on resume. Passing
  `0` for `--max-ocr-scans` or `--max-total-ocr-tokens` persists an unlimited
  budget for that resumed round.

## 8. What one round does

1. **Preflight:** require `dev`, a clean worktree, `HEAD == origin/dev`, no open
   `dev` to `main` PR, working tools, and hosted OCR configuration.
2. **Lock and state:** create a per-checkout lock and a private round directory.
3. **Implementation:** start a fresh OMP worker with the configured default model.
   The worker plans, implements, tests, commits, closes roadmap rows, updates
   documentation bundles, and performs feature wrap-up. For changes under
   `scripts/**` or `githooks/**`, it applies the
   [Script & tooling review](../docs/content/docs/agents/tooling-review.md) checklist,
   including a sibling-path/caller/platform sweep before committing. A
   retrospective runs only for a concrete process finding.
4. **Local verification:** the driver, not the model, verifies clean Git state,
   signed descendant commits, selected-row closure, and scope compliance.
5. **Hosted OCR:** scan exactly `round_start_sha..HEAD`. GDScript changes receive
   the additional mirror review. A failed or incomplete scan (nonzero exit,
   invalid or missing main report, or a missing GDScript mirror) is retried up to
   three total attempts before stopping with the logs preserved.
6. **Triage:** a separate worker classifies every *new* finding as confirmed or
   unconfirmed and records evidence before any fix is allowed. Confirmed evidence
   names adjacent sibling paths and platform branches checked for the same
   mechanism. Identical findings are matched across scans by fingerprint: prior
   unconfirmed evidence is carried without another worker, and a prior confirmed
   finding that recurs is carried as still confirmed for another bounded fix.
7. **Confirmed fixes:** each confirmed finding gets a fresh worker, the smallest
   source fix that includes directly equivalent siblings of the same mechanism,
   a focused check, and one or more focused commits (or no new commit when the
   finding is already fixed at HEAD; the driver records HEAD and the rescan
   verifies). When that fix also resolves another separately confirmed finding
   (for example a test finding mirroring the same formula), the worker lists
   only those other disposition indices in the result's `resolved` array and
   the driver records the same commit for them, skipping their own fix steps.
   Listing the current index is harmless (it is implied and ignored); an
   out-of-range, unconfirmed, or already-committed
   index is warned about and ignored rather than aborting the round. Otherwise a
   separately confirmed finding stays for its own step.
   Unconfirmed findings cause no code change. After triage the
   driver logs `OCR triage scan N: X confirmed, Y unconfirmed`; when no finding is
   confirmed it logs the push transition without entering fix phases.
8. **Rescan:** only a confirmed fix triggers another OCR scan. An all-clean or
   all-unconfirmed scan can proceed to push. An identical confirmed finding that
   persists after two confirmed fixes stops with `OCR non-convergence` before
   another scan consumes budget.
9. **Push or bounded gate repair:** run `scripts/pr push`. Its pre-push hook owns
   the full local gate. A recognized gate failure preserves its logs and starts a
   fresh repair worker when budget remains. A retry requires new descendant
   commits and another hosted OCR scan; an unchanged tree is never retried.
10. **Verify:** fetch and require `origin/dev == HEAD`. Select another row if
    rounds remain, or stop after a round that changed control-plane files.

The worker cannot ask interactive questions. It yields `blocked` with the required
human decision instead.

## 9. Push and control-plane behavior

A completed round is pushed even when it changes the factory itself. After such a
round, the driver prints:

```text
factory: control plane changed; restart factory
```

It then stops so the next round uses the new driver, hooks, gates, workflows, or
lifecycle skills. Restart with a new invocation after the verified push.

### Pre-push gate failures

Each push attempt has its own `push-N.stdout.log`, `push-N.stderr.log`, and
`ci-check-N/` directory under the round. The driver recognizes an actual local
gate failure from its output; an authentication, network, usage, or other external
push failure stops without invoking a model.

By default one fresh repair worker may inspect the failed gate, establish the
mechanism, file a roadmap row for an unrelated defect, and create focused signed
commits. The driver then runs hosted OCR over the complete repaired round before
the next push. Set `--max-gate-repairs 0` to disable this, or a larger explicit
bound when an unattended round may need more than one repair. Repeated failure
after the budget stops at `ready_push`; resume never retries an unchanged tree.

The factory does not merge `dev` to `main`. The initial `HEAD == origin/dev` check
means local `dev` commits must be pushed before starting; it does not request a
`main` merge. If an open `dev` to `main` PR already exists, normal branch-freeze
policy applies: wait for that PR to merge or close before using the factory.

## 10. Failures and recovery

The factory never resets, cleans, stashes, discards, force-pushes, or amends away
work to recover. A failed or interrupted round leaves its state and artifacts for
inspection.

Inspect the active round:

```bash
jq . TEMP/factory/active.json
ls -la "TEMP/factory/$(jq -r .round_id TEMP/factory/active.json)"
```

Repair the environment or make the requested human decision, ensure the worktree
is clean, then run:

```bash
scripts/factory --resume
```

Resume uses the persisted selector, provider, and model. Pass any budget-limit flag
on the resume command to override and persist that limit for this round:

```bash
scripts/factory --resume --max-ocr-scans 6 --max-total-ocr-tokens 1500000
```

Resume validates the original base and current Git state, continues implementation,
triage, fix, or gate-repair OMP sessions when their session directory exists, adopts
an already-created fix or gate-repair commit without duplicating it, and verifies an
already-landed push without pushing again. A dirty worktree is accepted on resume
only for a phase with a resumable OMP session; otherwise repair it manually. It
processes one interrupted round and then stops. State version 1 rounds are migrated
in place to the version 2 scan-limit schema without changing their remaining budget.

A new invocation refuses to start while `TEMP/factory/active.json` exists. Do not
delete state merely to bypass an unfinished round. If work must be abandoned,
inspect and resolve its commits and files deliberately first; there is no automatic
`abort` or discard operation.

### Common messages

| Message or condition | Meaning and action |
| --- | --- |
| `HEAD must equal origin/dev before a new round` | Local and remote `dev` differ. If ahead with intended commits, publish them through `scripts/pr push`. If behind, fast-forward with normal Git workflow. If diverged, inspect and reconcile manually. A `main` merge is not implied. |
| `worktree must be clean` | Commit or deliberately remove uncommitted tracked and untracked files outside ignored scratch directories. The factory will not clean them for you. |
| `factory must run on dev` | Switch your dedicated checkout to `dev`. |
| `dev has an open PR to main` | Respect the branch freeze; wait for merge or close the PR before starting. |
| `an unfinished round exists; use --resume` | Inspect `TEMP/factory/active.json` and resume; do not start another round over it. |
| `another factory holds .../lock` | Another driver is active in this checkout, or a previous process left a stale lock. Check the recorded PID before considering stale-lock cleanup. |
| `hosted OCR requires ...` | Set both `GPTY_OCR_PROVIDER` and `GPTY_OCR_MODEL`, or pass their command-line equivalents. |
| `factory OCR must use a hosted provider` | Replace the local/Basalt provider with a hosted OCR configuration. |
| `worker blocked: ...` | Read the exact blocker in the result JSON, resolve it, and resume. |
| `OCR scan budget exhausted: N of M scans used` | Another full review is required for the latest fixes, but the round reached its total scan cap (the initial scan counts). Inspect findings, then resume with `--max-ocr-scans` (or `0` for unlimited) or start deliberate manual work. |
| `OCR non-convergence: identical finding ... persisted after ... fixes` | The same confirmed finding survived two fix commits. The attempted scan was not counted and the round was not pushed. Diagnose the root cause; do not blindly retry the same fix. |
| `OCR token reservation budget exhausted: reserved ...` | The next reserved pass does not fit. Resume with `--max-total-ocr-tokens` (or `0` for unlimited) or a larger `--ocr-max-tokens`; these values are reserved caps, not measured usage. |
| `OMP phase ... failed` | A worker exited non-zero or timed out. The driver prints the captured stderr/stdout tail (last 20 lines) and names the log paths; state is preserved for `--resume`. |
| `OCR ... failed; state preserved` | A failed or malformed OCR scan was retried twice and still did not produce a valid report; it kept the same scan number and did not consume the reservation. The driver prints the captured stderr/stdout tail (last 20 lines) and names the log paths; repair the provider issue and resume to retry that scan. |
| `GDScript OCR mirror is missing or invalid` | A `.gd` change requires the mirror pass; the scan was retried twice and still lacked a valid mirror report, so no scan or token reservation was consumed. Inspect the OCR logs and resume. |
| `--resume uses persisted OCR provider/model` | Budget limits may change on resume; provider and model stay fixed for the round. Finish or resolve this round before changing them. |
| `pre-push gate failed; logs preserved ...` | The driver is starting a bounded repair, or stopped because its repair budget is exhausted. Read the named `ci-check-N/` logs; do not rerun the unchanged tree merely to fish for green. |
| `gate-repair worker produced no commits` | The repair returned done without changing HEAD, so no retry is permitted. Inspect its result and logs, resolve the issue, and resume. |
| `push failed outside the local gate` | Credential, network, usage, or another non-gate failure. The captured stderr/stdout tail and log paths are printed; repair that external cause, since no repair worker is launched automatically. |
| `origin/dev does not match ...` | Do not push manually around the driver. Inspect local/remote history and resume only after the expected base/head relationship is restored. |
| `control plane changed; restart factory` | Expected successful stop. Start a new invocation to use the updated tooling. |

### Locks and signals

The lock is per repository checkout and is held through OCR, push, and completion.
Normal exit and handled signals remove a lock owned by that process. Interrupting
a run preserves round state and forwards termination to the active child where
possible.

After an uncatchable termination such as `kill -9`, a stale lock can remain. Check
`TEMP/factory/lock/pid` and verify that no factory process is still running before
manually removing only the stale lock directory. Keep the round state for
`--resume`.

## 11. Artifacts and logs

Each round has a UTC timestamp/PID directory:

```text
TEMP/factory/
├── active.json                    # Pointer/state for the unfinished round
├── lock/                          # Per-checkout mutex while running
 └── <round-id>/
     ├── state.json                 # Versioned selector, phase, base, and budgets
     ├── events.jsonl               # Append-only phase/attempt/stop event log
     ├── stats.json                 # Rebuilt per-round token/cost/duration/finding statistics
     ├── implementation-result.json # Strict worker result
    ├── implementation.stderr.log  # Worker diagnostics
    ├── omp/                       # Resumable per-phase OMP sessions
    ├── ocr-N.json                 # Main hosted OCR report
    ├── ocr-N-gdscript.json        # GDScript mirror report, when applicable
    ├── ocr-findings-N.json        # Canonical findings used by the driver
    ├── ocr-triage-N.json          # Confirmed/unconfirmed dispositions plus evidence
    ├── push-N.stdout.log          # Output for each push attempt
    ├── push-N.stderr.log
    ├── ci-check-N/                # Detailed pre-push gate logs for that attempt
    └── *.stdout.log / *.stderr.log
```

`N` is the OCR scan number. Temporary triage/fix working files use the same round
directory; `ocr-triage.json` is bound to the current scan and copied to
`ocr-triage-N.json` after its fixes. Prior dispositions are indexed by finding
fingerprint for carry-forward. Round directories and OMP sessions are mode `0700`;
state and reports are mode `0600` where the driver creates them. `TEMP/` is
gitignored, so these artifacts are not committed.

 Treat the logs as potentially sensitive source-bearing data. Do not paste complete
 reports or credentials into public issues. Use the round ID and specific finding
 references when asking for help.

### Statistics

Each round maintains an append-only `events.jsonl` and a rebuilt, mode-`0600`
`stats.json`. The driver records round identity/outcome, every phase and attempt
(implementation, triage, each confirmed fix, gate repair), OMP session token and
provider-cost totals from its JSONL logs, OCR scan attempts and findings counts,
triage confirmed/unconfirmed/carried counts, fix outcomes/commits, push attempts,
limits/overrides, and UTC timestamps/durations. It records metadata only: never
prompt text, source text, finding content, or environment values.

Query the active or completed rounds:

```bash
scripts/factory stats                 # human summary of every round
scripts/factory stats <round-id>      # one round
scripts/factory stats all --json      # machine-readable all rounds
```

`stats.json` is the source of truth. A round with no `events.jsonl` (older rounds)
is skipped by `stats`, or can be bootstrapped with
`python3 scripts/factory-stats.py bootstrap TEMP/factory/<round-id>`. OCR actual
token usage remains `null` with an explicit reason; reservations and per-pass caps
are recorded. OMP provider-reported cost may be `0` for an unpriced subscription.

## 12. Exit status

| Status | Meaning |
| --- | --- |
| `0` | Requested rounds completed, the selected scope was empty/drained, or a resumed round completed. A control-plane restart message can accompany success after a verified push. |
| `1` | General refusal, blocked worker, invalid repository state, budget exhaustion, or failed verification. State is preserved where a round was active. |
| `2` | Command-line usage error. |
| `3` | OMP's per-process cost cap was reached. |
| `4` | OMP failed structured-output/schema validation. |
| `124` | A driver's outer child-process timeout expired. |
| Other nonzero | Propagated OMP, OCR, GitHub, or push failure where applicable. |

A zero exit means the requested factory operation finished; it does not mean a PR
was opened or `main` changed.

## 13. Verification without a live factory round

```bash
scripts/factory --help
scripts/factory --dry-run --area BUILD
scripts/factory selftest
```

The selftest uses temporary repositories and PATH stubs for OMP, OCR, and GitHub.
It makes no live model or network calls and does not push this repository. The
repository tooling gate also runs it:

```bash
scripts/tooling-smoke
```

## 14. Operational checklist

Before an unattended run:

- [ ] `dev` is checked out, clean, signed-commit capable, and equal to `origin/dev`.
- [ ] No open `dev` to `main` PR is freezing the branch.
- [ ] No other agent or editor will mutate this checkout.
- [ ] `omp stats --json` works and the intended default model is selected.
- [ ] `ocr llm test` succeeds with the hosted provider.
- [ ] `GPTY_OCR_PROVIDER` and `GPTY_OCR_MODEL` are set for a new round.
- [ ] `scripts/bot-token --check` and `gh auth status` succeed.
- [ ] The selector and all cost/time/token limits match what may be published to
      nightly without another review.
- [ ] You understand that the worker is auto-approved and hosted OCR receives the
      round's source diff.

While running, watch the selected row, current phase, OCR scan/fix count, budget
messages, push attempts and gate repairs, and the final `origin/dev` verification.
A successful round may have more than one push attempt only after committed gate
repairs and a fresh OCR pass. On any refusal,
inspect the named artifact and use `--resume`; do not improvise a second cleanup or
push path.
